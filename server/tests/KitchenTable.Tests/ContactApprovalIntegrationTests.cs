using Google.Api.Gax;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using KitchenTable.Infrastructure;
using MediatR;
using Microsoft.AspNetCore.Builder;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Xunit;

namespace KitchenTable.Tests;

public class ContactApprovalIntegrationTests
{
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
        var mail = await db.Document($"approvalMail/{id}").GetSnapshotAsync();
        Assert.True(mail.Exists);
        var secret = mail.GetValue<string>("secret");
        using var wakeup = new ApprovalMailWakeup();
        var handler = new FirestoreApprovals(db, TimeProvider.System, wakeup);
        Assert.Equal("approved", await handler.Handle(new DecideApproval(id, secret, true), CancellationToken.None));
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
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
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
            var secret = (await db.Document($"approvalMail/{digest}").GetSnapshotAsync()).GetValue<string>("secret");
            if (expired)
            {
                var late = new FirestoreApprovals(db, new FixedClock(new DateTimeOffset(request.ExpiresAt).AddMinutes(0)), wakeup);
                await Assert.ThrowsAsync<ApprovalFailure>(() => late.Handle(new DecideApproval(digest, secret, true), CancellationToken.None));
            }
            else
            {
                Assert.Equal("rejected", await handler.Handle(new DecideApproval(digest, secret, false), CancellationToken.None));
                Assert.Equal("rejected", (await db.Document($"subscribers/{scanner}/approval/current").GetSnapshotAsync()).GetValue<string>("status"));
            }
            Assert.False((await db.Document($"subscribers/{scanner}/contacts/{owner}").GetSnapshotAsync()).Exists);
            Assert.False((await db.Document($"subscribers/{owner}/contacts/{scanner}").GetSnapshotAsync()).Exists);
        }
    }

    [Fact, Trait("Category", "ApprovalIntegration")]
    public async Task Scanning_is_idempotent_and_decision_creates_both_contacts_atomically()
    {
        var db = new FirestoreDbBuilder { ProjectId = "demo-kitchentable", EmulatorDetection = EmulatorDetection.EmulatorOnly }.Build();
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
        var secret = mail.GetValue<string>("secret");
        await Assert.ThrowsAsync<ApprovalFailure>(() => handler.Handle(new DecideApproval(digest, new string('a', 64), true), CancellationToken.None));
        Assert.Equal("approved", await handler.Handle(new DecideApproval(digest, secret, true), CancellationToken.None));
        Assert.True((await db.Document($"subscribers/{scanner}/contacts/{owner}").GetSnapshotAsync()).Exists);
        Assert.True((await db.Document($"subscribers/{owner}/contacts/{scanner}").GetSnapshotAsync()).Exists);
        Assert.Equal("approved", (await db.Document($"subscribers/{scanner}/approval/current").GetSnapshotAsync()).GetValue<string>("status"));
        await Assert.ThrowsAsync<ApprovalFailure>(() => handler.Handle(new DecideApproval(digest, secret, false), CancellationToken.None));
    }
}
