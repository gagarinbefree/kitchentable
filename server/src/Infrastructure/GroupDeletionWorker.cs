using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public sealed class GroupDeletionWorker(TurnAccess access, AvatarStore avatars, ILogger<GroupDeletionWorker> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        var pending = access.Database.Collection("groups").WhereEqualTo("deleting", true);
        while (!ct.IsCancellationRequested)
        {
            var listener = pending.Listen(async (snapshot, token) =>
            {
                foreach (var change in snapshot.Changes.Where(c => c.ChangeType != DocumentChange.Type.Removed))
                {
                    await avatars.RemoveGroup(change.Document.Id, token);
                    await Erase(change.Document.Reference, token);
                }
            }, ct);
            try { await listener.ListenerTask; }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { return; }
            catch (Exception ex) { logger.LogWarning("Group cleanup will retry ({Type}).", ex.GetType().Name); }
            finally
            {
                try { await listener.StopAsync(CancellationToken.None); }
                catch (Exception) when (listener.ListenerTask.IsCompleted) { }
            }
            await Task.Delay(TimeSpan.FromSeconds(5), ct);
        }
    }

    public static async Task Erase(DocumentReference group, CancellationToken ct)
    {
        var header = await group.GetSnapshotAsync(ct);
        if (!header.TryGetValue<bool>("deleting", out var deleting) || !deleting) return;
        foreach (var collection in new[] { "groupMembers", "messages" })
        {
            while (true)
            {
                var rows = await group.Collection(collection).Limit(250).GetSnapshotAsync(ct);
                if (rows.Count == 0) break;
                var batch = group.Database.StartBatch();
                foreach (var doc in rows.Documents) batch.Delete(doc.Reference);
                await batch.CommitAsync(ct);
            }
        }
        // Reserve the old ID, so stale invites or clients cannot recreate the group.
        await group.SetAsync(new Dictionary<string, object> { ["deleted"] = true }, cancellationToken: ct);
    }
}
