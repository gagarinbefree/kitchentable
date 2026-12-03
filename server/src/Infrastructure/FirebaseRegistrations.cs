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

    public static async Task<long> Identify(FirestoreDb database, string digest, string clientAddress, CancellationToken ct)
    {
        var reference = database.Collection("deviceCredentials").Document(digest);
        var counter = database.Collection("system").Document("subscriberCounter");
        return await database.RunTransactionAsync(async transaction =>
        {
            var existing = await transaction.GetSnapshotAsync(reference, ct);
            if (existing.Exists) return existing.GetValue<long>("number");
            var state = await transaction.GetSnapshotAsync(counter, ct);
            if (!state.Exists) throw new InvalidOperationException("Subscriber credentials have not been migrated.");
            var addressHash = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(clientAddress)));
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
            if (!RegistrationLimit.Allowed(false, local.count, local.start, now) ||
                !RegistrationLimit.GlobalAllowed(total.count, total.start, now))
                throw new RegistrationLimitException();
            transaction.Set(perAddress, new Dictionary<string, object> {
                ["start"] = Timestamp.FromDateTimeOffset(local.start), ["count"] = local.count + 1
            });
            transaction.Set(global, new Dictionary<string, object> {
                ["start"] = Timestamp.FromDateTimeOffset(total.start), ["count"] = total.count + 1
            });
            var number = checked(state.GetValue<long>("lastNumber") + 1);
            transaction.Update(counter, new Dictionary<string, object> { ["lastNumber"] = number });
            transaction.Create(reference, new Dictionary<string, object> { ["number"] = number });
            return number;
        }, cancellationToken: ct);
    }

}
