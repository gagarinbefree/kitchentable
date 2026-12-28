using Google.Cloud.Firestore;
using KitchenTable.Application;
using KitchenTable.Domain;
using MediatR;

namespace KitchenTable.Infrastructure;

public sealed class ContactReviewUpgrade(FirestoreDb db, TimeProvider clock, ApprovalMailWakeup wakeup) : IHostedService
{
    public Task StartAsync(CancellationToken ct) => new FirestoreApprovals(db, clock, wakeup).UpgradePending(ct);
    public Task StopAsync(CancellationToken ct) => Task.CompletedTask;
}

public sealed class FirestoreApprovals(FirestoreDb db, TimeProvider clock, ApprovalMailWakeup wakeup) :
    IRequestHandler<SubmitApproval, ApprovalView>, IRequestHandler<DecideApproval, string>, IRequestHandler<SaveContactProfile>
{
    private DocumentReference Current(long scanner) => db.Document($"subscribers/{scanner}/approval/current");
    private DocumentReference Profile(long n) => db.Document($"contactProfiles/{n}");
    private DocumentReference Contact(long owner, long peer) => db.Document($"subscribers/{owner}/contacts/{peer}");
    private DocumentReference Card(long id) => db.Document($"subscribers/{AdministratorContacts.Number}/messages/{id}");

    private static string Label(long number, DocumentSnapshot profile) =>
        profile.TryGetValue<string>("name", out var name) && !string.IsNullOrWhiteSpace(name)
            ? $"{name} ({number})" : $"Абонент {number}";

    private async Task<long> PublishCard(Transaction tx, string id, long scanner, long owner, DateTime deadline, CancellationToken ct)
    {
        var counter = db.Document("system/messageCounter");
        var rows = await tx.GetAllSnapshotsAsync([counter, Profile(scanner), Profile(owner)], cancellationToken: ct);
        var next = checked((rows[0].Exists ? rows[0].GetValue<long>("lastId") : 0L) + 1);
        tx.Set(counter, new { lastId = next }, SetOptions.MergeAll);
        // Server-only metadata is excluded by validMessage in the client write rules.
        // No sender copy, send token or read receipts for administrative events.
        tx.Create(Card(next), new {
            id = next, sender = scanner, recipient = AdministratorContacts.Number,
            body = "Заявка на добавление абонента", sentAt = FieldValue.ServerTimestamp,
            kind = "contactApproval", approvalId = id, target = owner, status = "pending",
            requesterLabel = Label(scanner, rows[1]), targetLabel = Label(owner, rows[2]),
            expiresAt = Timestamp.FromDateTime(deadline)
        });
        return next;
    }

    // Only carry over requests which could still be decided at cutover.
    public async Task UpgradePending(CancellationToken ct)
    {
        var marker = db.Document("system/contactReviewV1");
        if ((await marker.GetSnapshotAsync(ct)).Exists) return;
        var now = clock.GetUtcNow().UtcDateTime;
        var live = db.Collection("contactApprovals").WhereGreaterThan("expiresAt", Timestamp.FromDateTime(now));
        await foreach (var row in live.StreamAsync(ct))
        {
            if (!row.ContainsField("secretHash") || row.GetValue<string>("status") != "pending") continue;
            await db.RunTransactionAsync(async tx =>
            {
                var previous = await tx.GetSnapshotAsync(row.Reference, ct);
                if (!previous.Exists || !previous.ContainsField("secretHash") || previous.ContainsField("cardId") ||
                    !ContactApprovalPolicy.CanDecide(previous.GetValue<string>("status"), Deadline(previous), now)) return;
                var scanner = previous.GetValue<long>("scanner");
                var owner = previous.GetValue<long>("owner");
                if (scanner == AdministratorContacts.Number || owner == AdministratorContacts.Number) return;
                var active = await tx.GetSnapshotAsync(Current(scanner), ct);
                if (!active.Exists || active.GetValue<string>("id") != row.Id) return;
                var queued = await tx.GetSnapshotAsync(db.Document($"approvalMail/{row.Id}"), ct);
                var created = previous.CreateTime!.Value.ToDateTime();
                var deadline = created + ContactApprovalPolicy.Lifetime;
                var cardId = await PublishCard(tx, row.Id, scanner, owner, deadline, ct);
                var expiresAt = Timestamp.FromDateTime(deadline);
                tx.Update(previous.Reference, new Dictionary<string, object> {
                    ["expiresAt"] = expiresAt, ["cardId"] = cardId, ["secretHash"] = FieldValue.Delete
                });
                tx.Update(active.Reference, "expiresAt", expiresAt);
                if (queued.Exists)
                    tx.Set(queued.Reference, new { kind = "requested", owner, scanner, cardId,
                        due = Timestamp.FromDateTime(now), at = Timestamp.FromDateTime(created), expiresAt });
            }, cancellationToken: ct);
        }
        await marker.SetAsync(new { completedAt = FieldValue.ServerTimestamp }, cancellationToken: ct);
    }

    // Private to the service. Renaming must never create a new contact or unhide one.
    public Task Handle(SaveContactProfile cmd, CancellationToken ct) => db.RunTransactionAsync(async tx =>
    {
        var profile = Profile(cmd.Subscriber);
        var previous = await tx.GetSnapshotAsync(profile, ct);
        var name = cmd.Name.Trim();
        previous.TryGetValue<string>("name", out var oldName);
        if (name == (oldName ?? "")) return;
        var now = clock.GetUtcNow().UtcDateTime;
        var sameWindow = previous.TryGetValue<Timestamp>("start", out var start) && start.ToDateTime().AddHours(1) > now;
        var count = sameWindow ? previous.GetValue<long>("count") : 0;
        if (count >= 12) throw new ApprovalFailure(429, "Profile change limit reached");
        var own = await tx.GetSnapshotAsync(db.Collection($"subscribers/{cmd.Subscriber}/contacts"), ct);
        if (own.Count > 0)
        {
            var mirrors = own.Documents.Select(row => Contact(row.GetValue<long>("peer"), cmd.Subscriber));
            var contacts = await tx.GetAllSnapshotsAsync(mirrors, cancellationToken: ct);
            foreach (var contact in contacts.Where(c => c.Exists))
            {
                contact.TryGetValue<string>("groupName", out var current);
                if (name.Length > 0 && current != name) tx.Update(contact.Reference, "groupName", name);
                if (name.Length == 0 && current == oldName) tx.Update(contact.Reference, "groupName", FieldValue.Delete);
            }
        }
        tx.Set(profile, new { name, start = sameWindow ? start : Timestamp.FromDateTime(now), count = count + 1 });
    }, cancellationToken: ct);

    private async Task<long> ReadQrOwner(Transaction tx, DocumentReference invite, SubmitApproval cmd, DateTime now, CancellationToken ct)
    {
        var qr = await tx.GetSnapshotAsync(invite, ct);
        if (!qr.Exists || qr.GetValue<long>("claimedBy") != 0 ||
            !(qr.TryGetValue<Timestamp>("createdAt", out var created) ? created.ToDateTime().AddMinutes(5) > now :
              qr.TryGetValue<Timestamp>("expiresAt", out var expires) && expires.ToDateTime() > now))
            throw new ApprovalFailure(410, "QR expired");
        var owner = qr.GetValue<long>("owner");
        var pointer = await tx.GetSnapshotAsync(db.Document($"contactInviteOwners/{owner}"), ct);
        if (owner == cmd.Scanner || !pointer.Exists || pointer.GetValue<string>("digest") != cmd.Digest)
            throw new ApprovalFailure(409, "QR unavailable");
        return owner;
    }

    private static DateTime Deadline(DocumentSnapshot doc) => doc.GetValue<Timestamp>("expiresAt").ToDateTime();
    private static Dictionary<string, object> ViewData(string id, long owner, string status, DateTime deadline) =>
        new() { ["id"] = id, ["peer"] = owner, ["status"] = status, ["expiresAt"] = Timestamp.FromDateTime(deadline) };

    public async Task<ApprovalView> Handle(SubmitApproval cmd, CancellationToken ct)
    {
        var request = db.Collection("contactApprovals").Document(cmd.Digest);
        var invite = db.Collection("contactInvites").Document(cmd.Digest);
        var current = Current(cmd.Scanner);
        var (view, queued) = await db.RunTransactionAsync(async tx =>
        {
            var now = clock.GetUtcNow().UtcDateTime;
            var previous = await tx.GetSnapshotAsync(request, ct);
            if (previous.Exists)
            {
                if (previous.GetValue<long>("scanner") != cmd.Scanner) throw new ApprovalFailure(409, "QR already used");
                var status = previous.GetValue<string>("status");
                var end = Deadline(previous);
                return (new ApprovalView(request.Id, previous.GetValue<long>("owner"),
                    status == "pending" && end <= now ? "expired" : status, end), false);
            }
            var byNumber = cmd.Number.HasValue;
            var owner = cmd.Number ?? await ReadQrOwner(tx, invite, cmd, now, ct);
            if (owner == cmd.Scanner || owner <= 0) throw new ApprovalFailure(400, "Invalid number");
            if (cmd.Scanner == AdministratorContacts.Number || owner == AdministratorContacts.Number)
                throw new ApprovalFailure(409, "Already a contact");
            var active = await tx.GetSnapshotAsync(current, ct);
            if (active.Exists && ContactApprovalPolicy.CanDecide(active.GetValue<string>("status"), Deadline(active), now))
            {
                if (byNumber && active.GetValue<long>("peer") == owner && active.ContainsField("byNumber"))
                    return (new ApprovalView(active.GetValue<string>("id"), owner, "pending", Deadline(active)), false);
                throw new ApprovalFailure(409, "Another request is pending");
            }

            var deadline = new DateTime((now + ContactApprovalPolicy.Lifetime).Ticks / 10 * 10, DateTimeKind.Utc);
            var pending = ViewData(cmd.Digest, owner, "pending", deadline);
            var view = new ApprovalView(request.Id, owner, "pending", deadline);
            var eligible = true;
            if (byNumber)
            {
                pending["byNumber"] = true;
                var existing = await tx.GetSnapshotAsync(Contact(cmd.Scanner, owner), ct);
                if (existing.Exists && !existing.GetValue<bool>("hidden"))
                    throw new ApprovalFailure(409, "Already a contact");
                var devices = db.Collection("deviceCredentials").WhereEqualTo("number", owner).Limit(1);
                eligible = (await tx.GetSnapshotAsync(devices, ct)).Count != 0;
            }
            // A number alone must not let other people exhaust the recipient's outgoing or QR quota.
            var quotas = await tx.GetAllSnapshotsAsync(new[] {
                db.Document($"approvalLimits/{cmd.Scanner}"),
                db.Document(byNumber ? $"numberInviteLimits/{owner}" : $"approvalLimits/{owner}")
            }, cancellationToken: ct);
            var limits = new List<(DocumentReference Reference, DateTime Start, long Count)>();
            foreach (var quota in quotas)
            {
                var outgoing = quota.Id == cmd.Scanner.ToString();
                if (!outgoing && !eligible) continue;
                var window = quota.Exists ? quota.GetValue<Timestamp>("start").ToDateTime() : now;
                var sameWindow = now < window.AddHours(1);
                var count = quota.Exists && sameWindow ? quota.GetValue<long>("count") : 0;
                if (byNumber && !outgoing && count >= 6)
                {
                    eligible = false;
                    continue;
                }
                if (count >= 6) throw new ApprovalFailure(429, "Request limit reached");
                limits.Add((quota.Reference, sameWindow ? window : now, count + 1));
            }
            var cardId = eligible ? await PublishCard(tx, request.Id, cmd.Scanner, owner, deadline, ct) : 0L;
            foreach (var limit in limits)
                tx.Set(limit.Reference, new { start = Timestamp.FromDateTime(limit.Start), count = limit.Count });
            tx.Set(current, pending);
            // Same observable state for an unknown or rate-limited recipient, without an actionable link.
            if (!eligible) return (view, false);
            tx.Create(request, new Dictionary<string, object> { ["owner"] = owner, ["scanner"] = cmd.Scanner, ["status"] = "pending",
                ["byNumber"] = byNumber, ["expiresAt"] = Timestamp.FromDateTime(deadline), ["cardId"] = cardId });
            if (!byNumber) tx.Update(invite, "claimedBy", cmd.Scanner);
            tx.Create(db.Document($"approvalMail/{request.Id}"), new {
                kind = "requested", owner, scanner = cmd.Scanner, byNumber, cardId,
                due = Timestamp.FromDateTime(now), at = Timestamp.FromDateTime(now), expiresAt = Timestamp.FromDateTime(deadline)
            });
            return (view, true);
        }, cancellationToken: ct);
        if (queued) wakeup.Notify();
        return view;
    }

    public async Task<string> Handle(DecideApproval cmd, CancellationToken ct)
    {
        var reference = db.Document($"contactApprovals/{cmd.Id}");
        var result = await db.RunTransactionAsync(async tx =>
        {
            var actor = await tx.GetSnapshotAsync(db.Document($"deviceCredentials/{cmd.DeviceDigest}"), ct);
            if (!actor.Exists || SubscriberModeration.Banned(actor) ||
                actor.GetValue<long>("number") != AdministratorContacts.Number)
                throw new ApprovalFailure(403, "Administrator required");
            var doc = await tx.GetSnapshotAsync(reference, ct);
            if (!doc.Exists || !doc.TryGetValue<long>("cardId", out var cardId)) throw new ApprovalFailure(404, "Unknown request");
            var now = clock.GetUtcNow().UtcDateTime;
            var end = Deadline(doc);
            if (!ContactApprovalPolicy.CanDecide(doc.GetValue<string>("status"), end, now))
                throw new ApprovalFailure(410, "Request closed");
            var owner = doc.GetValue<long>("owner");
            var scanner = doc.GetValue<long>("scanner");
            var current = await tx.GetSnapshotAsync(Current(scanner), ct);
            if (!current.Exists || current.GetValue<string>("id") != cmd.Id)
                throw new ApprovalFailure(410, "Request replaced");
            var status = cmd.Approve ? "approved" : "rejected";
            if (cmd.Approve)
            {
                var sessions = await tx.GetAllSnapshotsAsync([db.Document($"accountResets/{owner}"),
                    db.Document($"accountResets/{scanner}")], cancellationToken: ct);
                if (sessions.Any(SubscriberModeration.Banned)) throw new ApprovalFailure(409, "Subscriber banned");
                var profiles = await tx.GetAllSnapshotsAsync(
                    new[] { Profile(owner), Profile(scanner) }, cancellationToken: ct);
                foreach (var (subscriber, peer) in new[] { (owner, scanner), (scanner, owner) })
                {
                    var fields = new Dictionary<string, object> { ["peer"] = peer, ["hidden"] = false, ["invite"] = cmd.Id };
                    var profile = profiles.Single(p => p.Id == peer.ToString());
                    if (profile.TryGetValue<string>("name", out var name) && !string.IsNullOrEmpty(name))
                        fields["groupName"] = name;
                    tx.Set(Contact(subscriber, peer), fields, SetOptions.MergeAll);
                }
                tx.Create(db.Document($"approvalMail/{cmd.Id}-added"), new {
                    kind = "added", owner, scanner, cardId, requestId = cmd.Id,
                    due = Timestamp.FromDateTime(now), at = Timestamp.FromDateTime(now),
                    expiresAt = Timestamp.FromDateTime(now.AddDays(1))
                });
            }
            tx.Update(Card(cardId), new Dictionary<string, object> {
                ["status"] = status, ["revision"] = 1L,
                ["body"] = cmd.Approve ? "Добавление подтверждено" : "Добавление отклонено"
            });
            tx.Set(db.Document($"subscribers/{AdministratorContacts.Number}/removals/edit-{cardId}"),
                new { editedId = cardId, revision = 1L });
            tx.Update(reference, new Dictionary<string, object> { ["status"] = status, ["decidedAt"] = FieldValue.ServerTimestamp });
            tx.Set(Current(scanner), ViewData(cmd.Id, owner, status, end));
            return status;
        }, cancellationToken: ct);
        if (result == "approved") wakeup.Notify();
        return result;
    }
}
