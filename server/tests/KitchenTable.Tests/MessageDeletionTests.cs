using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class MessageDeletionTests
{
    private static FirestoreDb Database() => new FirestoreDbBuilder
    {
        ProjectId = "demo-message-delete", EmulatorDetection = EmulatorDetection.EmulatorOnly
    }.Build();

    [Theory, Trait("Category", "GroupIntegration")]
    [InlineData("42")]
    [InlineData("00000000000000000042")]
    public async Task Only_sender_can_remove_both_copies_and_retry(string key)
    {
        var db = Database();
        var token = Guid.NewGuid().ToString();
        var sent = db.Document($"subscribers/51/sent/{token}");
        var mine = db.Document($"subscribers/51/messages/{key}");
        var theirs = db.Document($"subscribers/52/messages/{key}");
        var message = new { id = 42L, sender = 51L, recipient = 52L, body = "hello", token };
        await mine.SetAsync(message);
        await theirs.SetAsync(message);
        await sent.SetAsync(new { id = 42L, recipient = 52L, body = "hello" });
        var target = new DeleteMessage("42", null);
        await Assert.ThrowsAsync<PhotoFailure>(() => target.Execute(db, 52, default));
        Assert.True((await mine.GetSnapshotAsync()).Exists);
        await target.Execute(db, 51, default);
        await target.Execute(db, 51, default);
        Assert.False((await mine.GetSnapshotAsync()).Exists);
        Assert.False((await theirs.GetSnapshotAsync()).Exists);
        Assert.False((await sent.GetSnapshotAsync()).ContainsField("body"));
        Assert.Equal(42L, (await db.Document("subscribers/52/removals/d42").GetSnapshotAsync()).GetValue<long>("directId"));
    }

    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Only_current_author_can_recall_a_group_photo_and_revoke_pending_downloads()
    {
        var db = Database();
        var photos = new PhotoRecords(db);
        var group = db.Collection("groups").Document();
        await group.SetAsync(new { owner = 62L });
        foreach (var n in new long[] {61, 62, 63, 64})
            await group.Collection("groupMembers").Document(n.ToString()).SetAsync(new
                { number = n, state = "active", displayName = "Test", joinedAt = FieldValue.ServerTimestamp });
        var id = Guid.NewGuid();
        await photos.Publish(61, id, new(null, group.Id), 64, new string('a', 64), default);
        await photos.Settle(id, 62, default);
        await photos.Settle(id, 64, default);
        await group.Collection("groupMembers").Document("64").DeleteAsync();
        var target = new DeleteMessage(id.ToString(), group.Id);
        await Assert.ThrowsAsync<PhotoFailure>(() => target.Execute(db, 62, default));
        Assert.True(await photos.CanReceive(63, id, default));
        Assert.Equal(id, await target.Execute(db, 61, default));
        Assert.False(await photos.CanReceive(63, id, default));
        Assert.False((await group.Collection("messages").Document(id.ToString()).GetSnapshotAsync()).Exists);
        Assert.False((await db.Document($"subscribers/63/photoInbox/{id}").GetSnapshotAsync()).Exists);
        Assert.True((await db.Document($"subscribers/62/removals/p{id}").GetSnapshotAsync()).Exists);
        // A former participant who saved the photo still receives the cleanup instruction.
        var cleanup = await db.Document($"subscribers/64/removals/p{id}").GetSnapshotAsync();
        Assert.Equal(id.ToString(), cleanup.GetValue<string>("photoId"));
        Assert.False(cleanup.ContainsField("group"));
        var notice = group.Collection("messages").Document();
        await notice.SetAsync(new {sender = 61L, kind = "memberJoined", sentAt = FieldValue.ServerTimestamp});
        var text = new DeleteMessage(notice.Id, group.Id);
        await Assert.ThrowsAsync<PhotoFailure>(() => text.Execute(db, 61, default));
        await notice.SetAsync(new {sender = 61L, body = "hello", sentAt = FieldValue.ServerTimestamp});
        await text.Execute(db, 61, default);
        Assert.False((await notice.GetSnapshotAsync()).Exists);
    }
}
