using System.Security.Cryptography;
using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class PhotoTests
{
    [Fact, Trait("Category","Unit")]
    public void Saved_attachments_require_an_explicit_private_destination()
    {
        Assert.True(new PhotoTarget(11, null, Saved: true).Valid(11));
        Assert.False(new PhotoTarget(11, null).Valid(11));
        Assert.False(new PhotoTarget(12, null, Saved: true).Valid(11));
        Assert.False(new PhotoTarget(null, "group", Saved: true).Valid(11));
    }

    [Fact, Trait("Category","DeviceIntegration")]
    public async Task Saved_attachment_only_targets_other_devices_of_the_same_account()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-photo-devices", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var photos = new PhotoRecords(db);
        var id = Guid.NewGuid();
        await db.Document("deviceSets/77").SetAsync(new { ids=new[]{"first","second"} });
        var target = new PhotoTarget(77, null, Saved: true);
        await photos.Publish(77,id,target,64,new string('d',64),default,origin:"first");
        await photos.Publish(77,id,target,64,new string('d',64),default,origin:"first");
        var note = db.Document($"subscribers/77/savedNotes/{id}");
        Assert.True((await note.GetSnapshotAsync()).Exists);
        Assert.False(await photos.CanReceive(77,id,default,"first"));
        Assert.True(await photos.CanReceive(77,id,default,"second"));
        Assert.False(await photos.CanReceive(78,id,default,"second"));
        Assert.Null(await new DeleteMessage(id.ToString(), "saved").Execute(db,78,default));
        Assert.True((await note.GetSnapshotAsync()).Exists);
        Assert.Equal(id,await new DeleteMessage(id.ToString(), "saved").Execute(db,77,default));
        Assert.False(await photos.CanReceive(77,id,default,"second"));
        Assert.False((await note.GetSnapshotAsync()).Exists);
    }

    [Fact, Trait("Category","DeviceIntegration")]
    public async Task Outgoing_copy_and_both_receiving_devices_must_save_before_deletion()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-photo-devices", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var photos = new PhotoRecords(db);
        var id = Guid.NewGuid();
        await db.Document("system/messageCounter").SetAsync(new { lastId=0 });
        await db.Document("subscribers/11/contacts/12").SetAsync(new { hidden=false });
        await db.Document("subscribers/12/contacts/11").SetAsync(new { hidden=false });
        await db.Document("deviceSets/11").SetAsync(new { ids=new[]{"first","second"} });
        await db.Document("deviceSets/12").SetAsync(new { ids=new[]{"phone","tablet"} });
        await photos.Publish(11,id,new(12,null),64,new string('d',64),default,origin:"first");
        Assert.False(await photos.CanReceive(11,id,default,"first"));
        Assert.True(await photos.CanReceive(11,id,default,"second"));
        Assert.False(await photos.Settle(id,12,default,"phone"));
        Assert.False(await photos.Settle(id,12,default,"phone"));
        Assert.False(await photos.CanReceive(12,id,default,"phone"));
        Assert.True(await photos.CanReceive(12,id,default,"tablet"));
        Assert.False(await photos.Settle(id,12,default,"tablet"));
        Assert.Equal(1,(await photos.Transfer(id).GetSnapshotAsync()).GetValue<long>("delivered"));
        Assert.True(await photos.Settle(id,11,default,"second"));
        Assert.False((await db.Document($"subscribers/11/photoInbox/{id}").GetSnapshotAsync()).Exists);
    }

    [Fact, Trait("Category", "Unit")]
    public async Task Documents_have_a_separate_limit_safe_names_and_a_per_sender_quota()
    {
        Assert.True(ChatDocument.ValidName("Отчёт за май 2026.pdf"));
        foreach (var name in new[] { "..", "../a", "a\\b", "a\u202eb.pdf", "a\nb", "", new string('я', 130) })
            Assert.False(ChatDocument.ValidName(name));
        var directory = Directory.CreateTempSubdirectory();
        try
        {
            var disk = new PhotoFiles(directory.FullName);
            const int limit = 20 * 1024 * 1024;
            var id = Guid.NewGuid();
            Assert.Equal(1, await disk.Append(1, id, 0, [1], limit, default, document: true));
            await Assert.ThrowsAsync<PhotoFailure>(() => disk.Append(1, Guid.NewGuid(), 0, [1], limit + 1, default, document: true));
            await Assert.ThrowsAsync<PhotoFailure>(() => disk.Append(1, Guid.NewGuid(), 0, [1], limit, default));
            await Assert.ThrowsAsync<PhotoFailure>(() => disk.Seal(1, id, 1, new string('0', 64), default, document: true));
            using (var file = File.Create(disk.Ready(1, Guid.NewGuid(), true))) file.SetLength(200L * 1024 * 1024 - 1);
            async Task<int> Send() {
                try { await disk.Append(1, Guid.NewGuid(), 0, [1], 1, default, document: true); return 200; }
                catch (PhotoFailure e) { return e.Status; }
            }
            Assert.Equal(new[] {200, 413}, (await Task.WhenAll(Send(), Send())).Order());
            Assert.Equal(1, await disk.Append(2, Guid.NewGuid(), 0, [1], 1, default, document: true));
        }
        finally { directory.Delete(true); }
    }

    internal static byte[] Voice(int seconds)
    {
        var pcm = new byte[32000 * seconds];
        using var output = new MemoryStream();
        using var writer = new BinaryWriter(output);
        writer.Write("RIFF"u8);
        writer.Write(36 + pcm.Length);
        writer.Write("WAVEfmt "u8);
        writer.Write(16); writer.Write((short)1); writer.Write((short)1);
        writer.Write(16000); writer.Write(32000); writer.Write((short)2); writer.Write((short)16);
        writer.Write("data"u8); writer.Write(pcm.Length); writer.Write(pcm);
        return output.ToArray();
    }

    [Fact, Trait("Category", "Unit")]
    public async Task Voice_requires_valid_pcm_matching_the_declared_duration()
    {
        var directory = Directory.CreateTempSubdirectory();
        try
        {
            var disk = new PhotoFiles(directory.FullName);
            async Task Seal(byte[] data, int seconds)
            {
                var id = Guid.NewGuid();
                for (int offset = 0; offset < data.Length; offset += PhotoFiles.ChunkSize)
                    await disk.Append(1, id, offset, data[offset..Math.Min(data.Length, offset + PhotoFiles.ChunkSize)], data.Length, default);
                await disk.Seal(1, id, data.Length, Convert.ToHexStringLower(SHA256.HashData(data)), default, voiceSeconds: seconds);
            }
            await Seal(Voice(1), 1);
            await Seal(Voice(60), 60);
            await Assert.ThrowsAsync<PhotoFailure>(() => Seal(Voice(61), 61));
            await Assert.ThrowsAsync<PhotoFailure>(() => Seal(Voice(61), 60));
            await Assert.ThrowsAsync<PhotoFailure>(() => Seal(Voice(2), 1));
            await Assert.ThrowsAsync<PhotoFailure>(() => Seal(Voice(1)[..^1], 1));
            var invalid = Voice(1);
            invalid[22] = 2;
            await Assert.ThrowsAsync<PhotoFailure>(() => Seal(invalid, 1));
        }
        finally { directory.Delete(true); }
    }

    [Fact, Trait("Category", "Unit")]
    public async Task Chunks_resume_without_duplicates_and_require_the_declared_hash()
    {
        var directory = Directory.CreateTempSubdirectory();
        try
        {
            var disk = new PhotoFiles(directory.FullName);
            var id = Guid.NewGuid();
            byte[] png = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13];
            var sha = Convert.ToHexStringLower(SHA256.HashData(png));
            Assert.Equal(8, await disk.Append(1, id, 0, png[..8], png.Length, default));
            Assert.Equal(8, await disk.Append(1, id, 0, png[..8], png.Length, default));
            Assert.Equal(png.Length, await disk.Append(1, id, 8, png[8..], png.Length, default));
            await Assert.ThrowsAsync<PhotoFailure>(() => disk.Seal(1, id, png.Length, new string('0', 64), default));
            await disk.Append(1, id, 0, png, png.Length, default);
            await disk.Seal(1, id, png.Length, sha, default);
            Assert.Equal(png, File.ReadAllBytes(disk.Ready(1, id)));
        }
        finally { directory.Delete(true); }
    }

    [Fact, Trait("Category", "Unit")]
    public async Task Round_video_requires_a_video_track_and_cannot_masquerade_as_a_photo()
    {
        var directory = Directory.CreateTempSubdirectory();
        try
        {
            var disk = new PhotoFiles(directory.FullName);
            async Task Seal(byte[] data, bool video)
            {
                var id = Guid.NewGuid();
                await disk.Append(1, id, 0, data, data.Length, default);
                await disk.Seal(1, id, data.Length, Convert.ToHexStringLower(SHA256.HashData(data)), default, video);
            }
            byte[] mp4 = "\0\0\0\u0018ftypisom....moov....vide....mdat"u8.ToArray();
            byte[] webm = [0x1a, 0x45, 0xdf, 0xa3, .. "....webm....V_VP9...."u8];
            await Seal(mp4, true);
            await Seal(webm, true);
            await Assert.ThrowsAsync<PhotoFailure>(() => Seal(mp4, false));
            await Assert.ThrowsAsync<PhotoFailure>(() => Seal("\0\0\0\u0018ftypisom....moov....soun....mdat"u8.ToArray(), true));
            await Assert.ThrowsAsync<PhotoFailure>(() => Seal("RIFF....WEBP"u8.ToArray(), true));
        }
        finally { directory.Delete(true); }
    }

    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Group_waits_for_each_recipient_and_revokes_a_rejoined_member()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var photos = new PhotoRecords(db);
        var id = Guid.NewGuid();
        var group = db.Collection("groups").Document();
        await group.SetAsync(new { owner = 811L });
        var roster = group.Collection("groupMembers");
        async Task Join(long n) => await roster.Document(n.ToString()).SetAsync(new { number = n, state = "active", displayName = "Test", joinedAt = FieldValue.ServerTimestamp });
        foreach (var n in new long[] { 811, 812, 813, 814 }) await Join(n);
        await roster.Document("815").SetAsync(new { number = 815L, state = "invited" });
        var target = new PhotoTarget(null, group.Id);
        await photos.Publish(811, id, target, 64, new string('a', 64), default, 12);
        await photos.Publish(811, id, target, 64, new string('a', 64), default, 12);
        var circle = await group.Collection("messages").Document(id.ToString("D")).GetSnapshotAsync();
        Assert.Equal(12, circle.GetValue<long>("roundSeconds"));
        Assert.Equal("Видеокружок", circle.GetValue<string>("body"));
        await Assert.ThrowsAsync<PhotoFailure>(() => photos.Publish(811, id, target, 64, new string('a', 64), default));
        Assert.True(await photos.CanReceive(812, id, default));
        Assert.False(await photos.CanReceive(815, id, default));
        Assert.False(await photos.Settle(id, 812, default));
        Assert.False(await photos.Settle(id, 812, default));
        await roster.Document("813").DeleteAsync();
        await Join(813);
        Assert.False(await photos.CanReceive(813, id, default));
        Assert.True(await photos.Settle(id, 814, default));
        var receipt = await db.Document($"photoTransfers/{id:D}").GetSnapshotAsync();
        Assert.Equal(2, receipt.GetValue<long>("delivered"));
        Assert.Equal(2, receipt.GetValue<long>("total"));
        Assert.Empty(receipt.GetValue<long[]>("pending"));
    }
}
