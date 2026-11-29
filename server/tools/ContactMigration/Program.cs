using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using KitchenTable.Infrastructure;
using Microsoft.EntityFrameworkCore;

var project = Environment.GetEnvironmentVariable("FIREBASE_PROJECT_ID") ?? "kitchentable-1473277610-test";
if (project is not ("kitchentable-1473277610-test" or "kitchentable-1473277610-prod"))
    throw new InvalidOperationException("Unexpected Firebase project.");
var connection = Environment.GetEnvironmentVariable("ConnectionStrings__Chat")
    ?? throw new InvalidOperationException("Set ConnectionStrings__Chat.");
var token = await Console.In.ReadLineAsync();
if (string.IsNullOrWhiteSpace(token))
    throw new InvalidOperationException("Supply a short-lived Google access token on standard input.");

var options = new DbContextOptionsBuilder<ChatDbContext>().UseNpgsql(connection).Options;
await using var db = new ChatDbContext(options);
using var http = new HttpClient
{
    BaseAddress = new Uri($"https://firestore.googleapis.com/v1/projects/{project}/databases/(default)/documents/")
};
http.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", token);
http.DefaultRequestHeaders.Add("X-Goog-User-Project", project);

var contacts = await db.Contacts.AsNoTracking().OrderBy(c => c.FirstNumber)
    .ThenBy(c => c.SecondNumber).ToListAsync();
var created = 0;
var existing = 0;
var updated = 0;
var refresh = args.Contains("--refresh", StringComparer.Ordinal);
foreach (var entry in contacts.SelectMany(ContactExport.Entries))
{
    var owner = entry.Owner.ToString(CultureInfo.InvariantCulture);
    var peer = entry.Peer.ToString(CultureInfo.InvariantCulture);
    var collection = $"subscribers/{owner}/contacts";
    var document = new
    {
        fields = new
        {
            peer = new { integerValue = peer },
            hidden = new { booleanValue = entry.Hidden }
        }
    };
    using var response = await http.PostAsJsonAsync($"{collection}?documentId={peer}", document);
    if (response.StatusCode == HttpStatusCode.Conflict)
    {
        using var current = await http.GetFromJsonAsync<JsonDocument>($"{collection}/{peer}")
            ?? throw new InvalidOperationException("Existing contact is missing.");
        var fields = current.RootElement.GetProperty("fields");
        if (fields.GetProperty("peer").GetProperty("integerValue").GetString() != peer ||
            fields.GetProperty("hidden").GetProperty("booleanValue").GetBoolean() != entry.Hidden)
        {
            if (!refresh) throw new InvalidOperationException($"Contact {owner}/{peer} differs; no data was overwritten.");
            var version = Uri.EscapeDataString(current.RootElement.GetProperty("updateTime").GetString()!);
            using var update = await http.PatchAsJsonAsync(
                $"{collection}/{peer}?currentDocument.updateTime={version}", document);
            update.EnsureSuccessStatusCode();
            updated++;
        }
        else existing++;
    }
    else
    {
        response.EnsureSuccessStatusCode();
        created++;
    }
}
Console.WriteLine($"Contact documents created: {created}; already present: {existing}; refreshed: {updated}.");
