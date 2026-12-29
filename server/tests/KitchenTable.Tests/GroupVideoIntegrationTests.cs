using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

[Trait("Category", "Integration")]
public sealed class GroupVideoIntegrationTests
{
    [Fact]
    public async Task Only_accepted_members_connect_and_survivors_keep_their_connection()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var group = Guid.NewGuid().ToString("N");
        var start = new GroupVideoStart(Guid.NewGuid(), group);
        var room = start.Id.ToString("D");
        var head = db.Document($"groups/{group}");
        await head.CreateAsync(new { title = "Клуб" });
        for (long n = 1; n <= 6; n++)
            await head.Collection("groupMembers").Document($"{n}").CreateAsync(new
            {
                number = n, state = n == 5 ? "invited" : "active", joinedAt = FieldValue.ServerTimestamp
            });
        await db.Document("calls/busy").SetAsync(new { state = "accepted" });
        await db.Document("callSlots/6").SetAsync(new { id = "busy", updatedAt = FieldValue.ServerTimestamp });
        Assert.Equal(403, (await Assert.ThrowsAsync<PhotoFailure>(() => start.Execute(db, 5, "guest", default))).Status);
        await start.Execute(db, 3, "host", default);
        Assert.Equal(409, (await Assert.ThrowsAsync<PhotoFailure>(() => start.Execute(db, 2, "guest", default))).Status);
        var seats = (await db.Collection("calls").WhereEqualTo("conference", room).GetSnapshotAsync())
            .Documents.ToDictionary(s => s.GetValue<long>("callee"), s => s.Reference);
        Assert.Equal(4, seats.Count);
        Assert.False(seats.ContainsKey(5));
        Assert.False(seats.ContainsKey(6));
        Task Sync() => GroupVideoWorker.Reconcile(db, room, default);
        async Task<Dictionary<string, string>> Links(int n) =>
            (await seats[n].GetSnapshotAsync()).GetValue<Dictionary<string, string>>("links");
        await Sync();
        Assert.Empty(await Links(3));
        foreach (var n in new[] { 1, 2 })
            await seats[n].UpdateAsync(new Dictionary<string, object> { ["state"] = "accepted", ["answeredBy"] = $"dev{n}", ["acceptedAt"] = FieldValue.ServerTimestamp });
        await seats[4].UpdateAsync("state", "ended");
        await Sync();
        var links = await Links(1);
        Assert.Equal(2, links.Count);
        Assert.Equal(links["2"], (await Links(2))["1"]);
        Assert.Equal(links["3"], (await Links(3))["1"]);
        var pair = db.Document($"calls/{links["2"]}");
        Assert.Equal("dev1", (await pair.GetSnapshotAsync()).GetValue<string>("callerDevice"));
        Assert.Equal("dev2", (await pair.GetSnapshotAsync()).GetValue<string>("answeredBy"));
        await seats[3].UpdateAsync("state", "ended");
        await Sync();
        Assert.Equal(links["2"], Assert.Single(await Links(1)).Value);
        Assert.False((await db.Document("callSlots/3").GetSnapshotAsync()).Exists);
        await head.Collection("groupMembers").Document("1").DeleteAsync();
        await Sync();
        Assert.Equal("ended", (await pair.GetSnapshotAsync()).GetValue<string>("state"));
        Assert.False((await db.Document("callSlots/2").GetSnapshotAsync()).Exists);
        Assert.Equal("busy", (await db.Document("callSlots/6").GetSnapshotAsync()).GetValue<string>("id"));
    }
}
