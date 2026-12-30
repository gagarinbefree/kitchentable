using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public sealed class GroupContactWorker(FirestoreDb db, ILogger<GroupContactWorker> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        var checkpoint = db.Document("system/groupContactCursor");
        var admissions = db.CollectionGroup("groupMembers").OrderBy("joinedAt").OrderBy(FieldPath.DocumentId);
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var cursor = await checkpoint.GetSnapshotAsync(ct);
                var query = cursor.Exists
                    ? admissions.StartAfter(cursor.GetValue<Timestamp>("joinedAt"), cursor.GetValue<DocumentReference>("member"))
                    : admissions;
                // An idle listener waits for the next admission without polling Spark.
                var ready = new TaskCompletionSource<QuerySnapshot>(TaskCreationOptions.RunContinuationsAsynchronously);
                var listener = query.Limit(32).Listen(page =>
                {
                    if (page.Count > 0) ready.TrySetResult(page);
                }, ct);
                try { await await Task.WhenAny(ready.Task, listener.ListenerTask).WaitAsync(ct); }
                finally { await listener.StopAsync(CancellationToken.None); }
                if (!ready.Task.IsCompleted) continue;
                var page = await ready.Task;
                foreach (var member in page.Documents)
                    await LinkAdmission(member, ct);
                var last = page.Documents[^1];
                await checkpoint.SetAsync(new Dictionary<string, object>
                {
                    ["joinedAt"] = last.GetValue<Timestamp>("joinedAt"), ["member"] = last.Reference
                }, cancellationToken: ct);
            }
            catch (Exception ex) when (!ct.IsCancellationRequested)
            {
                logger.LogWarning("Group contact sync will retry ({Type}).", ex.GetType().Name);
                await Task.Delay(TimeSpan.FromSeconds(5), ct);
            }
        }
    }

    public static async Task LinkAdmission(DocumentSnapshot admission, CancellationToken ct)
    {
        var membership = admission.Reference;
        var group = membership.Parent.Parent;
        if (group == null || group.Id == NewsGroup.Id || group.Parent.Id != "groups" || group.Parent.Parent != null) return;
        var joined = admission.GetValue<Timestamp>("joinedAt");
        var roster = membership.Parent.WhereLessThanOrEqualTo("joinedAt", joined)
            .OrderBy("joinedAt").OrderBy(FieldPath.DocumentId).Limit(50);
        DocumentSnapshot? after = null;
        do
        {
            after = await group.Database.RunTransactionAsync<DocumentSnapshot?>(async tx =>
            {
                var header = await tx.GetSnapshotAsync(group, ct);
                var self = await tx.GetSnapshotAsync(membership, ct);
                if (!header.Exists || header.ContainsField("deleting") || header.ContainsField("deleted") ||
                    !self.TryGetValue<Timestamp>("joinedAt", out var current) || current != joined ||
                    self.GetValue<string>("state") != "active") return null;

                var page = await tx.GetSnapshotAsync(after == null ? roster : roster.StartAfter(after), ct);
                var candidates = new Dictionary<DocumentReference, (long Peer, string Name)>();
                var owner = self.GetValue<long>("number");
                foreach (var peer in page.Documents)
                {
                    if (peer.Reference.Equals(membership) || peer.GetValue<string>("state") != "active") continue;
                    var other = peer.GetValue<long>("number");
                    candidates[Contact(group.Database, owner, other)] = (other, peer.GetValue<string>("displayName"));
                    candidates[Contact(group.Database, other, owner)] = (owner, self.GetValue<string>("displayName"));
                }
                if (candidates.Count > 0)
                {
                    var contacts = await tx.GetAllSnapshotsAsync(candidates.Keys, cancellationToken: ct);
                    var missing = contacts.Where(c => !c.Exists).ToArray();
                    if (missing.Length == 0) return page.Count == 50 ? page.Documents[^1] : null;
                    var profiles = await tx.GetAllSnapshotsAsync(missing.Select(c => candidates[c.Reference].Peer)
                        .Distinct().Select(n => group.Database.Document($"contactProfiles/{n}")), cancellationToken: ct);
                    var names = profiles.Where(p => p.Exists).ToDictionary(p => p.Id, p => p.GetValue<string>("name"));
                    foreach (var contact in missing)
                    {
                        var peer = candidates[contact.Reference];
                        var name = names.GetValueOrDefault(peer.Peer.ToString());
                        tx.Create(contact.Reference, new Dictionary<string, object>
                        {
                            ["peer"] = peer.Peer, ["hidden"] = false, ["groupName"] = string.IsNullOrEmpty(name) ? peer.Name : name
                        });
                    }
                }
                return page.Count == 50 ? page.Documents[^1] : null;
            }, cancellationToken: ct);
        } while (after != null);
    }

    private static DocumentReference Contact(FirestoreDb db, long owner, long peer) =>
        db.Document(FormattableString.Invariant($"subscribers/{owner}/contacts/{peer}"));
}
