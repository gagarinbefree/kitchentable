using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using KitchenTable.Infrastructure;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Configuration;
using Microsoft.IdentityModel.Tokens;
using Xunit;

namespace KitchenTable.Tests;

public class AppCheckTests
{
    private const string TestWeb = "1:795711864884:web:28aa05472b65946e47ca61";
    private const string PagesWeb = "1:733048532247:web:2f6fdcf1f22ffeb5325b52";

    internal sealed class Keys(string json) : HttpMessageHandler, IHttpClientFactory
    {
        public int Reads { get; private set; }
        public HttpClient CreateClient(string name) => new(this, false);
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage req, CancellationToken ct)
        {
            Assert.Equal("https://firebaseappcheck.googleapis.com/v1/jwks", req.RequestUri!.AbsoluteUri);
            Reads++;
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(json) });
        }
    }

    [Theory, Trait("Category", "Unit")]
    [InlineData("test", "795711864884", "1:795711864884:android:75becf2065a4db2747ca61", TestWeb, PagesWeb)]
    [InlineData("prod", "733048532247", "1:733048532247:android:42c9f207d44052fe325b52", PagesWeb, TestWeb)]
    public async Task Only_registered_apps_in_the_selected_project_can_enter_the_handler(
        string environment, string projectNumber, string androidApp, string webApp, string otherWebApp)
    {
        using var signing = RSA.Create(2048);
        using var unrelated = RSA.Create(2048);
        var pub = signing.ExportParameters(false);
        using var keys = new Keys(JsonSerializer.Serialize(new { keys = new[] { new {
            kty = "RSA", kid = "test", alg = "RS256", use = "sig",
            n = Base64UrlEncoder.Encode(pub.Modulus!), e = Base64UrlEncoder.Encode(pub.Exponent!) } } }));
        var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string,string?> {
            ["Firebase:NativeProject"] = $"kitchentable-1473277610-{environment}" }).Build();
        var filter = new AppCheckFilter(new AppCheck(keys, config, TimeProvider.System));
        var ctx = EndpointFilterInvocationContext.Create(new DefaultHttpContext());
        string Token(RSA key, string? project = null, string? audience = null, string? app = null, int ttl = 300)
        {
            var prefix = Base64UrlEncoder.Encode("""{"alg":"RS256","typ":"JWT","kid":"test"}""") + "." +
                Base64UrlEncoder.Encode(JsonSerializer.Serialize(new {
                    iss = "https://firebaseappcheck.googleapis.com/" + (project ?? projectNumber), aud = new[] { "projects/" + (audience ?? projectNumber) },
                    sub = app ?? androidApp, exp = DateTimeOffset.UtcNow.ToUnixTimeSeconds() + ttl }));
            return prefix + "." + Base64UrlEncoder.Encode(key.SignData(Encoding.ASCII.GetBytes(prefix),
                HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1));
        }
        int lookups = 0;
        ValueTask<object?> Lookup(EndpointFilterInvocationContext _) { lookups++; return ValueTask.FromResult<object?>(42); }
        foreach (var token in new[] { "", "invalid", Token(unrelated), Token(signing, project:"other"),
            Token(signing, audience:"other"), Token(signing, app:"other"), Token(signing, ttl:-1),
            Token(signing, app:"1:795711864884:web:unregistered"), Token(unrelated, app:webApp),
            Token(signing, app:otherWebApp) })
        {
            if (token.Length != 0) ctx.HttpContext.Request.Headers["X-Firebase-AppCheck"] = token;
            var result = await filter.InvokeAsync(ctx, Lookup);
            Assert.Equal(401, Assert.IsAssignableFrom<IStatusCodeHttpResult>(result).StatusCode);
        }
        Assert.Equal(0, lookups);
        ctx.HttpContext.Request.Headers["X-Firebase-AppCheck"] = Token(signing);
        Assert.Equal(42, await filter.InvokeAsync(ctx, Lookup));
        ctx.HttpContext.Request.Headers["X-Firebase-AppCheck"] = Token(signing, app:webApp);
        Assert.Equal(42, await filter.InvokeAsync(ctx, Lookup));
        Assert.Equal(2, lookups);
        Assert.Equal(1, keys.Reads);
    }
}
