using System.Net;
using System.Security.Cryptography;
using Microsoft.Extensions.Configuration;
using Microsoft.IdentityModel.Tokens;
using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Xunit;
namespace KitchenTable.Tests;

public class MessagePushTests
{
    [Fact, Trait("Category", "Unit")]
    public async Task English_is_used_only_for_the_selected_installation()
    {
        using var payload = MessagePushWorker.AndroidPayload("example", null, Timestamp.GetCurrentTimestamp(),
            TimeSpan.FromMinutes(1), english: true);
        using var json = System.Text.Json.JsonDocument.Parse(await payload.ReadAsStringAsync());
        Assert.Equal("New message", json.RootElement.GetProperty("message").GetProperty("notification").GetProperty("body").GetString());
        using var call = System.Text.Json.JsonDocument.Parse(WebCallPush.CallPayload(false, DateTimeOffset.UtcNow, english: true));
        var notice = call.RootElement.GetProperty("notification");
        Assert.Equal("en", notice.GetProperty("lang").GetString());
        Assert.Contains("Incoming video call", notice.GetProperty("body").GetString());
    }

    [Fact, Trait("Category", "Unit")]
    public async Task Admin_push_identifies_a_request_without_disclosing_the_two_profiles()
    {
        using var payload = MessagePushWorker.AndroidPayload("example", null, Timestamp.GetCurrentTimestamp(),
            TimeSpan.FromHours(24), approval: true);
        using var json = System.Text.Json.JsonDocument.Parse(await payload.ReadAsStringAsync());
        Assert.Equal("Заявка на добавление абонента", json.RootElement.GetProperty("message").GetProperty("notification").GetProperty("body").GetString());
    }

    [Fact, Trait("Category", "Unit")]
    public async Task Voice_notification_is_distinct_from_a_photo()
    {
        using var payload = MessagePushWorker.AndroidPayload("example", null, Timestamp.GetCurrentTimestamp(),
            TimeSpan.FromMinutes(1), photo: true, voice: true);
        using var json = System.Text.Json.JsonDocument.Parse(await payload.ReadAsStringAsync());
        Assert.Equal("Голосовое сообщение", json.RootElement.GetProperty("message").GetProperty("notification").GetProperty("body").GetString());
    }

    [Fact, Trait("Category", "Unit")]
    public async Task File_notification_is_distinct_from_a_photo()
    {
        using var payload = MessagePushWorker.AndroidPayload("example", null, Timestamp.GetCurrentTimestamp(),
            TimeSpan.FromMinutes(1), photo: true, file: true);
        using var json = System.Text.Json.JsonDocument.Parse(await payload.ReadAsStringAsync());
        Assert.Equal("Файл", json.RootElement.GetProperty("message").GetProperty("notification").GetProperty("body").GetString());
    }

    [Theory, Trait("Category", "Unit")]
    [InlineData(null, "direct_message")]
    [InlineData("group42", "group_message:group42")]
    public async Task Android_alert_identifies_the_chat_and_uses_the_message_time(string? group, string tag)
    {
        var stamp = Timestamp.FromDateTime(new DateTime(2026, 12, 1, 12, 30, 15, DateTimeKind.Utc));
        using var payload = MessagePushWorker.AndroidPayload("example", group, stamp, TimeSpan.FromMinutes(1));
        using var json = System.Text.Json.JsonDocument.Parse(await payload.ReadAsStringAsync());
        var alert = json.RootElement.GetProperty("message").GetProperty("android").GetProperty("notification");
        Assert.Equal(tag, alert.GetProperty("tag").GetString());
        Assert.Equal(stamp.ToDateTime(), alert.GetProperty("event_time").GetDateTime());
    }

    [Fact, Trait("Category", "MessagePushIntegration")]
    public async Task Resume_after_a_saved_document_preserves_messages_with_the_same_timestamp()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var messages = db.Collection("testStreams").Document().Collection("messages");
        var first = messages.Document("a");
        var second = messages.Document("b");
        var cursor = db.Collection("testCursors").Document();
        var stamp = Timestamp.FromDateTime(DateTime.UtcNow.AddDays(1));
        var batch = db.StartBatch();
        var message = new Dictionary<string, object> { ["sentAt"] = stamp };
        batch.Set(first, message);
        batch.Set(second, message);
        batch.Set(cursor, new Dictionary<string, object> { ["at"] = stamp, ["document"] = first });
        await batch.CommitAsync();
        var saved = await cursor.GetSnapshotAsync();
        // Use the timestamp precision actually persisted by Firestore.
        var query = MessagePushWorker.ResumeMessages(db, saved.GetValue<Timestamp>("at"), saved);
        var next = await query.Limit(1).GetSnapshotAsync();
        Assert.Equal(second, Assert.Single(next.Documents).Reference);
    }

    private sealed class CapturePush : HttpMessageHandler, IHttpClientFactory
    {
        public string Topic { get; init; } = "messages";
        public int Requests { get; private set; }
        public HttpClient CreateClient(string name) => new(this, disposeHandler: false);
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Assert.Equal("vapid", request.Headers.Authorization?.Scheme);
            Assert.Equal("web.push.apple.com", request.RequestUri!.Host);
            Assert.Contains("aes128gcm", request.Content!.Headers.ContentEncoding);
            var topic = request.Headers.GetValues("Topic").Single();
            Assert.InRange(topic.Length, 1, 32);
            Assert.Equal(Topic, System.Text.Encoding.UTF8.GetString(Base64UrlEncoder.DecodeBytes(topic)));
            if (Topic == "calls")
            {
                Assert.InRange(int.Parse(request.Headers.GetValues("TTL").Single()), 1, 45);
                Assert.Equal("high", request.Headers.GetValues("Urgency").Single());
            }
            var encrypted = await request.Content.ReadAsByteArrayAsync(ct);
            Assert.True(encrypted.Length > 86);
            Requests++;
            return new HttpResponseMessage(HttpStatusCode.Created);
        }
    }

    [Fact, Trait("Category", "MessagePushIntegration")]
    public async Task Call_alert_is_encrypted_urgent_expires_and_is_sent_only_once()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var registration = db.Collection("testRegistrations").Document();
        var marker = db.Collection("testCallMarkers").Document();
        using var key = ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256);
        using var signing = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var pem = Path.GetTempFileName();
        try
        {
            await File.WriteAllTextAsync(pem, signing.ExportECPrivateKeyPem());
            var capture = new CapturePush { Topic = "calls" };
            var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?> { { "WebPush:KeyFile", pem } }).Build();
            var service = new WebCallPush(capture, config);
            var q = key.ExportParameters(false).Q;
            await registration.SetAsync(new Dictionary<string, object> {
                {"endpoint","https://web.push.apple.com/example"},
                {"p256dh",Base64UrlEncoder.Encode((byte[])[4,..q.X!,..q.Y!])},{"auth",Base64UrlEncoder.Encode(RandomNumberGenerator.GetBytes(16))}
            });
            await service.Send(registration, marker, DateTimeOffset.UtcNow.AddSeconds(-1), default);
            Assert.Equal(0, capture.Requests);
            var deadline = DateTimeOffset.UtcNow.AddSeconds(40);
            await service.Send(registration, marker, deadline, default);
            await service.Send(registration, marker, deadline, default);
            Assert.Equal(1, capture.Requests);
        }
        finally { File.Delete(pem); }
    }

    [Fact, Trait("Category", "MessagePushIntegration")]
    public async Task Sends_encrypted_message_using_current_web_keys_but_skips_legacy_call_only_subscription()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var registration = db.Collection("testRegistrations").Document();
        using var clientKey = ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256);
        using var signing = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var pem = Path.GetTempFileName();
        try
        {
            await File.WriteAllTextAsync(pem, signing.ExportECPrivateKeyPem());
            var capture = new CapturePush();
            var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?> { { "WebPush:KeyFile", pem } }).Build();
            var service = new WebCallPush(capture, config);
            await registration.SetAsync(new Dictionary<string, object> { { "endpoint", "https://web.push.apple.com/example" } });
            await service.SendMessage(await registration.GetSnapshotAsync(), TimeSpan.FromMinutes(1), default);
            Assert.Equal(0, capture.Requests);
            var q = clientKey.ExportParameters(false).Q;
            await registration.UpdateAsync(new Dictionary<string, object>{
                {"p256dh",Base64UrlEncoder.Encode((byte[])[4,..q.X!,..q.Y!])},{"auth",Base64UrlEncoder.Encode(RandomNumberGenerator.GetBytes(16))}
            });
            await service.SendMessage(await registration.GetSnapshotAsync(), TimeSpan.FromMinutes(1), default);
            Assert.Equal(1, capture.Requests);
        }
        finally { File.Delete(pem); }
    }

    [Fact, Trait("Category", "MessagePushIntegration")]
    public async Task Notify_only_the_unread_recipient_copy_and_current_eligible_group_members()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var group = db.Collection("groups").Document();
        var stamp = Timestamp.GetCurrentTimestamp();
        var batch = db.StartBatch();
        batch.Set(group, new Dictionary<string, object> { { "owner", 11 } });
        foreach (var (number, state, joined) in new[] { (11, "active", -1), (12, "active", -1), (13, "invited", -1), (14, "active", 1), (15, "active", -1) })
        {
            var data = new Dictionary<string, object> { { "number", number }, { "state", state }, { "joinedAt", Timestamp.FromDateTime(stamp.ToDateTime().AddSeconds(joined)) } };
            if (number == 15) { data["readAt"] = stamp; data["readId"] = "zzzzzzzzzzzzzzzzzzzz"; }
            batch.Set(group.Collection("groupMembers").Document(number.ToString()), data);
        }
        var post = group.Collection("messages").Document();
        var direct = db.Document("subscribers/22/messages/9981");
        var self = db.Document("subscribers/21/messages/9981");
        var text = new Dictionary<string, object> { { "sender", 21 }, { "recipient", 22 }, { "id", 9981 }, { "sentAt", stamp } };
        batch.Set(direct, text); batch.Set(self, text); batch.Set(post, new Dictionary<string, object> { { "sentAt", stamp }, { "sender", 11 } });
        await batch.CommitAsync();
        Assert.Equal(new long[] { 12 }, await MessagePushWorker.Recipients(await post.GetSnapshotAsync(), default));
        Assert.Equal(new long[] { 22 }, await MessagePushWorker.Recipients(await direct.GetSnapshotAsync(), default));
        Assert.Empty(await MessagePushWorker.Recipients(await self.GetSnapshotAsync(), default));
        await db.Document("subscribers/21/receipts/22/progress/read").SetAsync(new Dictionary<string, object> { { "id", 9981 } });
        Assert.Empty(await MessagePushWorker.Recipients(await direct.GetSnapshotAsync(), default));
        await group.UpdateAsync("deleting", true);
        Assert.Empty(await MessagePushWorker.Recipients(await post.GetSnapshotAsync(), default));
    }
}
