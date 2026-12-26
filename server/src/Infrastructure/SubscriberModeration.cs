using System.Security.Cryptography;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using MediatR;

namespace KitchenTable.Infrastructure;

public sealed class SubscriberModeration(FirestoreDb db) : IRequestHandler<ModerateSubscriber, bool>
{
    public static bool Banned(DocumentSnapshot doc) =>
        doc.TryGetValue<bool>("banned", out var banned) && banned;

    public Task<bool> Handle(ModerateSubscriber cmd, CancellationToken ct) =>
        db.RunTransactionAsync(async tx =>
        {
            var actor = await tx.GetSnapshotAsync(db.Document($"deviceCredentials/{cmd.DeviceDigest}"), ct);
            if (!actor.Exists || Banned(actor) || actor.GetValue<long>("number") != AdministratorContacts.Number)
                throw new ApprovalFailure(403, "Administrator required");
            if (cmd.Target is <= 0 or AdministratorContacts.Number or > 9007199254740991)
                throw new ApprovalFailure(400, "Invalid target");
            var reset = db.Document($"accountResets/{cmd.Target}");
            var current = await tx.GetSnapshotAsync(reset, ct);
            var blocked = Banned(current);
            if (cmd.Banned is not bool desired || desired == blocked) return blocked;
            var devices = await tx.GetSnapshotAsync(db.Collection("deviceCredentials").WhereEqualTo("number", cmd.Target), ct);
            if (devices.Count == 0) throw new ApprovalFailure(404, "Subscriber not found");
            if (desired)
            {
                var push = await tx.GetSnapshotAsync(db.Collection($"subscribers/{cmd.Target}/push"), ct);
                foreach (var endpoint in push) tx.Delete(endpoint.Reference);
                // Every Firestore request checks this generation. No device is issued
                // the temporary value. Preserve the generation from any prior recovery.
                tx.Set(reset, new {
                    banned = true, session = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32)),
                    previous = current.TryGetValue<string>("session", out var session) ? session : ""
                });
            }
            else
            {
                var previous = current.GetValue<string>("previous");
                if (previous.Length == 0) tx.Delete(reset);
                else tx.Set(reset, new { session = previous });
            }
            // Change the watched inbox in the same commit, so idle clients also
            // re-evaluate access immediately. Keep the administrator's list intact.
            tx.Set(db.Document($"subscribers/{cmd.Target}/contacts/{AdministratorContacts.Number}"),
                new { peer = AdministratorContacts.Number, hidden = desired }, SetOptions.MergeAll);
            foreach (var device in devices)
                tx.Update(device.Reference, "banned", desired ? (object)true : FieldValue.Delete);
            return desired;
        }, cancellationToken: ct);
}
