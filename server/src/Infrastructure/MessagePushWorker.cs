using System.Globalization;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using Google.Cloud.Firestore;
using Grpc.Core;

namespace KitchenTable.Infrastructure;

public sealed class MessagePushWorker(TurnAccess access, WebCallPush web, IHttpClientFactory clients,
    ILogger<MessagePushWorker> logger) : BackgroundService
{
    private static readonly TimeSpan Lifetime = TimeSpan.FromHours(24);
    private FirestoreDb Db => access.Database;
    protected override Task ExecuteAsync(CancellationToken ct) => Task.WhenAll(Watch(ct), Retry(ct));

    private async Task Watch(CancellationToken ct)
    {
        var cursor = Db.Document("system/messagePushCursor");
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var position = await cursor.GetSnapshotAsync(ct);
                if (!position.Exists)
                {
                    // First deployment starts with new messages. Restarts resume the saved cursor.
                    try { await cursor.CreateAsync(new Dictionary<string, object> { { "at", FieldValue.ServerTimestamp } }, ct); }
                    catch (RpcException e) when (e.StatusCode == StatusCode.AlreadyExists) { }
                    continue;
                }
                var floor = Timestamp.FromDateTime(DateTime.UtcNow - Lifetime);
                var stream = ResumeMessages(Db, floor, position);
                var listener = stream.Listen(async (snapshot, token) =>
                {
                    DocumentSnapshot? last = null;
                    foreach (var change in snapshot.Changes.Where(c => c.ChangeType == DocumentChange.Type.Added).OrderBy(c => c.NewIndex))
                    {
                        last = change.Document;
                        var recipients = await Recipients(last, token);
                        foreach (var recipient in recipients)
                            await DeliverOrQueue(last, recipient, "all", token);
                    }
                    if (last != null)
                        await cursor.SetAsync(new Dictionary<string, object> { { "at", last.GetValue<Timestamp>("sentAt") }, { "document", last.Reference } }, cancellationToken: token);
                }, ct);
                try { await Task.WhenAny(listener.ListenerTask, Task.Delay(TimeSpan.FromHours(1), ct)); }
                finally { await listener.StopAsync(CancellationToken.None); }
                await listener.ListenerTask;
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { return; }
            catch (Exception e) { logger.LogWarning("Message push listener retry ({Type}).", e.GetType().Name); await Task.Delay(5000, ct); }
        }
    }

    public static Query ResumeMessages(FirestoreDb db, Timestamp floor, DocumentSnapshot position)
    {
        var query = db.CollectionGroup("messages").WhereGreaterThanOrEqualTo("sentAt", floor)
            .OrderBy("sentAt").OrderBy(FieldPath.DocumentId);
        var at = position.GetValue<Timestamp>("at");
        if (at < floor) return query;
        return position.TryGetValue<DocumentReference>("document", out var document)
            ? query.StartAfter(at, document)
            : query.StartAt(at);
    }

    // Release posts carry the administrator's byline but have no sending device.
    // Older releases were the only server-written bilingual news posts.
    private static bool IsRelease(DocumentSnapshot message) =>
        message.Reference.Parent.Parent is { Id: NewsGroup.Id, Parent.Id: "groups", Parent.Parent: null } &&
        message.GetValue<long>("sender") == AdministratorContacts.Number &&
        (message.TryGetValue<bool>("release", out var release) ? release : message.ContainsField("bodyEn"));

    public static async Task<List<long>> Recipients(DocumentSnapshot message, CancellationToken ct)
    {
        var parent = message.Reference.Parent.Parent;
        if (!message.Exists || parent == null || parent.Parent.Parent != null) return [];
        var sender = message.GetValue<long>("sender");
        if (parent.Parent.Id == "subscribers")
        {
            var recipient = message.GetValue<long>("recipient");
            if (sender == recipient || parent.Id != recipient.ToString(CultureInfo.InvariantCulture)) return [];
            if (message.ContainsField("approvalId"))
                return recipient == AdministratorContacts.Number && message.GetValue<string>("status") == "pending" &&
                    message.GetValue<Timestamp>("expiresAt") > Timestamp.GetCurrentTimestamp() ? [recipient] : [];
            var receipt = await message.Reference.Database.Document($"subscribers/{sender}/receipts/{recipient}/progress/read").GetSnapshotAsync(ct);
            return receipt.TryGetValue<long>("id", out var read) && read >= message.GetValue<long>("id") ? [] : [recipient];
        }
        if (parent.Parent.Id != "groups") return [];
        var header = await parent.GetSnapshotAsync(ct);
        if (!header.Exists || header.ContainsField("deleting") || header.ContainsField("deleted")) return [];
        var members = await parent.Collection("groupMembers").WhereEqualTo("state", "active").GetSnapshotAsync(ct);
        var sent = message.GetValue<Timestamp>("sentAt");
        var release = IsRelease(message);
        return members.Documents.Where(m => (release || m.GetValue<long>("number") != sender) && m.GetValue<Timestamp>("joinedAt") <= sent
            && (!m.TryGetValue<Timestamp>("readAt", out var readAt) || readAt < sent ||
                (readAt == sent && string.CompareOrdinal(m.GetValue<string>("readId"), message.Id) < 0)))
            .Select(m => m.GetValue<long>("number")).ToList();
    }

    private async Task DeliverOrQueue(DocumentSnapshot message, long recipient, string platform, CancellationToken ct, DocumentSnapshot? device = null)
    {
        try
        {
            if (device == null) await Deliver(message, recipient, platform, ct);
            else
            {
                var remaining = message.GetValue<Timestamp>("sentAt").ToDateTime() + Lifetime - DateTime.UtcNow;
                if (remaining > TimeSpan.Zero)
                    await DeliverOne(message,device.ContainsField("endpoint") ? "web" : "android",device,remaining,ct);
            }
        }
        catch (Exception error) when (!ct.IsCancellationRequested)
        {
            logger.LogWarning("Message push {Platform} queued for retry ({Type}).", platform, error.GetType().Name);
            var path = message.Reference.Path;
            var key = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes($"{path}:{recipient}:{platform}")));
            await Db.Collection("messagePushRetries").Document(key).SetAsync(new Dictionary<string, object>{
                {"document",message.Reference},{"recipient",recipient},{"platform",platform},{"due",Timestamp.FromDateTime(DateTime.UtcNow.AddMinutes(1))},
                {"expires",Timestamp.FromDateTime(message.GetValue<Timestamp>("sentAt").ToDateTime()+Lifetime)}
            }, cancellationToken: ct);
        }
    }

    private async Task Retry(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var rows = await Db.Collection("messagePushRetries").WhereLessThanOrEqualTo("due", Timestamp.GetCurrentTimestamp()).Limit(40).GetSnapshotAsync(ct);
                foreach (var row in rows.Documents)
                {
                    try
                    {
                        if (row.GetValue<Timestamp>("expires") > Timestamp.GetCurrentTimestamp())
                        {
                            var message = await row.GetValue<DocumentReference>("document").GetSnapshotAsync(ct);
                            var recipient = row.GetValue<long>("recipient");
                            if ((await Recipients(message, ct)).Contains(recipient)) await Deliver(message, recipient, row.GetValue<string>("platform"), ct);
                        }
                        await row.Reference.DeleteAsync(cancellationToken: ct);
                    }
                    catch (Exception) when (!ct.IsCancellationRequested)
                    {
                        await row.Reference.UpdateAsync("due", Timestamp.FromDateTime(DateTime.UtcNow.AddMinutes(5)), cancellationToken: ct);
                    }
                }
            }
            catch (Exception ex) when (!ct.IsCancellationRequested) { logger.LogWarning("Message push retry queue unavailable ({Type}).", ex.GetType().Name); }
            await Task.Delay(TimeSpan.FromMinutes(1), ct);
        }
    }

    private async Task Deliver(DocumentSnapshot message, long recipient, string platform, CancellationToken ct)
    {
        var remaining = message.GetValue<Timestamp>("sentAt").ToDateTime() + Lifetime - DateTime.UtcNow;
        if (remaining <= TimeSpan.Zero) return;
        var registrations = await Db.Collection($"subscribers/{recipient}/push").GetSnapshotAsync(ct);
        var targets = CallPushWorker.Registrations(registrations);
        if (platform == "all")
        {
            await Task.WhenAll(targets.Select(d=>DeliverOrQueue(message,recipient,"device:"+d.Id,ct,d)));
            return;
        }
        // Also drain retry records created before per-device delivery.
        await Task.WhenAll(targets
            .Where(d=>platform.StartsWith("device:",StringComparison.Ordinal)
                ? platform == "device:"+d.Id : d.ContainsField("endpoint")== (platform=="web"))
            .Select(d=>DeliverOne(message,d.ContainsField("endpoint") ? "web" : "android",d,remaining,ct)));
    }

    private async Task DeliverOne(DocumentSnapshot message,string platform,DocumentSnapshot registration,TimeSpan remaining,CancellationToken ct)
    {
        var voice = message.ContainsField("voiceSeconds");
        var file = message.ContainsField("fileName");
        var approval = message.ContainsField("approvalId");
        var release = IsRelease(message);
        if (platform == "web") { await web.SendMessage(registration, remaining, ct, message.ContainsField("photoId"), message.ContainsField("roundSeconds"), voice, file, approval, release); return; }
        using var request = new HttpRequestMessage(HttpMethod.Post, $"https://fcm.googleapis.com/v1/projects/{access.Project}/messages:send");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", await access.FcmAccessToken(ct));
        var conversation = message.Reference.Parent.Parent!;
        request.Content = AndroidPayload(registration.GetValue<string>("token"),
            conversation.Parent.Id == "groups" ? conversation.Id : null, message.GetValue<Timestamp>("sentAt"), remaining, message.ContainsField("photoId"), message.ContainsField("roundSeconds"), voice, file, approval, WebCallPush.UsesEnglish(registration), release);
        using var response = await clients.CreateClient("fcm").SendAsync(request, ct);
        if (response.IsSuccessStatusCode) return;
        if (!(await response.Content.ReadAsStringAsync(ct)).Contains("UNREGISTERED", StringComparison.Ordinal))
            response.EnsureSuccessStatusCode();
        try { await registration.Reference.DeleteAsync(Precondition.LastUpdated(registration.UpdateTime!.Value), ct); }
        catch (RpcException e) when (e.StatusCode == StatusCode.FailedPrecondition) { }
    }

    public static HttpContent AndroidPayload(string token, string? groupId, Timestamp sentAt, TimeSpan remaining, bool photo = false, bool video = false, bool voice = false, bool file = false, bool approval = false, bool english = false, bool release = false)
    {
        var tag = groupId != null ? $"group_message:{groupId}" : "direct_message";
        return JsonContent.Create(new
        {
            message = new
            {
                token,
                notification = new { title = "KitchenTable", body = release
                    ? (english ? "A new version of KitchenTable is available" : "Вышла новая версия KitchenTable")
                    : english ? (approval ? "Contact request" : file ? "File" : voice ? "Voice message" : video ? "Video message" : photo ? "Photo" : "New message")
                    : approval ? "Заявка на добавление абонента" : file ? "Файл" : voice ? "Голосовое сообщение" : video ? "Видеокружок" : photo ? "Фото" : "Новое сообщение" },
                android = new
                {
                    priority = "high",
                    ttl = $"{(int)remaining.TotalSeconds}s",
                    collapse_key = release ? "releases" : "text_messages",
                    notification = new
                    {
                        tag, channel_id = "incoming_messages", icon = "ic_message_notification",
                        event_time = sentAt.ToDateTime()
                    }
                }
            }
        });
    }
}
