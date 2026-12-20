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

    [Theory, Trait("Category", "Unit")]
    [InlineData(true, "голосовой звонок")]
    [InlineData(false, "видеозвонок")]
    public void Call_has_a_declarative_notification_with_an_in_scope_destination(bool voice, string label)
    {
        var deadline = DateTimeOffset.UtcNow.AddSeconds(35);
        using var json = JsonDocument.Parse(WebCallPush.CallPayload(voice, deadline));
        var root = json.RootElement;
        Assert.Equal(8030, root.GetProperty("web_push").GetInt32());
        var notice = root.GetProperty("notification");
        Assert.Equal("https://gagarinbefree.github.io/kitchentable/", notice.GetProperty("navigate").GetString());
        Assert.Equal("KitchenTable", notice.GetProperty("title").GetString());
        Assert.Contains(label, notice.GetProperty("body").GetString());
        Assert.False(notice.GetProperty("silent").GetBoolean());
        var data = notice.GetProperty("data");
        Assert.Equal("call", data.GetProperty("type").GetString());
        Assert.Equal(voice, data.GetProperty("voice").GetBoolean());
        Assert.Equal(deadline.ToUnixTimeMilliseconds(), data.GetProperty("expiresAt").GetInt64());
    }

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
