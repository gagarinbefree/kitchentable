using System.Security.Cryptography;
using System.Text;
using Google.Cloud.Firestore;
using KitchenTable.Domain;

namespace KitchenTable.Infrastructure;

public static class FirebaseRegistrations
{
    public static async Task<bool> HasVisibleContacts(FirestoreDb database, long number, CancellationToken ct)
    {
        var contacts = await database.Collection("subscribers").Document(number.ToString())
            .Collection("contacts").WhereEqualTo("hidden", false).Limit(1).GetSnapshotAsync(ct);
        return contacts.Count != 0;
    }

    public static async Task RestoreAdmission(FirestoreDb database, RegistrationAdmission admission, CancellationToken ct)
    {
        await foreach (var doc in database.Collection("deviceCredentials").Select(Array.Empty<string>()).StreamAsync(ct))
            admission.RememberDevice(doc.Id);
        var now = DateTimeOffset.UtcNow;
        var local = database.Collection("registrationLimits").WhereGreaterThan("start", Timestamp.FromDateTimeOffset(now.AddHours(-1)));
        await foreach (var doc in local.StreamAsync(ct))
            if (doc.GetValue<long>("count") >= RegistrationLimit.PerAddress)
                admission.RestoreWindow(doc.Id, doc.GetValue<Timestamp>("start").ToDateTimeOffset().AddHours(1));
        var global = await database.Document("system/registrationLimit").GetSnapshotAsync(ct);
        if (global.Exists && global.GetValue<long>("count") >= RegistrationLimit.GlobalDaily)
            admission.RestoreWindow(null, global.GetValue<Timestamp>("start").ToDateTimeOffset().AddDays(1));
    }

    public static string AddressHash(string address) =>
        Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(address)));

    public static async Task<long> Identify(FirestoreDb database, string digest, string clientAddress, CancellationToken ct) =>
        (await IdentifyWithQuota(database, digest, AddressHash(clientAddress), ct)).Number;

    public static async Task<RegistrationResult> IdentifyWithQuota(FirestoreDb database, string digest, string addressHash, CancellationToken ct)
    {
        var reference = database.Collection("deviceCredentials").Document(digest);
        var counter = database.Collection("system").Document("subscriberCounter");
        return await database.RunTransactionAsync(async transaction =>
        {
            var existing = await transaction.GetSnapshotAsync(reference, ct);
            if (existing.Exists) return new RegistrationResult(existing.GetValue<long>("number"),
                Session: existing.TryGetValue<string>("session", out var session) ? session : "");
            var state = await transaction.GetSnapshotAsync(counter, ct);
            if (!state.Exists) throw new InvalidOperationException("Subscriber credentials have not been migrated.");
            var perAddress = database.Collection("registrationLimits").Document(addressHash);
            var global = database.Collection("system").Document("registrationLimit");
            var quotas = await transaction.GetAllSnapshotsAsync([perAddress, global], cancellationToken: ct);
            var now = DateTimeOffset.UtcNow;
            static (long count, DateTimeOffset start) Window(DocumentSnapshot snapshot, DateTimeOffset now, TimeSpan window)
            {
                if (!snapshot.Exists) return (0, now);
                var start = snapshot.GetValue<Timestamp>("start").ToDateTimeOffset();
                return now >= start + window ? (0, now) : (snapshot.GetValue<long>("count"), start);
            }
            var local = Window(quotas[0], now, TimeSpan.FromHours(1));
            var total = Window(quotas[1], now, TimeSpan.FromDays(1));
            if (!RegistrationLimit.GlobalAllowed(total.count, total.start, now))
                throw new RegistrationLimitException(true, total.start.AddDays(1));
            if (!RegistrationLimit.Allowed(false, local.count, local.start, now))
                throw new RegistrationLimitException(false, local.start.AddHours(1));
            transaction.Set(perAddress, new Dictionary<string, object> {
                ["start"] = Timestamp.FromDateTimeOffset(local.start), ["count"] = local.count + 1
            });
            transaction.Set(global, new Dictionary<string, object> {
                ["start"] = Timestamp.FromDateTimeOffset(total.start), ["count"] = total.count + 1
            });
            var number = checked(state.GetValue<long>("lastNumber") + 1);
            transaction.Update(counter, new Dictionary<string, object> { ["lastNumber"] = number });
            transaction.Create(reference, new Dictionary<string, object> { ["number"] = number });
            return new RegistrationResult(number,
                local.count + 1 >= RegistrationLimit.PerAddress ? local.start.AddHours(1) : null,
                total.count + 1 >= RegistrationLimit.GlobalDaily ? total.start.AddDays(1) : null);
        }, cancellationToken: ct);
    }

}
