using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using Google.Apis.Auth.OAuth2;
using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public sealed class TurnAccess
{
    private readonly FirestoreDb database;
    private readonly IConfiguration configuration;
    private readonly GoogleCredential googleCredential;
    internal FirestoreDb Database => database;
    internal string Project => database.ProjectId;
    internal Task<string> FcmAccessToken(CancellationToken ct) =>
        googleCredential.UnderlyingCredential.GetAccessTokenForRequestAsync(null, ct);

    public TurnAccess(IConfiguration configuration)
    {
        this.configuration = configuration;
        var project = configuration["Firebase:NativeProject"];
        if (project is not ("kitchentable-1473277610-test" or "kitchentable-1473277610-prod"))
            throw new InvalidOperationException("Unexpected Firebase project.");
        var account = configuration["Firebase:ServiceAccount"] ?? throw new InvalidOperationException("Missing Firebase account.");
        var path = configuration["Firebase:PrivateKeyFile"] ?? throw new InvalidOperationException("Missing Firebase key.");
        var initializer = new ServiceAccountCredential.Initializer(account)
        {
            Scopes = ["https://www.googleapis.com/auth/datastore", "https://www.googleapis.com/auth/firebase.messaging"]
        };
        googleCredential = GoogleCredential.FromServiceAccountCredential(
            new ServiceAccountCredential(initializer.FromPrivateKey(File.ReadAllText(path))));
        database = new FirestoreDbBuilder
        {
            ProjectId = project,
            GoogleCredential = googleCredential
        }.Build();
    }

    public static string? KeyDigest(string header)
    {
        if (header.Length != 71 || !header.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase)) return null;
        try
        {
            return Convert.ToHexStringLower(SHA256.HashData(Convert.FromHexString(header.AsSpan(7))));
        }
        catch (FormatException)
        {
            return null;
        }
    }

    public async Task<long> Identify(string digest, CancellationToken ct)
    {
        var reference = database.Collection("deviceCredentials").Document(digest);
        var counter = database.Collection("system").Document("subscriberCounter");
        return await database.RunTransactionAsync(async transaction =>
        {
            var existing = await transaction.GetSnapshotAsync(reference, ct);
            if (existing.Exists) return existing.GetValue<long>("number");
            var state = await transaction.GetSnapshotAsync(counter, ct);
            if (!state.Exists) throw new InvalidOperationException("Subscriber credentials have not been migrated.");
            var number = checked(state.GetValue<long>("lastNumber") + 1);
            transaction.Update(counter, new Dictionary<string, object> { ["lastNumber"] = number });
            transaction.Create(reference, new Dictionary<string, object> { ["number"] = number });
            return number;
        }, cancellationToken: ct);
    }

    public object[] IceServers(long number)
    {
        var host = configuration["Turn:Host"];
        var secret = configuration["Turn:Secret"];
        if (string.IsNullOrWhiteSpace(host) || string.IsNullOrWhiteSpace(secret)) return [];
        var username = $"{DateTimeOffset.UtcNow.AddHours(12).ToUnixTimeSeconds()}:{number.ToString(CultureInfo.InvariantCulture)}";
        var password = Convert.ToBase64String(HMACSHA1.HashData(Encoding.UTF8.GetBytes(secret), Encoding.UTF8.GetBytes(username)));
        return [
            new { urls = new[] { $"stun:{host}" } },
            new { urls = new[] { $"turn:{host}?transport=udp", $"turn:{host}?transport=tcp" }, username, credential = password }
        ];
    }
}
