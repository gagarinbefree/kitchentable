using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Infrastructure;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.IdentityModel.Tokens;
using Xunit;

namespace KitchenTable.Tests;

public class PhotoDeliveryTests
{
    [Fact, Trait("Category", "GroupIntegration")]
    public async Task Offline_peer_downloads_after_sender_disconnects_and_only_ack_removes_file()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-photo-delivery", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var dir = Directory.CreateTempSubdirectory();
        var disk = new PhotoFiles(dir.FullName);
        var builder = WebApplication.CreateBuilder();
        builder.Configuration.AddInMemoryCollection(new Dictionary<string, string?> { ["Firebase:NativeProject"] = "kitchentable-1473277610-test" });
        builder.WebHost.UseUrls("http://127.0.0.1:0");
        builder.Services.AddSingleton(db);
        builder.Services.AddSingleton(disk);
        builder.Services.AddSingleton<PhotoRecords>();
        builder.Services.AddSingleton<LinkPreview>();
        builder.Services.AddSingleton<AvatarStore>();
        builder.Services.AddSingleton<HawkReporter>();
        using var signing = RSA.Create(2048);
        var pub = signing.ExportParameters(false);
        using var keys = new AppCheckTests.Keys(JsonSerializer.Serialize(new
        {
            keys = new[]{new {
            kty="RSA",kid="test",alg="RS256",use="sig",n=Base64UrlEncoder.Encode(pub.Modulus!),e=Base64UrlEncoder.Encode(pub.Exponent!)}}
        }));
        builder.Services.AddSingleton<IHttpClientFactory>(keys);
        builder.Services.AddSingleton(TimeProvider.System);
        builder.Services.AddSingleton<AppCheck>();
        builder.Services.AddCors(o => o.AddPolicy("photos", p => p.WithOrigins("https://gagarinbefree.github.io").AllowAnyHeader().AllowAnyMethod()));
        await using var app = builder.Build();
        app.UseCors();
        app.MapPhotos();
        await app.StartAsync();
        try
        {
            async Task<HttpClient> Device(long number, string appId)
            {
                var credential = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));
                var header = TurnAccess.KeyDigest("Bearer " + credential)!;
                await db.Document($"deviceCredentials/{header}").SetAsync(new { number });
                var client = new HttpClient { BaseAddress = new Uri(app.Urls.Single()) };
                client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", credential);
                var prefix = Base64UrlEncoder.Encode("""{"alg":"RS256","typ":"JWT","kid":"test"}""") + "." +
                    Base64UrlEncoder.Encode(JsonSerializer.Serialize(new
                    {
                        iss = "https://firebaseappcheck.googleapis.com/795711864884",
                        aud = new[] { "projects/795711864884" },
                        sub = appId,
                        exp = DateTimeOffset.UtcNow.AddMinutes(5).ToUnixTimeSeconds()
                    }));
                client.DefaultRequestHeaders.Add("X-Firebase-AppCheck", prefix + "." + Base64UrlEncoder.Encode(signing.SignData(Encoding.ASCII.GetBytes(prefix), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1)));
                return client;
            }
            var id = Guid.NewGuid(); const long sender = 9901, recipient = 9902;
            await db.Document($"subscribers/{sender}/contacts/{recipient}").SetAsync(new { peer = recipient, hidden = false });
            await db.Document($"subscribers/{recipient}/contacts/{sender}").SetAsync(new { peer = sender, hidden = true });
            await db.Document("system/messageCounter").SetAsync(new { lastId = 0 });
            const string android = "1:795711864884:android:75becf2065a4db2747ca61", web = "1:795711864884:web:28aa05472b65946e47ca61";
            var bytes = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO6F2mcAAAAASUVORK5CYII=");
            var hash = Convert.ToHexStringLower(SHA256.HashData(bytes));
            var url = $"/photos/{id:D}";
            var query = $"?size={bytes.Length}&peer={recipient}";
            using (var from = await Device(sender, android))
            {
                (await from.PutAsync(url + query + "&offset=0", new ByteArrayContent(bytes[..18]))).EnsureSuccessStatusCode();
                (await from.PutAsync(url + query + "&offset=18", new ByteArrayContent(bytes[18..]))).EnsureSuccessStatusCode();
                for (int retry = 0; retry < 2; retry++)
                    (await from.PostAsync(url + "/publish" + query + "&sha256=" + hash, null)).EnsureSuccessStatusCode();
            }
            Assert.True(File.Exists(disk.Ready(sender, id)));
            Assert.Single((await db.Collection($"subscribers/{recipient}/messages").GetSnapshotAsync()).Documents);
            using var other = await Device(9903, web);
            Assert.Equal(HttpStatusCode.NotFound, (await other.GetAsync(url + "?offset=0")).StatusCode);
            using var to = await Device(recipient, web);
            var saved = await to.GetByteArrayAsync(url + "?offset=0");
            Assert.Equal(bytes, saved);
            Assert.True(File.Exists(disk.Ready(sender, id)));
            (await to.PostAsync(url + "/saved", null)).EnsureSuccessStatusCode();
            (await to.PostAsync(url + "/saved", null)).EnsureSuccessStatusCode();
            Assert.False(File.Exists(disk.Ready(sender, id)));
            using var linked = await Device(recipient, android);
            string DeviceKey(HttpClient client) => DeviceAccess.DeviceId(TurnAccess.KeyDigest(client.DefaultRequestHeaders.Authorization!.ToString())!);
            var pair = new string('a',64);
            var job = db.Document($"subscribers/{recipient}/deviceSync/{pair}");
            await job.SetAsync(new {source=DeviceKey(to),target=DeviceKey(linked),cursor="",expiresAt=Timestamp.FromDateTime(DateTime.UtcNow.AddDays(1))});
            var history = $"/photos/sync/{pair}";
            var item = $"?key=image-{id:D}";
            var put = history + item + $"&size={bytes.Length}&upload={id:D}&offset=";
            Assert.Equal(HttpStatusCode.Forbidden,(await linked.PutAsync(put+"0", new ByteArrayContent(bytes))).StatusCode);
            (await to.PutAsync(put+"0", new ByteArrayContent(bytes[..18]))).EnsureSuccessStatusCode();
            Assert.False((await linked.GetAsync(history+item+"&offset=0")).IsSuccessStatusCode);
            (await to.PutAsync(put+"18", new ByteArrayContent(bytes[18..]))).EnsureSuccessStatusCode();
            Assert.False((await other.GetAsync(history+item+"&offset=0")).IsSuccessStatusCode);
            Assert.False((await to.GetAsync(history+item+"&offset=0")).IsSuccessStatusCode);
            Assert.Equal(bytes, await linked.GetByteArrayAsync(history+item+"&offset=0"));
            Assert.False((await to.PostAsync(history+"/saved"+item,null)).IsSuccessStatusCode);
            for(int i=0;i<2;i++) (await linked.PostAsync(history+"/saved"+item,null)).EnsureSuccessStatusCode();
            Assert.Empty(dir.GetFiles("*.device"));
            Assert.Equal($"image-{id:D}",(await job.GetSnapshotAsync()).GetValue<string>("cursor"));
            (await to.PostAsync(history+"/complete",null)).EnsureSuccessStatusCode();
            Assert.False((await job.GetSnapshotAsync()).Exists);
            Assert.False((await db.Document($"subscribers/{recipient}/photoInbox/{id:D}").GetSnapshotAsync()).Exists);
            Assert.Equal(bytes, saved);

            var nextId = Guid.NewGuid();
            bytes = "\0\0\0\u0018ftypisom....moov....vide....mdat"u8.ToArray();
            hash = Convert.ToHexStringLower(SHA256.HashData(bytes));
            query = $"?size={bytes.Length}&peer={recipient}";
            var nextUrl = $"/photos/{nextId:D}";
            using var author = await Device(sender, android);
            Assert.Equal(HttpStatusCode.BadRequest, (await author.PostAsync("/links/preview",
                new StringContent("file:///private"))).StatusCode);
            (await author.PutAsync(nextUrl + query + "&offset=0", new ByteArrayContent(bytes))).EnsureSuccessStatusCode();
            var publish = nextUrl + "/publish" + query + "&sha256=" + hash;
            Assert.Equal(HttpStatusCode.BadRequest, (await author.PostAsync(publish + "&roundSeconds=31", null)).StatusCode);
            (await author.PostAsync(publish + "&roundSeconds=30", null)).EnsureSuccessStatusCode();
            var video = await db.Document($"subscribers/{recipient}/messages/2").GetSnapshotAsync();
            Assert.Equal(30, video.GetValue<long>("roundSeconds"));
            Assert.Equal("Видеокружок", video.GetValue<string>("body"));
            Assert.Equal(bytes, await to.GetByteArrayAsync(nextUrl + "?offset=0"));
            var deletion = new { id = "2" };
            Assert.Equal(HttpStatusCode.Forbidden, (await to.PostAsJsonAsync("/messages/delete", deletion)).StatusCode);
            Assert.True(File.Exists(disk.Ready(sender, nextId)));
            Assert.Equal(HttpStatusCode.NoContent, (await author.PostAsJsonAsync("/messages/delete", deletion)).StatusCode);
            Assert.False(File.Exists(disk.Ready(sender, nextId)));
            Assert.Equal(HttpStatusCode.NotFound, (await to.GetAsync(nextUrl + "?offset=0")).StatusCode);

            var linkId = Guid.NewGuid();
            var packet = new { audience = new[] { recipient }, data = "e30=" };
            var linkUrl = $"/links/{linkId:D}?peer={recipient}";
            (await author.PostAsJsonAsync(linkUrl, packet)).EnsureSuccessStatusCode();
            (await author.PostAsJsonAsync(linkUrl, packet)).EnsureSuccessStatusCode();
            var link = await db.Document($"subscribers/{recipient}/messages/3").GetSnapshotAsync();
            Assert.Equal("Ссылка", link.GetValue<string>("body"));
            Assert.Equal(linkId.ToString("D"), link.GetValue<string>("linkId"));
            Assert.False(link.ContainsField("data"));
            var transfer = $"/photos/{linkId:D}";
            Assert.Equal(HttpStatusCode.NotFound, (await other.GetAsync(transfer + "?offset=0&link=true")).StatusCode);
            Assert.NotEmpty(await to.GetByteArrayAsync(transfer + "?offset=0&link=true"));
            Assert.Equal(HttpStatusCode.Conflict, (await to.PostAsync(transfer + "/saved", null)).StatusCode);
            Assert.True(File.Exists(disk.Ready(sender, linkId)));
            (await to.PostAsync(transfer + "/read", null)).EnsureSuccessStatusCode();
            (await to.PostAsync(transfer + "/read", null)).EnsureSuccessStatusCode();
            Assert.False(File.Exists(disk.Ready(sender, linkId)));

            // Replace an already-read link, then remove the URL before the new preview is read.
            var replacement = Guid.NewGuid();
            var edit = new { id = "3", revision = 0, linkId = replacement, link = packet };
            var foreign = edit with { link = new { audience = new[] { sender }, data = "e30=" } };
            Assert.Equal(HttpStatusCode.Forbidden, (await to.PostAsJsonAsync("/messages/edit", foreign)).StatusCode);
            Assert.False(File.Exists(disk.Ready(recipient, replacement)));
            (await author.PostAsJsonAsync("/messages/edit", edit)).EnsureSuccessStatusCode();
            Assert.True(File.Exists(disk.Ready(sender, replacement)));
            var edited = await link.Reference.GetSnapshotAsync();
            Assert.Equal(replacement.ToString("D"), edited.GetValue<string>("linkId"));
            Assert.Equal(link.GetValue<Timestamp>("sentAt"), edited.GetValue<Timestamp>("sentAt"));
            Assert.Equal(HttpStatusCode.Conflict, (await author.PostAsJsonAsync("/messages/edit", edit)).StatusCode);
            Assert.NotEmpty(await to.GetByteArrayAsync($"/photos/{replacement:D}?offset=0&link=true"));
            (await author.PostAsJsonAsync("/messages/edit", new { id="3", revision=1, body="Только текст" })).EnsureSuccessStatusCode();
            Assert.False(File.Exists(disk.Ready(sender, replacement)));
            Assert.False((await link.Reference.GetSnapshotAsync()).ContainsField("linkId"));
            Assert.False((await db.Document($"subscribers/{recipient}/photoInbox/{replacement:D}").GetSnapshotAsync()).Exists);
            Assert.True((await db.Document($"subscribers/{recipient}/removals/p{replacement:D}").GetSnapshotAsync()).Exists);

            const string group = "linksGroup0123456789";
            var header = db.Document($"groups/{group}");
            await header.SetAsync(new { owner = sender });
            foreach (var number in new[] { sender, recipient, 9903L })
                await header.Collection("groupMembers").Document(number.ToString()).SetAsync(
                    new { number, displayName = "Member", state = "active", joinedAt = FieldValue.ServerTimestamp });
            var groupId = Guid.NewGuid();
            var groupUrl = $"/links/{groupId:D}?group={group}";
            Assert.Equal(HttpStatusCode.Conflict, (await author.PostAsJsonAsync(groupUrl, packet)).StatusCode);
            (await author.PostAsJsonAsync(groupUrl, new { audience = new[] { recipient, 9903L }, data = "e30=" })).EnsureSuccessStatusCode();
            var read = $"/photos/{groupId:D}/read";
            (await to.PostAsync(read, null)).EnsureSuccessStatusCode();
            Assert.True(File.Exists(disk.Ready(sender, groupId)));
            (await other.PostAsync(read, null)).EnsureSuccessStatusCode();
            Assert.False(File.Exists(disk.Ready(sender, groupId)));
            var answer = Guid.NewGuid();
            var answerUrl = $"/links/{answer:D}?peer={sender}&replyTo=3";
            (await to.PostAsJsonAsync(answerUrl, new { audience = new[] { sender }, data = "e30=" })).EnsureSuccessStatusCode();
            var response = await db.Document($"subscribers/{recipient}/messages/4").GetSnapshotAsync();
            Assert.Equal("3", response.GetValue<string>("replyTo"));
            (await to.PostAsJsonAsync("/messages/delete", new { id = "4" })).EnsureSuccessStatusCode();
            Assert.False(File.Exists(disk.Ready(recipient, answer)));
            Assert.False((await db.Document($"subscribers/{sender}/photoInbox/{answer:D}").GetSnapshotAsync()).Exists);

            var wav = PhotoTests.Voice(1);
            var digest = Convert.ToHexStringLower(SHA256.HashData(wav));
            foreach (var direct in new[] { true, false })
            {
                var audioId = Guid.NewGuid();
                var audioUrl = $"/photos/{audioId:D}";
                var target = $"?size={wav.Length}&" + (direct ? $"peer={recipient}" : $"group={group}");
                (await author.PutAsync(audioUrl + target + "&offset=0", new ByteArrayContent(wav))).EnsureSuccessStatusCode();
                var send = audioUrl + "/publish" + target + $"&sha256={digest}&voiceSeconds=1";
                Assert.Equal(HttpStatusCode.BadRequest, (await author.PostAsync(send + "&roundSeconds=1", null)).StatusCode);
                (await author.PostAsync(send, null)).EnsureSuccessStatusCode();
                (await author.PostAsync(send, null)).EnsureSuccessStatusCode();
                Assert.Equal(HttpStatusCode.Conflict, (await author.PostAsync(send.Replace("voiceSeconds=1","voiceSeconds=2"), null)).StatusCode);
                var doc = await db.Document(direct ? $"subscribers/{recipient}/messages/5" : $"groups/{group}/messages/{audioId:D}").GetSnapshotAsync();
                Assert.Equal("Голосовое сообщение", doc.GetValue<string>("body"));
                Assert.Equal(1, doc.GetValue<long>("voiceSeconds"));
                Assert.False(doc.ContainsField("roundSeconds"));
                var inbox = await db.Document($"subscribers/{recipient}/photoInbox/{audioId:D}").GetSnapshotAsync();
                Assert.Equal(1, inbox.GetValue<long>("voiceSeconds"));
                Assert.Equal(HttpStatusCode.NotFound, (await to.GetAsync(audioUrl + "?offset=0")).StatusCode);
                Assert.Equal(wav, await to.GetByteArrayAsync(audioUrl + "?offset=0&voice=true"));
                (await to.PostAsync(audioUrl + "/saved", null)).EnsureSuccessStatusCode();
                if (!direct)
                {
                    Assert.True(File.Exists(disk.Ready(sender, audioId)));
                    Assert.Equal(wav, await other.GetByteArrayAsync(audioUrl + "?offset=0&voice=true"));
                    (await other.PostAsync(audioUrl + "/saved", null)).EnsureSuccessStatusCode();
                }
                Assert.False(File.Exists(disk.Ready(sender, audioId)));
            }

            foreach (var direct in new[] { true, false })
            {
                var fileId = Guid.NewGuid();
                var path = $"/photos/{fileId:D}";
                var data = "Arbitrary attachment"u8.ToArray();
                var target = $"?file=true&size={data.Length}&" + (direct ? $"peer={recipient}" : $"group={group}");
                var send = path + "/publish" + target + "&sha256=" + Convert.ToHexStringLower(SHA256.HashData(data));
                (await author.PutAsync(path + target + "&offset=0", new ByteArrayContent(data))).EnsureSuccessStatusCode();
                Assert.Equal(HttpStatusCode.BadRequest, (await author.PostAsync(send, new StringContent("../x"))).StatusCode);
                const string name = "Таблица 1.xlsx";
                (await author.PostAsync(send, new StringContent(name))).EnsureSuccessStatusCode();
                (await author.PostAsync(send, new StringContent(name))).EnsureSuccessStatusCode();
                Assert.Equal(HttpStatusCode.Conflict, (await author.PostAsync(send, new StringContent("other.doc"))).StatusCode);
                var doc = await db.Document(direct ? $"subscribers/{recipient}/messages/6" : $"groups/{group}/messages/{fileId:D}").GetSnapshotAsync();
                Assert.Equal(name, doc.GetValue<string>("fileName"));
                Assert.Equal(data.Length, doc.GetValue<long>("fileSize"));
                Assert.Equal(HttpStatusCode.NotFound, (await to.GetAsync(path + "?offset=0")).StatusCode);
                Assert.Equal(data[3..], await to.GetByteArrayAsync(path + "?file=true&offset=3"));
                (await to.PostAsync(path + "/saved", null)).EnsureSuccessStatusCode();
                var onDisk = disk.Ready(sender, fileId, true);
                if (!direct)
                {
                    Assert.True(File.Exists(onDisk));
                    var transferRef = db.Document($"photoTransfers/{fileId:D}");
                    await transferRef.UpdateAsync("sentAt", Timestamp.FromDateTime(DateTime.UtcNow.AddDays(-8)));
                    Assert.Equal(HttpStatusCode.NotFound, (await other.GetAsync(path + "?file=true&offset=0")).StatusCode);
                    var cleanup = new PhotoCleanup(disk, new PhotoRecords(db), Microsoft.Extensions.Logging.Abstractions.NullLogger<PhotoCleanup>.Instance);
                    await cleanup.Sweep(default);
                    Assert.False((await db.Document($"subscribers/9903/photoInbox/{fileId:D}").GetSnapshotAsync()).Exists);
                    var expired = await transferRef.GetSnapshotAsync();
                    Assert.Equal(1, expired.GetValue<long>("delivered"));
                    Assert.Equal(2, expired.GetValue<long>("total"));
                }
                Assert.False(File.Exists(onDisk));
            }

            // An existing private note gains an encrypted cover, never a second message.
            var note = Guid.NewGuid();
            var notes = db.Collection($"subscribers/{recipient}/savedNotes");
            await notes.Document($"{note:D}").SetAsync(new { box = "private", revision = 0, sentAt = FieldValue.ServerTimestamp });
            using var tablet = await Device(recipient, web);
            var targets = new[] { DeviceKey(linked), DeviceKey(tablet) };
            await db.Document($"deviceSets/{recipient}").SetAsync(new { ids = targets.Prepend(DeviceKey(to)).ToArray() });
            Guid CoverId(int rev) => Guid.ParseExact(Convert.ToHexString(SHA256.HashData(
                Encoding.UTF8.GetBytes($"saved-cover/v1/{recipient}/{note:D}/{rev}")))[..32], "N");
            var coverId = CoverId(0);
            var coverUrl = $"/photos/{coverId:D}";
            var uploadCover = coverUrl + $"/cover?note={note:D}&revision=0";
            var cover = new { audience = Array.Empty<long>(), cipher = "wrapped", data = "e30=" };
            Assert.False((await other.PostAsJsonAsync(uploadCover, cover)).IsSuccessStatusCode);
            Assert.False((await to.PostAsJsonAsync(uploadCover, new { audience = new[] { sender }, cipher = "wrapped", data = "e30=" })).IsSuccessStatusCode);
            Assert.False((await to.PostAsJsonAsync(uploadCover, new { audience = Array.Empty<long>(), data = "e30=" })).IsSuccessStatusCode);
            for (int attempt = 0; attempt < 2; attempt++)
                (await to.PostAsJsonAsync(uploadCover, cover)).EnsureSuccessStatusCode();
            var coverInbox = db.Document($"subscribers/{recipient}/photoInbox/{coverId:D}");
            var task = await coverInbox.GetSnapshotAsync();
            Assert.Equal(targets, task.GetValue<string[]>("devices"));
            Assert.Equal($"{note:D}", task.GetValue<string>("savedNote"));
            Assert.Single(await notes.GetSnapshotAsync());
            var getCover = coverUrl + "?link=true&offset=0";
            Assert.Equal(HttpStatusCode.NotFound, (await other.GetAsync(getCover)).StatusCode);
            Assert.Equal(HttpStatusCode.NotFound, (await to.GetAsync(getCover)).StatusCode);
            Assert.Equal("wrapped", (await linked.GetFromJsonAsync<LinkPacket>(getCover))!.Cipher);
            for (int attempt = 0; attempt < 2; attempt++)
                (await linked.PostAsync(coverUrl + "/read", null)).EnsureSuccessStatusCode();
            Assert.True(File.Exists(disk.Ready(recipient, coverId)));
            Assert.Equal(new[] { DeviceKey(tablet) }, (await coverInbox.GetSnapshotAsync()).GetValue<string[]>("devices"));
            Assert.Equal(HttpStatusCode.NotFound, (await linked.GetAsync(getCover)).StatusCode);
            Assert.Equal("wrapped", (await tablet.GetFromJsonAsync<LinkPacket>(getCover))!.Cipher);
            (await tablet.PostAsync(coverUrl + "/read", null)).EnsureSuccessStatusCode();
            Assert.False(File.Exists(disk.Ready(recipient, coverId)));
            Assert.False((await coverInbox.GetSnapshotAsync()).Exists);
            await notes.Document($"{note:D}").UpdateAsync("revision", 1);
            var editedCover = $"/photos/{CoverId(1):D}";
            (await to.PostAsJsonAsync(editedCover + $"/cover?note={note:D}&revision=1", cover)).EnsureSuccessStatusCode();
            await notes.Document($"{note:D}").UpdateAsync("revision", 2);
            Assert.Equal(HttpStatusCode.NotFound, (await linked.GetAsync(editedCover + "?link=true&offset=0")).StatusCode);
            editedCover = $"/photos/{CoverId(2):D}";
            (await to.PostAsJsonAsync(editedCover + $"/cover?note={note:D}&revision=2", cover)).EnsureSuccessStatusCode();
            await notes.Document($"{note:D}").DeleteAsync();
            Assert.Equal(HttpStatusCode.NotFound, (await linked.GetAsync(editedCover + "?link=true&offset=0")).StatusCode);
        }
        finally { await app.StopAsync(); dir.Delete(true); }
    }
}
