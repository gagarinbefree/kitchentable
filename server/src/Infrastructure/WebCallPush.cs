using System.Globalization;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Google.Cloud.Firestore;
using Microsoft.IdentityModel.Tokens;

namespace KitchenTable.Infrastructure;

public sealed class WebPushAuthorization(string pem)
{
    private readonly Dictionary<string, (DateTimeOffset Expiry, string Header)> headers = new();

    public string For(string origin)
    {
        lock (headers)
        {
            var now = DateTimeOffset.UtcNow;
            if (headers.TryGetValue(origin, out var current) && current.Expiry > now.AddMinutes(10))
                return current.Header;
            using var key = ECDsa.Create();
            key.ImportFromPem(pem);
            var point = key.ExportParameters(false).Q;
            var publicKey = Base64UrlEncoder.Encode((byte[])[4, .. point.X!, .. point.Y!]);
            var expiry = now.AddHours(12);
            var claims = JsonSerializer.SerializeToUtf8Bytes(new
            {
                aud = origin, exp = expiry.ToUnixTimeSeconds(), sub = "mailto:gagarinbefree@gmail.com"
            });
            var unsigned = Base64UrlEncoder.Encode("{\"alg\":\"ES256\",\"typ\":\"JWT\"}") + "." + Base64UrlEncoder.Encode(claims);
            var signature = key.SignData(Encoding.ASCII.GetBytes(unsigned), HashAlgorithmName.SHA256);
            var header = $"vapid t={unsigned}.{Base64UrlEncoder.Encode(signature)}, k={publicKey}";
            headers[origin] = (expiry, header);
            return header;
        }
    }
}

public sealed class WebCallPush(IHttpClientFactory clients, IConfiguration config)
{
    private readonly Lazy<WebPushAuthorization> signer = new(() =>
        new WebPushAuthorization(File.ReadAllText(config["WebPush:KeyFile"] ?? "/run/secrets/web-push.pem")));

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
