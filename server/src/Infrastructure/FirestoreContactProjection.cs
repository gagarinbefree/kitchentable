using System.Globalization;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using Google.Apis.Auth.OAuth2;
using Microsoft.EntityFrameworkCore;

namespace KitchenTable.Infrastructure;

public sealed class FirestoreContactProjection : IDisposable
{
    private readonly IDbContextFactory<ChatDbContext> contexts;
    private readonly IHttpClientFactory clients;
    private readonly string? project;
    private readonly ServiceAccountCredential? credential;
    private readonly SemaphoreSlim gate = new(1, 1);
    private readonly Dictionary<long, Dictionary<long, bool>> published = new();
    private readonly Dictionary<long, long> historyCheckpoints = new();

    public FirestoreContactProjection(IDbContextFactory<ChatDbContext> contexts,
        IHttpClientFactory clients, IConfiguration config)
    {
        this.contexts = contexts;
        this.clients = clients;
        project = config["Firebase:ContactsProject"];
        if (string.IsNullOrWhiteSpace(project)) return;
        if (project != "kitchentable-1473277610-test")
            throw new InvalidOperationException("The contact projection is configured for the test project only.");
        var account = config["Firebase:ServiceAccount"] ?? throw new InvalidOperationException("Missing Firebase account.");
        var path = config["Firebase:PrivateKeyFile"] ?? throw new InvalidOperationException("Missing Firebase key.");
        var initializer = new ServiceAccountCredential.Initializer(account)
        {
            Scopes = ["https://www.googleapis.com/auth/datastore"]
        };
        credential = new ServiceAccountCredential(initializer.FromPrivateKey(File.ReadAllText(path)));
    }

    public async Task Sync(long owner, CancellationToken ct)
    {
        if (credential is null) return;
        await gate.WaitAsync(ct);
        try
        {
            await using var db = await contexts.CreateDbContextAsync(ct);
            var contacts = await db.Contacts.AsNoTracking()
                .Where(c => c.FirstNumber == owner || c.SecondNumber == owner).ToListAsync(ct);
            var current = contacts.SelectMany(ContactExport.Entries).Where(x => x.Owner == owner)
                .ToDictionary(x => x.Peer, x => x.Hidden);
            var previous = published.GetValueOrDefault(owner) ?? new Dictionary<long, bool>();
            var changes = ContactProjection.Changes(previous, current);
            if (changes.Count == 0) return;
            var accessToken = await credential.GetAccessTokenForRequestAsync(cancellationToken: ct);
            var prefix = $"projects/{project}/databases/(default)/documents";
            using var http = clients.CreateClient();
            http.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
            foreach (var batch in changes.Chunk(400))
            {
                var writes = batch.Select(row => new
                {
                    update = new
                    {
                        name = $"{prefix}/subscribers/{owner.ToString(CultureInfo.InvariantCulture)}/contacts/{row.Key.ToString(CultureInfo.InvariantCulture)}",
                        fields = new
                        {
                            peer = new { integerValue = row.Key.ToString(CultureInfo.InvariantCulture) },
                            hidden = new { booleanValue = row.Value }
                        }
                    }
                }).ToArray();
                using var response = await http.PostAsJsonAsync(
                    $"https://firestore.googleapis.com/v1/projects/{project}/databases/(default)/documents:commit",
                    new { writes }, ct);
                response.EnsureSuccessStatusCode();
            }
            published[owner] = current;
        }
        finally
        {
            gate.Release();
        }
    }

    public async Task SyncHistory(long owner, CancellationToken ct)
    {
        if (credential is null) return;
        await gate.WaitAsync(ct);
        try
        {
            await using var db = await contexts.CreateDbContextAsync(ct);
            var checkpoint = historyCheckpoints.GetValueOrDefault(owner);
            var messages = await db.Messages.AsNoTracking()
                .Where(m => (m.Sender == owner || m.Recipient == owner) && m.Id > checkpoint)
                .OrderBy(m => m.Id).Take(200).ToListAsync(ct);
            if (messages.Count == 0) return;
            var accessToken = await credential.GetAccessTokenForRequestAsync(cancellationToken: ct);
            using var http = clients.CreateClient();
            http.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
            var prefix = $"projects/{project}/databases/(default)/documents";
            var writes = messages.Select(message => new
            {
                update = new
                {
                    name = $"{prefix}/subscribers/{owner.ToString(CultureInfo.InvariantCulture)}/messages/{message.Id.ToString("D20", CultureInfo.InvariantCulture)}",
                    fields = new
                    {
                        id = new { integerValue = message.Id.ToString(CultureInfo.InvariantCulture) },
                        sender = new { integerValue = message.Sender.ToString(CultureInfo.InvariantCulture) },
                        recipient = new { integerValue = message.Recipient.ToString(CultureInfo.InvariantCulture) },
                        body = new { stringValue = message.Body },
                        token = new { stringValue = message.Token.ToString("D") },
                        sentAt = new { timestampValue = message.SentAt.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture) }
                    }
                }
            }).ToArray();
            using var response = await http.PostAsJsonAsync(
                $"https://firestore.googleapis.com/v1/projects/{project}/databases/(default)/documents:commit",
                new { writes }, ct);
            response.EnsureSuccessStatusCode();
            historyCheckpoints[owner] = messages[^1].Id;
        }
        finally
        {
            gate.Release();
        }
    }

    public void Dispose() => gate.Dispose();
}
