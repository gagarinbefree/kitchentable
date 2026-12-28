using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using KitchenTable.Infrastructure;
using MediatR;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.IdentityModel.Tokens;
using System.Net;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Xunit;

namespace KitchenTable.Tests;

public class ContactApprovalIntegrationTests
{
    [Fact, Trait("Category", "ApprovalIntegration")]
    public async Task Http_review_requires_admin_device_and_works_without_email_configuration()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-approval-http", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        using var signing = RSA.Create(2048);
        var pub = signing.ExportParameters(false);
        using var keys = new AppCheckTests.Keys(JsonSerializer.Serialize(new { keys = new[] { new {
            kty = "RSA", kid = "test", alg = "RS256", use = "sig",
            n = Base64UrlEncoder.Encode(pub.Modulus!), e = Base64UrlEncoder.Encode(pub.Exponent!) } } }));
        var builder = WebApplication.CreateBuilder();
        builder.WebHost.UseUrls("http://127.0.0.1:0");
        builder.Configuration["Firebase:NativeProject"] = "kitchentable-1473277610-test";
        builder.Configuration["Approval:SmtpHost"] = "";
        builder.AddContactApprovals();
        builder.Services.AddSingleton(db);
        builder.Services.AddSingleton<DeviceAccess>();
        builder.Services.AddSingleton<AppCheck>();
        builder.Services.AddSingleton<IHttpClientFactory>(keys);
        builder.Services.AddCors(o => o.AddPolicy("pages", p => p.WithOrigins("https://gagarinbefree.github.io").AllowAnyHeader().AllowAnyMethod()));
        await using var app = builder.Build();
        app.UseCors();
        app.MapContactApprovals();
        await app.StartAsync();
        try
        {
            using var client = new HttpClient { BaseAddress = new Uri(app.Urls.Single()) };
            foreach (var number in new[] { 100001, 100002, 100003 })
            {
                var digest = TurnAccess.KeyDigest("Bearer " + number.ToString("x64"));
                await db.Document($"deviceCredentials/{digest}").CreateAsync(new { number });
            }
            client.DefaultRequestHeaders.Authorization = new("Bearer", 100002.ToString("x64"));
            var input = new { number = 100003 };
            Assert.Equal(HttpStatusCode.Unauthorized, (await client.PostAsJsonAsync("/contacts/requests", input)).StatusCode);
            var prefix = Base64UrlEncoder.Encode("""{"alg":"RS256","typ":"JWT","kid":"test"}""") + "." +
                Base64UrlEncoder.Encode(JsonSerializer.Serialize(new {
                    iss = "https://firebaseappcheck.googleapis.com/795711864884", aud = new[] { "projects/795711864884" },
                    sub = "1:795711864884:web:28aa05472b65946e47ca61", exp = DateTimeOffset.UtcNow.AddMinutes(5).ToUnixTimeSeconds() }));
            client.DefaultRequestHeaders.Add("X-Firebase-AppCheck", prefix + "." + Base64UrlEncoder.Encode(
                signing.SignData(Encoding.ASCII.GetBytes(prefix), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1)));
            var request = await client.PostAsJsonAsync("/contacts/requests", input);
            var view = await request.EnsureSuccessStatusCode().Content.ReadFromJsonAsync<ApprovalView>();
            var decision = new { id = view!.Id, action = "approve" };
            Assert.Equal(HttpStatusCode.Gone, (await client.PostAsJsonAsync("/contacts/decision",
                new { decision.id, decision.action, secret = new string('a',64), credential = "old", device = false })).StatusCode);
            Assert.Equal(HttpStatusCode.Forbidden, (await client.PostAsJsonAsync("/contacts/resolve", decision)).StatusCode);
            client.DefaultRequestHeaders.Authorization = new("Bearer", 100001.ToString("x64"));
            Assert.Equal(HttpStatusCode.OK, (await client.PostAsJsonAsync("/contacts/resolve", decision)).StatusCode);
            Assert.Equal(HttpStatusCode.Gone, (await client.PostAsJsonAsync("/contacts/resolve", decision)).StatusCode);
            Assert.Equal(2, (await db.Collection("approvalMail").GetSnapshotAsync()).Count);
        }
        finally { await app.StopAsync(); }
    }

    [Fact, Trait("Category", "ApprovalIntegration")]
    public async Task Migration_only_carries_over_live_requests_once_and_drops_the_old_link()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-approval-upgrade", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var now = DateTime.UtcNow;
        var requests = db.Collection("contactApprovals");
        foreach (var (id, status, minutes) in new[] { ("old","pending",-1), ("done","rejected",2), ("live","pending",5) })
            await requests.Document(id).SetAsync(new { status, expiresAt = Timestamp.FromDateTime(now.AddMinutes(minutes)),
                scanner = 100002L, owner = 100003L, secretHash = new byte[32] });
        var view = db.Document("subscribers/100002/approval/current");
        await view.SetAsync(new { id = "live", status = "pending", peer = 100003L });
        await db.Document("approvalMail/live").SetAsync(new { secret = "old" });
        using var wake = new ApprovalMailWakeup();
        var service = new FirestoreApprovals(db, TimeProvider.System, wake);
        await service.UpgradePending(default);
        await service.UpgradePending(default);
        var card = Assert.Single((await db.Collection("subscribers/100001/messages").GetSnapshotAsync()).Documents);
        Assert.Equal("live", card.GetValue<string>("approvalId"));
        Assert.False((await requests.Document("live").GetSnapshotAsync()).ContainsField("secretHash"));
        Assert.False((await db.Document("approvalMail/live").GetSnapshotAsync()).ContainsField("secret"));
        var deadline = (await view.GetSnapshotAsync()).GetValue<Timestamp>("expiresAt");
        Assert.Equal(card.GetValue<Timestamp>("expiresAt"), deadline);
        Assert.True(deadline.ToDateTime() > now.AddHours(23));
    }

    [Fact, Trait("Category", "ApprovalIntegration")]
    public async Task Two_devices_racing_to_decide_close_only_one_card()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-approval-race", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        foreach (var device in new[] { "phone", "pc" })
            await db.Document($"deviceCredentials/{device}").SetAsync(new { number = 100001L });
        await db.Document("deviceCredentials/peer").SetAsync(new { number = 100003L });
        using var wake = new ApprovalMailWakeup();
        var service = new FirestoreApprovals(db, TimeProvider.System, wake);
        await service.Handle(new SubmitApproval(100002, "race", 100003), default);
        async Task<string> Decide(string device, bool approve)
        {
            try { return await service.Handle(new DecideApproval("race", device, approve), default); }
            catch (ApprovalFailure e) when (e.Status == 410) { return "closed"; }
        }
        var decisions = await Task.WhenAll(Decide("phone", true), Decide("pc", false));
        var winner = Assert.Single(decisions, x => x != "closed");
        var card = Assert.Single((await db.Collection("subscribers/100001/messages").GetSnapshotAsync()).Documents);
        Assert.Equal(winner, card.GetValue<string>("status"));
        Assert.Equal(winner == "approved", (await db.Document("approvalMail/race-added").GetSnapshotAsync()).Exists);
        Assert.Equal(winner == "approved", (await db.Document("subscribers/100002/contacts/100003").GetSnapshotAsync()).Exists);
        Assert.Equal(winner == "approved", (await db.Document("subscribers/100003/contacts/100002").GetSnapshotAsync()).Exists);
    }

    [Fact, Trait("Category", "RealApprovalIntegration")]
    public async Task Test_project_accepts_the_android_approval_request()
    {
        var id = Environment.GetEnvironmentVariable("KT_TEST_APPROVAL_ID") ?? throw new InvalidOperationException();
        var initializer = new Google.Apis.Auth.OAuth2.ServiceAccountCredential.Initializer(
            "subscriber-auth@kitchentable-1473277610-test.iam.gserviceaccount.com")
        {
            Scopes = ["https://www.googleapis.com/auth/datastore"]
        };
        var credential = Google.Apis.Auth.OAuth2.GoogleCredential.FromServiceAccountCredential(
            new Google.Apis.Auth.OAuth2.ServiceAccountCredential(initializer.FromPrivateKey(
                await File.ReadAllTextAsync("/run/secrets/firebase-test.pem"))));
        var db = new FirestoreDbBuilder { ProjectId = "kitchentable-1473277610-test", GoogleCredential = credential }.Build();
        var admin = Assert.Single((await db.Collection("deviceCredentials").WhereEqualTo("number", 100001L).Limit(1).GetSnapshotAsync()).Documents);
        using var wakeup = new ApprovalMailWakeup();
        var handler = new FirestoreApprovals(db, TimeProvider.System, wakeup);
        Assert.Equal("approved", await handler.Handle(new DecideApproval(id, admin.Id, true), CancellationToken.None));
    }

    [Fact, Trait("Category", "ApprovalIntegration")]
    public async Task Worker_recovers_queued_jobs_on_startup_and_wakes_after_a_new_scan()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable-mail", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var builder = WebApplication.CreateBuilder();
        builder.Configuration["Approval:SmtpHost"] = "127.0.0.1";
        builder.Configuration["Approval:SmtpPort"] = "1";
        builder.Configuration["Approval:SmtpUser"] = "";
        builder.AddContactApprovals();
        builder.Services.AddSingleton(db);
        await using var provider = builder.Services.BuildServiceProvider();
        var worker = provider.GetServices<IHostedService>().OfType<ApprovalMail>().Single();
        var sender = provider.GetRequiredService<ISender>();
        var token = CancellationToken.None;

        // Expired jobs allow startup recovery to be observed without sending email.
        var mail = db.Collection("approvalMail");
        var expired = Enumerable.Range(0, 12).Select(i => mail.Document($"expired-{i}")).ToArray();
        var batch = db.StartBatch();
        var yesterday = Timestamp.FromDateTime(DateTime.UtcNow.AddDays(-1));
        foreach (var item in expired)
            batch.Set(item, new { due = yesterday, expiresAt = yesterday });
        await batch.CommitAsync();

        const long owner = 310001, scanner = 310002;
        var digest = new string('e', 64);
        await db.Document($"contactInvites/{digest}").SetAsync(new { owner, claimedBy = 0, createdAt = Timestamp.GetCurrentTimestamp() });
        await db.Document($"contactInviteOwners/{owner}").SetAsync(new { digest });

        await worker.StartAsync(token);
        try
        {
            await WaitUntil(async () => (await db.GetAllSnapshotsAsync(expired)).All(d => !d.Exists));
            await sender.Send(new SubmitApproval(scanner, digest), token);
            // A loopback SMTP failure leaves the job leased for retry.
            await WaitUntil(async () => (await mail.Document(digest).GetSnapshotAsync())
                .GetValue<Timestamp>("due").ToDateTime() > DateTime.UtcNow);
        }
        finally
        {
            await worker.StopAsync(token);
        }
    }

    private static async Task WaitUntil(Func<Task<bool>> condition)
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(6));
        while (!await condition().WaitAsync(deadline.Token))
            await Task.Delay(50, deadline.Token);
    }

    private sealed class FixedClock(DateTimeOffset now) : TimeProvider
    {
        public override DateTimeOffset GetUtcNow() => now;
    }

    [Fact, Trait("Category", "ApprovalIntegration")]
    public async Task Rejected_and_expired_requests_never_create_contacts()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-approval-expiry", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var start = DateTimeOffset.UtcNow;
        foreach (var expired in new[] { false, true })
        {
            var scanner = expired ? 220001L : 220003L;
            var owner = expired ? 220002L : 220004L;
            var digest = new string(expired ? 'c' : 'd', 64);
            await db.Document($"contactInvites/{digest}").SetAsync(new Dictionary<string, object> {
                ["owner"] = owner, ["claimedBy"] = 0, ["createdAt"] = Timestamp.FromDateTimeOffset(start)
            });
            await db.Document($"contactInviteOwners/{owner}").SetAsync(new Dictionary<string, object> { ["digest"] = digest });
            using var wakeup = new ApprovalMailWakeup();
            var handler = new FirestoreApprovals(db, new FixedClock(start), wakeup);
            var request = await handler.Handle(new SubmitApproval(scanner, digest), CancellationToken.None);
            const string adminDigest = "admin-device";
            await db.Document("deviceCredentials/admin-device").SetAsync(new { number = 100001 });
            Assert.Equal(24, (request.ExpiresAt - start.UtcDateTime).TotalHours, 6);
            if (expired)
            {
                var late = new FirestoreApprovals(db, new FixedClock(new DateTimeOffset(request.ExpiresAt).AddMinutes(0)), wakeup);
                await Assert.ThrowsAsync<ApprovalFailure>(() => late.Handle(new DecideApproval(digest, adminDigest, true), CancellationToken.None));
            }
            else
            {
                Assert.Equal("rejected", await handler.Handle(new DecideApproval(digest, adminDigest, false), CancellationToken.None));
                Assert.Equal("rejected", (await db.Document($"subscribers/{scanner}/approval/current").GetSnapshotAsync()).GetValue<string>("status"));
            }
            Assert.False((await db.Document($"subscribers/{scanner}/contacts/{owner}").GetSnapshotAsync()).Exists);
            Assert.False((await db.Document($"subscribers/{owner}/contacts/{scanner}").GetSnapshotAsync()).Exists);
        }
    }

    [Fact, Trait("Category", "ApprovalIntegration")]
    public async Task Scanning_is_idempotent_and_decision_creates_both_contacts_atomically()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-approval-scan", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
        var scanner = 110001L;
        var owner = 110002L;
        var digest = new string('b', 64);
        await db.Document($"contactInvites/{digest}").SetAsync(new Dictionary<string, object> {
            ["owner"] = owner, ["claimedBy"] = 0, ["createdAt"] = Timestamp.GetCurrentTimestamp()
        });
        await db.Document($"contactInviteOwners/{owner}").SetAsync(new Dictionary<string, object> { ["digest"] = digest });
        using var wakeup = new ApprovalMailWakeup();
        var handler = new FirestoreApprovals(db, TimeProvider.System, wakeup);
        var first = await handler.Handle(new SubmitApproval(scanner, digest), CancellationToken.None);
        Assert.True(await wakeup.WaitAsync(TimeSpan.Zero, CancellationToken.None));
        var second = await handler.Handle(new SubmitApproval(scanner, digest), CancellationToken.None);
        Assert.Equal(first, second);
        Assert.False(await wakeup.WaitAsync(TimeSpan.Zero, CancellationToken.None));
        Assert.False((await db.Document($"subscribers/{scanner}/contacts/{owner}").GetSnapshotAsync()).Exists);
        Assert.False((await db.Document($"subscribers/{owner}/contacts/{scanner}").GetSnapshotAsync()).Exists);
        await Assert.ThrowsAsync<ApprovalFailure>(() => handler.Handle(new SubmitApproval(110003, digest), CancellationToken.None));
        var mail = await db.Document($"approvalMail/{digest}").GetSnapshotAsync();
        Assert.False(mail.ContainsField("secret"));
        const string adminDigest = "admin-device";
        await db.Document("deviceCredentials/admin-device").SetAsync(new { number = 100001 });
        await db.Document("deviceCredentials/scanner").SetAsync(new { number = scanner });
        var card = Assert.Single((await db.Collection("subscribers/100001/messages").WhereEqualTo("approvalId",digest).GetSnapshotAsync()).Documents);
        Assert.Equal(scanner, card.GetValue<long>("sender"));
        Assert.Equal(owner, card.GetValue<long>("target"));
        Assert.False((await db.Document($"subscribers/{scanner}/messages/{card.Id}").GetSnapshotAsync()).Exists);
        await Assert.ThrowsAsync<ApprovalFailure>(() => handler.Handle(new DecideApproval(digest, "scanner", true), default));
        await Assert.ThrowsAsync<ApprovalFailure>(() => handler.Handle(new DecideApproval(digest, new string('a', 64), true), CancellationToken.None));
        Assert.Equal("approved", await handler.Handle(new DecideApproval(digest, adminDigest, true), CancellationToken.None));
        Assert.Equal("approved", (await card.Reference.GetSnapshotAsync()).GetValue<string>("status"));
        Assert.True((await mail.Reference.GetSnapshotAsync()).Exists);
        var added = await db.Document($"approvalMail/{digest}-added").GetSnapshotAsync();
        Assert.Equal("added", added.GetValue<string>("kind"));
        Assert.False(added.ContainsField("secret"));
        Assert.True((await db.Document($"subscribers/{scanner}/contacts/{owner}").GetSnapshotAsync()).Exists);
        Assert.True((await db.Document($"subscribers/{owner}/contacts/{scanner}").GetSnapshotAsync()).Exists);
        Assert.Equal("approved", (await db.Document($"subscribers/{scanner}/approval/current").GetSnapshotAsync()).GetValue<string>("status"));
        await Assert.ThrowsAsync<ApprovalFailure>(() => handler.Handle(new DecideApproval(digest, adminDigest, false), CancellationToken.None));
    }
}
