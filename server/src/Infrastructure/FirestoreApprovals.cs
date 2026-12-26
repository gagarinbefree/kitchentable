using System.Security.Cryptography;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using KitchenTable.Domain;
using MediatR;

namespace KitchenTable.Infrastructure;

public sealed class FirestoreApprovals(FirestoreDb db, TimeProvider clock, ApprovalMailWakeup wakeup) :
    IRequestHandler<SubmitApproval, ApprovalView>, IRequestHandler<DecideApproval, string>, IRequestHandler<SaveContactProfile>
{
    private DocumentReference Current(long scanner) => db.Document($"subscribers/{scanner}/approval/current");
    private DocumentReference Profile(long n) => db.Document($"contactProfiles/{n}");
    private DocumentReference Contact(long owner, long peer) => db.Document($"subscribers/{owner}/contacts/{peer}");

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
        var secret = RandomNumberGenerator.GetBytes(32);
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
                tx.Set(quota.Reference, new Dictionary<string, object> { ["start"] = Timestamp.FromDateTime(sameWindow ? window : now), ["count"] = count + 1 });
            }
            tx.Set(current, pending);
            // Same observable state for an unknown or rate-limited recipient, without an actionable link.
            if (!eligible) return (view, false);
            tx.Create(request, new Dictionary<string, object> { ["owner"] = owner, ["scanner"] = cmd.Scanner, ["status"] = "pending",
                ["byNumber"] = byNumber, ["expiresAt"] = Timestamp.FromDateTime(deadline), ["secretHash"] = SHA256.HashData(secret) });
            if (!byNumber) tx.Update(invite, "claimedBy", cmd.Scanner);
            tx.Create(db.Document($"approvalMail/{request.Id}"), new Dictionary<string, object> { ["owner"] = owner, ["scanner"] = cmd.Scanner,
                ["byNumber"] = byNumber, ["secret"] = Convert.ToHexStringLower(secret), ["due"] = Timestamp.FromDateTime(now),
                ["expiresAt"] = Timestamp.FromDateTime(deadline) });
            return (view, true);
        }, cancellationToken: ct);
        if (queued) wakeup.Notify();
        return view;
    }

    public Task<string> Handle(DecideApproval cmd, CancellationToken ct)
    {
        var reference = db.Document($"contactApprovals/{cmd.Id}");
        return db.RunTransactionAsync(async tx =>
        {
            var doc = await tx.GetSnapshotAsync(reference, ct);
            if (!doc.Exists || !CryptographicOperations.FixedTimeEquals(doc.GetValue<byte[]>("secretHash"),
                    SHA256.HashData(Convert.FromHexString(cmd.Secret)))) throw new ApprovalFailure(404, "Unknown link");
            var now = clock.GetUtcNow().UtcDateTime;
            var end = Deadline(doc);
            if (!ContactApprovalPolicy.CanDecide(doc.GetValue<string>("status"), end, now))
                throw new ApprovalFailure(410, "Request closed");
            var owner = doc.GetValue<long>("owner");
            var scanner = doc.GetValue<long>("scanner");
            var status = cmd.Approve ? "approved" : "rejected";
            if (cmd.Approve)
            {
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
            }
            tx.Update(reference, new Dictionary<string, object> { ["status"] = status, ["decidedAt"] = FieldValue.ServerTimestamp });
            tx.Set(Current(scanner), ViewData(cmd.Id, owner, status, end));
            tx.Delete(db.Document($"approvalMail/{cmd.Id}"));
            return status;
        }, cancellationToken: ct);
    }
}
