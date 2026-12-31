using System.Net;
using System.Net.Http.Headers;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public static class NewsGroup
{
    public const string Id = "KitchenTableNews0001";
    const long Admin = AdministratorContacts.Number;
    const string Name = AdministratorContacts.InitialName;
    public static bool CanPublish(string? group, long sender) => group != Id || sender == Admin;

    public static object Member(long number) => new
    {
        number, state = "active", joinedAt = FieldValue.ServerTimestamp,
        displayName = number == Admin ? Name : $"Абонент {number}"
    };

    static object Header() => new { owner = Admin, title = "Новости", news = true, createdAt = FieldValue.ServerTimestamp };

    // Called only for a newly allocated number, never on login or device linking.
    public static void Register(FirestoreDb db, Transaction tx, long number)
    {
        var group = db.Document($"groups/{Id}");
        if (number == Admin) tx.Create(group, Header());
        tx.Create(group.Collection("groupMembers").Document($"{number}"), Member(number));
    }

    public static async Task Backfill(FirestoreDb db, ICollection<long> numbers, CancellationToken ct)
    {
        if (!numbers.Contains(Admin)) return;
        var marker = db.Document("system/newsV1");
        if ((await marker.GetSnapshotAsync(ct)).Exists) return;
        var group = db.Document($"groups/{Id}");
        await db.RunTransactionAsync(async tx =>
        {
            var header = await tx.GetSnapshotAsync(group, ct);
            if (!header.Exists) tx.Create(group, Header());
            else if (!header.TryGetValue<bool>("news", out var news) || !news || header.GetValue<long>("owner") != Admin)
                throw new InvalidOperationException("Reserved news group ID is already in use.");
        }, cancellationToken:ct);
        foreach (var page in numbers.Distinct().Chunk(100))
        {
            await db.RunTransactionAsync(async tx =>
            {
                var members = group.Collection("groupMembers");
                var rows = await tx.GetAllSnapshotsAsync(page.Select(n => members.Document($"{n}")), cancellationToken:ct);
                // Exclusions are durable documents without number or joinedAt. Never
                // overwrite them, or the read cursor of an existing subscriber.
                foreach (var row in rows.Where(row => !row.Exists))
                    tx.Create(row.Reference, Member(long.Parse(row.Id)));
            }, cancellationToken:ct);
        }
        await marker.SetAsync(new { completedAt = FieldValue.ServerTimestamp }, cancellationToken:ct);
    }

    public static bool StableTag(string? tag) => tag is { Length: <= 32 }
        && Regex.IsMatch(tag, @"\Av[0-9]+\.[0-9]+\.[0-9]+\z");

    public static string Announcement(string tag, string? notes, bool english = false)
    {
        var title = english ? $"KitchenTable {tag[1..]} is available." : $"Вышла новая версия KitchenTable {tag[1..]}.";
        var prompt = english ? "Update the app." : "Обновите приложение.";
        var heading = english ? "What's new" : "Что нового";
        // Only the leading list written by our release job belongs in the chat.
        // The remainder includes Windows setup and GitHub-generated notes.
        using var lines = new StringReader(notes ?? "");
        var changes = new List<string>();
        var first = lines.ReadLine();
        if (english && first == "## Что нового")
        {
            while (lines.ReadLine() is { } line && line.StartsWith("- ", StringComparison.Ordinal)) { }
            first = lines.ReadLine();
        }
        if (first == "## " + heading)
        {
            while (changes.Count < 7 && lines.ReadLine() is { } line && line.StartsWith("- ", StringComparison.Ordinal))
            {
                var change = line[2..].Trim();
                if (change.Length is > 0 and <= 240 && !changes.Contains(change))
                    changes.Add(change);
            }
        }
        return changes.Count == 0 ? $"{title} {prompt}"
            : $"{title}\n\n{heading}\n• {string.Join("\n• ", changes)}\n\n{prompt}";
    }

    public static Task Announce(FirestoreDb db, string tag, DateTimeOffset published, CancellationToken ct, string? notes = null)
    {
        if (!StableTag(tag)) throw new ArgumentException("Expected a stable version tag", nameof(tag));
        var group = db.Document($"groups/{Id}");
        var marker = db.Document($"newsReleases/{tag}");
        return db.RunTransactionAsync(async tx =>
        {
            if ((await tx.GetSnapshotAsync(marker,ct)).Exists) return;
            var header = await tx.GetSnapshotAsync(group,ct);
            if (!header.Exists || header.GetValue<long>("owner") != Admin || !header.GetValue<bool>("news") ||
                published < header.GetValue<Timestamp>("createdAt").ToDateTimeOffset()) return;
            var post = group.Collection("messages").Document();
            tx.Create(post, new
            {
                sender = Admin, authorName = Name, sentAt = FieldValue.ServerTimestamp,
                release = true, body = Announcement(tag, notes),
                bodyEn = Announcement(tag, notes, english: true)
            });
            // Keep the marker after an admin deletes the post.
            tx.Create(marker, new { message = post.Id, publishedAt = Timestamp.FromDateTimeOffset(published) });
        }, cancellationToken:ct);
    }
}

public sealed record NewsRelease(
    [property:JsonPropertyName("tag_name")] string Tag,
    [property:JsonPropertyName("published_at")] DateTimeOffset? Published,
    bool Draft, bool Prerelease, string? Body = null)
{
    public bool Ready => !Draft && !Prerelease && Published.HasValue && NewsGroup.StableTag(Tag);
}

// Read published releases, not commits, tags, or successful intermediate builds.
// No GitHub token or externally writable webhook is required.
public sealed class ReleaseNewsWorker(FirestoreDb db, IHttpClientFactory clients, ILogger<ReleaseNewsWorker> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        EntityTagHeaderValue? etag = null;
        while (!ct.IsCancellationRequested)
        {
            try
            {
                using var client = clients.CreateClient("news-releases");
                using var request = new HttpRequestMessage(HttpMethod.Get,
                    "https://api.github.com/repos/gagarinbefree/kitchentable/releases?per_page=100");
                request.Headers.UserAgent.ParseAdd("KitchenTable-News/1.0");
                if (etag != null) request.Headers.IfNoneMatch.Add(etag);
                using var response = await client.SendAsync(request, ct);
                if (response.StatusCode != HttpStatusCode.NotModified)
                {
                    response.EnsureSuccessStatusCode();
                    var releases = await response.Content.ReadFromJsonAsync<NewsRelease[]>(ct);
                    var group = await db.Document($"groups/{NewsGroup.Id}").GetSnapshotAsync(ct);
                    if (group.Exists && releases != null)
                    {
                        var since = group.GetValue<Timestamp>("createdAt").ToDateTimeOffset();
                        foreach (var item in releases.Where(r => r.Ready && r.Published >= since).OrderBy(r => r.Published))
                            await NewsGroup.Announce(db, item.Tag, item.Published!.Value, ct, item.Body);
                        etag = response.Headers.ETag;
                    }
                }
            }
            catch (Exception error) when (!ct.IsCancellationRequested)
            {
                logger.LogWarning("Release announcements will retry ({Type}).", error.GetType().Name);
            }
            await Task.Delay(TimeSpan.FromMinutes(3), ct);
        }
    }
}
