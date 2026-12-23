using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using KitchenTable.Domain;
using Google.Apis.Auth.OAuth2;
using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public sealed class TurnAccess : IHostedService
{
    private readonly FirestoreDb database;
    private readonly RegistrationAdmission admission;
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
        admission = new RegistrationAdmission(() => DateTimeOffset.UtcNow);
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

    public Task StartAsync(CancellationToken ct) => FirebaseRegistrations.RestoreAdmission(database, admission, ct);

    public Task StopAsync(CancellationToken ct) => Task.CompletedTask;

    public void RememberDevice(string digest) => admission.RememberDevice(digest);

    public async Task<RegistrationResult> Identify(string digest, string clientAddress, CancellationToken ct)
    {
        var hash = FirebaseRegistrations.AddressHash(clientAddress);
        RegistrationResult result = default;
        await admission.Identify(digest, hash,
            async token => result = await FirebaseRegistrations.IdentifyWithQuota(database, digest, hash, token), ct);
        return result;
    }

    public Task<bool> HasVisibleContacts(long number, CancellationToken ct) =>
        FirebaseRegistrations.HasVisibleContacts(database, number, ct);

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
