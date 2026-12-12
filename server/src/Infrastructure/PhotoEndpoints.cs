using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public static class PhotoEndpoints
{
    public static void MapPhotos(this WebApplication app)
    {
        var authenticated = app.MapGroup("").RequireCors("photos").RequireRateLimiting("photos")
            .AddEndpointFilter<AppCheckFilter>();
        authenticated.AddEndpointFilter(async (ctx, next) =>
        {
            var http = ctx.HttpContext;
            http.Response.Headers.CacheControl = "no-store";
            var digest = TurnAccess.KeyDigest(http.Request.Headers.Authorization.ToString());
            if (digest == null) return Results.Unauthorized();
            var db = http.RequestServices.GetRequiredService<FirestoreDb>();
            var device = await db.Document($"deviceCredentials/{digest}").GetSnapshotAsync(http.RequestAborted);
            if (!device.Exists) return Results.Unauthorized();
            http.Items["photoOwner"] = device.GetValue<long>("number");
            try { return await next(ctx); }
            catch (PhotoFailure e) { return Results.StatusCode(e.Status); }
        });
        authenticated.MapPost("/messages/delete", async (DeleteMessage request, HttpContext http,
            FirestoreDb db, PhotoFiles disk, CancellationToken ct) =>
        {
            var owner = Owner(http);
            var photo = await request.Execute(db, owner, ct);
            if (photo.HasValue && Directory.Exists(disk.Root)) File.Delete(disk.Ready(owner, photo.Value));
            return Results.NoContent();
        });
        var routes = authenticated.MapGroup("/photos/{id:guid}");
        routes.MapPut("", Upload);
        routes.MapPost("/publish", Publish);
        routes.MapGet("", Download);
        routes.MapPost("/saved", Saved);
    }
    private static long Owner(HttpContext http) => (long)http.Items["photoOwner"]!;

    private static async Task<IResult> Upload(Guid id, long offset, int size, long? peer, string? group,
        HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct)
    {
        var target = new PhotoTarget(peer, group);
        var owner = Owner(http);
        if (!target.Valid(owner) || size is <= 0 or > PhotoFiles.MaxSize || offset < 0 || offset >= size)
            return Results.BadRequest();
        if (!await records.MaySend(owner, target, ct)) return Results.StatusCode(403);
        // Bound the body even for clients using chunked HTTP without a Content-Length.
        if (http.Request.ContentLength > PhotoFiles.ChunkSize) return Results.StatusCode(413);
        var bytes = new byte[PhotoFiles.ChunkSize + 1];
        int count = await http.Request.Body.ReadAtLeastAsync(bytes, bytes.Length, false, ct);
        if (count == bytes.Length) return Results.StatusCode(413);
        var gate = disk.Gate(id);
        await gate.WaitAsync(ct);
        try
        {
            var existing = await records.Transfer(id).GetSnapshotAsync(ct);
            if (existing.Exists) return existing.GetValue<long>("sender") == owner ?
                Results.Ok(new { offset = existing.GetValue<long>("size") }) : Results.Conflict();
            var next = await disk.Append(owner, id, offset, bytes[..count], size, ct);
            return Results.Ok(new { offset = next });
        }
        finally { gate.Release(); }
    }

    private static async Task<IResult> Publish(Guid id, int size, string sha256, long? peer, string? group, int? roundSeconds,
        HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct)
    {
        var owner = Owner(http);
        var target = new PhotoTarget(peer, group);
        if (roundSeconds is < 1 or > 60) return Results.BadRequest();
        if (!target.Valid(owner) || size is <= 0 or > PhotoFiles.MaxSize || sha256.Length != 64 || !sha256.All(char.IsAsciiHexDigit))
            return Results.BadRequest();
        var gate = disk.Gate(id);
        await gate.WaitAsync(ct);
        try
        {
            var doc = await records.Transfer(id).GetSnapshotAsync(ct);
            if (doc.Exists) return PhotoRecords.Matches(doc, owner, target, size, sha256, roundSeconds) ? Results.NoContent() : Results.Conflict();
            await disk.Seal(owner, id, size, sha256, ct, roundSeconds.HasValue);
            await records.Publish(owner, id, target, size, sha256, ct, roundSeconds);
            if ((await records.Transfer(id).GetSnapshotAsync(ct)).GetValue<long[]>("pending").Length == 0)
                File.Delete(disk.Ready(owner, id));
            return Results.NoContent();
        }
        finally { gate.Release(); }
    }

    private static async Task<IResult> Download(Guid id, long offset, HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct)
    {
        if (offset < 0) return Results.BadRequest();
        if (!await records.CanReceive(Owner(http), id, ct)) return Results.NotFound();
        var doc = await records.Transfer(id).GetSnapshotAsync(ct);
        var path = disk.Ready(doc.GetValue<long>("sender"), id);
        try
        {
            await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            if (offset >= stream.Length) return Results.StatusCode(416);
            stream.Position = offset;
            var part = new byte[(int)Math.Min(PhotoFiles.ChunkSize, stream.Length - offset)];
            await stream.ReadExactlyAsync(part, ct);
            return Results.Bytes(part, "application/octet-stream");
        }
        catch (FileNotFoundException) { return Results.NotFound(); }
    }

    private static async Task<IResult> Saved(Guid id, HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct)
    {
        var doc = await records.Transfer(id).GetSnapshotAsync(ct);
        var owner = Owner(http);
        // An already acknowledged item may be retried after a lost HTTP response.
        if (!doc.Exists || !doc.GetValue<long[]>("pending").Contains(owner)) return Results.NoContent();
        if (await records.Settle(id, owner, ct)) File.Delete(disk.Ready(doc.GetValue<long>("sender"), id));
        return Results.NoContent();
    }
}

public sealed class PhotoCleanup(PhotoFiles files, PhotoRecords records, ILogger<PhotoCleanup> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try { await Sweep(ct); }
            catch (Exception ex) when (!ct.IsCancellationRequested) { logger.LogWarning("Photo cleanup retry ({Type}).", ex.GetType().Name); }
            await Task.Delay(TimeSpan.FromHours(1), ct);
        }
    }

    private async Task Sweep(CancellationToken ct)
    {
        Directory.CreateDirectory(files.Root);
        foreach (var path in Directory.EnumerateFiles(files.Root))
        {
            var name = Path.GetFileNameWithoutExtension(path);
            var split = name.IndexOf('-');
            if (split < 1 || !long.TryParse(name[..split], out var owner) || !Guid.TryParseExact(name[(split + 1)..], "D", out var id)) continue;
            var gate = files.Gate(id);
            await gate.WaitAsync(ct);
            try
            {
                var info = new FileInfo(path);
                if (!info.Exists) continue;
                var stale = info.LastWriteTimeUtc < DateTime.UtcNow.AddDays(-1);
                if (info.Extension == ".part") { if (stale) info.Delete(); continue; }
                if (info.Extension != ".photo") continue;
                var doc = await records.Transfer(id).GetSnapshotAsync(ct);
                if (!doc.Exists || doc.GetValue<long>("sender") != owner) { if (stale) info.Delete(); continue; }
                if (doc.GetValue<long[]>("pending").Length == 0 ||
                    (doc.GetValue<string>("group") != "" && await records.Settle(id, null, ct))) info.Delete();
            }
            finally { gate.Release(); }
        }
    }
}
