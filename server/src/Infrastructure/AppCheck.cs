using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace KitchenTable.Infrastructure;

public sealed class AppCheck(IHttpClientFactory clients, IConfiguration config, TimeProvider clock)
{
    private const string KeysUrl = "https://firebaseappcheck.googleapis.com/v1/jwks";
    private readonly SemaphoreSlim refresh = new(1);
    private readonly JsonWebTokenHandler handler = new() { MaximumTokenSizeInBytes = 8192 };
    private IList<SecurityKey> keys = [];
    private DateTimeOffset expires, nextRefresh;

    public async Task<bool> Accepts(string token, CancellationToken ct)
    {
        if (token.Length is 0 or > 8192 || !handler.CanReadToken(token)) return false;
        JsonWebToken jwt;
        try { jwt = handler.ReadJsonWebToken(token); }
        catch (ArgumentException) { return false; }
        var (androidApp, webApp) = config["Firebase:NativeProject"] switch
        {
            "kitchentable-1473277610-prod" =>
                ("1:733048532247:android:42c9f207d44052fe325b52", "1:733048532247:web:2f6fdcf1f22ffeb5325b52"),
            "kitchentable-1473277610-test" =>
                ("1:795711864884:android:75becf2065a4db2747ca61", "1:795711864884:web:28aa05472b65946e47ca61"),
            _ => throw new InvalidOperationException("Unexpected Firebase project.")
        };
        var project = androidApp.Split(':')[1];
        if (jwt.Alg != SecurityAlgorithms.RsaSha256 || jwt.Typ != "JWT" || string.IsNullOrEmpty(jwt.Kid)
            || (jwt.Subject != androidApp && jwt.Subject != webApp)) return false;
        var signingKeys = await SigningKeys(jwt.Kid, ct);
        var result = await handler.ValidateTokenAsync(token, new TokenValidationParameters
        {
            ValidateIssuerSigningKey = true, IssuerSigningKeys = signingKeys, TryAllIssuerSigningKeys = false,
            ValidAlgorithms = [SecurityAlgorithms.RsaSha256], ValidTypes = ["JWT"],
            ValidIssuer = "https://firebaseappcheck.googleapis.com/" + project,
            ValidAudience = "projects/" + project, IgnoreTrailingSlashWhenValidatingAudience = false,
            RequireSignedTokens = true, RequireExpirationTime = true, ValidateLifetime = true,
            ValidateIssuer = true, ValidateAudience = true, ClockSkew = TimeSpan.Zero
        });
        return result.IsValid;
    }

    private async Task<IList<SecurityKey>> SigningKeys(string kid, CancellationToken ct)
    {
        await refresh.WaitAsync(ct);
        try
        {
            var now = clock.GetUtcNow();
            if (now < expires && (keys.Any(k => k.KeyId == kid) || now < nextRefresh)) return keys;
            if (now < nextRefresh) throw new HttpRequestException("App Check verification keys unavailable");
            nextRefresh = now.AddSeconds(30);
            var json = await clients.CreateClient("app-check").GetStringAsync(KeysUrl, ct);
            var fetched = new JsonWebKeySet(json).GetSigningKeys();
            if (fetched.Count == 0) throw new HttpRequestException("Empty App Check key set");
            keys = fetched;
            expires = now.AddHours(6);
            nextRefresh = now.AddMinutes(5);
            return keys;
        }
        finally { refresh.Release(); }
    }
}

public sealed class AppCheckFilter(AppCheck verifier) : IEndpointFilter
{
    public async ValueTask<object?> InvokeAsync(EndpointFilterInvocationContext ctx, EndpointFilterDelegate next)
    {
        var http = ctx.HttpContext;
        var header = http.Request.Headers["X-Firebase-AppCheck"];
        if (header.Count != 1) return Results.Unauthorized();
        try
        {
            if (!await verifier.Accepts(header[0] ?? "", http.RequestAborted)) return Results.Unauthorized();
        }
        catch (HttpRequestException) { return Results.StatusCode(503); }
        catch (OperationCanceledException) when (!http.RequestAborted.IsCancellationRequested) { return Results.StatusCode(503); }
        return await next(ctx);
    }
}
