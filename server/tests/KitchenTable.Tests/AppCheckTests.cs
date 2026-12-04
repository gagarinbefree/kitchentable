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
    private const string Project = "795711864884";
    private const string WebApp = "1:795711864884:web:28aa05472b65946e47ca61";
    private const string App = "1:795711864884:android:75becf2065a4db2747ca61";

    private sealed class Keys(string json) : HttpMessageHandler, IHttpClientFactory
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

    [Fact, Trait("Category", "Unit")]
    public async Task Only_an_unexpired_signed_token_for_this_app_can_enter_the_handler()
    {
        using var signing = RSA.Create(2048);
        using var unrelated = RSA.Create(2048);
        var pub = signing.ExportParameters(false);
        using var keys = new Keys(JsonSerializer.Serialize(new { keys = new[] { new {
            kty = "RSA", kid = "test", alg = "RS256", use = "sig",
            n = Base64UrlEncoder.Encode(pub.Modulus!), e = Base64UrlEncoder.Encode(pub.Exponent!) } } }));
        var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string,string?> {
            ["Firebase:NativeProject"] = "kitchentable-1473277610-test" }).Build();
        var filter = new AppCheckFilter(new AppCheck(keys, config, TimeProvider.System));
        var ctx = EndpointFilterInvocationContext.Create(new DefaultHttpContext());
        string Token(RSA key, string project = Project, string audience = Project, string app = App, int ttl = 300)
        {
            var prefix = Base64UrlEncoder.Encode("""{"alg":"RS256","typ":"JWT","kid":"test"}""") + "." +
                Base64UrlEncoder.Encode(JsonSerializer.Serialize(new {
                    iss = "https://firebaseappcheck.googleapis.com/" + project, aud = new[] { "projects/" + audience },
                    sub = app, exp = DateTimeOffset.UtcNow.ToUnixTimeSeconds() + ttl }));
            return prefix + "." + Base64UrlEncoder.Encode(key.SignData(Encoding.ASCII.GetBytes(prefix),
                HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1));
        }
        int lookups = 0;
        ValueTask<object?> Lookup(EndpointFilterInvocationContext _) { lookups++; return ValueTask.FromResult<object?>(42); }
        foreach (var token in new[] { "", "invalid", Token(unrelated), Token(signing, project:"other"),
            Token(signing, audience:"other"), Token(signing, app:"other"), Token(signing, ttl:-1),
            Token(signing, app:"1:795711864884:web:unregistered"), Token(unrelated, app:WebApp),
            Token(signing, project:"733048532247", audience:"733048532247", app:WebApp) })
        {
            if (token.Length != 0) ctx.HttpContext.Request.Headers["X-Firebase-AppCheck"] = token;
            var result = await filter.InvokeAsync(ctx, Lookup);
            Assert.Equal(401, Assert.IsAssignableFrom<IStatusCodeHttpResult>(result).StatusCode);
        }
        Assert.Equal(0, lookups);
        ctx.HttpContext.Request.Headers["X-Firebase-AppCheck"] = Token(signing);
        Assert.Equal(42, await filter.InvokeAsync(ctx, Lookup));
        ctx.HttpContext.Request.Headers["X-Firebase-AppCheck"] = Token(signing, app:WebApp);
        Assert.Equal(42, await filter.InvokeAsync(ctx, Lookup));
        Assert.Equal(2, lookups);
        Assert.Equal(1, keys.Reads);
    }
}
