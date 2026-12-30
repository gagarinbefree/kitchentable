using System.Buffers.Binary;
using System.Globalization;
using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public sealed record AvatarKey(bool Group, string Id)
{
    public string Path => Group ? $"groupAvatars/{Id}" : $"userAvatars/{Id}";

    public static AvatarKey Parse(string kind, string id)
    {
        if (kind == "user" && long.TryParse(id, NumberStyles.None, CultureInfo.InvariantCulture, out var n)
            && n > 0 && id == n.ToString(CultureInfo.InvariantCulture)) return new(false, id);
        if (kind == "group" && PhotoTarget.ValidGroupId(id)) return new(true, id);
        throw new PhotoFailure(400);
    }
}

public sealed class AvatarStore(FirestoreDb db, PhotoFiles disk)
{
    public const int Limit = 65536;
    private readonly string root = Path.Combine(disk.Root, "avatars");
    private string FileName(string version) => Guid.TryParseExact(version,"N", out var id)
        ? Path.Combine(root, $"{id:N}.jpg") : throw new PhotoFailure(400);

    // Check the baseline JPEG emitted by our encoder, without decoding untrusted images.
    // No application metadata except JFIF, embedded thumbnails or trailing payloads.
    public static bool Valid(ReadOnlySpan<byte> data)
    {
        if (data.Length is < 620 or > Limit || data[0] != 255 || data[1] != 216 ||
            data[^2] != 255 || data[^1] != 217) return false;
        int offset = 2;
        foreach (var (marker, size) in new[] { (0xe0,16), (0xdb,132), (0xc0,17), (0xc4,418), (0xda,12) })
        {
            if (data[offset] != 255 || data[offset+1] != marker ||
                BinaryPrimitives.ReadUInt16BigEndian(data[(offset+2)..]) != size) return false;
            var body = data.Slice(offset+4, size-2);
            if (marker == 0xe0 && (!body.StartsWith("JFIF\0"u8) || body[^1] != 0 || body[^2] != 0)) return false;
            if (marker == 0xc0 && (body[0] != 8 || body[5] != 3 ||
                BinaryPrimitives.ReadUInt16BigEndian(body[1..]) != 256 ||
                BinaryPrimitives.ReadUInt16BigEndian(body[3..]) != 256)) return false;
            offset += size + 2;
        }
        for (var i = offset; i < data.Length - 2; i++)
            if (data[i] == 255 && data[++i] != 0) return false;
        return true;
    }

    private static async Task Authorize(Transaction tx, FirestoreDb db, AvatarKey key, long actor,
        bool editing, CancellationToken ct)
    {
        if (key.Group)
        {
            var group = db.Document($"groups/{key.Id}");
            var header = await tx.GetSnapshotAsync(group, ct);
            if (!header.Exists || header.ContainsField("deleted") || header.ContainsField("deleting") ||
                (editing && (header.GetValue<long>("owner") != actor || !NewsGroup.CanPublish(key.Id, actor))))
                throw new PhotoFailure(403);
            var me = await tx.GetSnapshotAsync(group.Collection("groupMembers").Document($"{actor}"), ct);
            if (!me.Exists || me.GetValue<string>("state") != "active") throw new PhotoFailure(403);
        }
        else if (key.Id != actor.ToString(CultureInfo.InvariantCulture))
        {
            if (editing) throw new PhotoFailure(403);
            var contacts = await tx.GetAllSnapshotsAsync([
                db.Document($"subscribers/{actor}/contacts/{key.Id}"),
                db.Document($"subscribers/{key.Id}/contacts/{actor}")
            ], cancellationToken: ct);
            if (contacts.Any(c => !c.Exists)) throw new PhotoFailure(403);
        }
    }

    public async Task<byte[]> Read(AvatarKey key, long actor, string version, CancellationToken ct)
    {
        var path = FileName(version);
        await db.RunTransactionAsync(async tx =>
        {
            await Authorize(tx, db, key, actor, false, ct);
            var meta = await tx.GetSnapshotAsync(db.Document(key.Path), ct);
            if (!meta.TryGetValue<string>("version", out var current) || current != version)
                throw new PhotoFailure(404);
        }, cancellationToken: ct);
        try { return await File.ReadAllBytesAsync(path, ct); }
        catch (FileNotFoundException) { throw new PhotoFailure(404); }
    }

    public async Task<string?> Change(AvatarKey key, long actor, byte[]? jpeg, CancellationToken ct)
    {
        if (jpeg != null && !Valid(jpeg)) throw new PhotoFailure(400);
        var version = jpeg == null ? null : Guid.NewGuid().ToString("N");
        var meta = db.Document(key.Path);
        var limit = db.Document($"avatarLimits/{actor}");
        // Keep the previous file available until Firestore commits the new version.
        // Transaction retries can rewrite only this request's unique file.
        string? previous;
        try
        {
            previous = await db.RunTransactionAsync<string?>(async tx =>
            {
                await Authorize(tx, db, key, actor, true, ct);
                var old = await tx.GetSnapshotAsync(meta, ct);
                old.TryGetValue<string>("version", out var prior);
                if (version == null && prior == null) return null;
                var usage = await tx.GetSnapshotAsync(limit,ct);
                var now = usage.ReadTime.ToDateTime();
                var same = usage.TryGetValue<Timestamp>("start", out var start) && start.ToDateTime().AddHours(1) > now;
                var count = same ? usage.GetValue<long>("count") : 0;
                if (count >= 12) throw new PhotoFailure(429);
                if (jpeg != null)
                {
                    Directory.CreateDirectory(root);
                    await File.WriteAllBytesAsync(FileName(version!), jpeg, ct);
                }
                tx.Set(limit, new { start = same ? start : usage.ReadTime, count = count + 1 });
                if (version == null) tx.Delete(meta);
                else tx.Set(meta, new { version });
                return prior;
            }, cancellationToken: ct);
        }
        catch (PhotoFailure)
        {
            if (version != null && Directory.Exists(root)) File.Delete(FileName(version));
            throw;
        }
        if (previous != null && Directory.Exists(root)) File.Delete(FileName(previous));
        return version;
    }

    public async Task RemoveGroup(string id, CancellationToken ct)
    {
        var meta = db.Document(new AvatarKey(true,id).Path);
        var old = await meta.GetSnapshotAsync(ct);
        if (!old.Exists) return;
        if (old.TryGetValue<string>("version",out var prior) && Directory.Exists(root)) File.Delete(FileName(prior));
        await meta.DeleteAsync(cancellationToken: ct);
    }
}
