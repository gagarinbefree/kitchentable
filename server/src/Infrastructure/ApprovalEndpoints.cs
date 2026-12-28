using System.Security.Cryptography;
using Google.Apis.Auth;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using MediatR;

namespace KitchenTable.Infrastructure;

public static class ApprovalEndpoints
{
    public record Scan(string? Token = null, long? Number = null)
    {
        public bool Valid => Number == null ? HexKey(Token) : Token == null && Number is > 0 and <= 9007199254740991;
    }
    public record Profile(string? Name);
    public record Moderation(long Number, bool? Banned);
    public record Review(string Id, string Action);
    public record Decision(string Id, string Secret, string Action, string Credential, bool Device = false);
    private static bool HexKey(string? value) => value?.Length == 64 && value.All(char.IsAsciiHexDigit);

    public static void AddContactApprovals(this WebApplicationBuilder builder)
    {
        var services = builder.Services;
        var options = builder.Configuration.GetSection("Approval").Get<ApprovalOptions>() ?? new();
        services.AddSingleton(options);
        services.AddSingleton<ApprovalMailWakeup>();
        services.AddSingleton(TimeProvider.System);
        services.AddSingleton(sp => sp.GetRequiredService<TurnAccess>().Database);
        services.AddTransient<ISender>(sp => new Mediator(sp));
        services.AddTransient<IRequestHandler<SubmitApproval, ApprovalView>, FirestoreApprovals>();
        services.AddTransient<IRequestHandler<SaveContactProfile>, FirestoreApprovals>();
        services.AddTransient<IRequestHandler<ModerateSubscriber, bool>, SubscriberModeration>();
        services.AddTransient<IRequestHandler<DecideApproval, string>, FirestoreApprovals>();
        services.AddHostedService<ContactReviewUpgrade>();
        if (options.MailReady) services.AddHostedService<ApprovalMail>();
    }

    public static void MapContactApprovals(this WebApplication app)
    {
        app.MapPost("/contacts/moderation", async (Moderation body, HttpContext http, ISender sender, CancellationToken ct) =>
        {
            http.Response.Headers.CacheControl = "no-store";
            var key = TurnAccess.KeyDigest(http.Request.Headers.Authorization.ToString());
            if (key == null) return Results.Unauthorized();
            try
            {
                var banned = await sender.Send(new ModerateSubscriber(key, body.Number, body.Banned), ct);
                return Results.Ok(new { banned });
            }
            catch (ApprovalFailure e) { return Results.StatusCode(e.Status); }
        }).RequireCors("pages").AddEndpointFilter<AppCheckFilter>().RequireRateLimiting("turn");

        app.MapPost("/contacts/resolve", async (Review body, HttpContext http, ISender sender, CancellationToken ct) =>
        {
            http.Response.Headers.CacheControl = "no-store";
            var key = TurnAccess.KeyDigest(http.Request.Headers.Authorization.ToString());
            if (key == null) return Results.Unauthorized();
            if (!HexKey(body.Id) || body.Action is not ("approve" or "reject")) return Results.BadRequest();
            try
            {
                var status = await sender.Send(new DecideApproval(body.Id, key, body.Action == "approve"), ct);
                return Results.Ok(new { status });
            }
            catch (ApprovalFailure e) { return Results.StatusCode(e.Status); }
        }).RequireCors("pages").AddEndpointFilter<AppCheckFilter>().RequireRateLimiting("turn");

        app.MapPost("/contacts/requests", async (Scan body, HttpContext http, FirestoreDb db, ISender sender, CancellationToken ct) =>
        {
            var key = TurnAccess.KeyDigest(http.Request.Headers.Authorization.ToString());
            if (key is null) return Results.Unauthorized();
            if (!body.Valid) return Results.BadRequest();
            var device = await db.Document($"deviceCredentials/{key}").GetSnapshotAsync(ct);
            if (!device.Exists) return Results.Unauthorized();
            if (SubscriberModeration.Banned(device)) return Results.StatusCode(403);
            var digest = Convert.ToHexStringLower(body.Token == null
                ? RandomNumberGenerator.GetBytes(32) : SHA256.HashData(Convert.FromHexString(body.Token)));
            try { return Results.Ok(await sender.Send(new SubmitApproval(device.GetValue<long>("number"), digest, body.Number), ct)); }
            catch (ApprovalFailure e) { return Results.StatusCode(e.Status); }
        }).AddEndpointFilter<AppCheckFilter>().RequireRateLimiting("turn");

        app.MapPost("/contacts/profile", async (Profile body, HttpContext http, FirestoreDb db, ISender sender, CancellationToken ct) =>
        {
            var key = TurnAccess.KeyDigest(http.Request.Headers.Authorization.ToString());
            if (key is null) return Results.Unauthorized();
            if (body.Name is { } name && (name.Length > 256 || name.Any(char.IsControl))) return Results.BadRequest();
            var device = await db.Document($"deviceCredentials/{key}").GetSnapshotAsync(ct);
            if (!device.Exists) return Results.Unauthorized();
            if (SubscriberModeration.Banned(device)) return Results.StatusCode(403);
            if (body.Name == null)
            {
                if (device.GetValue<long>("number") != AdministratorContacts.Number) return Results.BadRequest();
                var profile = await db.Document($"contactProfiles/{AdministratorContacts.Number}").GetSnapshotAsync(ct);
                return Results.Ok(new { name = profile.TryGetValue<string>("name", out var value) ? value : AdministratorContacts.InitialName });
            }
            try { await sender.Send(new SaveContactProfile(device.GetValue<long>("number"), body.Name), ct); }
            catch (ApprovalFailure e) { return Results.StatusCode(e.Status); }
            return Results.NoContent();
        }).RequireCors("pages").AddEndpointFilter<AppCheckFilter>().RequireRateLimiting("turn");

        app.MapGet("/contacts/review", (HttpContext http, ApprovalOptions config, IWebHostEnvironment env) =>
        {
            http.Response.Headers.CacheControl = "no-store";
            http.Response.Headers["Referrer-Policy"] = "no-referrer";
            http.Response.Headers["X-Frame-Options"] = "DENY";
            http.Response.Headers["Cross-Origin-Opener-Policy"] = "same-origin-allow-popups";
            if (!config.Ready) return Results.StatusCode(503);
            return Results.Content(File.ReadAllText(Path.Combine(env.ContentRootPath, "ApprovalPage.html"))
                .Replace("__CLIENT_ID__", System.Net.WebUtility.HtmlEncode(config.GoogleClientId)), "text/html; charset=utf-8");
        });
        app.MapPost("/contacts/decision", async (Decision body, DeviceAccess devices, ApprovalOptions config, CancellationToken ct) =>
        {
            if (!body.Device) return Results.StatusCode(410);
            if (!config.Ready) return Results.StatusCode(503);
            if (!HexKey(body.Id) || !HexKey(body.Secret) || body.Action is not ("approve" or "reject") ||
                string.IsNullOrEmpty(body.Credential) || body.Credential.Length > 8192) return Results.BadRequest();
            GoogleJsonWebSignature.Payload identity;
            try
            {
                identity = await GoogleJsonWebSignature.ValidateAsync(body.Credential,
                    new GoogleJsonWebSignature.ValidationSettings { Audience = [config.GoogleClientId] });
            }
            catch (InvalidJwtException) { return Results.Unauthorized(); }
            if (!identity.EmailVerified || !StringComparer.OrdinalIgnoreCase.Equals(config.AdminEmail, identity.Email))
                return Results.StatusCode(403);
            try
            {
                return Results.Ok(await devices.Decide(body.Id, body.Secret, body.Action == "approve", ct));
            }
            catch (ApprovalFailure e) { return Results.StatusCode(e.Status); }
        }).RequireRateLimiting("turn");
    }
}
