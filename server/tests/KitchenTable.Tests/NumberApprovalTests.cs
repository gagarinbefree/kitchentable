using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class NumberApprovalTests
{
    private static FirestoreDb Database() => new FirestoreDbBuilder {
        ProjectId = "demo-number-" + Guid.NewGuid().ToString("N")[..12],
        EmulatorDetection = EmulatorDetection.EmulatorOnly
    }.Build();
    private const long Alice = 100003, Bob = 100002;
    private static readonly string Id = new('c', 64);
    private static readonly CancellationToken Ct = CancellationToken.None;

    [Fact, Trait("Category", "Unit")]
    public void Number_and_QR_are_mutually_exclusive()
    {
        Assert.True(new ApprovalEndpoints.Scan(Id).Valid);
        Assert.True(new ApprovalEndpoints.Scan(Number: Alice).Valid);
        Assert.False(new ApprovalEndpoints.Scan(Id, Alice).Valid);
        Assert.False(new ApprovalEndpoints.Scan().Valid);
        Assert.False(new ApprovalEndpoints.Scan(Number: -1).Valid);
        Assert.False(new ApprovalEndpoints.Scan(Number: 9007199254740992).Valid);
    }

    [Theory, Trait("Category", "ApprovalIntegration")]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Approval_shares_only_the_two_profiles_even_when_peer_updates_later(bool online)
    {
        var db = Database();
        using var wake = new ApprovalMailWakeup();
        var service = new FirestoreApprovals(db, TimeProvider.System, wake);
        await db.Document("deviceCredentials/b").SetAsync(new { number = Bob });
        await service.Handle(new SaveContactProfile(Alice, " Алиса "), Ct);
        if (online) await service.Handle(new SaveContactProfile(Bob, "Борис"), Ct);
        var first = await service.Handle(new SubmitApproval(Alice, Id, Bob), Ct);
        Assert.Equal(first, await service.Handle(new SubmitApproval(Alice, new string('d', 64), Bob), Ct));
        var mail = Assert.Single((await db.Collection("approvalMail").GetSnapshotAsync()).Documents);
        Assert.True(mail.GetValue<bool>("byNumber"));
        var a = db.Document($"subscribers/{Alice}/contacts/{Bob}");
        var b = db.Document($"subscribers/{Bob}/contacts/{Alice}");
        Assert.False((await a.GetSnapshotAsync()).Exists);
        Assert.False((await b.GetSnapshotAsync()).Exists);
        Assert.False(mail.ContainsField("secret"));
        await db.Document("deviceCredentials/admin").SetAsync(new { number = 100001 });
        var approve = new DecideApproval(Id, "admin", true);
        Assert.Equal("approved", await service.Handle(approve, Ct));
        Assert.Equal("Алиса", (await b.GetSnapshotAsync()).GetValue<string>("groupName"));
        Assert.False((await a.GetSnapshotAsync()).GetValue<bool>("hidden"));
        if (!online) await service.Handle(new SaveContactProfile(Bob, "Борис"), Ct);
        Assert.Equal("Борис", (await a.GetSnapshotAsync()).GetValue<string>("groupName"));
        await b.UpdateAsync("hidden", true);
        await service.Handle(new SaveContactProfile(Alice, "Аля"), Ct);
        var renamed = await b.GetSnapshotAsync();
        Assert.Equal("Аля", renamed.GetValue<string>("groupName"));
        Assert.True(renamed.GetValue<bool>("hidden"));
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Handle(approve, Ct));
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Handle(new SubmitApproval(Alice, new string('e', 64), Bob), Ct));
    }

    [Fact, Trait("Category", "ApprovalIntegration")]
    public async Task Existing_contacts_receive_names_but_no_contact_is_created_by_renaming()
    {
        var db = Database();
        using var wake = new ApprovalMailWakeup();
        var service = new FirestoreApprovals(db, TimeProvider.System, wake);
        var alice = db.Document($"subscribers/{Alice}/contacts/{Bob}");
        var bob = db.Document($"subscribers/{Bob}/contacts/{Alice}");
        await alice.SetAsync(new { peer = Bob, hidden = false });
        await service.Handle(new SaveContactProfile(Alice, "Алиса"), Ct);
        Assert.False((await bob.GetSnapshotAsync()).Exists);
        await bob.SetAsync(new { peer = Alice, hidden = false, groupName = "Абонент 100001" });
        await service.Handle(new SaveContactProfile(Alice, "Аля"), Ct);
        Assert.Equal("Аля", (await bob.GetSnapshotAsync()).GetValue<string>("groupName"));
        await service.Handle(new SaveContactProfile(Alice, ""), Ct);
        Assert.False((await bob.GetSnapshotAsync()).ContainsField("groupName"));
    }

    [Fact, Trait("Category", "ApprovalIntegration")]
    public async Task Self_unknown_and_rejected_requests_cannot_create_contacts()
    {
        var db = Database();
        using var wake = new ApprovalMailWakeup();
        var service = new FirestoreApprovals(db, TimeProvider.System, wake);
        await Assert.ThrowsAsync<ApprovalFailure>(() => service.Handle(new SubmitApproval(Alice, Id, Alice), Ct));
        await db.Document("deviceCredentials/b").SetAsync(new { number = Bob });
        await service.Handle(new SubmitApproval(Alice, Id, Bob), Ct);
        await db.Document("deviceCredentials/admin").SetAsync(new { number = 100001 });
        await service.Handle(new DecideApproval(Id, "admin", false), Ct);
        Assert.False((await db.Document($"subscribers/{Alice}/contacts/{Bob}").GetSnapshotAsync()).Exists);
        Assert.False((await db.Document($"subscribers/{Bob}/contacts/{Alice}").GetSnapshotAsync()).Exists);
        var unknown = await service.Handle(new SubmitApproval(Alice, new string('e', 64), 199999), Ct);
        Assert.Equal("pending", unknown.Status);
        Assert.Single((await db.Collection("approvalMail").GetSnapshotAsync()).Documents);
        var card = Assert.Single((await db.Collection("subscribers/100001/messages").GetSnapshotAsync()).Documents);
        Assert.Equal("rejected", card.GetValue<string>("status"));
        Assert.False((await db.Document($"contactApprovals/{unknown.Id}").GetSnapshotAsync()).Exists);
        Assert.Equal(2L, (await db.Document($"approvalLimits/{Alice}").GetSnapshotAsync()).GetValue<long>("count"));
    }
}
