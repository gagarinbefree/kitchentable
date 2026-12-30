using KitchenTable.Infrastructure;
using KitchenTable.Application;
using KitchenTable.Domain;
using System.Net;
using Microsoft.AspNetCore.RateLimiting;
using System.Threading.RateLimiting;

var builder = WebApplication.CreateBuilder(args);
builder.Services.AddHttpClient("hawk", client => client.Timeout = TimeSpan.FromSeconds(6))
    .ConfigurePrimaryHttpMessageHandler(() => new HttpClientHandler { AllowAutoRedirect = false })
    .RemoveAllLoggers();
builder.Services.AddSingleton<HawkReporter>();
builder.Services.AddHostedService(sp => sp.GetRequiredService<HawkReporter>());
builder.AddContactApprovals();
builder.Services.AddSingleton<DeviceAccess>();
builder.Services.AddHostedService<DeviceCleanup>();
builder.Services.AddCors(options => options.AddPolicy("pages", policy => policy
    .WithOrigins("https://gagarinbefree.github.io")
    .WithMethods("POST")
    .WithHeaders("Authorization", "Content-Type", "X-Firebase-AppCheck")));
builder.Services.AddHttpClient("app-check", client => client.Timeout = TimeSpan.FromSeconds(5));
builder.Services.AddCors(options => options.AddPolicy("photos", policy => policy
    .WithOrigins("https://gagarinbefree.github.io").WithMethods("GET","PUT","POST")
    .WithHeaders("Authorization","Content-Type","X-Firebase-AppCheck")));
builder.Services.AddSingleton(new PhotoFiles(builder.Configuration["Photos:Directory"] ?? "/var/lib/kitchentable/photos"));
builder.Services.AddSingleton<PhotoRecords>();
builder.Services.AddSingleton<AvatarStore>();
builder.Services.AddSingleton<LinkPreview>();
builder.Services.AddHostedService<PhotoCleanup>();
builder.Services.AddSingleton<AppCheck>();
builder.Services.AddSingleton<TurnAccess>();
builder.Services.AddHostedService(sp => sp.GetRequiredService<TurnAccess>());
builder.Services.AddHostedService<GroupDeletionWorker>();
builder.Services.AddHostedService<GroupContactWorker>();
builder.Services.AddHttpClient("news-releases", client => client.Timeout = TimeSpan.FromSeconds(20));
builder.Services.AddHostedService<ReleaseNewsWorker>();
builder.Services.AddHostedService<GroupVideoWorker>();
builder.Services.AddSingleton<FirebaseSubscriberTokens>();
builder.Services.AddHttpClient("web-push", client => client.Timeout = TimeSpan.FromSeconds(8))
    .ConfigurePrimaryHttpMessageHandler(() => new HttpClientHandler { AllowAutoRedirect = false })
    .RemoveAllLoggers();
builder.Services.AddSingleton<WebCallPush>();
builder.Services.AddHttpClient("fcm", client => client.Timeout = TimeSpan.FromSeconds(8));
if (builder.Configuration.GetValue<bool>("Firebase:EnableCallPush"))
{
    builder.Services.AddHostedService<CallPushWorker>();
    builder.Services.AddHostedService<MessagePushWorker>();
}
var trustedGateway = IPAddress.TryParse(builder.Configuration["Proxy:TrustedAddress"], out var gateway) ? gateway : null;
builder.Services.AddRateLimiter(options =>
{
    options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    options.AddPolicy("diagnostics", context =>
        RateLimitPartition.GetFixedWindowLimiter(ClientAddress.Get(context, trustedGateway),
            _ => new FixedWindowRateLimiterOptions { PermitLimit = 12, Window = TimeSpan.FromMinutes(1), QueueLimit = 0 }));
    options.AddPolicy("device-start", context =>
        RateLimitPartition.GetFixedWindowLimiter(ClientAddress.Get(context, trustedGateway),
            _ => new FixedWindowRateLimiterOptions { PermitLimit = 6, Window = TimeSpan.FromMinutes(10), QueueLimit = 0 }));
    options.AddPolicy("photos", context =>
        RateLimitPartition.GetFixedWindowLimiter(ClientAddress.Get(context, trustedGateway),
            _ => new FixedWindowRateLimiterOptions { PermitLimit = 360, Window = TimeSpan.FromMinutes(1), QueueLimit = 0 }));
    options.AddPolicy("turn", context =>
        RateLimitPartition.GetFixedWindowLimiter(ClientAddress.Get(context, trustedGateway),
            _ => new FixedWindowRateLimiterOptions
            {
                PermitLimit = 60, Window = TimeSpan.FromMinutes(1), QueueLimit = 0
            }));
});
var turnApp = builder.Build();
var hawk = turnApp.Services.GetRequiredService<HawkReporter>();
turnApp.Services.GetRequiredService<ILoggerFactory>().AddProvider(new HawkLogProvider(hawk.Report));
turnApp.Use(async (http, next) =>
{
    var started = Environment.TickCount64;
    try { await next(); }
    catch (Exception ex) when (!http.RequestAborted.IsCancellationRequested)
    {
        hawk.Report(Diagnostic.Server("requestFailed", ex.GetType().Name, Environment.TickCount64 - started));
        throw;
    }
    var elapsed = Environment.TickCount64 - started;
    if (!http.RequestAborted.IsCancellationRequested && (http.Response.StatusCode >= 500 || elapsed >= 5000))
    {
        // Only a static route template, never the request path, query or headers.
        var route = (http.GetEndpoint() as RouteEndpoint)?.RoutePattern.RawText ?? "unknown";
        hawk.Report(Diagnostic.Server(http.Response.StatusCode >= 500 ? "httpError" : "slowRequest",
            $"{http.Response.StatusCode} {route}", elapsed));
    }
});
turnApp.UseWhen(context => context.Request.Path == "/turn/credentials" || context.Request.Path == "/contacts/requests",
    branch => branch.UseCors("pages"));
turnApp.UseCors();
turnApp.UseRateLimiter();
turnApp.MapPhotos();
turnApp.MapContactApprovals();
turnApp.MapDevices();
turnApp.MapGet("/health", () => Results.Ok());
turnApp.MapPost("/turn/credentials", async (HttpContext context, TurnAccess access, FirebaseSubscriberTokens tokens) =>
{
    context.Response.Headers.CacheControl = "no-store";
    var digest = TurnAccess.KeyDigest(context.Request.Headers.Authorization.ToString());
    if (digest is null) return Results.Unauthorized();
    RegistrationResult device;
    try { device = await access.Identify(digest, ClientAddress.Get(context, trustedGateway), context.RequestAborted); }
    catch (SubscriberBannedException) { return Results.Json(new { error = "subscriber_banned" }, statusCode: 403); }
    catch (RegistrationLimitException) { return Results.StatusCode(StatusCodes.Status429TooManyRequests); }
    var number = device.Number;
    var token = tokens.ForSubscriber(number, device.Session,
        context.Request.Query["devices"] == "1" ? DeviceAccess.DeviceId(digest) : "");
    if (token is null) return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
    var iceServers = await access.HasVisibleContacts(number, context.RequestAborted) ? access.IceServers(number) : [];
    return Results.Ok(new { number, firebaseToken = token, iceServers });
}).AddEndpointFilter<AppCheckFilter>().RequireRateLimiting("turn");
await turnApp.RunAsync();
