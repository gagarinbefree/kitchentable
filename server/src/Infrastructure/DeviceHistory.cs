using Google.Cloud.Firestore;
using System.Text.RegularExpressions;

namespace KitchenTable.Infrastructure;

// A QR pairing allows one encrypted item in transit. File names never come from the client.
public static class DeviceHistory
{
    private static readonly Regex Key = new(@"^(image|video|voice|file|link)-[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}\z");
    public static void Map(RouteGroupBuilder routes)
    {
        var group = routes.MapGroup("/photos/sync/{pair}");
        group.MapMethods("", ["PUT", "GET"], Handle);
        group.MapPost("/{action}", Handle);
    }

    private static async Task<IResult> Handle(string pair, string? action, string? key, int? size, int? offset,
        Guid? upload, HttpContext http, FirestoreDb db, PhotoFiles disk, CancellationToken ct)
    {
        if (!DeviceAccess.ValidId(pair)) return Results.BadRequest();
        var owner = (long)http.Items["photoOwner"]!;
        var device = (string)http.Items["photoDevice"]!;
        var reference = db.Document($"subscribers/{owner}/deviceSync/{pair}");
        var path = Path.Combine(disk.Root, $"{owner}-{pair}.device");
        var gate = disk.Gate(Guid.ParseExact(pair[..32], "N"));
        await gate.WaitAsync(ct);
        try
        {
            var job = await reference.GetSnapshotAsync(ct);
            if (!job.Exists || job.GetValue<Timestamp>("expiresAt").ToDateTime() <= DateTime.UtcNow)
                return Results.NotFound();
            var put = HttpMethods.IsPut(http.Request.Method);
            var post = HttpMethods.IsPost(http.Request.Method);
            if (!post && action != null) return Results.BadRequest();
            if (post && action is not ("saved" or "complete")) return Results.BadRequest();
            if (job.GetValue<string>(put || action == "complete" ? "source" : "target") != device)
                return Results.StatusCode(403);
            var check = Precondition.LastUpdated(job.UpdateTime!.Value);
            job.TryGetValue<string>("item", out var item);
            var cursor = job.GetValue<string>("cursor");
            if (action == "complete")
            {
                if (item != null) return Results.Conflict();
                await reference.DeleteAsync(check, ct);
                File.Delete(path);
                return Results.NoContent();
            }
            if (key == null || key.Length > 43 || !Key.IsMatch(key)) return Results.BadRequest();
            if (action == "saved")
            {
                if (cursor == key) return Results.NoContent();
                if (item != key) return Results.Conflict();
                await reference.UpdateAsync(new Dictionary<string,object> {
                    ["cursor"] = key, ["item"] = FieldValue.Delete, ["size"] = FieldValue.Delete
                }, check, ct);
                File.Delete(path);
                return Results.NoContent();
            }
            if (offset is null or < 0) return Results.BadRequest();
            if (!put)
            {
                if (item != key || !File.Exists(path)) return Results.NotFound();
                await using var input = File.OpenRead(path);
                if (input.Length <= 16L + offset.Value) return Results.BadRequest();
                input.Position = 16L + offset.Value;
                var chunk = new byte[(int)Math.Min(PhotoFiles.ChunkSize, input.Length - input.Position)];
                await input.ReadExactlyAsync(chunk, ct);
                return Results.Bytes(chunk, "application/octet-stream");
            }
            if (item != null || string.CompareOrdinal(key, cursor) <= 0) return Results.Conflict();
            if (upload == null || size is null or <= 40 or > ChatDocument.Limit + 2048 || offset >= size)
                return Results.BadRequest();
            var buffer = new byte[PhotoFiles.ChunkSize + 1];
            var count = await http.Request.Body.ReadAtLeastAsync(buffer, buffer.Length, false, ct);
            if (count < 1 || count >= buffer.Length || offset + count > size) return Results.BadRequest();
            var budget = disk.Budget(owner);
            await budget.WaitAsync(ct);
            try
            {
                Directory.CreateDirectory(disk.Root);
                if (new DriveInfo(disk.Root).AvailableFreeSpace < 512L * 1024 * 1024) return Results.StatusCode(507);
                var used = new DirectoryInfo(disk.Root).EnumerateFiles($"{owner}-*")
                    .Where(f => f.FullName != path && f.Extension is ".file" or ".upload" or ".device")
                    .Sum(f => f.Length);
                if (used + size + 16 > ChatDocument.Quota) return Results.StatusCode(413);
                if (offset != 0 && !File.Exists(path)) return Results.Conflict();
                await using var stream = File.Open(path, offset == 0 ? FileMode.Create : FileMode.Open);
                if (offset == 0) await stream.WriteAsync(upload.Value.ToByteArray(), ct);
                else
                {
                    if (stream.Length != 16 + offset) return Results.Conflict();
                    var header = new byte[16];
                    await stream.ReadExactlyAsync(header, ct);
                    if (new Guid(header) != upload.Value) return Results.Conflict();
                    stream.Position = stream.Length;
                }
                await stream.WriteAsync(buffer.AsMemory(0,count), ct);
                stream.Flush(true);
            }
            finally { budget.Release(); }
            if (offset + count == size)
                await reference.UpdateAsync(new Dictionary<string,object> {["item"]=key, ["size"]=size.Value},check,ct);
            return Results.NoContent();
        }
        finally { gate.Release(); }
    }
}
