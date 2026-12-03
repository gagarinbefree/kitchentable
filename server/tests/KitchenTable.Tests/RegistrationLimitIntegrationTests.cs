using System.Security.Cryptography;
using System.Text;
using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Domain;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class RegistrationLimitIntegrationTests
{
    [Fact, Trait("Category", "RegistrationIntegration")]
    public async Task Only_subscribers_with_a_visible_contact_can_receive_turn_credentials()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        const long number = 200001, peer = 200002;
        var reference = db.Document($"subscribers/{number}/contacts/{peer}");
        Assert.False(await FirebaseRegistrations.HasVisibleContacts(db, number, CancellationToken.None));
        await reference.SetAsync(new Dictionary<string, object> { ["peer"] = peer, ["hidden"] = true });
        Assert.False(await FirebaseRegistrations.HasVisibleContacts(db, number, CancellationToken.None));
        await reference.UpdateAsync("hidden", false);
        Assert.True(await FirebaseRegistrations.HasVisibleContacts(db, number, CancellationToken.None));
    }

    [Fact, Trait("Category", "RegistrationIntegration")]
    public async Task Limit_blocks_new_installations_without_blocking_existing_ones()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        const string address = "198.51.100.42";
        var addressId = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(address)));
        var quota = db.Document($"registrationLimits/{addressId}");
        var global = db.Document("system/registrationLimit");
        await db.Document("system/subscriberCounter").SetAsync(new Dictionary<string, object> { ["lastNumber"] = 100000 });
        var now = Timestamp.GetCurrentTimestamp();
        await quota.SetAsync(new Dictionary<string, object> { ["start"] = now, ["count"] = 19 });
        await global.SetAsync(new Dictionary<string, object> { ["start"] = now, ["count"] = 0 });
        var first = new string('a', 64);
        Assert.Equal(100001, await FirebaseRegistrations.Identify(db, first, address, CancellationToken.None));
        await Assert.ThrowsAsync<RegistrationLimitException>(() =>
            FirebaseRegistrations.Identify(db, new string('b', 64), address, CancellationToken.None));
        Assert.Equal(100001, await FirebaseRegistrations.Identify(db, first, address, CancellationToken.None));
        Assert.False((await db.Document("deviceCredentials/" + new string('b', 64)).GetSnapshotAsync()).Exists);
        Assert.Equal(100002, await FirebaseRegistrations.Identify(db, new string('c', 64), "198.51.100.43", CancellationToken.None));
        await global.SetAsync(new Dictionary<string, object> { ["start"] = now, ["count"] = RegistrationLimit.GlobalDaily });
        await Assert.ThrowsAsync<RegistrationLimitException>(() =>
            FirebaseRegistrations.Identify(db, new string('d', 64), "198.51.100.44", CancellationToken.None));
        Assert.Equal(100001, await FirebaseRegistrations.Identify(db, first, address, CancellationToken.None));

        var restarted = new RegistrationAdmission(() => DateTimeOffset.UtcNow);
        await FirebaseRegistrations.RestoreAdmission(db, restarted, default);
        var calls = 0;
        Task<RegistrationResult> Lookup(CancellationToken unused) { calls++; return Task.FromResult(new RegistrationResult(100001)); }
        await Assert.ThrowsAsync<RegistrationLimitException>(() =>
            restarted.Identify(new string('e', 64), FirebaseRegistrations.AddressHash(address), Lookup, default));
        Assert.Equal(0, calls);
        Assert.Equal(100001, await restarted.Identify(first, FirebaseRegistrations.AddressHash(address), Lookup, default));
        Assert.Equal(1, calls);
    }
}
