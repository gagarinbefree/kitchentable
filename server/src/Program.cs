using KitchenTable.Infrastructure;
using Microsoft.AspNetCore.RateLimiting;
using System.Threading.RateLimiting;

var builder = WebApplication.CreateBuilder(args);
builder.AddContactApprovals();
builder.Services.AddSingleton<TurnAccess>();
builder.Services.AddSingleton<FirebaseSubscriberTokens>();
builder.Services.AddHttpClient("fcm", client => client.Timeout = TimeSpan.FromSeconds(8));
if (builder.Configuration.GetValue<bool>("Firebase:EnableCallPush"))
    builder.Services.AddHostedService<CallPushWorker>();
builder.Services.AddRateLimiter(options => options.AddPolicy("turn", context =>
    RateLimitPartition.GetFixedWindowLimiter(context.Connection.RemoteIpAddress?.ToString() ?? "unknown",
        _ => new FixedWindowRateLimiterOptions
        {
            PermitLimit = 60, Window = TimeSpan.FromMinutes(1), QueueLimit = 0
        })));
var turnApp = builder.Build();
turnApp.UseRateLimiter();
turnApp.MapContactApprovals();
turnApp.MapGet("/health", () => Results.Ok());
turnApp.MapPost("/turn/credentials", async (HttpContext context, TurnAccess access, FirebaseSubscriberTokens tokens) =>
{
    context.Response.Headers.CacheControl = "no-store";
    var digest = TurnAccess.KeyDigest(context.Request.Headers.Authorization.ToString());
    if (digest is null) return Results.Unauthorized();
    var number = await access.Identify(digest, context.RequestAborted);
    var token = tokens.ForSubscriber(number);
    if (token is null) return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
    return Results.Ok(new { number, firebaseToken = token, iceServers = access.IceServers(number) });
}).RequireRateLimiting("turn");
await turnApp.RunAsync();
