using KitchenTable.Application;
using KitchenTable.Hubs;
using KitchenTable.Infrastructure;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;

var builder = WebApplication.CreateBuilder(args);
var connection = builder.Configuration.GetConnectionString("Chat")
    ?? throw new InvalidOperationException("Set ConnectionStrings__Chat.");
builder.Services.AddDbContextFactory<ChatDbContext>(options => options.UseNpgsql(connection));
builder.Services.AddSingleton<PostgresDirectMessages>();
builder.Services.AddSingleton<PostgresContacts>();
builder.Services.AddSingleton<FirestoreContactProjection>();
builder.Services.AddSingleton<FirebaseSubscriberTokens>();
builder.Services.AddSingleton<KitchenTable.Domain.VideoCalls>();
builder.Services.AddHostedService<RingTimeout>();
if (builder.Configuration.GetValue<bool>("Firebase:UseNativeStore"))
{
    builder.Services.AddSingleton<FirestoreNativeStore>();
    builder.Services.AddSingleton<IContactStore>(sp => sp.GetRequiredService<FirestoreNativeStore>());
    builder.Services.AddSingleton<IDirectStore>(sp => sp.GetRequiredService<FirestoreNativeStore>());
}
else
{
    builder.Services.AddSingleton<IContactStore>(sp => sp.GetRequiredService<PostgresContacts>());
    builder.Services.AddSingleton<IDirectStore>(sp => sp.GetRequiredService<PostgresDirectMessages>());
}
builder.Services.AddAuthentication(SubscriberAuthentication.Method)
    .AddScheme<Microsoft.AspNetCore.Authentication.AuthenticationSchemeOptions, SubscriberAuthentication>(
        SubscriberAuthentication.Method, _ => { });
builder.Services.AddAuthorization();
builder.Services.AddMediatR(options => options.RegisterServicesFromAssemblyContaining<SendDirect>());
builder.Services.AddSignalR(options => { options.MaximumReceiveMessageSize = 65536; options.AddFilter<HawkHubFilter>(); });
builder.Services.AddHttpClient("hawk", http => http.Timeout = TimeSpan.FromSeconds(3));
builder.Services.AddSingleton<HawkReporter>();
builder.Services.AddRateLimiter(options => options.AddFixedWindowLimiter("diagnostics", limiter =>
{
    limiter.PermitLimit = 20;
    limiter.Window = TimeSpan.FromMinutes(1);
}));
var app = builder.Build();
await using (var db = await app.Services.GetRequiredService<IDbContextFactory<ChatDbContext>>()
    .CreateDbContextAsync(app.Lifetime.ApplicationStopping))
{
    await ChatDatabase.Migrate(db, app.Lifetime.ApplicationStopping);
}
app.UseAuthentication();
app.UseAuthorization();
app.UseRateLimiter();
app.MapHub<DirectHub>("/direct").RequireAuthorization();
app.MapGet("/health", () => Results.Ok());
app.MapPost("/diagnostics/{code}", async (string code, HawkReporter reporter) =>
{
    if (code is not ("flutter-error" or "platform-error" or "send-failed")) return Results.BadRequest();
    await reporter.Report("flutter", code);
    return Results.NoContent();
}).RequireRateLimiting("diagnostics");
await app.RunAsync();
