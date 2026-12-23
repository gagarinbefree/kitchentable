using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class FirebaseSubscriberTests
{
    [Fact, Trait("Category", "Unit")]
    public void Issues_a_short_lived_signed_token_for_the_authenticated_number()
    {
        using var rsa = RSA.Create(2048);
        const string account = "subscriber@example.iam.gserviceaccount.com";
        var now = DateTimeOffset.FromUnixTimeSeconds(1700000000);
        var parts = FirebaseSubscriberTokens.Sign(42, account, rsa, now, "current").Split('.');
        static byte[] Decode(string part) => Convert.FromBase64String(
            part.Replace('-', '+').Replace('_', '/').PadRight((part.Length + 3) / 4 * 4, '='));
        using var header = JsonDocument.Parse(Decode(parts[0]));
        using var body = JsonDocument.Parse(Decode(parts[1]));
        var claims = body.RootElement;
        Assert.Equal("RS256", header.RootElement.GetProperty("alg").GetString());
        Assert.Equal("42", claims.GetProperty("uid").GetString());
        Assert.Equal("current", claims.GetProperty("claims").GetProperty("session").GetString());
        Assert.Equal(account, claims.GetProperty("iss").GetString());
        Assert.Equal(account, claims.GetProperty("sub").GetString());
        Assert.Equal("https://identitytoolkit.googleapis.com/google.identity.identitytoolkit.v1.IdentityToolkit",
            claims.GetProperty("aud").GetString());
        Assert.Equal(now.ToUnixTimeSeconds(), claims.GetProperty("iat").GetInt64());
        Assert.Equal(now.AddMinutes(5).ToUnixTimeSeconds(), claims.GetProperty("exp").GetInt64());
        Assert.True(rsa.VerifyData(Encoding.ASCII.GetBytes(parts[0] + "." + parts[1]), Decode(parts[2]),
            HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1));
    }
}
