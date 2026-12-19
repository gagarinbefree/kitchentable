using System.Globalization;
using System.Net;
using System.Security.Cryptography;
using Lib.Net.Http.WebPush;
using Lib.Net.Http.WebPush.Authentication;
using Microsoft.Extensions.Caching.Memory;
using Google.Cloud.Firestore;
using Microsoft.IdentityModel.Tokens;

namespace KitchenTable.Infrastructure;

public sealed class WebPushAuthorization : IVapidTokenCache, IDisposable
{
    private readonly MemoryCache tokens = new(new MemoryCacheOptions { SizeLimit = 64 });
    public VapidAuthentication Authentication { get; }

    public WebPushAuthorization(string pem)
    {
        using var key = ECDsa.Create();
        key.ImportFromPem(pem);
        var parameters = key.ExportParameters(true);
        var point = parameters.Q;
        Authentication = new VapidAuthentication(
            Base64UrlEncoder.Encode((byte[])[4, .. point.X!, .. point.Y!]),
            Base64UrlEncoder.Encode(parameters.D!))
        {
            Subject = "mailto:gagarinbefree@gmail.com",
            TokenCache = this
        };
    }

    public string For(string origin) => "vapid " + Authentication.GetVapidSchemeAuthenticationHeaderValueParameter(origin);
    public void Put(string audience, DateTimeOffset expiration, string token) =>
        tokens.Set(audience, token, new MemoryCacheEntryOptions { AbsoluteExpiration = expiration.AddMinutes(-10), Size = 1 });
    public string? Get(string audience) => tokens.Get<string>(audience);
    public void Dispose() { Authentication.Dispose(); tokens.Dispose(); }
}

public sealed class WebCallPush(IHttpClientFactory clients, IConfiguration config)
{
    private readonly Lazy<WebPushAuthorization> signer = new(() =>
        new WebPushAuthorization(File.ReadAllText(config["WebPush:KeyFile"] ?? "/run/secrets/web-push.pem")));

    public async Task SendMessage(DocumentSnapshot registration, TimeSpan remaining, CancellationToken ct, bool photo = false, bool video = false, bool voice = false, bool file = false)
    {
        if (!registration.TryGetValue<string>("p256dh", out var p256dh)
            || !registration.TryGetValue<string>("auth", out var auth)
            || Endpoint(registration.GetValue<string>("endpoint")) is not { } endpoint) return;
        using var http = clients.CreateClient("web-push");

        var service = new PushServiceClient(http) { AutoRetryAfter = false, DefaultAuthentication = signer.Value.Authentication };
        var subscription = new PushSubscription
        {
            Endpoint = endpoint.AbsoluteUri,
            Keys = new Dictionary<string, string> { { "auth", auth }, { "p256dh", p256dh } }
        };
        var message = new PushMessage(file ? "{\"type\":\"file\"}" : voice ? "{\"type\":\"voice\"}" : video ? "{\"type\":\"roundVideo\"}" : photo ? "{\"type\":\"photo\"}" : "{\"type\":\"message\"}")
        {
            TimeToLive = Math.Max(0, (int)remaining.TotalSeconds),
            // APNs validates the Base64URL encoding of the coalescing topic.
            Topic = Base64UrlEncoder.Encode("messages"),
            Urgency = PushMessageUrgency.High
        };
        try { await service.RequestPushMessageDeliveryAsync(subscription, message, ct); }
        catch (PushServiceClientException e) when (e.StatusCode is HttpStatusCode.Gone or HttpStatusCode.NotFound)
        {
            try { await registration.Reference.DeleteAsync(Precondition.LastUpdated(registration.UpdateTime!.Value), ct); }
            catch (Grpc.Core.RpcException ex) when (ex.StatusCode == Grpc.Core.StatusCode.FailedPrecondition) { }
        }
        catch (CryptographicException) { /* Malformed subscriber key. A later registration can replace it. */ }
    }

    public static Uri? Endpoint(string value)
    {
        if (value.Length > 2048 || !Uri.TryCreate(value, UriKind.Absolute, out var uri)
            || uri.Scheme != "https" || !uri.IsDefaultPort || uri.UserInfo.Length != 0
            || uri.Fragment.Length != 0 || uri.AbsolutePath.Length <= 1) return null;
        var host = uri.IdnHost;
        var allowed = host.EndsWith(".push.apple.com", StringComparison.Ordinal)
            || (host == "fcm.googleapis.com" && uri.AbsolutePath.StartsWith("/fcm/send/", StringComparison.Ordinal))
            || host == "updates.push.services.mozilla.com";
        return allowed ? uri : null;
    }

    public async Task Send(DocumentReference device, DocumentReference marker, DateTimeOffset deadline, CancellationToken ct)
    {
        var registration = await device.GetSnapshotAsync(ct);
        if (!registration.Exists || Endpoint(registration.GetValue<string>("endpoint")) is not { } endpoint) return;
        if ((await marker.GetSnapshotAsync(ct)).Exists) return;
        var ttl = (int)Math.Ceiling((deadline - DateTimeOffset.UtcNow).TotalSeconds);
        if (ttl <= 0) return;
        // A payload-free push only signals an incoming call. The authenticated app resolves who is calling.
        using var request = new HttpRequestMessage(HttpMethod.Post, endpoint) { Content = new ByteArrayContent([]) };
        request.Headers.TryAddWithoutValidation("Authorization", signer.Value.For(endpoint.GetLeftPart(UriPartial.Authority)));
        request.Headers.Add("TTL", Math.Min(45, ttl).ToString(CultureInfo.InvariantCulture));
        request.Headers.Add("Urgency", "high");
        using var response = await clients.CreateClient("web-push").SendAsync(request, ct);
        if (response.StatusCode is HttpStatusCode.Gone or HttpStatusCode.NotFound)
        {
            try { await device.DeleteAsync(Precondition.LastUpdated(registration.UpdateTime!.Value), ct); }
            catch (Grpc.Core.RpcException error) when (error.StatusCode == Grpc.Core.StatusCode.FailedPrecondition) { }
            return;
        }
        response.EnsureSuccessStatusCode();
        await marker.SetAsync(new Dictionary<string, object> { ["sentAt"] = FieldValue.ServerTimestamp }, cancellationToken: ct);
    }
}
