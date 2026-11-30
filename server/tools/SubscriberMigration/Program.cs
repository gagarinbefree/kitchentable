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
var options = new DbContextOptionsBuilder<ChatDbContext>().UseNpgsql(connection).Options;
await using var db = new ChatDbContext(options);
var rows = await db.Subscribers.AsNoTracking().OrderBy(subscriber => subscriber.Number).ToListAsync();
if (args.Contains("--count", StringComparer.Ordinal))
{
    Console.WriteLine($"Subscribers: {rows.Count}.");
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
foreach (var row in rows)
{
    var id = Convert.ToHexStringLower(row.KeyHash);
    var number = row.Number.ToString(CultureInfo.InvariantCulture);
    var body = new { fields = new { number = new { integerValue = number } } };
    using var response = await http.PostAsJsonAsync($"deviceCredentials?documentId={id}", body);
    if (response.StatusCode == HttpStatusCode.Conflict)
    {
        using var current = await http.GetFromJsonAsync<JsonDocument>($"deviceCredentials/{id}")
            ?? throw new InvalidOperationException("Existing installation is missing.");
        if (current.RootElement.GetProperty("fields").GetProperty("number").GetProperty("integerValue").GetString() != number)
            throw new InvalidOperationException("An installation mapping differs; no data was overwritten.");
        existing++;
    }
    else
    {
        response.EnsureSuccessStatusCode();
        created++;
    }
}
var last = rows.Count == 0 ? 100000 : rows[^1].Number;
var counter = new { fields = new { lastNumber = new { integerValue = last.ToString(CultureInfo.InvariantCulture) } } };
using var savedCounter = await http.PostAsJsonAsync("system?documentId=subscriberCounter", counter);
if (savedCounter.StatusCode == HttpStatusCode.Conflict)
{
    using var current = await http.GetFromJsonAsync<JsonDocument>("system/subscriberCounter")
        ?? throw new InvalidOperationException("Existing subscriber counter is missing.");
    if (current.RootElement.GetProperty("fields").GetProperty("lastNumber").GetProperty("integerValue").GetString()
        != last.ToString(CultureInfo.InvariantCulture))
        throw new InvalidOperationException("The subscriber counter differs; no data was overwritten.");
}
else savedCounter.EnsureSuccessStatusCode();
Console.WriteLine($"Installations created: {created}; already present: {existing}.");
