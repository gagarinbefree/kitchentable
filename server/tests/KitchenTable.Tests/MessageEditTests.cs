using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class MessageEditTests
{
    static FirestoreDb Database() => new FirestoreDbBuilder
    {
        ProjectId = "demo-message-edit", EmulatorDetection = EmulatorDetection.EmulatorOnly
    }.Build();

    [Theory, Trait("Category", "Unit")]
    [InlineData(" ", 0)]
    [InlineData("ok", -1)]
    public void Invalid_edit_rejected_before_fetch(string body, int revision) =>
        Assert.Throws<PhotoFailure>(() => new EditMessage("12", null, revision, body).Validate());

    [Fact, Trait("Category", "Unit")]
    public void Rejects_ambiguous_payloads_and_invalid_paths()
    {
        new EditMessage("42", null, 0, "OK").Validate();
        Assert.Throws<PhotoFailure>(() => new EditMessage("4/2", null, 0, "x").Validate());
        Assert.Throws<PhotoFailure>(() => new EditMessage("42", null, 0, "x", "cipher").Validate());
        Assert.Throws<PhotoFailure>(() => new EditMessage("42", null, 0, new string('x', 2001)).Validate());
    }

    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Edit_is_atomic_preserves_reply_and_rejects_stale_or_foreign_writes()
    {
        var db = Database();
        var token = Guid.NewGuid().ToString();
        var sender = db.Document("subscribers/51/messages/42");
        var receiver = db.Document("subscribers/52/messages/42");
        var sent = db.Document($"subscribers/51/sent/{token}");
        var now = Timestamp.GetCurrentTimestamp();
        var message = new { sender = 51L, recipient = 52L, id = 42L, sentAt = now, replyTo = "3", token, body = "old" };
        await sender.SetAsync(message);
        await receiver.SetAsync(message);
        await sent.SetAsync(new { id = 42L, body = "old" });
        var edit = new EditMessage("42", null, 0, "new");
        Task Save(long who) => edit.Execute(db, who, "dev", null!, default);
        await Assert.ThrowsAsync<PhotoFailure>(() => Save(52));
        await Save(51);
        Assert.Equal(409, (await Assert.ThrowsAsync<PhotoFailure>(() => Save(51))).Status);
        foreach (var doc in new[] {sender, receiver})
        {
            var copy = await doc.GetSnapshotAsync();
            Assert.Equal(1, copy.GetValue<long>("revision"));
            Assert.Equal("new", copy.GetValue<string>("body"));
            Assert.True(copy.ContainsField("editedAt"));
            Assert.Equal("3", copy.GetValue<string>("replyTo"));
            Assert.Equal(now.ToProto().Seconds, copy.GetValue<Timestamp>("sentAt").ToProto().Seconds);
        }
        Assert.False((await sent.GetSnapshotAsync()).ContainsField("body"));
        Assert.Equal(1, (await db.Document("subscribers/52/removals/e42").GetSnapshotAsync()).GetValue<long>("revision"));
        await new DeleteMessage("42", null).Execute(db, 51, default);
        await Assert.ThrowsAsync<PhotoFailure>(() => Save(51));
        Assert.False((await receiver.GetSnapshotAsync()).Exists);
    }

    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Simultaneous_edits_of_a_legacy_message_have_one_winner_and_no_partial_write()
    {
        var db = Database();
        const string key = "00000000000000000077";
        var original = new { sender = 61L, recipient = 62L, id = 77L, sentAt = FieldValue.ServerTimestamp, body = "old" };
        var mine = db.Document($"subscribers/61/messages/{key}");
        var peer = db.Document($"subscribers/62/messages/{key}");
        await mine.SetAsync(original);
        await peer.SetAsync(original);
        async Task<string?> Attempt(string value)
        {
            try
            {
                await new EditMessage(key, null, 0, value).Execute(db, 61, "dev", null!, default);
                return value;
            }
            catch (PhotoFailure e) when (e.Status == 409) { return null; }
        }
        var results = await Task.WhenAll(Attempt("first"), Attempt("second"));
        var saved = Assert.Single(results.OfType<string>());
        Assert.Equal(saved, (await mine.GetSnapshotAsync()).GetValue<string>("body"));
        Assert.Equal(saved, (await peer.GetSnapshotAsync()).GetValue<string>("body"));
        await mine.UpdateAsync("photoId", Guid.NewGuid().ToString());
        var failure = await Assert.ThrowsAsync<PhotoFailure>(() =>
            new EditMessage(key, null, 1, "invalid").Execute(db, 61, "dev", null!, default));
        Assert.Equal(403, failure.Status);
        Assert.Equal(saved, (await peer.GetSnapshotAsync()).GetValue<string>("body"));
    }

    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Group_requires_current_author_and_original_audience_and_never_downgrades_cipher()
    {
        var db = Database();
        var group = db.Collection("groups").Document();
        await group.SetAsync(new {owner=51L});
        var doc = group.Collection("messages").Document();
        var roster = group.Collection("groupMembers");
        foreach (var n in new long[]{51,52})
            await roster.Document(n.ToString()).SetAsync(new { number=n, state="active", joinedAt=FieldValue.ServerTimestamp });
        await doc.SetAsync(new { sender=51L, sentAt=FieldValue.ServerTimestamp, body="hidden", cipher="old" });
        await roster.Document("53").SetAsync(new {number=53L,state="active",joinedAt=FieldValue.ServerTimestamp});
        var edit = new EditMessage(doc.Id, group.Id, 0, "plain");
        Task Save(EditMessage e) => e.Execute(db,51,"dev",null!,default);
        await Assert.ThrowsAsync<PhotoFailure>(()=>Save(edit));
        var box = Convert.ToBase64String(new byte[50]);
        string Cipher(long peer) => System.Text.Json.JsonSerializer.Serialize(new {v=1,boxes=new Dictionary<string,string>{{"51",box},{peer.ToString(),box}}});
        await Assert.ThrowsAsync<PhotoFailure>(()=>Save(edit with { Body=null,Cipher=Cipher(53) }));
        await Save(edit with { Body=null,Cipher=Cipher(52) });
        Assert.Equal(Cipher(52),(await doc.GetSnapshotAsync()).GetValue<string>("cipher"));
        await roster.Document("51").DeleteAsync();
        await Assert.ThrowsAsync<PhotoFailure>(()=>Save(edit with {Revision=1,Body=null,Cipher=Cipher(52)}));
    }
}
