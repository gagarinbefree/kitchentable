using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public static class AdministratorContacts
{
    public const long Number = 100001;
    public const string InitialName = "Юра Админ";

    private static DocumentReference Contact(FirestoreDb db, long owner, long peer) =>
        db.Document($"subscribers/{owner}/contacts/{peer}");

    private static void Ensure(Transaction tx, DocumentSnapshot contact, long peer, DocumentSnapshot profile)
    {
        var fields = new Dictionary<string, object>();
        if (!contact.Exists) fields["peer"] = peer;
        if (!contact.Exists || contact.GetValue<bool>("hidden")) fields["hidden"] = false;
        profile.TryGetValue<string>("name", out var name);
        if (peer == Number && string.IsNullOrWhiteSpace(name)) name = InitialName;
        if (!string.IsNullOrWhiteSpace(name)
            && (!contact.TryGetValue<string>("groupName", out var previous) || previous != name))
            fields["groupName"] = name;
        if (fields.Count > 0) tx.Set(contact.Reference, fields, SetOptions.MergeAll);
    }

    // Called before any other writes in the registration transaction.
    public static async Task Link(FirestoreDb db, Transaction tx, IReadOnlyList<long> users, CancellationToken ct)
    {
        var profiles = db.Collection("contactProfiles");
        var refs = new List<DocumentReference> { profiles.Document(Number.ToString()) };
        foreach (var user in users)
        {
            refs.Add(Contact(db, user, Number));
            refs.Add(Contact(db, Number, user));
            refs.Add(profiles.Document(user.ToString()));
        }
        var rows = await tx.GetAllSnapshotsAsync(refs, cancellationToken: ct);
        for (var i = 0; i < users.Count; ++i)
        {
            var row = 1 + i * 3;
            Ensure(tx, rows[row], Number, rows[0]);
            Ensure(tx, rows[row + 1], users[i], rows[row + 2]);
        }
    }

    public static async Task Backfill(FirestoreDb db, ICollection<long> numbers, CancellationToken ct)
    {
        if (!numbers.Contains(Number)) return;
        var marker = db.Document("system/administratorContactsV1");
        if ((await marker.GetSnapshotAsync(ct)).Exists) return;
        await db.Document($"contactProfiles/{Number}").SetAsync(new { name = InitialName }, SetOptions.MergeAll, ct);
        foreach (var page in numbers.Where(n => n != Number).Chunk(50))
            await db.RunTransactionAsync(tx => Link(db, tx, page, ct), cancellationToken: ct);
        await marker.SetAsync(new { completedAt = FieldValue.ServerTimestamp }, cancellationToken: ct);
    }
}
