using Google.Cloud.Firestore;
using System.Security.Cryptography;
using System.Text.Json;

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
            if (SubscriberModeration.Banned(device)) return Results.StatusCode(403);
            http.Items["photoOwner"] = device.GetValue<long>("number");
            http.Items["photoDevice"] = DeviceAccess.DeviceId(digest);
            try { return await next(ctx); }
            catch (PhotoFailure e) { return Results.StatusCode(e.Status); }
        });
        authenticated.MapPost("/photos/diagnostics", (Diagnostic[] events, HawkReporter reporter) =>
        {
            if (events.Length is 0 or > 5 || events.Any(item => item is null || !item.ValidClient()))
                return Results.BadRequest();
            foreach (var item in events) reporter.Report(item);
            return Results.NoContent();
        }).RequireRateLimiting("diagnostics")
          .WithMetadata(new Microsoft.AspNetCore.Mvc.RequestSizeLimitAttribute(4096));
        const string avatarPath = "/photos/avatar/{kind}/{id}";
        authenticated.MapGet(avatarPath, async (string kind, string id, string version, HttpContext http,
            AvatarStore store, CancellationToken ct) =>
        {
            var jpeg = await store.Read(AvatarKey.Parse(kind, id), Owner(http), version, ct);
            return Results.Bytes(jpeg, "image/jpeg");
        });
        authenticated.MapPut(avatarPath, async (string kind, string id, HttpContext http,
            AvatarStore store, CancellationToken ct) =>
        {
            var key = AvatarKey.Parse(kind, id);
            if (http.Request.ContentLength > AvatarStore.Limit) throw new PhotoFailure(413);
            var data = new byte[AvatarStore.Limit + 1];
            var count = await http.Request.Body.ReadAtLeastAsync(data, data.Length, false, ct);
            if (count > AvatarStore.Limit) throw new PhotoFailure(413);
            var version = await store.Change(key, Owner(http), data[..count], ct);
            return Results.Text(version!);
        }).WithMetadata(new Microsoft.AspNetCore.Mvc.RequestSizeLimitAttribute(AvatarStore.Limit));
        authenticated.MapPost(avatarPath + "/remove", async (string kind, string id, HttpContext http,
            AvatarStore store, CancellationToken ct) =>
        {
            await store.Change(AvatarKey.Parse(kind,id), Owner(http), null, ct);
            return Results.NoContent();
        });
        authenticated.MapPost("/calls/group", async (GroupVideoStart request, HttpContext http,
            FirestoreDb db, CancellationToken ct) =>
        {
            await request.Execute(db, Owner(http), Device(http), ct);
            return Results.NoContent();
        }).WithMetadata(new Microsoft.AspNetCore.Mvc.RequestSizeLimitAttribute(1024));
        authenticated.MapPost("/messages/react", async (ReactMessage request, HttpContext http,
            FirestoreDb db, CancellationToken ct) =>
        {
            await request.Execute(db, Owner(http), ct);
            return Results.NoContent();
        }).WithMetadata(new Microsoft.AspNetCore.Mvc.RequestSizeLimitAttribute(1024));
        authenticated.MapPost("/messages/edit", async (EditMessage request, HttpContext http,
            FirestoreDb db, PhotoFiles disk, CancellationToken ct) =>
        {
            await request.Execute(db, Owner(http), Device(http), disk, ct);
            return Results.NoContent();
        }).WithMetadata(new Microsoft.AspNetCore.Mvc.RequestSizeLimitAttribute(1200000));
        authenticated.MapPost("/messages/delete", async (DeleteMessage request, HttpContext http,
            FirestoreDb db, PhotoFiles disk, CancellationToken ct) =>
        {
            var owner = Owner(http);
            var photo = await request.Execute(db, owner, ct);
            if (photo.HasValue && Directory.Exists(disk.Root))
            {
                File.Delete(disk.Ready(owner, photo.Value));
                File.Delete(disk.Ready(owner, photo.Value, true));
            }
            return Results.NoContent();
        });
        authenticated.MapPost("/links/preview", (HttpContext http, CancellationToken ct) =>
            http.RequestServices.GetRequiredService<LinkPreview>().Preview(http.Request, ct));
        authenticated.MapPost("/links/{id:guid}", (Guid id, long? peer, string? group, string? replyTo,
            HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct) =>
            PublishLink(id, peer, group, replyTo, http, disk, records, ct));
        DeviceHistory.Map(authenticated);
        var routes = authenticated.MapGroup("/photos/{id:guid}");
        routes.MapPut("", Upload);
        routes.MapPost("/publish", Publish);
        routes.MapPost("/cover", (Guid id, Guid note, int revision, HttpContext http, PhotoFiles disk,
            PhotoRecords records, CancellationToken ct) =>
            PublishLink(id, Owner(http), null, null, http, disk, records, ct, note, revision));
        routes.MapGet("", Download);
        routes.MapPost("/saved", Saved);
        routes.MapPost("/read", (Guid id, HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct)
            => Acknowledge(id, http, disk, records, true, ct));
    }
    private static long Owner(HttpContext http) => (long)http.Items["photoOwner"]!;
    private static string Device(HttpContext http) => (string)http.Items["photoDevice"]!;

    private static async Task<IResult> PublishLink(Guid id, long? peer, string? group, string? replyTo,
        HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct, Guid? note = null, int revision = 0)
    {
        var owner = Owner(http);
        var target = new PhotoTarget(peer, group, note != null);
        if (note.HasValue && (revision < 0 || id != PhotoRecords.CoverId(owner, note.Value, revision)))
            return Results.BadRequest();
        if (!target.Valid(owner) || !LinkPacket.ValidReply(target, replyTo)) return Results.BadRequest();
        if (http.Request.ContentLength > PhotoFiles.MaxLinkSize) return Results.StatusCode(413);
        var buffer = new byte[PhotoFiles.MaxLinkSize + 1];
        var count = await http.Request.Body.ReadAtLeastAsync(buffer, buffer.Length, false, ct);
        if (count == buffer.Length) return Results.StatusCode(413);
        LinkPacket? link;
        try { link = JsonSerializer.Deserialize<LinkPacket>(buffer.AsSpan(0, count), JsonSerializerOptions.Web); }
        catch (JsonException) { return Results.BadRequest(); }
        if (link == null || !link.Valid(owner)) return Results.BadRequest();
        if (note.HasValue && (link.Audience.Length != 0 || link.Cipher == null)) return Results.BadRequest();
        var hash = Convert.ToHexStringLower(SHA256.HashData(buffer.AsSpan(0, count)));
        var gate = disk.Gate(id);
        await gate.WaitAsync(ct);
        try
        {
            var doc = await records.Transfer(id).GetSnapshotAsync(ct);
            if (doc.Exists) return PhotoRecords.Matches(doc, owner, target, count, hash, link: true, replyTo: replyTo)
                ? Results.NoContent() : Results.Conflict();
            if (!await records.MaySend(owner, target, ct)) return Results.StatusCode(403);
            await disk.SaveLink(owner, id, buffer[..count], ct);
            try
            {
                if (note is Guid key)
                    await records.PublishCover(owner, key, revision, count, hash, link, Device(http), ct);
                else
                    await records.Publish(owner, id, target, count, hash, ct, link: link, replyTo: replyTo, origin: Device(http));
            }
            catch (PhotoFailure) { File.Delete(disk.Ready(owner, id)); throw; }
            if (link.Audience.Length == 0 && (await records.Transfer(id).GetSnapshotAsync(ct)).GetValue<long[]>("pending").Length == 0)
                File.Delete(disk.Ready(owner, id));
            return Results.NoContent();
        }
        finally { gate.Release(); }
    }

    private static async Task<IResult> Upload(Guid id, long offset, int size, long? peer, string? group, bool? saved, bool? file,
        HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct)
    {
        var target = new PhotoTarget(peer, group, saved == true);
        var owner = Owner(http);
        if (!target.Valid(owner) || size <= 0 || size > (file == true ? ChatDocument.Limit : PhotoFiles.MaxSize) || offset < 0 || offset >= size)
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
            var next = await disk.Append(owner, id, offset, bytes[..count], size, ct, file == true);
            return Results.Ok(new { offset = next });
        }
        finally { gate.Release(); }
    }

    private static async Task<IResult> Publish(Guid id, int size, string sha256, long? peer, string? group, bool? saved, int? roundSeconds,
        int? voiceSeconds, bool? file, HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct)
    {
        var owner = Owner(http);
        var target = new PhotoTarget(peer, group, saved == true);
        if (file == true && (roundSeconds.HasValue || voiceSeconds.HasValue)) return Results.BadRequest();
        string? fileName = file == true ? await ChatDocument.ReadName(http.Request.Body, ct) : null;
        if (roundSeconds is < 1 or > 30) return Results.BadRequest();
        if (voiceSeconds is < 1 or > 60 || (voiceSeconds.HasValue && roundSeconds.HasValue)) return Results.BadRequest();
        if (!target.Valid(owner) || size <= 0 || size > (file == true ? ChatDocument.Limit : PhotoFiles.MaxSize) || sha256.Length != 64 || !sha256.All(char.IsAsciiHexDigit))
            return Results.BadRequest();
        var gate = disk.Gate(id);
        await gate.WaitAsync(ct);
        try
        {
            var doc = await records.Transfer(id).GetSnapshotAsync(ct);
            if (doc.Exists) return PhotoRecords.Matches(doc, owner, target, size, sha256, roundSeconds, voiceSeconds: voiceSeconds, fileName: fileName) ? Results.NoContent() : Results.Conflict();
            await disk.Seal(owner, id, size, sha256, ct, roundSeconds.HasValue, voiceSeconds, file == true);
            await records.Publish(owner, id, target, size, sha256, ct, roundSeconds, voiceSeconds: voiceSeconds, fileName: fileName, origin: Device(http));
            if ((await records.Transfer(id).GetSnapshotAsync(ct)).GetValue<long[]>("pending").Length == 0)
                File.Delete(disk.Ready(owner, id, file == true));
            return Results.NoContent();
        }
        finally { gate.Release(); }
    }

    private static async Task<IResult> Download(Guid id, long offset, bool? link, bool? voice, bool? file, HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct)
    {
        if (offset < 0) return Results.BadRequest();
        if (!await records.CanReceive(Owner(http), id, ct, Device(http))) return Results.NotFound();
        var doc = await records.Transfer(id).GetSnapshotAsync(ct);
        if (doc.ContainsField("link") != (link == true)) return Results.NotFound();
        if (doc.ContainsField("voiceSeconds") != (voice == true)) return Results.NotFound();
        if (doc.ContainsField("fileName") != (file == true)) return Results.NotFound();
        var path = disk.Ready(doc.GetValue<long>("sender"), id, file == true);
        try
        {
            await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            if (offset >= stream.Length) return Results.StatusCode(416);
            stream.Position = offset;
            var limit = link == true ? PhotoFiles.MaxLinkSize : PhotoFiles.ChunkSize;
            var part = new byte[(int)Math.Min(limit, stream.Length - offset)];
            await stream.ReadExactlyAsync(part, ct);
            return Results.Bytes(part, "application/octet-stream");
        }
        catch (FileNotFoundException) { return Results.NotFound(); }
    }

    private static Task<IResult> Saved(Guid id, HttpContext http, PhotoFiles disk, PhotoRecords records, CancellationToken ct) =>
        Acknowledge(id, http, disk, records, false, ct);

    private static async Task<IResult> Acknowledge(Guid id, HttpContext http, PhotoFiles disk, PhotoRecords records, bool read, CancellationToken ct)
    {
        var doc = await records.Transfer(id).GetSnapshotAsync(ct);
        var owner = Owner(http);
        // An already acknowledged item may be retried after a lost HTTP response.
        if (!doc.Exists || !doc.GetValue<long[]>("pending").Contains(owner)) return Results.NoContent();
        if (doc.ContainsField("link") != read) return Results.Conflict();
        if (await records.Settle(id, owner, ct, Device(http))) File.Delete(disk.Ready(doc.GetValue<long>("sender"), id, doc.ContainsField("fileName")));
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

    public async Task Sweep(CancellationToken ct)
    {
        Directory.CreateDirectory(files.Root);
        foreach (var path in Directory.EnumerateFiles(files.Root))
        {
            if (Path.GetExtension(path) == ".device")
            {
                if (File.GetLastWriteTimeUtc(path) < DateTime.UtcNow.AddDays(-7)) File.Delete(path);
                continue;
            }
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
                if (info.Extension is ".part" or ".upload") { if (stale) info.Delete(); continue; }
                if (info.Extension is not (".photo" or ".file")) continue;
                var doc = await records.Transfer(id).GetSnapshotAsync(ct);
                if (!doc.Exists || doc.GetValue<long>("sender") != owner || doc.ContainsField("fileName") != (info.Extension == ".file"))
                {
                    if (stale) info.Delete();
                    continue;
                }
                if (doc.GetValue<long[]>("pending").Length == 0 ||
                    ((ChatDocument.Expired(doc) || doc.ContainsField("devices") || doc.GetValue<string>("group") != "") && await records.Settle(id, null, ct))) info.Delete();
            }
            finally { gate.Release(); }
        }
    }
}
