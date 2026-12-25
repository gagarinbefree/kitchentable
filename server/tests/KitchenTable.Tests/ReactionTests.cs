using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class ReactionTests
{
    private static FirestoreDb Database() => new FirestoreDbBuilder
    {
        ProjectId = "demo-reactions", EmulatorDetection = EmulatorDetection.EmulatorOnly
    }.Build();

    [Theory, Trait("Category", "Unit")]
    [InlineData("12", null, 2)]
    [InlineData("12", null, -2)]
    [InlineData("0", null, 1)]
    [InlineData("12/other", null, 1)]
    [InlineData("42", "invalid", 1)]
    [InlineData("invalid", "12345678901234567890", 0)]
    public void Invalid_reactions_are_rejected(string id, string? group, int vote) =>
        Assert.Equal(400, Assert.Throws<PhotoFailure>(() => new ReactMessage(id, group, vote).Validate()).Status);

    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Only_recipient_can_set_replace_or_clear_and_deletion_cleans_both_sides()
    {
        var db = Database();
        const string key = "00000000000000000042";
        var original = new { sender = 11L, recipient = 12L, id = 42L, cipher = "secret", revision = 2L };
        var sender = db.Document($"subscribers/11/messages/{key}");
        var recipient = db.Document($"subscribers/12/messages/{key}");
        await sender.SetAsync(original);
        await recipient.SetAsync(original);
        Task Vote(long who, int vote) => new ReactMessage(key, null, vote).Execute(db, who, default);
        await Assert.ThrowsAsync<PhotoFailure>(() => Vote(11, 1));
        await Assert.ThrowsAsync<PhotoFailure>(() => Vote(13, 1));
        async Task Check(int vote)
        {
            foreach (var user in new[] {11,12})
            {
                var doc = await db.Document($"subscribers/{user}/removals/r42").GetSnapshotAsync();
                Assert.Equal(vote != 0, doc.Exists);
                if (doc.Exists) Assert.Equal(vote, doc.GetValue<long>("vote"));
            }
        }
        foreach (var vote in new[] {1,1,-1,0,1})
        {
            await Vote(12, vote);
            await Check(vote);
        }
        Assert.Equal("secret", (await sender.GetSnapshotAsync()).GetValue<string>("cipher"));
        Assert.Equal(2, (await recipient.GetSnapshotAsync()).GetValue<long>("revision"));
        await new DeleteMessage(key, null).Execute(db, 11, default);
        await Check(0);
        await Assert.ThrowsAsync<PhotoFailure>(() => Vote(12, 1));
    }

    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Group_votes_are_per_member_and_respect_join_time_and_service_messages()
    {
        var db = Database();
        var group = db.Collection("groups").Document();
        await group.SetAsync(new { owner = 1L });
        var at = Timestamp.GetCurrentTimestamp();
        var post = group.Collection("messages").Document();
        await post.SetAsync(new { sender = 1L, sentAt = at, body = "post" });
        foreach (var n in new[] {1,2,3,4,5})
            await group.Collection("groupMembers").Document($"{n}").SetAsync(new {
                state = n == 4 ? "invited" : "active", number = n,
                joinedAt = n == 5 ? Timestamp.FromDateTime(at.ToDateTime().AddHours(1)) : at
            });
        Task Vote(long who, int v) => new ReactMessage(post.Id, group.Id, v).Execute(db, who, default);
        foreach (var who in new[] {1,4,5,6}) await Assert.ThrowsAsync<PhotoFailure>(() => Vote(who, 1));
        await Task.WhenAll(Vote(2, 1), Vote(3, -1));
        var votes = (await post.GetSnapshotAsync()).GetValue<Dictionary<string,long>>("reactions");
        Assert.Equal(1, votes["2"]);
        Assert.Equal(-1, votes["3"]);
        await Vote(2, 0);
        Assert.Single((await post.GetSnapshotAsync()).GetValue<Dictionary<string,long>>("reactions"));
        await post.UpdateAsync("kind", "memberJoined");
        await Assert.ThrowsAsync<PhotoFailure>(() => Vote(2, 1));
    }
}
