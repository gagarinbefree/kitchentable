using Google.Cloud.Firestore;
using KitchenTable.Domain;

namespace KitchenTable.Infrastructure;

public sealed class GroupVideoWorker(FirestoreDb db, ILogger<GroupVideoWorker> log) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try { await Watch(ct); }
            catch (Exception e) when (!ct.IsCancellationRequested)
            {
                log.LogWarning("Group call listener restarting ({Error}).", e.GetType().Name);
                await Task.Delay(TimeSpan.FromSeconds(5), ct);
            }
        }
    }

    private async Task Watch(CancellationToken ct)
    {
        // Wake immediately on an answer or hangup. Check leases only for live rooms.
        using var wake = new SemaphoreSlim(0, 1);
        var live = Array.Empty<string>();
        var listener = db.Collection("calls").WhereEqualTo("conferenceLive", true).Listen(snapshot =>
        {
            Volatile.Write(ref live, snapshot.Documents.Select(d => d.GetValue<string>("conference")).Distinct().ToArray());
            if (wake.CurrentCount == 0) wake.Release();
        }, ct);
        try
        {
            while (!listener.ListenerTask.IsCompleted)
            {
                await wake.WaitAsync(TimeSpan.FromSeconds(20), ct);
                foreach (var room in Volatile.Read(ref live))
                {
                    try { await Reconcile(db, room, ct); }
                    catch (Exception e) when (!ct.IsCancellationRequested)
                    {
                        log.LogWarning("Group call will retry ({Error}).", e.GetType().Name);
                    }
                }
            }
            await listener.ListenerTask;
        }
        finally { await listener.StopAsync(CancellationToken.None); }
    }

    public static Task Reconcile(FirestoreDb db, string room, CancellationToken ct) =>
        db.RunTransactionAsync(async tx =>
        {
            var snapshot = await tx.GetSnapshotAsync(db.Collection("calls").WhereEqualTo("conference", room), ct);
            var seats = snapshot.Documents.Where(d => d.GetValue<bool>("conferenceLive"))
                .ToDictionary(d => d.GetValue<long>("callee"));
            if (seats.Count == 0) return;
            var first = seats.Values.First();
            var host = first.GetValue<long>("caller");
            var group = first.GetValue<string>("groupId");
            var guard = await tx.GetSnapshotAsync(db.Document($"groupVideoLocks/{group}"), ct);
            var header = await tx.GetSnapshotAsync(db.Document($"groups/{group}"), ct);
            var now = header.ReadTime.ToDateTime();
            var ownsRoom = guard.Exists && guard.GetValue<string>("room") == room;
            async Task<Dictionary<long, DocumentSnapshot>> Read(string path) =>
                (await tx.GetAllSnapshotsAsync(seats.Keys.Select(n => db.Document($"{path}/{n}")), cancellationToken: ct))
                    .ToDictionary(d => long.Parse(d.Id));
            var slots = await Read("callSlots");
            var members = await Read($"groups/{group}/groupMembers");
            var bans = await Read("accountResets");
            var devices = new Dictionary<long, string>();
            var ringing = new List<long>();
            foreach (var (n, seat) in seats)
            {
                var member = members[n];
                if (!ownsRoom || !GroupVideoStart.Open(header) || SubscriberModeration.Banned(bans[n]) ||
                    !member.Exists || member.GetValue<string>("state") != "active" ||
                    member.GetValue<Timestamp>("joinedAt") != seat.GetValue<Timestamp>("memberSince") ||
                    !GroupVideoStart.Fresh(slots[n], now) || slots[n].GetValue<string>("id") != seat.Id) continue;
                if (seat.GetValue<string>("state") == "accepted" &&
                    seat.TryGetValue<string>(n == host ? "callerDevice" : "answeredBy", out var device))
                    devices[n] = device;
                else if (seat.GetValue<string>("state") == "ringing" &&
                         seat.GetValue<Timestamp>("createdAt").ToDateTime().AddSeconds(45) > now)
                    ringing.Add(n);
            }

            var plan = GroupVideoPlan.Create(host, devices.Keys, ringing);
            var old = seats.ToDictionary(p => p.Key, p => p.Value.GetValue<Dictionary<string, string>>("links"));
            var links = seats.Keys.ToDictionary(n => n, _ => new Dictionary<string, string>());
            var obsolete = old.Values.SelectMany(v => v.Values).ToHashSet();
            var stamp = FieldValue.ServerTimestamp;
            foreach (var (a,b) in plan.Pairs)
            {
                if (!old[a].TryGetValue($"{b}", out var id))
                {
                    id = Guid.NewGuid().ToString("D");
                    tx.Create(db.Document($"calls/{id}"), new
                    {
                        caller = a, callee = b, callerDevice = devices[a], answeredBy = devices[b],
                        state = "accepted", conferenceLink = true, createdAt = stamp, acceptedAt = stamp
                    });
                }
                obsolete.Remove(id);
                links[a][$"{b}"] = id;
                links[b][$"{a}"] = id;
            }
            foreach (var id in obsolete)
                tx.Update(db.Document($"calls/{id}"), new Dictionary<string, object> { ["state"] = "ended", ["endedAt"] = stamp });
            foreach (var (n, seat) in seats)
            {
                if (!plan.Keep.Contains(n))
                {
                    var updates = new Dictionary<string, object> { ["state"] = "ended", ["conferenceLive"] = false };
                    if (!seat.ContainsField("endedAt")) updates["endedAt"] = stamp;
                    tx.Update(seat.Reference, updates);
                    if (slots[n].Exists && slots[n].GetValue<string>("id") == seat.Id) tx.Delete(slots[n].Reference);
                }
                else if (old[n].Count != links[n].Count || links[n].Except(old[n]).Any())
                    tx.Update(seat.Reference, "links", links[n]);
            }
            if (!ownsRoom) return;
            if (plan.Keep.Count == 0) tx.Delete(guard.Reference);
            else if (guard.GetValue<Timestamp>("updatedAt").ToDateTime().AddSeconds(15) < now)
                tx.Update(guard.Reference, "updatedAt", stamp);
        }, cancellationToken: ct);
}
