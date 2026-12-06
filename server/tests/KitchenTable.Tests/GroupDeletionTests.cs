using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Xunit;
namespace KitchenTable.Tests;

public class GroupDeletionTests
{
    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Closing_a_group_erases_members_invitations_and_every_page_of_history()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var group = db.Collection("groups").Document();
        var batch = db.StartBatch();
        batch.Set(group, new Dictionary<string, object> { { "deleting", true } });
        for (var i = 0; i < 253; i++) batch.Set(group.Collection("messages").Document(), new Dictionary<string, object> { { "body", "test" } });
        batch.Set(group.Collection("groupMembers").Document("1"), new Dictionary<string, object> { { "state", "active" } });
        batch.Set(group.Collection("groupMembers").Document("2"), new Dictionary<string, object> { { "state", "invited" } });
        await batch.CommitAsync();
        await GroupDeletionWorker.Erase(group, default);
        await GroupDeletionWorker.Erase(group, default);
        Assert.Empty((await group.Collection("messages").GetSnapshotAsync()).Documents);
        Assert.Empty((await group.Collection("groupMembers").GetSnapshotAsync()).Documents);
        Assert.True((await group.GetSnapshotAsync()).GetValue<bool>("deleted"));
    }
}
