using System.Globalization;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using Google.Cloud.Firestore;
using KitchenTable.Domain;

namespace KitchenTable.Infrastructure;

public sealed class CallPushWorker(TurnAccess access, IHttpClientFactory clients, WebCallPush webPush,
    ILogger<CallPushWorker> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        while (!stoppingToken.IsCancellationRequested)
        {
            var listener = access.Database.Collection("calls").WhereEqualTo("state", "ringing")
                .OrderByDescending("createdAt").Limit(100)
                .Listen(async (snapshot, ct) =>
                {
                    await Task.WhenAll(snapshot.Changes.Select(async change =>
                    {
                        for (var attempt = 0; attempt < 3 && !ct.IsCancellationRequested; attempt++)
                        {
                            try
                            {
                                await Dispatch(change.Document.Reference,
                                    change.ChangeType == DocumentChange.Type.Removed, ct);
                                return;
                            }
                            catch (OperationCanceledException) when (ct.IsCancellationRequested) { return; }
                            catch (Exception error)
                            {
                                logger.LogWarning("Call push attempt failed ({ErrorType}).", error.GetType().Name);
                                await Task.Delay(TimeSpan.FromSeconds(attempt + 1), ct);
                            }
                        }
                    }));
                }, stoppingToken);
            try { await listener.ListenerTask; }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested) { break; }
            catch (Exception error)
            {
                logger.LogWarning("Call push listener reconnecting ({ErrorType}).", error.GetType().Name);
            }
            finally
            {
                try { await listener.StopAsync(CancellationToken.None); }
                catch (Exception error) { logger.LogDebug("Listener stop completed with {ErrorType}.", error.GetType().Name); }
            }
            await Task.Delay(TimeSpan.FromSeconds(5), stoppingToken);
        }
    }

    private async Task Dispatch(DocumentReference reference, bool removed, CancellationToken ct)
    {
        var call = await reference.GetSnapshotAsync(ct);
        if (!call.Exists) return;
        var caller = call.GetValue<long>("caller");
        var callee = call.GetValue<long>("callee");
        var state = call.GetValue<string>("state");
        var created = call.GetValue<Timestamp>("createdAt").ToDateTimeOffset();
        var now = DateTimeOffset.UtcNow;
        if (removed)
        {
            if (state == "ringing" || created.AddMinutes(2) <= now) return;
        }
        else if (!CallPushPolicy.CanRing(caller, callee, state, created, now)) return;
        var deadline = removed ? now.AddSeconds(45) : created.AddSeconds(45);
        var devices = access.Database.Collection("subscribers").Document(callee.ToString(CultureInfo.InvariantCulture)).Collection("push");
        var markers = access.Database.Collection("callPushes");
        var voice = call.TryGetValue<bool>("voice", out var audioOnly) && audioOnly;
        var groupVideo = call.ContainsField("conference");
        var registrations = await devices.GetSnapshotAsync(ct);
        await Task.WhenAll(Registrations(registrations).Select(registration =>
        {
            if (registration.ContainsField("token"))
                return SendAndroid(reference, removed, voice, groupVideo, caller, callee, now, deadline, registration, ct);
            var kind = removed ? "ended" : "incoming";
            var marker = markers.Document($"{reference.Id}_{registration.Id}_{kind}");
            return webPush.Send(registration.Reference, marker, deadline, ct, voice, reference.Id, removed, groupVideo);
        }));
    }

    // During upgrades a legacy platform slot and a device slot may hold the same endpoint.
    internal static IEnumerable<DocumentSnapshot> Registrations(QuerySnapshot snapshot) =>
        snapshot.Documents.Where(d => d.ContainsField("token") || d.ContainsField("endpoint"))
            .OrderByDescending(d => d.Id.Length)
            .DistinctBy(d => d.TryGetValue<string>("token",out var token) ? token : d.GetValue<string>("endpoint"));

    private async Task SendAndroid(DocumentReference reference, bool removed, bool voice, bool groupVideo, long caller, long callee,
        DateTimeOffset now, DateTimeOffset deadline, DocumentSnapshot registration, CancellationToken ct)
    {
        var kind = removed ? "call_ended" : "incoming_call";
        var device=registration.Reference;
        var marker = access.Database.Collection("callPushes").Document($"{reference.Id}_{device.Id}_{kind}");
        if ((await marker.GetSnapshotAsync(ct)).Exists) return;
        var token = registration.GetValue<string>("token");
        var remaining = Math.Clamp((int)(deadline - now).TotalSeconds, 1, 45);
        using var request = new HttpRequestMessage(HttpMethod.Post,
            $"https://fcm.googleapis.com/v1/projects/{access.Project}/messages:send");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", await access.FcmAccessToken(ct));
        request.Content = JsonContent.Create(new
        {
            message = new
            {
                token,
                data = new Dictionary<string, string>
                {
                    ["type"] = kind, ["id"] = reference.Id,
                    ["voice"] = voice ? "true" : "false",
                    ["groupVideo"] = groupVideo ? "true" : "false",
                    ["caller"] = caller.ToString(CultureInfo.InvariantCulture),
                    ["callee"] = callee.ToString(CultureInfo.InvariantCulture),
                    ["expiresAt"] = deadline.ToUnixTimeMilliseconds().ToString(CultureInfo.InvariantCulture)
                },
                android = new { priority = "high", ttl = $"{remaining}s", collapse_key = reference.Id }
            }
        });
        using var response = await clients.CreateClient("fcm").SendAsync(request, ct);
        if (!response.IsSuccessStatusCode)
        {
            var error = await response.Content.ReadAsStringAsync(ct);
            if (error.Contains("UNREGISTERED", StringComparison.Ordinal))
            {
                try { await device.DeleteAsync(Precondition.LastUpdated(registration.UpdateTime!.Value), ct); }
                catch (Grpc.Core.RpcException e) when (e.StatusCode == Grpc.Core.StatusCode.FailedPrecondition)
                { logger.LogDebug("The FCM token was already rotated; retained the newer registration."); }
            }
            else throw new HttpRequestException($"FCM returned {(int)response.StatusCode}.");
        }
        await marker.SetAsync(new Dictionary<string, object> { ["sentAt"] = FieldValue.ServerTimestamp }, cancellationToken: ct);
    }
}
