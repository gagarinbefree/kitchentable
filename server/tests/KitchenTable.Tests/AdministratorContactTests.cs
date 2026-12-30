using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using KitchenTable.Domain;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class AdministratorContactTests
{
    private const long Admin = 100001;
    private const long User = 100002;
    private static FirestoreDb Database() => new FirestoreDbBuilder {
        ProjectId = "demo-admin-" + Guid.NewGuid().ToString("N")[..12],
        EmulatorDetection = EmulatorDetection.EmulatorOnly
    }.Build();

    [Fact, Trait("Category", "RegistrationIntegration")]
    public async Task Registration_adds_visible_admin_without_a_request_and_only_the_news_group()
    {
        var db = Database();
        await db.Document("system/subscriberCounter").CreateAsync(new { lastNumber = Admin - 1 });
        Assert.Equal(Admin, await FirebaseRegistrations.Identify(db, "first", "local", default));
        Assert.Empty((await db.Collection($"subscribers/{Admin}/contacts").GetSnapshotAsync()).Documents);
        using var wake = new ApprovalMailWakeup();
        var profiles = new FirestoreApprovals(db, TimeProvider.System, wake);
        await profiles.Handle(new SaveContactProfile(Admin, "Иван"), default);
        Assert.Equal(User, await FirebaseRegistrations.Identify(db, "second", "local", default));
        var contact = db.Document($"subscribers/{User}/contacts/{Admin}");
        var admin = await contact.GetSnapshotAsync();
        Assert.True(admin.Exists);
        Assert.Equal(Admin, admin.GetValue<long>("peer"));
        Assert.False(admin.GetValue<bool>("hidden"));
        Assert.Equal("Иван", admin.GetValue<string>("groupName"));
        Assert.False((await db.Document($"subscribers/{Admin}/contacts/{User}").GetSnapshotAsync()).GetValue<bool>("hidden"));
        Assert.Empty((await db.Collection("approvalMail").GetSnapshotAsync()).Documents);
        var members = (await db.CollectionGroup("groupMembers").GetSnapshotAsync()).Documents;
        Assert.Equal(new[] {Admin, User}, members.Select(m => m.GetValue<long>("number")).Order());
        Assert.All(members, m =>
        {
            Assert.Equal(NewsGroup.Id, m.Reference.Parent.Parent!.Id);
            Assert.Equal("active",m.GetValue<string>("state"));
        });
        Assert.True(await FirebaseRegistrations.HasVisibleContacts(db, User, default));
        await profiles.Handle(new SaveContactProfile(Admin, "Ваня"), default);
        Assert.Equal("Ваня", (await contact.GetSnapshotAsync()).GetValue<string>("groupName"));
        await db.Document($"subscribers/{User}/contacts/100003").CreateAsync(new { peer = 100003L, hidden = false });
        Assert.True(await FirebaseRegistrations.HasVisibleContacts(db, User, default));
    }

    [Theory, Trait("Category", "RegistrationIntegration")]
    [InlineData("")]
    [InlineData("recovered")]
    public async Task Only_admin_can_suspend_every_device_and_restore_the_original_session(string session)
    {
        var db = Database();
        await db.Document("deviceCredentials/admin").CreateAsync(new { number = Admin });
        foreach (var id in new[] { "phone", "pc" })
            await db.Document($"deviceCredentials/{id}").CreateAsync(new { number = User, session });
        var reset = db.Document($"accountResets/{User}");
        var contact = db.Document($"subscribers/{User}/contacts/{Admin}");
        await contact.SetAsync(new { peer = Admin, hidden = false, groupName = "Юра Админ" });
        if (session != "") await reset.CreateAsync(new { session });
        var key = db.Document($"messagingKeys/{User}");
        await key.CreateAsync(new { key = "untouched" });
        await db.Document($"subscribers/{User}/push/device").CreateAsync(new { token = "test" });
        var service = new SubscriberModeration(db);
        Task<bool> Change(string actor, long target, bool? banned) =>
            service.Handle(new ModerateSubscriber(actor, target, banned), default);
        await Assert.ThrowsAsync<ApprovalFailure>(() => Change("phone", User, true));
        await Assert.ThrowsAsync<ApprovalFailure>(() => Change("admin", Admin, true));
        await Assert.ThrowsAsync<ApprovalFailure>(() => Change("unknown", User, true));
        await Assert.ThrowsAsync<ApprovalFailure>(() => Change("admin", 999999, true));
        Assert.False(await Change("admin", User, null));
        using var wake = new ApprovalMailWakeup();
        var access = new DeviceAccess(db, TimeProvider.System, wake);
        await access.Start("pending", "request", User, default);
        var secret = (await db.Document("approvalMail/request").GetSnapshotAsync()).GetValue<string>("secret");
        await access.Decide("request", secret, true, default);
        Assert.True(await Change("admin", User, true));
        Assert.True(await Change("admin", User, true));
        Assert.True(await Change("admin", User, null));
        var blocked = await reset.GetSnapshotAsync();
        Assert.NotEqual(session, blocked.GetValue<string>("session"));
        Assert.True((await contact.GetSnapshotAsync()).GetValue<bool>("hidden"));
        await Assert.ThrowsAsync<ApprovalFailure>(() => access.Status("pending", "request", default));
        Assert.Empty((await db.Collection($"subscribers/{User}/push").GetSnapshotAsync()).Documents);
        foreach (var id in new[] { "phone", "pc" })
            await Assert.ThrowsAsync<SubscriberBannedException>(() => FirebaseRegistrations.Identify(db, id, "local", default));
        await Assert.ThrowsAsync<ApprovalFailure>(() => access.Finish("pending", "request", "other", default));
        await access.Start("new", "next", User, default);
        Assert.False((await db.Document("approvalMail/next").GetSnapshotAsync()).Exists);
        await Assert.ThrowsAsync<ApprovalFailure>(() => Change("phone", User, false));
        Assert.False(await Change("admin", User, false));
        Assert.False(await Change("admin", User, false));
        foreach (var id in new[] { "phone", "pc" })
            Assert.Equal(session, (await FirebaseRegistrations.IdentifyWithQuota(db, id, "local", default)).Session);
        var restored = await reset.GetSnapshotAsync();
        var visible = await contact.GetSnapshotAsync();
        Assert.False(visible.GetValue<bool>("hidden"));
        Assert.Equal("Юра Админ", visible.GetValue<string>("groupName"));
        if (session == "") Assert.False(restored.Exists);
        else Assert.Equal(session, restored.GetValue<string>("session"));
        Assert.Equal("untouched", (await key.GetSnapshotAsync()).GetValue<string>("key"));
    }

    [Fact, Trait("Category", "RegistrationIntegration")]
    public async Task Existing_numbers_get_one_contact_and_keep_established_chats()
    {
        var db = Database();
        foreach (var number in new[] { Admin, User, User, 100003L })
            await db.Collection("deviceCredentials").AddAsync(new { number });
        var existing = db.Document($"subscribers/100003/contacts/{Admin}");
        var other = db.Document($"subscribers/{Admin}/contacts/100003");
        await existing.SetAsync(new { peer = Admin, hidden = true, invite = "approved" });
        await other.SetAsync(new { peer = 100003L, hidden = false, groupName = "Елена" });
        await db.Document($"contactProfiles/{Admin}").SetAsync(new { name = "Пётр" });
        await db.Document($"contactProfiles/{User}").SetAsync(new { name = "Оля" });
        Task Restart() => FirebaseRegistrations.RestoreAdmission(db,
            new RegistrationAdmission(() => DateTimeOffset.UtcNow), default);
        await Restart();
        var added = db.Document($"subscribers/{User}/contacts/{Admin}");
        var first = await added.GetSnapshotAsync();
        Assert.Equal("Юра Админ", first.GetValue<string>("groupName"));
        Assert.Equal("Оля", (await db.Document($"subscribers/{Admin}/contacts/{User}").GetSnapshotAsync()).GetValue<string>("groupName"));
        Assert.False((await existing.GetSnapshotAsync()).GetValue<bool>("hidden"));
        Assert.Equal("approved", (await existing.GetSnapshotAsync()).GetValue<string>("invite"));
        Assert.True(await FirebaseRegistrations.HasVisibleContacts(db, 100003, default));
        Assert.False((await other.GetSnapshotAsync()).GetValue<bool>("hidden"));
        Assert.Equal("Елена", (await other.GetSnapshotAsync()).GetValue<string>("groupName"));
        await Restart();
        Assert.Equal(first.UpdateTime, (await added.GetSnapshotAsync()).UpdateTime);
        using var wake = new ApprovalMailWakeup();
        await new FirestoreApprovals(db, TimeProvider.System, wake).Handle(new SaveContactProfile(Admin, "Юра"), default);
        await Restart();
        Assert.Equal("Юра", (await added.GetSnapshotAsync()).GetValue<string>("groupName"));
        Assert.Equal(2, (await db.Collection($"subscribers/{Admin}/contacts").GetSnapshotAsync()).Count);
    }
}
