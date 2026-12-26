using System.Security.Cryptography;
using Google.Cloud.Firestore;
using KitchenTable.Application;

namespace KitchenTable.Infrastructure;

public sealed record DeviceStatus(string State, DateTime ExpiresAt, long? Number = null, string? Packet = null, string? Key = null);

// Server-only documents. The QR carries a one-time transfer key that never enters this service.
public sealed class DeviceAccess(FirestoreDb db, TimeProvider clock, ApprovalMailWakeup wake)
{
    public static string DeviceId(string digest) => FirebaseRegistrations.AddressHash("installation/" + digest);
    public static bool ValidId(string? value) => value is { Length: 64 } && value.All(char.IsAsciiHexDigitLower);
    public static bool ValidKey(string? value) => value is { Length: 44 } &&
        Convert.TryFromBase64String(value, new byte[32], out var size) && size == 32 &&
        Convert.ToBase64String(Convert.FromBase64String(value)) == value && value != Convert.ToBase64String(new byte[32]);

    private DocumentReference Request(string id) => db.Document($"deviceRequests/{id}");
    private DocumentReference Device(string digest) => db.Document($"deviceCredentials/{digest}");
    private DocumentReference Mail(string id) => db.Document($"approvalMail/{id}");
    private Query Devices(long number) => db.Collection("deviceCredentials").WhereEqualTo("number", number);
    private static ApprovalFailure Closed() => new(410, "Request unavailable");
    private static ApprovalFailure Conflict() => new(409, "Device or key changed");
    private DateTime Now => clock.GetUtcNow().UtcDateTime;
    private static DateTime Deadline(DocumentSnapshot doc) => doc.GetValue<Timestamp>("expiresAt").ToDateTime();
    private void Check(DocumentSnapshot doc, string? digest = null, string? state = null)
    {
        if (!doc.Exists || (digest != null && doc.GetValue<string>("device") != digest) ||
            (state != null && (doc.GetValue<string>("state") != state || Deadline(doc) <= Now))) throw Closed();
    }

    public async Task Start(string digest, string id, long? number, CancellationToken ct)
    {
        var queued = await db.RunTransactionAsync(async tx =>
        {
            var request = await tx.GetSnapshotAsync(Request(id),ct);
            if (request.Exists)
            {
                Check(request,digest);
                if (!request.ContainsField("recovery") || request.GetValue<long?>("recovery") != number) throw Conflict();
                return false;
            }
            if ((await tx.GetSnapshotAsync(Device(digest),ct)).Exists) throw Conflict();
            var now = Now;
            var until = Timestamp.FromDateTime(now.AddMinutes(10));
            var data = new Dictionary<string,object?> {
                ["device"] = digest, ["recovery"] = number, ["state"] = "pending", ["expiresAt"] = until
            };
            // Same reply for missing numbers and repeated requests. Never send more than one email per window.
            if (number is long owner && (await tx.GetSnapshotAsync(Devices(owner).Limit(1),ct)).Documents
                    .Any(device => !SubscriberModeration.Banned(device)))
            {
                var limit = db.Document($"recoveryLimits/{owner}");
                var previous = await tx.GetSnapshotAsync(limit,ct);
                if (!previous.Exists || Deadline(previous) <= now)
                {
                    var secret = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));
                    data["proof"] = FirebaseRegistrations.AddressHash(secret);
                    tx.Set(limit, new { expiresAt = until });
                    tx.Create(Mail(id), new { kind = "device", secret, owner, due = Timestamp.FromDateTime(now), expiresAt = until });
                }
            }
            tx.Create(Request(id),data);
            return data.ContainsKey("proof");
        },cancellationToken: ct);
        if (queued) wake.Notify();
    }

    public async Task<DeviceStatus> Status(string digest, string id, CancellationToken ct)
    {
        var doc = await Request(id).GetSnapshotAsync(ct);
        Check(doc,digest);
        var state = doc.GetValue<string>("state");
        if (state != "complete" && Deadline(doc) <= Now) state = "expired";
        if (state != "approved") return new(state,Deadline(doc));
        var number = doc.GetValue<long>("number");
        if (SubscriberModeration.Banned(await db.Document($"accountResets/{number}").GetSnapshotAsync(ct)))
            throw new ApprovalFailure(403, "Subscriber banned");
        doc.TryGetValue<string>("packet",out var packet);
        doc.TryGetValue<string>("key",out var key);
        return new(state,Deadline(doc),number,packet,key);
    }

    public Task Link(string source, string id, string key, string packet, CancellationToken ct) =>
        db.RunTransactionAsync(async tx =>
        {
            var request = await tx.GetSnapshotAsync(Request(id),ct);
            Check(request,state:"pending");
            if (request.GetValue<long?>("recovery") != null) throw Closed();
            var device = await tx.GetSnapshotAsync(Device(source),ct);
            if (!device.Exists || SubscriberModeration.Banned(device)) throw Closed();
            var number = device.GetValue<long>("number");
            var current = await tx.GetSnapshotAsync(db.Document($"messagingKeys/{number}"),ct);
            if (!current.Exists || current.GetValue<string>("key") != key) throw Conflict();
            tx.Update(request.Reference,new Dictionary<string,object> {
                ["state"]="approved", ["number"]=number, ["key"]=key, ["packet"]=packet, ["source"]=source
            });
        },cancellationToken: ct);

    public Task<string> Decide(string id, string secret, bool approve, CancellationToken ct) =>
        db.RunTransactionAsync(async tx =>
        {
            var doc = await tx.GetSnapshotAsync(Request(id),ct);
            Check(doc,state:"pending");
            if (!doc.TryGetValue<string>("proof",out var proof) ||
                !CryptographicOperations.FixedTimeEquals(Convert.FromHexString(proof),
                    Convert.FromHexString(FirebaseRegistrations.AddressHash(secret)))) throw Closed();
            var state = approve ? "approved" : "rejected";
            tx.Update(doc.Reference,new Dictionary<string,object> {
                ["state"]=state, ["number"]=doc.GetValue<long>("recovery"), ["proof"]=FieldValue.Delete
            });
            tx.Delete(Mail(id));
            return state;
        },cancellationToken: ct);

    public Task Cancel(string digest, string id, CancellationToken ct) =>
        db.RunTransactionAsync(async tx =>
        {
            var doc = await tx.GetSnapshotAsync(Request(id),ct);
            if (doc.Exists)
            {
                Check(doc,digest);
                if (doc.GetValue<string>("state") == "complete") throw Conflict();
                if (doc.ContainsField("proof")) tx.Delete(Mail(id));
            }
            else
            {
                if ((await tx.GetSnapshotAsync(Device(digest),ct)).Exists) throw Conflict();
                throw Closed();
            }
            tx.Set(Request(id),new {device=digest, state="cancelled", expiresAt=Timestamp.FromDateTime(Now)});
        },cancellationToken: ct);

    public Task Finish(string digest, string id, string key, CancellationToken ct) =>
        db.RunTransactionAsync(async tx =>
        {
            var doc = await tx.GetSnapshotAsync(Request(id),ct);
            if (!doc.Exists)
            {
                // A restart may retry after cleanup if the response was lost.
                var existing = await tx.GetSnapshotAsync(Device(digest),ct);
                if (existing.Exists && existing.TryGetValue<string>("requestId",out var completed) && completed == id)
                    return;
                throw Closed();
            }
            Check(doc,digest);
            if (doc.GetValue<string>("state") == "complete") return;
            Check(doc,digest,"approved");
            if ((await tx.GetSnapshotAsync(Device(digest),ct)).Exists) throw Conflict();
            var number = doc.GetValue<long>("number");
            if (SubscriberModeration.Banned(await tx.GetSnapshotAsync(db.Document($"accountResets/{number}"), ct)))
                throw new ApprovalFailure(403, "Subscriber banned");
            var publicKey = db.Document($"messagingKeys/{number}");
            var roster = db.Document($"deviceSets/{number}");
            var target = DeviceId(digest);
            var subscriber = db.Document($"subscribers/{number}");
            var session = "";
            if (doc.GetValue<long?>("recovery") != null)
            {
                var old = await tx.GetSnapshotAsync(Devices(number),ct);
                if (old.Count == 0) throw Closed();
                var previous = await tx.GetSnapshotAsync(publicKey,ct);
                var registrations = await tx.GetSnapshotAsync(subscriber.Collection("push"),ct);
                var transfers = await tx.GetSnapshotAsync(subscriber.Collection("deviceSync"),ct);
                var history = previous.Exists && previous.TryGetValue<string[]>("previous",out var saved)
                    ? saved : Array.Empty<string>();
                if (previous.Exists)
                    history = history.Prepend(previous.GetValue<string>("key")).Distinct().ToArray();
                session = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));
                foreach (var device in old) tx.Delete(device.Reference);
                tx.Set(db.Document($"accountResets/{number}"),new { session });
                tx.Set(publicKey,new {key,previous=history});
                foreach (var registration in registrations) tx.Delete(registration.Reference);
                foreach (var transfer in transfers) tx.Delete(transfer.Reference);
                tx.Set(roster,new { ids=new[]{target} });
            }
            else
            {
                var source = await tx.GetSnapshotAsync(Device(doc.GetValue<string>("source")),ct);
                var published = await tx.GetSnapshotAsync(publicKey,ct);
                if (!source.Exists || source.GetValue<long>("number") != number ||
                    doc.GetValue<string>("key") != key || !published.Exists ||
                    published.GetValue<string>("key") != key) throw Conflict();
                if (source.TryGetValue<string>("session",out var current)) session = current;
                var devices = await tx.GetSnapshotAsync(Devices(number),ct);
                tx.Set(roster,new { ids=devices.Select(d=>DeviceId(d.Id)).Append(target).ToArray() });
                tx.Create(subscriber.Collection("deviceSync").Document(id),new {
                    source=DeviceId(source.Id),target,cursor="",expiresAt=Timestamp.FromDateTime(Now.AddDays(7))
                });
            }
            tx.Create(Device(digest),new {number,session,requestId=id});
            tx.Set(doc.Reference,new {device=digest,state="complete",expiresAt=Timestamp.FromDateTime(Deadline(doc))});
        },cancellationToken: ct);
}
