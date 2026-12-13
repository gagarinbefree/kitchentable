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
            Assert.False((await db.Document($"subscribers/{recipient}/photoInbox/{id:D}").GetSnapshotAsync()).Exists);
            Assert.Equal(bytes, saved);

            var nextId = Guid.NewGuid();
            bytes = "\0\0\0\u0018ftypisom....moov....vide....mdat"u8.ToArray();
            hash = Convert.ToHexStringLower(SHA256.HashData(bytes));
            query = $"?size={bytes.Length}&peer={recipient}";
            var nextUrl = $"/photos/{nextId:D}";
            using var author = await Device(sender, android);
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
        }
        finally { await app.StopAsync(); dir.Delete(true); }
    }
}
