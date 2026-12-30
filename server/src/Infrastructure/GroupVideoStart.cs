using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public sealed record GroupVideoStart(Guid Id, string Group)
{
    internal static bool Open(DocumentSnapshot group) =>
        group.Exists && !group.ContainsField("deleted") && !group.ContainsField("deleting");

    internal static bool Fresh(DocumentSnapshot slot, DateTime now) =>
        slot.Exists && slot.GetValue<Timestamp>("updatedAt").ToDateTime().AddSeconds(70) > now;

    public Task Execute(FirestoreDb db, long owner, string device, CancellationToken ct)
    {
        if (Group == NewsGroup.Id) throw new PhotoFailure(403);
        if (Id == Guid.Empty || !new PhotoTarget(null, Group).Valid(owner)) throw new PhotoFailure(400);
        return db.RunTransactionAsync(async tx =>
        {
            var group = db.Document($"groups/{Group}");
            var members = group.Collection("groupMembers");
            var header = await tx.GetSnapshotAsync(group, ct);
            var me = await tx.GetSnapshotAsync(members.Document($"{owner}"), ct);
            if (!Open(header) || !me.Exists || me.GetValue<string>("state") != "active")
                throw new PhotoFailure(403);
            var now = header.ReadTime.ToDateTime();
            var guard = await tx.GetSnapshotAsync(db.Document($"groupVideoLocks/{Group}"), ct);
            if (Fresh(guard, now)) throw new PhotoFailure(409);
            // Bound the quadratic mesh and keep the largest cleanup within a single transaction.
            var roster = await tx.GetSnapshotAsync(members.WhereEqualTo("state", "active").Limit(25), ct);
            if (roster.Count > 24) throw new PhotoFailure(413);
            var users = roster.Documents.ToDictionary(d => d.GetValue<long>("number"));
            var slots = await tx.GetAllSnapshotsAsync(users.Keys.Select(n => db.Document($"callSlots/{n}")), cancellationToken: ct);
            var bans = await tx.GetAllSnapshotsAsync(users.Keys.Select(n => db.Document($"accountResets/{n}")), cancellationToken: ct);
            foreach (var ban in bans.Where(SubscriberModeration.Banned)) users.Remove(long.Parse(ban.Id));
            foreach (var slot in slots.Where(s => Fresh(s, now)))
            {
                var call = await tx.GetSnapshotAsync(db.Collection("calls").Document(slot.GetValue<string>("id")), ct);
                if (call.Exists && call.GetValue<string>("state") != "ended") users.Remove(long.Parse(slot.Id));
            }
            if (!users.ContainsKey(owner) || users.Count < 2) throw new PhotoFailure(409);

            var room = Id.ToString("D");
            var stamp = FieldValue.ServerTimestamp;
            tx.Set(guard.Reference, new { room, updatedAt = stamp });
            foreach (var (number, member) in users)
            {
                var host = number == owner;
                var id = host ? room : Guid.NewGuid().ToString("D");
                var seat = new Dictionary<string, object>
                {
                    ["conference"] = room, ["conferenceLive"] = true,
                    ["groupId"] = Group, ["groupTitle"] = header.GetValue<string>("title"),
                    ["memberSince"] = member.GetValue<Timestamp>("joinedAt"),
                    ["caller"] = owner, ["callerDevice"] = host ? device : "server",
                    ["callee"] = number, ["state"] = host ? "accepted" : "ringing",
                    ["createdAt"] = stamp, ["links"] = new Dictionary<string, string>()
                };
                if (host) seat["acceptedAt"] = stamp;
                tx.Create(db.Document($"calls/{id}"), seat);
                tx.Set(db.Document($"callSlots/{number}"), new { id, peer = owner, updatedAt = stamp });
            }
        }, cancellationToken: ct);
    }
}
