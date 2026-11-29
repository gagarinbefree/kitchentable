using System.Globalization;
using Google.Apis.Auth.OAuth2;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using KitchenTable.Domain;

namespace KitchenTable.Infrastructure;

public sealed class FirestoreNativeStore : IContactStore, IDirectStore
{
    private readonly FirestoreDb db;

    public FirestoreNativeStore(IConfiguration config)
    {
        var project = config["Firebase:NativeProject"];
        if (project is not ("kitchentable-1473277610-test" or "kitchentable-1473277610-prod"))
            throw new InvalidOperationException("Unexpected Firebase project.");
        var account = config["Firebase:ServiceAccount"] ?? throw new InvalidOperationException("Missing Firebase account.");
        var path = config["Firebase:PrivateKeyFile"] ?? throw new InvalidOperationException("Missing Firebase key.");
        var initializer = new ServiceAccountCredential.Initializer(account)
        {
            Scopes = ["https://www.googleapis.com/auth/datastore"]
        };
        var service = new ServiceAccountCredential(initializer.FromPrivateKey(File.ReadAllText(path)));
        db = new FirestoreDbBuilder { ProjectId = project, GoogleCredential = GoogleCredential.FromServiceAccountCredential(service) }.Build();
    }

    private static string Number(long value) => value.ToString(CultureInfo.InvariantCulture);
    private DocumentReference Subscriber(long owner) => db.Collection("subscribers").Document(Number(owner));
    private DocumentReference Contact(long owner, long peer) => Subscriber(owner).Collection("contacts").Document(Number(peer));
    private DocumentReference Invitation(byte[] digest) => db.Collection("contactInvites").Document(Convert.ToHexStringLower(digest));
    private DocumentReference CurrentInvitation(long owner) => db.Collection("contactInviteOwners").Document(Number(owner));

    public async Task<List<long>> List(long owner, CancellationToken ct)
    {
        var snapshot = await Subscriber(owner).Collection("contacts").GetSnapshotAsync(ct);
        return snapshot.Documents.Where(doc => !doc.GetValue<bool>("hidden"))
            .Select(doc => doc.GetValue<long>("peer")).Order().ToList();
    }

    public async Task<bool> Hide(long owner, long peer, CancellationToken ct)
    {
        var reference = Contact(owner, peer);
        return await db.RunTransactionAsync(async tx =>
        {
            var contact = await tx.GetSnapshotAsync(reference, ct);
            if (!contact.Exists || contact.GetValue<bool>("hidden")) return false;
            tx.Update(reference, new Dictionary<string, object> { ["hidden"] = true });
            return true;
        }, cancellationToken: ct);
    }

    public async Task SaveInvite(long owner, byte[] digest, CancellationToken ct)
    {
        var invite = Invitation(digest);
        var marker = CurrentInvitation(owner);
        await db.RunTransactionAsync(async tx =>
        {
            var previous = await tx.GetSnapshotAsync(marker, ct);
            if (previous.Exists)
            {
                var previousDigest = previous.GetValue<string>("digest");
                if (previousDigest != Convert.ToHexStringLower(digest))
                    tx.Delete(db.Collection("contactInvites").Document(previousDigest));
            }
            tx.Set(invite, new Dictionary<string, object>
            {
                ["owner"] = owner, ["expiresAt"] = Timestamp.FromDateTimeOffset(DateTimeOffset.UtcNow.AddMinutes(5)),
                ["claimedBy"] = 0L
            });
            tx.Set(marker, new Dictionary<string, object> { ["digest"] = Convert.ToHexStringLower(digest) });
        }, cancellationToken: ct);
    }

    public async Task<long> Preview(long scanner, byte[] digest, CancellationToken ct)
    {
        var invite = await Invitation(digest).GetSnapshotAsync(ct);
        if (!invite.Exists) throw new MessageRuleException("QR invitation unavailable.");
        var owner = invite.GetValue<long>("owner");
        var marker = await CurrentInvitation(owner).GetSnapshotAsync(ct);
        if (!Available(invite, marker, scanner, digest)) throw new MessageRuleException("QR invitation unavailable.");
        return owner;
    }

    private static bool Available(DocumentSnapshot invite, DocumentSnapshot marker, long scanner, byte[] digest)
    {
        if (!invite.Exists || !marker.Exists) return false;
        var owner = invite.GetValue<long>("owner");
        var claimed = invite.GetValue<long>("claimedBy");
        return owner != scanner && invite.GetValue<Timestamp>("expiresAt").ToDateTimeOffset() > DateTimeOffset.UtcNow
            && (claimed == 0 || claimed == scanner)
            && marker.GetValue<string>("digest") == Convert.ToHexStringLower(digest);
    }

    public async Task<long> Accept(long scanner, byte[] digest, CancellationToken ct)
    {
        var reference = Invitation(digest);
        return await db.RunTransactionAsync(async tx =>
        {
            var invite = await tx.GetSnapshotAsync(reference, ct);
            if (!invite.Exists) throw new MessageRuleException("QR invitation unavailable.");
            var owner = invite.GetValue<long>("owner");
            var marker = await tx.GetSnapshotAsync(CurrentInvitation(owner), ct);
            if (!Available(invite, marker, scanner, digest)) throw new MessageRuleException("QR invitation unavailable.");
            if (invite.GetValue<long>("claimedBy") == scanner) return owner;
            tx.Update(reference, new Dictionary<string, object> { ["claimedBy"] = scanner });
            tx.Set(Contact(owner, scanner), new Dictionary<string, object> { ["peer"] = scanner, ["hidden"] = false });
            tx.Set(Contact(scanner, owner), new Dictionary<string, object> { ["peer"] = owner, ["hidden"] = false });
            return owner;
        }, cancellationToken: ct);
    }

    public async Task<long> Append(PersonalMessage message, CancellationToken ct)
    {
        var request = Subscriber(message.Sender).Collection("sent").Document(message.Token.ToString("D"));
        var counter = db.Collection("system").Document("messageCounter");
        return await db.RunTransactionAsync(async tx =>
        {
            var previous = await tx.GetSnapshotAsync(request, ct);
            if (previous.Exists)
            {
                if (previous.GetValue<long>("recipient") != message.Recipient || previous.GetValue<string>("body") != message.Body)
                    throw new MessageRuleException("Conflicting message token.");
                return previous.GetValue<long>("id");
            }
            var contacts = await tx.GetAllSnapshotsAsync(
                [Contact(message.Sender, message.Recipient), Contact(message.Recipient, message.Sender)], ct);
            if (contacts.Any(contact => !contact.Exists)) throw new MessageRuleException("Contact required.");
            var state = await tx.GetSnapshotAsync(counter, ct);
            if (!state.Exists) throw new InvalidOperationException("Message counter has not been migrated.");
            var id = checked(state.GetValue<long>("lastId") + 1);
            var timestamp = Timestamp.FromDateTimeOffset(DateTimeOffset.UtcNow);
            var data = new Dictionary<string, object>
            {
                ["id"] = id, ["sender"] = message.Sender, ["recipient"] = message.Recipient,
                ["body"] = message.Body, ["token"] = message.Token.ToString("D"), ["sentAt"] = timestamp
            };
            var documentId = id.ToString("D20", CultureInfo.InvariantCulture);
            tx.Update(counter, new Dictionary<string, object> { ["lastId"] = id });
            tx.Create(request, new Dictionary<string, object>
            {
                ["id"] = id, ["recipient"] = message.Recipient, ["body"] = message.Body
            });
            tx.Create(Subscriber(message.Sender).Collection("messages").Document(documentId), data);
            tx.Create(Subscriber(message.Recipient).Collection("messages").Document(documentId), data);
            if (contacts[1].GetValue<bool>("hidden"))
                tx.Update(Contact(message.Recipient, message.Sender), new Dictionary<string, object> { ["hidden"] = false });
            return id;
        }, cancellationToken: ct);
    }

    public async Task<List<DirectRow>> Inbox(long owner, long after, CancellationToken ct)
    {
        var query = Subscriber(owner).Collection("messages").WhereGreaterThan("id", after).OrderBy("id").Limit(200);
        var snapshot = await query.GetSnapshotAsync(ct);
        return snapshot.Documents.Select(row => new DirectRow(row.GetValue<long>("id"), row.GetValue<long>("sender"),
            row.GetValue<long>("recipient"), row.GetValue<string>("body"),
            row.GetValue<Timestamp>("sentAt").ToDateTimeOffset())).ToList();
    }
}
