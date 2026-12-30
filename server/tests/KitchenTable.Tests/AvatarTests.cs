using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public sealed class AvatarTests
{
    // A solid 256px JPEG from the Flutter encoder.
    static byte[] Photo() => Convert.FromBase64String(
        "/9j/4AAQSkZJRgABAQAAAQABAAD/2wCEAAUDBAQEAwUEBAQFBQUGBwwIBwcHBw8LCwkMEQ8SEhEPERETFhwXExQaFRERGCEY" +
        "Gh0dHx8fExciJCIeJBweHx4BBQUFBwYHDggIDh4UERQeHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4e" +
        "Hh4eHh4eHh4eHv/AABEIAQABAAMBIgACEQEDEQH/xAGiAAABBQEBAQEBAQAAAAAAAAAAAQIDBAUGBwgJCgsQAAIBAwMCBAMF" +
        "BQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElK" +
        "U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV" +
        "1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+gEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoLEQACAQIEBAMEBwUEBAABAncA" +
        "AQIDEQQFITEGEkFRB2FxEyIygQgUQpGhscEJIzNS8BVictEKFiQ04SXxFxgZGiYnKCkqNTY3ODk6Q0RFRkdISUpTVFVWV1hZ" +
        "WmNkZWZnaGlqc3R1dnd4eXqCg4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2dri" +
        "4+Tl5ufo6ery8/T19vf4+fr/2gAMAwEAAhEDEQA/APjKiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig" +
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigD//Z");

    [Fact, Trait("Category", "Unit")]
    public void Only_the_bounded_square_JPEG_format_is_allowed()
    {
        Assert.True(AvatarStore.Valid(Photo()));
        Assert.False(AvatarStore.Valid(new byte[65537]));
        Assert.False(AvatarStore.Valid(Photo()[..^2]));
        var bad = Photo();
        bad[3] = 0xe1;
        Assert.False(AvatarStore.Valid(bad));
        var oversized = Photo();
        oversized[Array.IndexOf(oversized, (byte)0xc0, 153) + 4] = 0xff;
        Assert.False(AvatarStore.Valid(oversized));
        Assert.Throws<PhotoFailure>(() => AvatarKey.Parse("group", "../bad"));
    }

    [Fact, Trait("Category", "Unit")]
    public void News_avatar_is_a_valid_group_path_even_for_readers()
    {
        Assert.Equal($"groupAvatars/{NewsGroup.Id}", AvatarKey.Parse("group", NewsGroup.Id).Path);
        Assert.False(new PhotoTarget(null, NewsGroup.Id).Valid(100002));
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Only_admin_changes_news_avatar_and_only_active_readers_can_download_it()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-avatar-" + Guid.NewGuid().ToString("N")[..12],
            EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var temp = Directory.CreateTempSubdirectory("kt-news-avatars-");
        try
        {
            var service = new AvatarStore(db, new PhotoFiles(temp.FullName));
            var key = AvatarKey.Parse("group", NewsGroup.Id);
            var group = db.Document($"groups/{key.Id}");
            await group.SetAsync(new { owner = 100001L, news = true, title = "Анонсы" });
            await group.Collection("groupMembers").Document("100001").SetAsync(NewsGroup.Member(100001));
            var reader = group.Collection("groupMembers").Document("100002");
            await reader.SetAsync(NewsGroup.Member(100002));
            var version = await service.Change(key, 100001, Photo(), default);
            Assert.Equal(Photo(), await service.Read(key, 100002, version!, default));
            foreach (var image in new byte[]?[] { Photo(), null })
                Assert.Equal(403, (await Assert.ThrowsAsync<PhotoFailure>(
                    () => service.Change(key, 100002, image, default))).Status);
            await reader.SetAsync(new { state = "excluded" });
            Assert.Equal(403, (await Assert.ThrowsAsync<PhotoFailure>(
                () => service.Read(key, 100002, version!, default))).Status);
            await service.Change(key, 100001, null, default);
            Assert.False((await db.Document(key.Path).GetSnapshotAsync()).Exists);
        }
        finally { temp.Delete(true); }
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Replacements_are_private_and_old_files_are_removed()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var temp = Directory.CreateTempSubdirectory("kt-avatars-");
        try
        {
            var service = new AvatarStore(db, new PhotoFiles(temp.FullName));
            var me = AvatarKey.Parse("user","100001");
            var g = AvatarKey.Parse("group", Guid.NewGuid().ToString("N"));
            var group = db.Document($"groups/{g.Id}");
            await group.SetAsync(new { owner = 100001L });
            foreach(var n in new long[]{100001,100002,100003})
                await group.Collection("groupMembers").Document($"{n}").SetAsync(new {state=n == 100003 ? "invited":"active"});
            foreach(var key in new[]{me,g})
            {
                var old = await service.Change(key, 100001, Photo(), default);
                var published = (await db.Document(key.Path).GetSnapshotAsync()).ToDictionary();
                Assert.Single(published);
                Assert.Equal(old, published["version"]);
                Assert.Equal(403,(await Assert.ThrowsAsync<PhotoFailure>(() => service.Change(key,100002,Photo(),default))).Status);
                Assert.Equal(403,(await Assert.ThrowsAsync<PhotoFailure>(() => service.Change(key,100002,null,default))).Status);
                Assert.Equal(403,(await Assert.ThrowsAsync<PhotoFailure>(() => service.Read(key,100003,old!,default))).Status);
                if(key == me)
                {
                    await db.Document("subscribers/100001/contacts/100002").SetAsync(new {hidden=false});
                    await db.Document("subscribers/100002/contacts/100001").SetAsync(new {hidden=false});
                }
                Assert.Equal(Photo(),await service.Read(key,100002,old!,default));
                var current = await service.Change(key,100001,Photo(),default);
                Assert.NotEqual(old,current);
                Assert.Equal(404,(await Assert.ThrowsAsync<PhotoFailure>(() => service.Read(key,100002,old!,default))).Status);
                Assert.Single(temp.GetFiles("*.jpg",SearchOption.AllDirectories));
                await service.Change(key,100001,null,default);
                Assert.False((await db.Document(key.Path).GetSnapshotAsync()).Exists);
                Assert.Empty(temp.GetFiles("*.jpg",SearchOption.AllDirectories));
            }
            await group.UpdateAsync("owner", 100002L);
            Assert.Equal(403,(await Assert.ThrowsAsync<PhotoFailure>(() => service.Change(g,100001,Photo(),default))).Status);
            await service.Change(g,100002,Photo(),default);
            await group.UpdateAsync("deleting",true);
            await service.RemoveGroup(g.Id,default);
            Assert.Empty(temp.GetFiles("*.jpg",SearchOption.AllDirectories));
            Assert.False((await db.Document(g.Path).GetSnapshotAsync()).Exists);
            await db.Document("avatarLimits/100001").SetAsync(new {count=12L, start=FieldValue.ServerTimestamp});
            Assert.Equal(429,(await Assert.ThrowsAsync<PhotoFailure>(() => service.Change(me,100001,Photo(),default))).Status);
        }
        finally { temp.Delete(true); }
    }
}
