using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.WebUtilities;

namespace KitchenTable.Infrastructure;

public sealed class FirebaseSubscriberTokens : IDisposable
{
    private readonly string? account;
    private readonly RSA? signingKey;

    public FirebaseSubscriberTokens(IConfiguration configuration)
    {
        account = configuration["Firebase:ServiceAccount"];
        var path = configuration["Firebase:PrivateKeyFile"];
        if (string.IsNullOrEmpty(account) && string.IsNullOrEmpty(path)) return;
        if (string.IsNullOrWhiteSpace(account) || string.IsNullOrWhiteSpace(path))
            throw new InvalidOperationException("Configure both Firebase signer settings.");
        signingKey = RSA.Create();
        signingKey.ImportFromPem(File.ReadAllText(path));
    }

    public string? ForSubscriber(long number, string session = "", string device = "")
    {
        if (signingKey is null) return null;
        lock (signingKey) return Sign(number, account!, signingKey, DateTimeOffset.UtcNow, session, device);
    }

    public static string Sign(long number, string account, RSA key, DateTimeOffset now, string session = "", string device = "")
    {
        var header = WebEncoders.Base64UrlEncode(JsonSerializer.SerializeToUtf8Bytes(new { alg = "RS256", typ = "JWT" }));
        var payload = WebEncoders.Base64UrlEncode(JsonSerializer.SerializeToUtf8Bytes(new
        {
            iss = account, sub = account, uid = number.ToString(CultureInfo.InvariantCulture),
            claims = new { session, device },
            aud = "https://identitytoolkit.googleapis.com/google.identity.identitytoolkit.v1.IdentityToolkit",
            iat = now.ToUnixTimeSeconds(), exp = now.AddMinutes(5).ToUnixTimeSeconds()
        }));
        var input = header + "." + payload;
        var signature = key.SignData(Encoding.ASCII.GetBytes(input), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        return input + "." + WebEncoders.Base64UrlEncode(signature);
    }

    public void Dispose() => signingKey?.Dispose();
}
