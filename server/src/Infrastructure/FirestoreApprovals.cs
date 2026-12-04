using System.Security.Cryptography;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using KitchenTable.Domain;
using MediatR;

namespace KitchenTable.Infrastructure;

public sealed class FirestoreApprovals(FirestoreDb db, TimeProvider clock, ApprovalMailWakeup wakeup) :
    IRequestHandler<SubmitApproval, ApprovalView>, IRequestHandler<DecideApproval, string>
{
    private DocumentReference Current(long scanner) => db.Document($"subscribers/{scanner}/approval/current");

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
            var qr = await tx.GetSnapshotAsync(invite, ct);
            if (!qr.Exists || qr.GetValue<long>("claimedBy") != 0 ||
                !(qr.TryGetValue<Timestamp>("createdAt", out var created) ? created.ToDateTime().AddMinutes(5) > now :
                  qr.TryGetValue<Timestamp>("expiresAt", out var expires) && expires.ToDateTime() > now))
                throw new ApprovalFailure(410, "QR expired");
            var owner = qr.GetValue<long>("owner");
            var pointer = await tx.GetSnapshotAsync(db.Document($"contactInviteOwners/{owner}"), ct);
            if (owner == cmd.Scanner || !pointer.Exists || pointer.GetValue<string>("digest") != cmd.Digest)
                throw new ApprovalFailure(409, "QR unavailable");
            var active = await tx.GetSnapshotAsync(current, ct);
            if (active.Exists && ContactApprovalPolicy.CanDecide(active.GetValue<string>("status"), Deadline(active), now))
                throw new ApprovalFailure(409, "Another request is pending");

            var quotas = await tx.GetAllSnapshotsAsync(new[] { owner, cmd.Scanner }
                .Select(n => db.Document($"approvalLimits/{n}")).ToArray(), cancellationToken: ct);
            foreach (var quota in quotas)
            {
                var window = quota.Exists ? quota.GetValue<Timestamp>("start").ToDateTime() : now;
                var sameWindow = now < window.AddHours(1);
                var count = quota.Exists && sameWindow ? quota.GetValue<long>("count") : 0;
                if (count >= 6) throw new ApprovalFailure(429, "Request limit reached");
                tx.Set(quota.Reference, new Dictionary<string, object> { ["start"] = Timestamp.FromDateTime(sameWindow ? window : now), ["count"] = count + 1 });
            }
            var deadline = new DateTime((now + ContactApprovalPolicy.Lifetime).Ticks / 10 * 10, DateTimeKind.Utc);
            var pending = ViewData(cmd.Digest, owner, "pending", deadline);
            tx.Create(request, new Dictionary<string, object> { ["owner"] = owner, ["scanner"] = cmd.Scanner, ["status"] = "pending",
                ["expiresAt"] = Timestamp.FromDateTime(deadline), ["secretHash"] = SHA256.HashData(secret) });
            tx.Update(invite, "claimedBy", cmd.Scanner);
            tx.Set(current, pending);
            tx.Create(db.Document($"approvalMail/{request.Id}"), new Dictionary<string, object> { ["owner"] = owner, ["scanner"] = cmd.Scanner,
                ["secret"] = Convert.ToHexStringLower(secret), ["due"] = Timestamp.FromDateTime(now),
                ["expiresAt"] = Timestamp.FromDateTime(deadline) });
            return (new ApprovalView(request.Id, owner, "pending", deadline), true);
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
                foreach (var (subscriber, peer) in new[] { (owner, scanner), (scanner, owner) })
                    tx.Set(db.Document($"subscribers/{subscriber}/contacts/{peer}"), new Dictionary<string, object> { ["peer"] = peer, ["hidden"] = false, ["invite"] = cmd.Id });
            }
            tx.Update(reference, new Dictionary<string, object> { ["status"] = status, ["decidedAt"] = FieldValue.ServerTimestamp });
            tx.Set(Current(scanner), ViewData(cmd.Id, owner, status, end));
            tx.Delete(db.Document($"approvalMail/{cmd.Id}"));
            return status;
        }, cancellationToken: ct);
    }
}
