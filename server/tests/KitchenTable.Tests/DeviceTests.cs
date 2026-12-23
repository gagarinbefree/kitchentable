using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using KitchenTable.Application;
using Xunit;

namespace KitchenTable.Tests;

public class DeviceTests
{
    private static readonly string Key = Convert.ToBase64String(Enumerable.Repeat((byte)7,32).ToArray());
    private static readonly string Other = Convert.ToBase64String(Enumerable.Repeat((byte)8,32).ToArray());
    private static readonly string Packet = Convert.ToBase64String(new byte[80]);
    private static readonly string Old = new('a',64), New = new('b',64), Id = new('c',64);
    private sealed class Clock : TimeProvider
    {
        public DateTimeOffset Now = DateTimeOffset.UtcNow;
        public override DateTimeOffset GetUtcNow() => Now;
    }

    [Fact, Trait("Category","Unit")]
    public void Invalid_keys_and_malformed_requests_are_rejected()
    {
        Assert.True(DeviceAccess.ValidKey(Key));
        Assert.False(DeviceAccess.ValidKey(Convert.ToBase64String(new byte[32])));
        Assert.False(DeviceAccess.ValidKey("bad"));
        Assert.False(DeviceAccess.ValidId(new string('/',64)));
        Assert.False(DeviceAccess.ValidId(null));
    }

    private static async Task<FirestoreDb> Seed()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-dev-" + Guid.NewGuid().ToString("N")[..10],
            EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        await db.Document($"deviceCredentials/{Old}").CreateAsync(new {number = 123456});
        await db.Document("messagingKeys/123456").CreateAsync(new {key = Key});
        return db;
    }

    [Fact, Trait("Category","DeviceIntegration")]
    public async Task Existing_pair_is_migrated_once_without_restarting_completed_transfers()
    {
        var db = await Seed();
        await db.Document($"deviceCredentials/{New}").CreateAsync(new {number = 123456});
        var jobs = db.Collection("subscribers/123456/deviceSync");
        Task Restore() => FirebaseRegistrations.RestoreAdmission(db,
            new RegistrationAdmission(() => DateTimeOffset.UtcNow), default);
        await Restore();
        var transfers = await jobs.GetSnapshotAsync();
        Assert.Equal(2, transfers.Count);
        Assert.Equal(transfers[0].GetValue<string>("source"), transfers[1].GetValue<string>("target"));
        await transfers[0].Reference.DeleteAsync();
        await Restore();
        Assert.Single(await jobs.GetSnapshotAsync());
    }

    [Fact, Trait("Category","DeviceIntegration")]
    public async Task Link_requires_both_devices_and_cannot_replace_the_existing_key()
    {
        var db = await Seed();
        using var wake = new ApprovalMailWakeup();
        var service = new DeviceAccess(db, new Clock(), wake);
        await service.Start(New, Id, null, default);
        Assert.Empty(await db.Collection("approvalMail").GetSnapshotAsync());
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Status(Old, Id, default));
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Link(New, Id, Key, Packet, default));
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Link(Old, Id, Other, Packet, default));
        await service.Link(Old, Id, Key, Packet, default);
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Link(Old, Id, Key, Packet, default));
        Assert.Equal(Packet, (await service.Status(New, Id, default)).Packet);
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Finish(New, Id, Other, default));
        Assert.False((await db.Document($"deviceCredentials/{New}").GetSnapshotAsync()).Exists);
        await service.Finish(New, Id, Key, default);
        await service.Finish(New, Id, Key, default);
        Assert.Null((await service.Status(New, Id, default)).Packet);
        var job = await db.Document($"subscribers/123456/deviceSync/{Id}").GetSnapshotAsync();
        Assert.Equal(DeviceAccess.DeviceId(Old), job.GetValue<string>("source"));
        Assert.Equal(DeviceAccess.DeviceId(New), job.GetValue<string>("target"));
        Assert.Equal(2,(await db.Document("deviceSets/123456").GetSnapshotAsync()).GetValue<string[]>("ids").Length);
        foreach (var digest in new[] {Old, New})
            Assert.Equal(123456, await FirebaseRegistrations.Identify(db,digest,"local",default));
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Start(Old, new string('d',64), 123456, default));
    }

    [Fact, Trait("Category","DeviceIntegration")]
    public async Task Recovery_rotates_only_after_both_confirmations_and_invalidates_old_sessions()
    {
        var db = await Seed();
        using var wake = new ApprovalMailWakeup();
        var service = new DeviceAccess(db, new Clock(), wake);
        var mail = db.Document($"approvalMail/{Id}");
        await service.Start(New, Id, 123456, default);
        var secret = (await mail.GetSnapshotAsync()).GetValue<string>("secret");
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Decide(Id, Old, true, default));
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Finish(New, Id, Other, default));
        await service.Decide(Id, secret, true, default);
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Decide(Id, secret, true, default));
        Assert.False((await mail.GetSnapshotAsync()).Exists);
        Assert.Equal(Key,(await db.Document("messagingKeys/123456").GetSnapshotAsync()).GetValue<string>("key"));
        await service.Finish(New, Id, Other, default);
        Assert.Equal(Other,(await db.Document("messagingKeys/123456").GetSnapshotAsync()).GetValue<string>("key"));
        Assert.Contains(Key,(await db.Document("messagingKeys/123456").GetSnapshotAsync()).GetValue<string[]>("previous"));
        Assert.Equal(123456,await FirebaseRegistrations.Identify(db,New,"local",default));
        var session = (await db.Document("accountResets/123456").GetSnapshotAsync()).GetValue<string>("session");
        Assert.Equal(session,(await FirebaseRegistrations.IdentifyWithQuota(db,New,"local",default)).Session);
        Assert.False((await db.Document($"deviceCredentials/{Old}").GetSnapshotAsync()).Exists);
        var linked = new string('d',64);
        var linkId = new string('e',64);
        await service.Start(linked, linkId,null,default);
        await service.Link(New,linkId,Other,Packet,default);
        await service.Finish(linked,linkId,Other,default);
        Assert.Equal(session,(await FirebaseRegistrations.IdentifyWithQuota(db,linked,"local",default)).Session);
        await db.Document($"deviceRequests/{linkId}").DeleteAsync();
        await service.Finish(linked,linkId,Other,default);
    }

    [Fact, Trait("Category","DeviceIntegration")]
    public async Task Unknown_expired_cancelled_and_rejected_requests_do_not_issue_credentials()
    {
        var db = await Seed();
        using var wake = new ApprovalMailWakeup();
        var clock = new Clock();
        var service = new DeviceAccess(db, clock, wake);
        await service.Start(New, Id, 999999, default);
        Assert.Empty(await db.Collection("approvalMail").GetSnapshotAsync());
        foreach(var action in new[]{"reject","expired","cancel"})
        {
            var id = FirebaseRegistrations.AddressHash(action);
            await service.Start(New,id,123456, default);
            var secret = (await db.Document($"approvalMail/{id}").GetSnapshotAsync()).GetValue<string>("secret");
            if(action == "reject") await service.Decide(id, secret, false, default);
            if(action == "cancel") await service.Cancel(New,id,default);
            if(action == "expired") clock.Now = clock.Now.AddMinutes(11);
            await Assert.ThrowsAsync<ApprovalFailure>(() => service.Decide(id,secret,true,default));
            await Assert.ThrowsAsync<ApprovalFailure>(() => service.Finish(New,id,Other,default));
            clock.Now = clock.Now.AddMinutes(11);
        }
    }
}
