using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class GroupContactTests
{
    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Worker_catches_up_existing_groups_and_listens_for_new_admissions()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-contact-worker", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var group = db.Collection("groups").Document();
        var members = group.Collection("groupMembers");
        await group.SetAsync(new { owner = 501L });
        Task Add(int n) => members.Document(n.ToString()).SetAsync(new {
            number = n, displayName = $"Member {n}", state = "active", joinedAt = FieldValue.ServerTimestamp
        });
        await Add(501);
        await Add(502);
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(35));
        using var worker = new GroupContactWorker(db, Microsoft.Extensions.Logging.Abstractions.NullLogger<GroupContactWorker>.Instance);
        await worker.StartAsync(timeout.Token);
        async Task WaitFor(int n)
        {
            var contact = db.Document($"subscribers/501/contacts/{n}");
            while (!(await contact.GetSnapshotAsync(timeout.Token)).Exists)
                await Task.Delay(100, timeout.Token);
        }
        try
        {
            await WaitFor(502);
            await Add(503);
            await WaitFor(503);
            Assert.True((await db.Document("subscribers/503/contacts/502").GetSnapshotAsync()).Exists);
        }
        finally { await worker.StopAsync(CancellationToken.None); }
    }

    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Admission_links_only_current_members_mutually_and_preserves_existing_contacts()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var group = db.Collection("groups").Document();
        var members = group.Collection("groupMembers");
        var joined = Timestamp.FromDateTime(DateTime.UnixEpoch.AddDays(5));
        var older = Timestamp.FromDateTime(DateTime.UnixEpoch.AddDays(4));
        var batch = db.StartBatch();
        batch.Set(group, new { owner = 901L });
        batch.Set(db.Document("contactProfiles/902"), new { name = "Current profile" });
        foreach (var n in new long[] { 901, 902, 903 })
            batch.Set(members.Document(n.ToString()), new { number = n, state = "active", displayName = $"Name {n}", joinedAt = n == 903 ? joined : older });
        batch.Set(members.Document("904"), new { number = 904L, state = "invited" });
        batch.Set(db.Document("subscribers/901/contacts/903"), new { peer = 903L, hidden = true, invite = "original" });
        await batch.CommitAsync();
        var admission = await members.Document("903").GetSnapshotAsync();
        await GroupContactWorker.LinkAdmission(admission, default);
        await GroupContactWorker.LinkAdmission(admission, default);
        async Task<DocumentSnapshot> Contact(int a, int b) => await db.Document($"subscribers/{a}/contacts/{b}").GetSnapshotAsync();
        Assert.Equal("Current profile", (await Contact(903, 902)).GetValue<string>("groupName"));
        Assert.Equal("Name 903", (await Contact(902, 903)).GetValue<string>("groupName"));
        Assert.False((await Contact(903, 901)).GetValue<bool>("hidden"));
        Assert.True((await Contact(901, 903)).GetValue<bool>("hidden"));
        Assert.Equal("original", (await Contact(901, 903)).GetValue<string>("invite"));
        Assert.False((await Contact(903, 904)).Exists);
        Assert.False((await Contact(904, 903)).Exists);
        Assert.False((await Contact(903, 903)).Exists);
        await members.Document("903").DeleteAsync();
        await members.Document("905").SetAsync(new { number = 905L, state = "active", displayName = "New", joinedAt = older });
        await GroupContactWorker.LinkAdmission(admission, default);
        Assert.False((await Contact(903, 905)).Exists);
        Assert.True((await Contact(902, 903)).Exists);
    }
}
