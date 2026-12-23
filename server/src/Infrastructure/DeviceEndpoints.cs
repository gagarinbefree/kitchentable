using Google.Cloud.Firestore;
using KitchenTable.Application;

namespace KitchenTable.Infrastructure;

public static class DeviceEndpoints
{
    public record Input(string Id, long? Number = null, string? Key = null, string? Packet = null, string? Nonce = null);

    public static void MapDevices(this WebApplication app)
    {
        var devices = app.MapGroup("/devices").RequireCors("pages").AddEndpointFilter<AppCheckFilter>();
        devices.AddEndpointFilter(async (context, next) =>
        {
            var http = context.HttpContext;
            http.Response.Headers.CacheControl = "no-store";
            var digest = TurnAccess.KeyDigest(http.Request.Headers.Authorization.ToString());
            if (digest is null) return Results.Unauthorized();
            if (!DeviceAccess.ValidId(context.GetArgument<Input>(0).Id)) return Results.BadRequest();
            http.Items["deviceDigest"] = digest;
            try { return await next(context); }
            catch (ApprovalFailure error) { return Results.StatusCode(error.Status); }
        });
        static string Digest(HttpContext context) => (string)context.Items["deviceDigest"]!;
        devices.MapPost("/start",async (Input input,HttpContext http,DeviceAccess access,ApprovalOptions config,CancellationToken ct) =>
        {
            if (input.Number is <= 0 or > 9007199254740991 ||
                !DeviceAccess.ValidId(input.Nonce) ||
                input.Id != FirebaseRegistrations.AddressHash($"{Digest(http)}:{input.Nonce}")) return Results.BadRequest();
            if (input.Number.HasValue && !config.Ready) return Results.StatusCode(503);
            await access.Start(Digest(http),input.Id,input.Number,ct);
            return Results.Ok();
        }).RequireRateLimiting("device-start");
        devices.MapPost("/status",(Input input,HttpContext http,DeviceAccess access,CancellationToken ct) =>
            access.Status(Digest(http),input.Id,ct)).RequireRateLimiting("turn");
        devices.MapPost("/link",async (Input input,HttpContext http,DeviceAccess access,CancellationToken ct) =>
        {
            if (!DeviceAccess.ValidKey(input.Key) || input.Packet is not {Length: >= 80 and <= 65536} ||
                !Convert.TryFromBase64String(input.Packet,new byte[49152],out _)) return Results.BadRequest();
            await access.Link(Digest(http),input.Id,input.Key!,input.Packet,ct);
            return Results.Ok();
        }).RequireRateLimiting("turn");
        devices.MapPost("/finish",async (Input input,HttpContext http,DeviceAccess access,TurnAccess turn,CancellationToken ct) =>
        {
            if (!DeviceAccess.ValidKey(input.Key)) return Results.BadRequest();
            await access.Finish(Digest(http),input.Id,input.Key!,ct);
            turn.RememberDevice(Digest(http));
            return Results.Ok();
        }).RequireRateLimiting("turn");
        devices.MapPost("/cancel",(Input input,HttpContext http,DeviceAccess access,CancellationToken ct) =>
            access.Cancel(Digest(http),input.Id,ct)).RequireRateLimiting("turn");
    }
}

public sealed class DeviceCleanup(FirestoreDb db, TimeProvider clock, ILogger<DeviceCleanup> log) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromMinutes(10));
        while (await timer.WaitForNextTickAsync(stoppingToken))
        {
            try
            {
                var expired = await db.Collection("deviceRequests")
                    .WhereLessThan("expiresAt",Timestamp.FromDateTimeOffset(clock.GetUtcNow()))
                    .Limit(200).GetSnapshotAsync(stoppingToken);
                if (expired.Count == 0) continue;
                var batch = db.StartBatch();
                foreach (var request in expired)
                    batch.Delete(request.Reference,Precondition.LastUpdated(request.UpdateTime!.Value));
                await batch.CommitAsync(stoppingToken);
            }
            catch (Exception ex) when (!stoppingToken.IsCancellationRequested)
            {
                log.LogWarning("Device request cleanup failed ({Type})",ex.GetType().Name);
            }
        }
    }
}
