using System.Security.Cryptography;
using System.Text.Json;
using KitchenTable.Infrastructure;
using Microsoft.IdentityModel.Tokens;
using Xunit;

namespace KitchenTable.Tests;

public class WebCallPushTests
{
    [Theory, Trait("Category", "Unit")]
    [InlineData("https://web.push.apple.com/abc", true)]
    [InlineData("https://fcm.googleapis.com/fcm/send/abc", true)]
    [InlineData("https://web.push.apple.com.evil.test/a", false)]
    [InlineData("https://alice@web.push.apple.com/a", false)]
    [InlineData("https://web.push.apple.com:8080/a", false)]
    [InlineData("https://127.0.0.1/a", false)]
    [InlineData("http://web.push.apple.com/a", false)]
    public void Restricts_push_destinations(string endpoint, bool allowed) =>
        Assert.Equal(allowed, WebCallPush.Endpoint(endpoint) is not null);

    [Fact, Trait("Category", "Unit")]
    public void Authorization_is_signed_for_the_service_origin_and_reused()
    {
        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var signer = new WebPushAuthorization(key.ExportECPrivateKeyPem());
        var origin = "https://web.push.apple.com";
        var header = signer.For(origin);
        Assert.Equal(header, signer.For(origin));
        var parts = header.Split(", k=")[0]["vapid t=".Length..].Split('.');
        var signed = System.Text.Encoding.ASCII.GetBytes(parts[0] + "." + parts[1]);
        Assert.True(key.VerifyData(signed, Base64UrlEncoder.DecodeBytes(parts[2]), HashAlgorithmName.SHA256));
        Assert.Equal(origin, JsonDocument.Parse(Base64UrlEncoder.DecodeBytes(parts[1])).RootElement.GetProperty("aud").GetString());
    }
}
