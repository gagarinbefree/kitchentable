using System.Globalization;
using System.Text.Json.Serialization;
using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

// The client sends the desired state, so retries cannot toggle a vote twice.
public sealed record ReactMessage(string Id, string? Group, [property: JsonRequired] int Vote)
{
    public void Validate()
    {
        EditMessage.ValidateTarget(Id, Group);
        if (Vote is < -1 or > 1) throw new PhotoFailure(400);
    }

    public Task Execute(FirestoreDb db, long actor, CancellationToken ct)
    {
        Validate();
        return db.RunTransactionAsync(async tx =>
        {
            if (Group == null)
            {
                var number = long.Parse(Id, CultureInfo.InvariantCulture);
                var received = await tx.GetSnapshotAsync(db.Document($"subscribers/{actor}/messages/{Id}"), ct);
                if (!received.Exists) throw new PhotoFailure(404);
                var sender = received.GetValue<long>("sender");
                if (sender == actor || received.GetValue<long>("recipient") != actor ||
                    received.GetValue<long>("id") != number || received.ContainsField("kind"))
                    throw new PhotoFailure(403);
                var sent = await tx.GetSnapshotAsync(db.Document($"subscribers/{sender}/messages/{Id}"), ct);
                if (!sent.Exists || sent.GetValue<long>("recipient") != actor ||
                    sent.GetValue<long>("sender") != sender || sent.GetValue<long>("id") != number)
                    throw new PhotoFailure(409);

                // Both inboxes already subscribe to this private change feed.
                // One recipient per message, so only one vote can exist.
                foreach (var user in new[] { sender, actor })
                {
                    var notice = db.Document($"subscribers/{user}/removals/r{number}");
                    if (Vote == 0) tx.Delete(notice);
                    else tx.Set(notice, new { reactionId = number, vote = Vote });
                }
                return;
            }

            var group = db.Document($"groups/{Group}");
            var member = await tx.GetSnapshotAsync(group.Collection("groupMembers").Document($"{actor}"), ct);
            if (!member.Exists || member.GetValue<string>("state") != "active" ||
                member.GetValue<long>("number") != actor) throw new PhotoFailure(403);
            var info = await tx.GetSnapshotAsync(group, ct);
            if (!info.Exists || info.ContainsField("deleting") || info.ContainsField("deleted"))
                throw new PhotoFailure(403);
            var post = await tx.GetSnapshotAsync(group.Collection("messages").Document(Id), ct);
            if (!post.Exists) throw new PhotoFailure(404);
            if (post.ContainsField("kind") || post.GetValue<long>("sender") == actor ||
                member.GetValue<Timestamp>("joinedAt") > post.GetValue<Timestamp>("sentAt"))
                throw new PhotoFailure(403);

            var votes = post.TryGetValue<Dictionary<string, long>>("reactions", out var previous)
                ? previous : new Dictionary<string, long>();
            var key = actor.ToString(CultureInfo.InvariantCulture);
            if (votes.GetValueOrDefault(key) == Vote) return;
            if (Vote == 0) votes.Remove(key);
            else votes[key] = Vote;
            tx.Update(post.Reference, "reactions", votes.Count == 0 ? FieldValue.Delete : votes);
        }, cancellationToken: ct);
    }
}
