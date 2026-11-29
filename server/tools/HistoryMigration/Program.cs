using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using KitchenTable.Infrastructure;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;

var project = Environment.GetEnvironmentVariable("FIREBASE_PROJECT_ID") ?? "kitchentable-1473277610-test";
if (project is not ("kitchentable-1473277610-test" or "kitchentable-1473277610-prod"))
    throw new InvalidOperationException("Unexpected Firebase project.");
var connection = Environment.GetEnvironmentVariable("ConnectionStrings__Chat")
    ?? throw new InvalidOperationException("Set ConnectionStrings__Chat.");
if (args.Contains("--probe", StringComparer.Ordinal))
{
    var configuration = new ConfigurationBuilder().AddEnvironmentVariables().Build();
    var store = new FirestoreNativeStore(configuration);
    await store.List(long.MaxValue, CancellationToken.None);
    Console.WriteLine("Firestore native connection succeeded.");
    return;
}
var options = new DbContextOptionsBuilder<ChatDbContext>().UseNpgsql(connection).Options;
await using var db = new ChatDbContext(options);
if (args.Contains("--count", StringComparer.Ordinal))
{
    Console.WriteLine($"Messages: {await db.Messages.LongCountAsync()}; contact pairs: {await db.Contacts.LongCountAsync()}.");
    return;
}
var token = await Console.In.ReadLineAsync();
if (string.IsNullOrWhiteSpace(token))
    throw new InvalidOperationException("Supply a short-lived Google access token on standard input.");

using var http = new HttpClient
{
    BaseAddress = new Uri($"https://firestore.googleapis.com/v1/projects/{project}/databases/(default)/documents/")
};
http.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", token);
http.DefaultRequestHeaders.Add("X-Goog-User-Project", project);
var created = 0;
var existing = 0;
await foreach (var message in db.Messages.AsNoTracking().OrderBy(m => m.Id).AsAsyncEnumerable())
{
    foreach (var entry in HistoryExport.Entries(message))
    {
        var owner = entry.Owner.ToString(CultureInfo.InvariantCulture);
        var collection = $"subscribers/{owner}/messages";
        var id = message.Id.ToString(CultureInfo.InvariantCulture);
        var sender = message.Sender.ToString(CultureInfo.InvariantCulture);
        var recipient = message.Recipient.ToString(CultureInfo.InvariantCulture);
        var sentAt = message.SentAt.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture);
        var document = new
        {
            fields = new
            {
                id = new { integerValue = id },
                sender = new { integerValue = sender },
                recipient = new { integerValue = recipient },
                body = new { stringValue = message.Body },
                token = new { stringValue = message.Token.ToString("D") },
                sentAt = new { timestampValue = sentAt }
            }
        };
        using var response = await http.PostAsJsonAsync($"{collection}?documentId={entry.DocumentId}", document);
        if (response.StatusCode == HttpStatusCode.Conflict)
        {
            using var current = await http.GetFromJsonAsync<JsonDocument>($"{collection}/{entry.DocumentId}")
                ?? throw new InvalidOperationException("Existing message is missing.");
            var fields = current.RootElement.GetProperty("fields");
            if (fields.GetProperty("id").GetProperty("integerValue").GetString() != id ||
                fields.GetProperty("sender").GetProperty("integerValue").GetString() != sender ||
                fields.GetProperty("recipient").GetProperty("integerValue").GetString() != recipient ||
                fields.GetProperty("body").GetProperty("stringValue").GetString() != message.Body ||
                fields.GetProperty("token").GetProperty("stringValue").GetString() != message.Token.ToString("D") ||
                fields.GetProperty("sentAt").GetProperty("timestampValue").GetDateTimeOffset() != message.SentAt)
                throw new InvalidOperationException($"Message {owner}/{entry.DocumentId} differs; no data was overwritten.");
            existing++;
        }
        else
        {
            response.EnsureSuccessStatusCode();
            created++;
        }
    }
    var senderId = message.Sender.ToString(CultureInfo.InvariantCulture);
    var requestId = message.Token.ToString("D");
    var requests = $"subscribers/{senderId}/sent";
    var request = new
    {
        fields = new
        {
            id = new { integerValue = message.Id.ToString(CultureInfo.InvariantCulture) },
            recipient = new { integerValue = message.Recipient.ToString(CultureInfo.InvariantCulture) },
            body = new { stringValue = message.Body }
        }
    };
    using var savedRequest = await http.PostAsJsonAsync($"{requests}?documentId={requestId}", request);
    if (savedRequest.StatusCode == HttpStatusCode.Conflict)
    {
        using var current = await http.GetFromJsonAsync<JsonDocument>($"{requests}/{requestId}")
            ?? throw new InvalidOperationException("Existing retry record is missing.");
        var fields = current.RootElement.GetProperty("fields");
        if (fields.GetProperty("id").GetProperty("integerValue").GetString() != message.Id.ToString(CultureInfo.InvariantCulture) ||
            fields.GetProperty("recipient").GetProperty("integerValue").GetString() != message.Recipient.ToString(CultureInfo.InvariantCulture) ||
            fields.GetProperty("body").GetProperty("stringValue").GetString() != message.Body)
            throw new InvalidOperationException($"Retry record {senderId}/{requestId} differs; no data was overwritten.");
    }
    else savedRequest.EnsureSuccessStatusCode();
}
var lastId = await db.Messages.MaxAsync(message => (long?)message.Id) ?? 0;
var counter = new { fields = new { lastId = new { integerValue = lastId.ToString(CultureInfo.InvariantCulture) } } };
using var counterResponse = await http.PostAsJsonAsync("system?documentId=messageCounter", counter);
if (counterResponse.StatusCode == HttpStatusCode.Conflict)
{
    using var current = await http.GetFromJsonAsync<JsonDocument>("system/messageCounter")
        ?? throw new InvalidOperationException("Existing message counter is missing.");
    var stored = long.Parse(current.RootElement.GetProperty("fields").GetProperty("lastId")
        .GetProperty("integerValue").GetString()!, CultureInfo.InvariantCulture);
    if (stored != lastId)
        throw new InvalidOperationException("The Firestore message counter differs; no data was overwritten.");
}
else counterResponse.EnsureSuccessStatusCode();
Console.WriteLine($"History documents created: {created}; already present: {existing}; last ID: {lastId}.");
