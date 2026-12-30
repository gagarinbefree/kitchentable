using System.Globalization;
using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public sealed record DeleteMessage(string Id, string? Group)
{
    private static bool AutoId(string value) => value.Length == 20 && value.All(char.IsAsciiLetterOrDigit);

    public Task<Guid?> Execute(FirestoreDb db, long owner, CancellationToken ct)
    {
        if (string.IsNullOrEmpty(Id)) throw new PhotoFailure(400);
        if (Group == "saved" && Guid.TryParseExact(Id, "D", out var note))
            return db.RunTransactionAsync<Guid?>(async tx =>
            {
                var row = await tx.GetSnapshotAsync(db.Document($"subscribers/{owner}/savedNotes/{note:D}"), ct);
                if (!row.Exists) return null;
                if (!row.TryGetValue<string>("photoId", out var photoId) || photoId != Id ||
                    row.GetValue<long>("sender") != owner) throw new PhotoFailure(403);
                var photo = await RevokePhoto(tx, db, row, ct);
                tx.Delete(row.Reference);
                tx.Set(db.Document($"subscribers/{owner}/removals/p{note:D}"), new { photoId });
                return photo;
            }, cancellationToken: ct);
        if (Group is null)
        {
            if (!long.TryParse(Id, NumberStyles.None, CultureInfo.InvariantCulture, out var number) || number <= 0)
                throw new PhotoFailure(400);
            return db.RunTransactionAsync(tx => Direct(tx, db, owner, number, ct), cancellationToken: ct);
        }
        if (!AutoId(Group) || !(AutoId(Id) || Guid.TryParseExact(Id, "D", out _))) throw new PhotoFailure(400);
        return db.RunTransactionAsync(tx => InGroup(tx, db, owner, ct), cancellationToken: ct);
    }

    private static async Task<Guid?> Direct(Transaction tx, FirestoreDb db, long owner, long number, CancellationToken ct)
    {
        // The original history export used zero-padded keys.
        var ids = new[] { number.ToString(CultureInfo.InvariantCulture), number.ToString("D20", CultureInfo.InvariantCulture) };
        var mine = await tx.GetAllSnapshotsAsync(ids.Select(key => db.Document($"subscribers/{owner}/messages/{key}")), ct);
        var message = mine.FirstOrDefault(doc => doc.Exists);
        if (message == null) return null;
        if (message.GetValue<long>("sender") != owner || message.GetValue<long>("id") != number)
            throw new PhotoFailure(403);
        var peer = message.GetValue<long>("recipient");
        var theirs = await tx.GetAllSnapshotsAsync(ids.Select(key => db.Document($"subscribers/{peer}/messages/{key}")), ct);
        var copies = mine.Concat(theirs).Where(doc => doc.Exists).ToList();
        if (copies.Any(doc => doc.GetValue<long>("sender") != owner || doc.GetValue<long>("recipient") != peer ||
            doc.GetValue<long>("id") != number)) throw new PhotoFailure(409);

        DocumentSnapshot? sent = null;
        if (message.TryGetValue<string>("token", out var token))
            sent = await tx.GetSnapshotAsync(db.Document($"subscribers/{owner}/sent/{token}"), ct);
        var photo = await RevokePhoto(tx, db, message, ct);
        foreach (var copy in copies) tx.Delete(copy.Reference);
        // Keep the idempotency key and delivery proof, but erase the original content.
        if (sent != null && sent.TryGetValue<long>("id", out var sentId) && sentId == number)
            tx.Update(sent.Reference, "body", FieldValue.Delete);
        foreach (var user in new[] { owner, peer })
        {
            tx.Delete(db.Document($"subscribers/{user}/removals/r{number}"));
            if (message.ContainsField("revision"))
                tx.Delete(db.Document($"subscribers/{user}/removals/e{number}"));
            tx.Set(db.Document($"subscribers/{user}/removals/d{number}"), new { directId = number, photoId = photo?.ToString("D") });
        }
        return photo;
    }

    private async Task<Guid?> InGroup(Transaction tx, FirestoreDb db, long owner, CancellationToken ct)
    {
        var group = db.Document($"groups/{Group}");
        var member = await tx.GetSnapshotAsync(group.Collection("groupMembers").Document(owner.ToString(CultureInfo.InvariantCulture)), ct);
        if (!member.TryGetValue<string>("state", out var state) || state != "active") throw new PhotoFailure(403);
        var message = await tx.GetSnapshotAsync(group.Collection("messages").Document(Id), ct);
        if (!message.Exists) return null;
        var sent = message.GetValue<Timestamp>("sentAt");
        if (message.GetValue<long>("sender") != owner || message.ContainsField("kind") ||
            sent < member.GetValue<Timestamp>("joinedAt")) throw new PhotoFailure(403);

        var roster = await tx.GetSnapshotAsync(group.Collection("groupMembers").WhereEqualTo("state", "active"), ct);
        var audience = roster.Documents.Where(d => d.GetValue<Timestamp>("joinedAt") <= sent)
            .Select(d => d.GetValue<long>("number")).ToHashSet();
        var photo = await RevokePhoto(tx, db, message, ct, audience);
        tx.Delete(message.Reference);
        // One changing revision per group refreshes counts even when an older post is removed.
        var key = photo.HasValue ? $"p{photo:D}" : $"g{Group}";
        foreach (var user in audience)
        {
            tx.Set(db.Document($"subscribers/{user}/removals/{key}"),
                new { group = Group, photoId = photo?.ToString("D"), at = FieldValue.ServerTimestamp });
        }
        return photo;
    }

    internal static async Task<Guid?> RevokePhoto(Transaction tx, FirestoreDb db, DocumentSnapshot message,
        CancellationToken ct, HashSet<long>? audience = null)
    {
        if (!message.TryGetValue<string>("photoId", out var value) &&
            !message.TryGetValue<string>("linkId", out value)) return null;
        var photo = Guid.ParseExact(value, "D");
        var transfer = await tx.GetSnapshotAsync(db.Document($"photoTransfers/{photo:D}"), ct);
        if (!transfer.Exists) return photo;
        if (transfer.GetValue<long>("sender") != message.GetValue<long>("sender")) throw new PhotoFailure(409);
        var pending = transfer.GetValue<long[]>("pending");
        foreach (var user in pending)
            tx.Delete(db.Document($"subscribers/{user}/photoInbox/{photo:D}"));
        if (audience != null)
        {
            var original = transfer.TryGetValue<long[]>("recipients", out var recipients) ? recipients : pending;
            foreach (var user in original.Except(audience))
                tx.Set(db.Document($"subscribers/{user}/removals/p{photo:D}"), new { photoId = value });
        }
        // Keep the transfer key so an interrupted publish cannot resurrect the message.
        tx.Update(transfer.Reference, new Dictionary<string, object>
        {
            ["pending"] = Array.Empty<long>(), ["recipients"] = FieldValue.Delete
        });
        return photo;
    }
}
