using Google.Api.Gax;
using System.Net;
using System.Net.Http.Json;
using Google.Cloud.Firestore;
using KitchenTable.Application;
using KitchenTable.Domain;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class NewsTests
{
    const long Admin = 100001, Alice = 100002, Bob = 100003;
    const string News = "KitchenTableNews0001";
    static FirestoreDb Database() => new FirestoreDbBuilder {
        ProjectId = "demo-news-" + Guid.NewGuid().ToString("N")[..12],
        EmulatorDetection = EmulatorDetection.EmulatorOnly
    }.Build();
    static DocumentReference Member(FirestoreDb db, long n) => db.Document($"groups/{News}/groupMembers/{n}");
    static Task Restart(FirestoreDb db) => FirebaseRegistrations.RestoreAdmission(db,
        new RegistrationAdmission(() => DateTimeOffset.UtcNow), default);
    static async Task<FirestoreDb> Seed()
    {
        var db = Database();
        foreach (var n in new[] {Admin, Alice, Bob})
            await db.Document($"deviceCredentials/{n}").SetAsync(new {number = n});
        await Restart(db);
        return db;
    }

    [Fact, Trait("Category","Unit")]
    public void Only_administrator_can_upload_into_the_news_group()
    {
        Assert.True(new PhotoTarget(null, News).Valid(Admin));
        Assert.False(new PhotoTarget(null, News).Valid(Alice));
        Assert.True(new PhotoTarget(null, "OrdinaryGroup").Valid(Alice));
    }

    [Theory, Trait("Category","Unit")]
    [InlineData("v1.0.130", false, false, true)]
    [InlineData("v1.0.131", false, true, false)]
    [InlineData("v1.0.132", true, false, false)]
    [InlineData("v1.0.132-rc1", false, false, false)]
    [InlineData("custom", false, false, false)]
    public void Only_stable_published_tags_are_news(string tag, bool draft, bool preview, bool expected)
    {
        var item = new NewsRelease(tag, DateTimeOffset.UtcNow, draft, preview);
        Assert.Equal(expected, item.Ready);
        Assert.False((item with { Published = null }).Ready);
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task Real_device_pairing_does_not_restore_an_excluded_subscriber()
    {
        var db = Database();
        string old = new('a',64), fresh = new('b',64), id = new('c',64);
        var key = Convert.ToBase64String(Enumerable.Repeat((byte)7,32).ToArray());
        await db.Document($"deviceCredentials/{old}").CreateAsync(new {number=Alice});
        await db.Document("deviceCredentials/admin").CreateAsync(new {number=Admin});
        await db.Document($"messagingKeys/{Alice}").CreateAsync(new {key});
        await Restart(db);
        await Member(db,Alice).SetAsync(new {state="excluded"});
        using var wake = new ApprovalMailWakeup();
        var service = new DeviceAccess(db, TimeProvider.System, wake);
        await service.Start(fresh,id,null,default);
        await service.Link(old,id,key,Convert.ToBase64String(new byte[80]),default);
        await service.Finish(fresh,id,key,default);
        await Restart(db);
        Assert.Equal(Alice,await FirebaseRegistrations.Identify(db,fresh,"local",default));
        Assert.Equal("excluded",(await Member(db,Alice).GetSnapshotAsync()).GetValue<string>("state"));
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task Replaying_all_news_admissions_never_links_readers_in_either_direction()
    {
        var db = await Seed();
        var group = db.Document($"groups/{News}");
        Assert.Equal(Admin, (await group.GetSnapshotAsync()).GetValue<long>("owner"));
        Assert.Equal(3, (await group.Collection("groupMembers").GetSnapshotAsync()).Count);
        for (var i = 0; i < 2; i++)
            foreach (var n in new[] {Admin, Alice, Bob})
                await GroupContactWorker.LinkAdmission(await Member(db,n).GetSnapshotAsync(),default);
        foreach (var n in new[] {Alice, Bob})
        {
            var contacts = await db.Collection($"subscribers/{n}/contacts").GetSnapshotAsync();
            Assert.Equal(Admin, Assert.Single(contacts).GetValue<long>("peer"));
        }
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task Live_worker_skips_news_even_on_restart_but_links_a_normal_group_with_the_same_title()
    {
        var db = await Seed();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(35));
        var ct = timeout.Token;
        var cursor = db.Document("system/groupContactCursor");
        async Task RunWorkerUntil(DocumentReference last)
        {
            using var worker = new GroupContactWorker(db,
                Microsoft.Extensions.Logging.Abstractions.NullLogger<GroupContactWorker>.Instance);
            await worker.StartAsync(ct);
            try
            {
                while (!(await cursor.GetSnapshotAsync(ct)).TryGetValue<DocumentReference>("member",out var row)
                       || row.Path != last.Path) await Task.Delay(100,ct);
            }
            finally { await worker.StopAsync(CancellationToken.None); }
        }
        // Make Bob the newest admission, independent of server timestamp tie-breaking.
        await Member(db,Bob).SetAsync(NewsGroup.Member(Bob));
        await RunWorkerUntil(Member(db,Bob));
        await cursor.DeleteAsync();
        await RunWorkerUntil(Member(db,Bob));
        var forward = db.Document($"subscribers/{Alice}/contacts/{Bob}");
        var reverse = db.Document($"subscribers/{Bob}/contacts/{Alice}");
        Assert.False((await forward.GetSnapshotAsync()).Exists);
        Assert.False((await reverse.GetSnapshotAsync()).Exists);
        var other = db.Document("groups/OrdinaryGroup1234567");
        await other.SetAsync(new {title="Новости",owner=Alice});
        var members = other.Collection("groupMembers");
        await members.Document($"{Alice}").SetAsync(NewsGroup.Member(Alice));
        var last = members.Document($"{Bob}");
        await last.SetAsync(NewsGroup.Member(Bob));
        await RunWorkerUntil(last);
        Assert.True((await forward.GetSnapshotAsync()).Exists);
        Assert.True((await reverse.GetSnapshotAsync()).Exists);
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task Rejoining_news_preserves_hidden_and_unrelated_contacts_and_never_creates_the_reverse()
    {
        var db = await Seed();
        var original = db.Document($"subscribers/{Alice}/contacts/{Bob}");
        await original.SetAsync(new {peer=Bob, hidden=true, groupName="old"});
        var before = await original.GetSnapshotAsync();
        var row = Member(db,Alice);
        var old = await row.GetSnapshotAsync();
        await row.SetAsync(new { state="excluded" });
        await GroupContactWorker.LinkAdmission(old,default);
        await row.SetAsync(NewsGroup.Member(Alice));
        await GroupContactWorker.LinkAdmission(await row.GetSnapshotAsync(),default);
        await GroupContactWorker.LinkAdmission(await Member(db,Bob).GetSnapshotAsync(),default);
        Assert.Equal(before.UpdateTime,(await original.GetSnapshotAsync()).UpdateTime);
        Assert.False((await db.Document($"subscribers/{Bob}/contacts/{Alice}").GetSnapshotAsync()).Exists);
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task Exclusion_survives_repeat_startup_concurrent_backfill_and_another_device()
    {
        var db = await Seed();
        var removed = Member(db,Alice);
        await removed.SetAsync(new {state="excluded"});
        var when = (await removed.GetSnapshotAsync()).UpdateTime;
        var retained = Member(db,Bob);
        await retained.UpdateAsync("readId","last");
        var prior = await retained.GetSnapshotAsync();
        await db.Document("deviceCredentials/extra").SetAsync(new {number=Alice});
        await Restart(db);
        await Restart(db);
        await db.Document("system/newsV1").DeleteAsync();
        await Task.WhenAll(Restart(db),Restart(db));
        Assert.Equal(Alice,await FirebaseRegistrations.Identify(db,"extra","local",default));
        var after = await removed.GetSnapshotAsync();
        Assert.Equal("excluded",after.GetValue<string>("state"));
        Assert.False(after.ContainsField("number"));
        Assert.Equal(when,after.UpdateTime);
        Assert.Equal(prior.UpdateTime,(await retained.GetSnapshotAsync()).UpdateTime);
        Assert.Empty(await db.CollectionGroup("groupMembers").WhereEqualTo("number",Alice).GetSnapshotAsync());
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task A_new_subscriber_joins_once_without_adding_readers_or_restoring_exclusions()
    {
        var db=await Seed();
        await Member(db,Alice).SetAsync(new {state="excluded"});
        await db.Document("system/subscriberCounter").SetAsync(new { lastNumber=Bob });
        var number=await FirebaseRegistrations.Identify(db,"new","local",default);
        var row=await Member(db,number).GetSnapshotAsync();
        Assert.Equal("active",row.GetValue<string>("state"));
        await GroupContactWorker.LinkAdmission(row,default);
        Assert.Equal(number,await FirebaseRegistrations.Identify(db,"new","local",default));
        Assert.Equal(row.UpdateTime,(await Member(db,number).GetSnapshotAsync()).UpdateTime);
        Assert.Equal("excluded",(await Member(db,Alice).GetSnapshotAsync()).GetValue<string>("state"));
        Assert.Single(await db.Collection($"subscribers/{number}/contacts").GetSnapshotAsync());
        Assert.False((await db.Document($"subscribers/{Bob}/contacts/{number}").GetSnapshotAsync()).Exists);
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task Reader_cannot_publish_attachments_links_or_start_a_call()
    {
        var db=await Seed();
        var photos=new PhotoRecords(db);
        var target=new PhotoTarget(null,News);
        Assert.False(await photos.MaySend(Alice,target,default));
        Assert.True(await photos.MaySend(Admin,target,default));
        await Assert.ThrowsAsync<PhotoFailure>(() => photos.Publish(Alice,Guid.NewGuid(),target,4,"test",default));
        await Assert.ThrowsAsync<PhotoFailure>(() => new GroupVideoStart(Guid.NewGuid(),News).Execute(db,Alice,"test",default));
        Assert.Empty(await db.Collection($"groups/{News}/messages").GetSnapshotAsync());
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task A_published_release_is_announced_once_as_admin_even_after_retry_and_deletion()
    {
        var db=await Seed();
        var published=DateTimeOffset.UtcNow.AddMinutes(1);
        Task Post() => NewsGroup.Announce(db,"v1.0.987",published,default);
        await NewsGroup.Announce(db,"v1.0.986",published.AddDays(-1),default);
        await Task.WhenAll(Post(),Post());
        var messages=db.Collection($"groups/{News}/messages");
        var post=Assert.Single(await messages.GetSnapshotAsync());
        Assert.Equal(Admin,post.GetValue<long>("sender"));
        Assert.Equal("Юра Админ",post.GetValue<string>("authorName"));
        Assert.Equal("Вышла новая версия KitchenTable 1.0.987. Обновите приложение.",post.GetValue<string>("body"));
        Assert.Equal(20,post.Id.Length);
        await post.Reference.DeleteAsync();
        await Restart(db);
        await Post();
        Assert.Empty(await messages.GetSnapshotAsync());
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task Release_push_includes_the_admin_but_not_readers_who_read_or_left_or_a_manual_author()
    {
        var db = await Seed();
        await Member(db, Bob).SetAsync(new { state = "removed" });
        await NewsGroup.Announce(db, "v1.0.140", DateTimeOffset.UtcNow.AddMinutes(1), default);
        var messages = db.Collection($"groups/{News}/messages");
        var release = Assert.Single(await messages.GetSnapshotAsync());
        Assert.True(release.GetValue<bool>("release"));
        Assert.Equal(new[] { Admin, Alice }, (await MessagePushWorker.Recipients(release, default)).Order());
        await Member(db, Admin).UpdateAsync(new Dictionary<string, object>
        {
            ["readAt"] = release.GetValue<Timestamp>("sentAt"), ["readId"] = release.Id
        });
        Assert.Equal(new[] { Alice }, await MessagePushWorker.Recipients(release, default));
        var manual = await messages.AddAsync(new
        {
            sender = Admin, body = release.GetValue<string>("body"), sentAt = FieldValue.ServerTimestamp
        });
        Assert.Equal(new[] { Alice }, await MessagePushWorker.Recipients(await manual.GetSnapshotAsync(), default));
        await NewsGroup.Announce(db, "v1.0.141", DateTimeOffset.UtcNow.AddMinutes(2), default);
        var next = (await messages.GetSnapshotAsync()).Single(m => m.Id != manual.Id && m.Id != release.Id);
        Assert.Equal(new[] { Admin, Alice }, (await MessagePushWorker.Recipients(next, default)).Order());
    }

    [Theory, Trait("Category","Unit")]
    [InlineData(false, "Вышла новая версия KitchenTable")]
    [InlineData(true, "A new version of KitchenTable is available")]
    public async Task Android_announces_a_release_in_the_news_group(bool english, string expected)
    {
        using var payload = MessagePushWorker.AndroidPayload("example", News, Timestamp.GetCurrentTimestamp(),
            TimeSpan.FromMinutes(1), english: english, release: true);
        using var json = System.Text.Json.JsonDocument.Parse(await payload.ReadAsStringAsync());
        var message = json.RootElement.GetProperty("message");
        Assert.Equal(expected, message.GetProperty("notification").GetProperty("body").GetString());
        Assert.Equal("group_message:" + News, message.GetProperty("android").GetProperty("notification").GetProperty("tag").GetString());
    }

    [Fact, Trait("Category","Unit")]
    public void Release_notes_are_separate_for_each_language()
    {
        const string notes = "## Что нового\n- Выбор языка\n\n## What's new\n- Language selection\n\nWindows x64\n- Internal";
        Assert.Equal("KitchenTable 1.0.140 is available.\n\nWhat's new\n• Language selection\n\nUpdate the app.",
            NewsGroup.Announcement("v1.0.140", notes, english: true));
        Assert.DoesNotContain("Language selection", NewsGroup.Announcement("v1.0.140", notes));
    }

    [Fact, Trait("Category","Unit")]
    public void Release_news_includes_only_unique_user_facing_changes()
    {
        var notes = "## Что нового\r\n- Аватарки.\r\n- Аватарки.\r\n- Выбор обложки.\r\n\r\nWindows x64\n## Changes\n- Internal";
        Assert.Equal("Вышла новая версия KitchenTable 1.0.133.\n\nЧто нового\n• Аватарки.\n• Выбор обложки.\n\nОбновите приложение.",
            NewsGroup.Announcement("v1.0.133", notes));
        foreach (var other in new[] { null, "", "Windows x64\n- Internal", "## Что нового\n- " + new string('x', 300) })
            Assert.Equal("Вышла новая версия KitchenTable 1.0.133. Обновите приложение.",
                NewsGroup.Announcement("v1.0.133", other));
    }

    private sealed class ReleaseFeed : HttpMessageHandler, IHttpClientFactory
    {
        public HttpClient CreateClient(string name) => new(this, disposeHandler:false);
        public Uri? Url { get; private set; }
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Url = request.RequestUri;
            var now = DateTimeOffset.UtcNow.AddMinutes(1);
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) {
                Content = JsonContent.Create(new object[] {
                    new {tag_name="v1.0.204", published_at=now, draft=true, prerelease=false},
                    new {tag_name="v1.0.203", published_at=now, draft=false, prerelease=true},
                    new {tag_name="v1.0.202", published_at=now, draft=false, prerelease=false,
                        body="## Что нового\n- Можно выбрать обложку.\n\nWindows x64"},
                    new {tag_name="v1.0.201", published_at=now.AddDays(-1), draft=false, prerelease=false}
                })
            });
        }
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task Release_worker_announces_only_a_new_stable_version_from_the_project_feed()
    {
        var db = await Seed();
        using var feed = new ReleaseFeed();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(25));
        using var worker = new ReleaseNewsWorker(db,feed,
            Microsoft.Extensions.Logging.Abstractions.NullLogger<ReleaseNewsWorker>.Instance);
        await worker.StartAsync(timeout.Token);
        var messages = db.Collection($"groups/{News}/messages");
        try
        {
            while (!(await db.Document("newsReleases/v1.0.202").GetSnapshotAsync(timeout.Token)).Exists)
                await Task.Delay(100,timeout.Token);
        }
        finally { await worker.StopAsync(CancellationToken.None); }
        Assert.Equal("api.github.com",feed.Url!.Host);
        Assert.Equal("/repos/gagarinbefree/kitchentable/releases",feed.Url.AbsolutePath);
        var post = Assert.Single(await messages.GetSnapshotAsync());
        Assert.Equal("Вышла новая версия KitchenTable 1.0.202.\n\nЧто нового\n• Можно выбрать обложку.\n\nОбновите приложение.",
            post.GetValue<string>("body"));
        Assert.Equal(Admin,post.GetValue<long>("sender"));
    }

    [Fact, Trait("Category","GroupIntegration")]
    public async Task Interrupted_bootstrap_across_pages_keeps_exclusions_and_read_cursors()
    {
        var db=Database();
        var numbers=Enumerable.Range((int)Admin,105).Select(n=>(long)n).ToArray();
        var tail=Member(db,numbers[^1]);
        await tail.SetAsync(new {state="excluded"});
        await Member(db,Alice).SetAsync(NewsGroup.Member(Alice));
        await Member(db,Alice).UpdateAsync("readId","old");
        await NewsGroup.Backfill(db,numbers,default);
        Assert.Equal("excluded",(await tail.GetSnapshotAsync()).GetValue<string>("state"));
        Assert.Equal("old",(await Member(db,Alice).GetSnapshotAsync()).GetValue<string>("readId"));
        var active=await db.Collection($"groups/{News}/groupMembers").WhereEqualTo("state","active").GetSnapshotAsync();
        Assert.Equal(104,active.Count);
        Assert.Empty(await db.CollectionGroup("contacts").GetSnapshotAsync());
    }
}
