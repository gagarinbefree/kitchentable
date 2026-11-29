using System.Net.Http.Json;
using System.Security.Cryptography;
using Microsoft.AspNetCore.SignalR;
using Microsoft.AspNetCore.SignalR.Client;
using Xunit;

namespace KitchenTable.Tests;

[Collection("Live SignalR")]
public class DirectDeliveryTests
{
    private record Row(long Id, long Sender, long Recipient, string Body, DateTimeOffset SentAt);
    private static HubConnection Connect(string url, string secret) =>
        new HubConnectionBuilder().WithUrl(url, options =>
            options.Headers["Authorization"] = "Bearer " + secret).Build();
    private static string Secret() => Convert.ToHexString(RandomNumberGenerator.GetBytes(32));

    [Fact, Trait("Category", "FirebaseCloud")]
    public async Task New_installation_signs_in_to_the_test_project_with_its_assigned_number()
    {
        var url = Environment.GetEnvironmentVariable("CHAT_TEST_URL")!;
        var apiKey = Environment.GetEnvironmentVariable("FIREBASE_TEST_API_KEY")
            ?? throw new InvalidOperationException("Set the public test SDK API key.");
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(45));
        var ct = limit.Token;
        await using var client = Connect(url, Secret());
        await client.StartAsync(ct);
        var number = await client.InvokeAsync<long>("MyNumber", ct);
        var token = await client.InvokeAsync<string>("FirebaseToken", ct);
        using var http = new HttpClient { BaseAddress = new Uri("https://identitytoolkit.googleapis.com/v1/") };
        using var session = await http.PostAsJsonAsync($"./accounts:signInWithCustomToken?key={apiKey}",
            new { token, returnSecureToken = true }, ct);
        Assert.True(session.IsSuccessStatusCode, $"Google token exchange returned {(int)session.StatusCode}");
        using var signedIn = await session.Content.ReadFromJsonAsync<System.Text.Json.JsonDocument>(ct);
        var idToken = signedIn!.RootElement.GetProperty("idToken").GetString();
        using var lookup = await http.PostAsJsonAsync($"./accounts:lookup?key={apiKey}", new { idToken }, ct);
        Assert.True(lookup.IsSuccessStatusCode);
        using var account = await lookup.Content.ReadFromJsonAsync<System.Text.Json.JsonDocument>(ct);
        Assert.Equal(number.ToString(System.Globalization.CultureInfo.InvariantCulture),
            account!.RootElement.GetProperty("users")[0].GetProperty("localId").GetString());
    }

    [Fact, Trait("Category", "FirebaseCloud")]
    public async Task Firestore_contacts_follow_QR_visibility_and_are_private()
    {
        var url = Environment.GetEnvironmentVariable("CHAT_TEST_URL")!;
        var apiKey = Environment.GetEnvironmentVariable("FIREBASE_TEST_API_KEY")!;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(90));
        var ct = limit.Token;
        await using var alice = Connect(url, Secret());
        await using var bob = Connect(url, Secret());
        await using var outsider = Connect(url, Secret());
        await Task.WhenAll(alice.StartAsync(ct), bob.StartAsync(ct), outsider.StartAsync(ct));
        var aliceNumber = await alice.InvokeAsync<long>("MyNumber", ct);
        var bobNumber = await bob.InvokeAsync<long>("MyNumber", ct);
        using var http = new HttpClient();
        async Task<string> SignIn(HubConnection client)
        {
            var token = await client.InvokeAsync<string>("FirebaseToken", ct);
            using var response = await http.PostAsJsonAsync(
                $"https://identitytoolkit.googleapis.com/v1/accounts:signInWithCustomToken?key={apiKey}",
                new { token, returnSecureToken = true }, ct);
            response.EnsureSuccessStatusCode();
            using var data = await response.Content.ReadFromJsonAsync<System.Text.Json.JsonDocument>(ct);
            return data!.RootElement.GetProperty("idToken").GetString()!;
        }
        var aliceToken = await SignIn(alice);
        var outsiderToken = await SignIn(outsider);
        await bob.InvokeAsync<long>("AcceptInvite", await alice.InvokeAsync<string>("CreateInvite", ct), ct);
        await alice.InvokeAsync<long[]>("Contacts", ct);
        await bob.InvokeAsync<long[]>("Contacts", ct);
        var document = $"https://firestore.googleapis.com/v1/projects/kitchentable-1473277610-test/databases/(default)/documents/subscribers/{aliceNumber}/contacts/{bobNumber}";
        async Task<HttpResponseMessage> Read(string token)
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, document);
            request.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", token);
            return await http.SendAsync(request, ct);
        }
        using (var own = await Read(aliceToken))
        {
            Assert.Equal(System.Net.HttpStatusCode.OK, own.StatusCode);
            using var data = await own.Content.ReadFromJsonAsync<System.Text.Json.JsonDocument>(ct);
            Assert.False(data!.RootElement.GetProperty("fields").GetProperty("hidden").GetProperty("booleanValue").GetBoolean());
        }
        using (var denied = await Read(outsiderToken))
            Assert.Equal(System.Net.HttpStatusCode.Forbidden, denied.StatusCode);
        await alice.InvokeAsync("HideContact", bobNumber, ct);
        await alice.InvokeAsync<long[]>("Contacts", ct);
        using (var hidden = await Read(aliceToken))
        {
            hidden.EnsureSuccessStatusCode();
            using var data = await hidden.Content.ReadFromJsonAsync<System.Text.Json.JsonDocument>(ct);
            Assert.True(data!.RootElement.GetProperty("fields").GetProperty("hidden").GetProperty("booleanValue").GetBoolean());
        }
        var messageToken = Guid.NewGuid();
        var messageId = await bob.InvokeAsync<long>("SendTo", aliceNumber, messageToken, "return contact", ct);
        Assert.Equal(messageId, await bob.InvokeAsync<long>("SendTo", aliceNumber, messageToken, "return contact", ct));
        await alice.InvokeAsync<Row[]>("History", 0L, ct);
        await bob.InvokeAsync<Row[]>("History", 0L, ct);
        var historyDocument = $"https://firestore.googleapis.com/v1/projects/kitchentable-1473277610-test/databases/(default)/documents/subscribers/{aliceNumber}/messages/{messageId:D20}";
        using (var historyRequest = new HttpRequestMessage(HttpMethod.Get, historyDocument))
        {
            historyRequest.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", aliceToken);
            using var history = await http.SendAsync(historyRequest, ct);
            history.EnsureSuccessStatusCode();
            using var data = await history.Content.ReadFromJsonAsync<System.Text.Json.JsonDocument>(ct);
            Assert.Equal("return contact", data!.RootElement.GetProperty("fields").GetProperty("body").GetProperty("stringValue").GetString());
        }
        using (var deniedRequest = new HttpRequestMessage(HttpMethod.Get, historyDocument))
        {
            deniedRequest.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", outsiderToken);
            using var deniedHistory = await http.SendAsync(deniedRequest, ct);
            Assert.Equal(System.Net.HttpStatusCode.Forbidden, deniedHistory.StatusCode);
        }
        await alice.InvokeAsync<long[]>("Contacts", ct);
        using var restored = await Read(aliceToken);
        restored.EnsureSuccessStatusCode();
        using var restoredData = await restored.Content.ReadFromJsonAsync<System.Text.Json.JsonDocument>(ct);
        Assert.False(restoredData!.RootElement.GetProperty("fields").GetProperty("hidden").GetProperty("booleanValue").GetBoolean());
    }

    [Fact, Trait("Category", "Live")]
    public async Task Refreshing_a_QR_invalidates_the_previous_invitation()
    {
        var url = Environment.GetEnvironmentVariable("CHAT_TEST_URL")!;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(60));
        var ct = limit.Token;
        await using var owner = Connect(url, Secret());
        await using var scanner = Connect(url, Secret());
        await Task.WhenAll(owner.StartAsync(ct), scanner.StartAsync(ct));
        var oldCode = await owner.InvokeAsync<string>("CreateInvite", ct);
        var newCode = await owner.InvokeAsync<string>("CreateInvite", ct);
        await Assert.ThrowsAsync<HubException>(() => scanner.InvokeAsync<long>("PreviewInvite", oldCode, ct));
        await Assert.ThrowsAsync<HubException>(() => scanner.InvokeAsync<long>("AcceptInvite", oldCode, ct));
        Assert.Equal(await owner.InvokeAsync<long>("MyNumber", ct),
            await scanner.InvokeAsync<long>("AcceptInvite", newCode, ct));
    }

    [Fact, Trait("Category", "FirebaseLive")]
    public async Task Firebase_tokens_belong_to_the_connected_subscriber_and_require_a_device_key()
    {
        var url = Environment.GetEnvironmentVariable("CHAT_TEST_URL")!;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var ct = limit.Token;
        await using var first = Connect(url, Secret());
        await using var second = Connect(url, Secret());
        await Task.WhenAll(first.StartAsync(ct), second.StartAsync(ct));
        var firstNumber = await first.InvokeAsync<long>("MyNumber", ct);
        var secondNumber = await second.InvokeAsync<long>("MyNumber", ct);
        Assert.NotEqual(firstNumber, secondNumber);
        foreach (var (client, number) in new[] { (first, firstNumber), (second, secondNumber) })
        {
            var jwt = await client.InvokeAsync<string>("FirebaseToken", ct);
            var bytes = Microsoft.AspNetCore.WebUtilities.WebEncoders.Base64UrlDecode(jwt.Split('.')[1]);
            using var claims = System.Text.Json.JsonDocument.Parse(bytes);
            Assert.Equal(number.ToString(System.Globalization.CultureInfo.InvariantCulture),
                claims.RootElement.GetProperty("uid").GetString());
        }
        await using var numberOnly = Connect(url, firstNumber.ToString(System.Globalization.CultureInfo.InvariantCulture));
        var denied = await Assert.ThrowsAsync<HttpRequestException>(() => numberOnly.StartAsync(ct));
        Assert.Equal(System.Net.HttpStatusCode.Unauthorized, denied.StatusCode);
    }

    [Fact, Trait("Category", "Live")]
    public async Task Video_calls_require_a_QR_contact_and_acceptance_before_signaling()
    {
        var url = Environment.GetEnvironmentVariable("CHAT_TEST_URL")!;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var ct = limit.Token;
        await using var caller = Connect(url, Secret());
        await using var receiver = Connect(url, Secret());
        await using var outsider = Connect(url, Secret());
        await Task.WhenAll(caller.StartAsync(ct), receiver.StartAsync(ct), outsider.StartAsync(ct));
        var target = await receiver.InvokeAsync<long>("MyNumber", ct);
        foreach (var client in new[] { caller, receiver, outsider }) await client.InvokeAsync("VideoReady", ct);
        var id = Guid.NewGuid();
        await Assert.ThrowsAsync<HubException>(() => caller.InvokeAsync("VideoStart", id, target, ct));
        await caller.InvokeAsync<long>("AcceptInvite", await receiver.InvokeAsync<string>("CreateInvite", ct), ct);
        var events = System.Threading.Channels.Channel.CreateUnbounded<System.Text.Json.JsonElement>();
        receiver.On<System.Text.Json.JsonElement>("VideoEvent", e => events.Writer.TryWrite(e));
        await caller.InvokeAsync("VideoStart", id, target, ct);
        Assert.Equal("ring", (await events.Reader.ReadAsync(ct)).GetProperty("kind").GetString());
        await Assert.ThrowsAsync<HubException>(() => caller.InvokeAsync("VideoSignal", id, "offer", "early", ct));
        await Assert.ThrowsAsync<HubException>(() => outsider.InvokeAsync("VideoAccept", id, ct));
        await receiver.InvokeAsync("VideoAccept", id, ct);
        await Assert.ThrowsAsync<HubException>(() => outsider.InvokeAsync("VideoIce", id, ct));
        await caller.InvokeAsync("VideoSignal", id, "offer", "example", ct);
        Assert.Equal("example", (await events.Reader.ReadAsync(ct)).GetProperty("data").GetString());
        await caller.StopAsync(ct);
        Assert.Equal("ended", (await events.Reader.ReadAsync(ct)).GetProperty("kind").GetString());
    }

    [Fact, Trait("Category", "Live")]
    public async Task Hiding_is_private_and_only_a_new_incoming_message_or_fresh_QR_restores_the_contact()
    {
        var url = Environment.GetEnvironmentVariable("CHAT_TEST_URL")!;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var ct = limit.Token;
        await using var a = Connect(url, Secret());
        var bobKey = Secret();
        await using var b = Connect(url, bobKey);
        await using var c = Connect(url, Secret());
        await Task.WhenAll(a.StartAsync(ct), b.StartAsync(ct), c.StartAsync(ct));
        var alice = await a.InvokeAsync<long>("MyNumber", ct);
        var bob = await b.InvokeAsync<long>("MyNumber", ct);
        var charlie = await c.InvokeAsync<long>("MyNumber", ct);
        var qr = await a.InvokeAsync<string>("CreateInvite", ct);
        await b.InvokeAsync<long>("AcceptInvite", qr, ct);
        await c.InvokeAsync<long>("AcceptInvite", await b.InvokeAsync<string>("CreateInvite", ct), ct);
        var firstToken = Guid.NewGuid();
        var first = await a.InvokeAsync<long>("SendTo", bob, firstToken, "before hiding", ct);
        var changed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        b.On("ContactsChanged", () => changed.TrySetResult());
        await b.InvokeAsync("HideContact", alice, ct);
        await changed.Task.WaitAsync(ct);
        await b.InvokeAsync("HideContact", alice, ct);
        Assert.Equal(new[] { bob }, await a.InvokeAsync<long[]>("Contacts", ct));
        Assert.Equal(new[] { charlie }, await b.InvokeAsync<long[]>("Contacts", ct));
        Assert.Equal(new[] { bob }, await c.InvokeAsync<long[]>("Contacts", ct));
        Assert.Equal(first, await a.InvokeAsync<long>("SendTo", bob, firstToken, "before hiding", ct));
        await b.StopAsync(ct);
        await b.StartAsync(ct);
        await b.InvokeAsync<long>("AcceptInvite", qr, ct);
        Assert.Equal(new[] { charlie }, await b.InvokeAsync<long[]>("Contacts", ct));
        await b.StopAsync(ct);
        var second = await a.InvokeAsync<long>("SendTo", bob, Guid.NewGuid(), "after hiding", ct);
        await b.StartAsync(ct);
        Assert.Contains(alice, await b.InvokeAsync<long[]>("Contacts", ct));
        await b.InvokeAsync("HideContact", alice, ct);
        await a.InvokeAsync<long>("AcceptInvite", await b.InvokeAsync<string>("CreateInvite", ct), ct);
        Assert.Contains(alice, await b.InvokeAsync<long[]>("Contacts", ct));
        Assert.Equal(new[] { first, second }, (await b.InvokeAsync<Row[]>("History", 0L, ct)).Select(row => row.Id));
        await a.InvokeAsync("HideContact", bob, ct);
        Assert.Empty(await a.InvokeAsync<long[]>("Contacts", ct));
        Assert.Contains(alice, await b.InvokeAsync<long[]>("Contacts", ct));
    }

    [Fact, Trait("Category", "Live")]
    public async Task Concurrent_connections_keep_one_identity_and_do_not_skip_history_cursors()
    {
        var url = Environment.GetEnvironmentVariable("CHAT_TEST_URL")!;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(45));
        var ct = limit.Token;
        var key = Secret();
        await using var first = Connect(url, key);
        await using var second = Connect(url, key);
        await using var receiver = Connect(url, Secret());
        await Task.WhenAll(first.StartAsync(ct), second.StartAsync(ct), receiver.StartAsync(ct));
        Assert.Equal(await first.InvokeAsync<long>("MyNumber", ct), await second.InvokeAsync<long>("MyNumber", ct));
        var recipient = await receiver.InvokeAsync<long>("MyNumber", ct);
        await first.InvokeAsync<long>("AcceptInvite", await receiver.InvokeAsync<string>("CreateInvite", ct), ct);
        var retry = Guid.NewGuid();
        var ids = await Task.WhenAll(first.InvokeAsync<long>("SendTo", recipient, retry, "retry", ct),
                                     second.InvokeAsync<long>("SendTo", recipient, retry, "retry", ct));
        Assert.Equal(ids[0], ids[1]);
        var writers = Task.WhenAll(Enumerable.Range(0, 24).Select(i =>
            (i % 2 == 0 ? first : second).InvokeAsync<long>("SendTo", recipient, Guid.NewGuid(), $"item {i}", ct)));
        var seen = new List<long> { ids[0] };
        async Task Poll()
        {
            var rows = await receiver.InvokeAsync<Row[]>("History", seen[^1], ct);
            seen.AddRange(rows.Select(row => row.Id));
        }
        while (!writers.IsCompleted) await Poll();
        var written = await writers;
        await Poll();
        Assert.Equal(written.Order(), seen.Skip(1));
    }

    [Fact, Trait("Category", "Live")]
    public async Task Former_public_hub_is_unavailable()
    {
        var direct = new Uri(Environment.GetEnvironmentVariable("CHAT_TEST_URL")!);
        using var http = new HttpClient { BaseAddress = direct };
        using var response = await http.PostAsync("/chat/negotiate?negotiateVersion=1", null);
        Assert.Equal(System.Net.HttpStatusCode.NotFound, response.StatusCode);
    }

    [Fact, Trait("Category", "Live")]
    public async Task Replaced_QR_is_invalid_and_only_one_concurrent_scanner_can_claim_its_replacement()
    {
        var url = Environment.GetEnvironmentVariable("CHAT_TEST_URL")!;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var ct = limit.Token;
        await using var owner = Connect(url, Secret());
        await using var first = Connect(url, Secret());
        await using var second = Connect(url, Secret());
        await Task.WhenAll(owner.StartAsync(ct), first.StartAsync(ct), second.StartAsync(ct));
        var old = await owner.InvokeAsync<string>("CreateInvite", ct);
        var current = await owner.InvokeAsync<string>("CreateInvite", ct);
        await Assert.ThrowsAsync<HubException>(() => first.InvokeAsync<long>("AcceptInvite", old, ct));
        async Task<bool> TryClaim(HubConnection scanner)
        {
            try { await scanner.InvokeAsync<long>("AcceptInvite", current, ct); return true; }
            catch (HubException) { return false; }
        }
        var claims = await Task.WhenAll(TryClaim(first), TryClaim(second));
        Assert.Single(claims, accepted => accepted);
        var winner = claims[0] ? first : second;
        var loser = claims[0] ? second : first;
        var winnerNumber = await winner.InvokeAsync<long>("MyNumber", ct);
        Assert.Equal(new[] { winnerNumber }, await owner.InvokeAsync<long[]>("Contacts", ct));
        Assert.Empty(await loser.InvokeAsync<long[]>("Contacts", ct));
    }

    [Fact, Trait("Category", "Live")]
    public async Task Direct_messages_and_notifications_are_visible_only_to_the_two_participants()
    {
        var directUrl = Environment.GetEnvironmentVariable("CHAT_TEST_URL")!;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(50));
        var ct = limit.Token;
        var secret = Secret();
        await using var a = Connect(directUrl, secret);
        await using var b = Connect(directUrl, Secret());
        await using var c = Connect(directUrl, Secret());
        var received = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var leaked = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        b.On("MessagesAvailable", () => received.TrySetResult());
        c.On("MessagesAvailable", () => leaked.TrySetResult());
        await Task.WhenAll(a.StartAsync(ct), b.StartAsync(ct), c.StartAsync(ct));
        var alice = await a.InvokeAsync<long>("MyNumber", ct);
        var bob = await b.InvokeAsync<long>("MyNumber", ct);
        Assert.NotEqual(alice, bob);
        Assert.Empty(await a.InvokeAsync<long[]>("Contacts", ct));
        Assert.Empty(await b.InvokeAsync<long[]>("Contacts", ct));
        await Assert.ThrowsAsync<HubException>(() => a.InvokeAsync<long>("SendTo", bob, Guid.NewGuid(), "before QR", ct));
        var aliceChanged = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bobChanged = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        a.On("ContactsChanged", () => aliceChanged.TrySetResult());
        b.On("ContactsChanged", () => bobChanged.TrySetResult());
        c.On("ContactsChanged", () => leaked.TrySetResult());
        var tokenQr = await a.InvokeAsync<string>("CreateInvite", ct);
        Assert.Equal(alice, await b.InvokeAsync<long>("PreviewInvite", tokenQr, ct));
        await Assert.ThrowsAsync<HubException>(() => a.InvokeAsync<long>("AcceptInvite", tokenQr, ct));
        await Assert.ThrowsAsync<HubException>(() => b.InvokeAsync<long>("AcceptInvite", alice.ToString(), ct));
        Assert.Empty(await b.InvokeAsync<long[]>("Contacts", ct));
        Assert.Equal(alice, await b.InvokeAsync<long>("AcceptInvite", tokenQr, ct));
        await Task.WhenAll(aliceChanged.Task, bobChanged.Task).WaitAsync(ct);
        Assert.Equal(new[] { bob }, await a.InvokeAsync<long[]>("Contacts", ct));
        Assert.Equal(new[] { alice }, await b.InvokeAsync<long[]>("Contacts", ct));
        Assert.Empty(await b.InvokeAsync<Row[]>("History", 0L, ct));
        Assert.Equal(alice, await b.InvokeAsync<long>("AcceptInvite", tokenQr, ct));
        await Assert.ThrowsAsync<HubException>(() => c.InvokeAsync<long>("AcceptInvite", tokenQr, ct));
        Assert.Empty(await c.InvokeAsync<long[]>("Contacts", ct));
        var token = Guid.NewGuid();
        var body = $"Личное {token}";
        var id = await a.InvokeAsync<long>("SendTo", bob, token, body, ct);
        await received.Task.WaitAsync(ct);
        Assert.Equal(id, await a.InvokeAsync<long>("SendTo", bob, token, body, ct));
        await Assert.ThrowsAsync<HubException>(() => a.InvokeAsync<long>("SendTo", bob, token, "Changed", ct));
        await Assert.ThrowsAsync<HubException>(() => a.InvokeAsync<long>("SendTo", alice, Guid.NewGuid(), body, ct));
        await Assert.ThrowsAsync<HubException>(() => a.InvokeAsync<long>("SendTo", long.MaxValue, Guid.NewGuid(), body, ct));
        var rows = await b.InvokeAsync<Row[]>("History", 0L, ct);
        var row = Assert.Single(rows);
        Assert.Equal((id, alice, bob, body), (row.Id, row.Sender, row.Recipient, row.Body));
        await a.StopAsync(ct);
        var reply = await b.InvokeAsync<long>("SendTo", alice, Guid.NewGuid(), "Ответ", ct);
        await a.StartAsync(ct);
        Assert.Equal(alice, await a.InvokeAsync<long>("MyNumber", ct));
        var missed = Assert.Single(await a.InvokeAsync<Row[]>("History", id, ct));
        Assert.Equal((reply, bob, alice), (missed.Id, missed.Sender, missed.Recipient));
        Assert.Empty(await c.InvokeAsync<Row[]>("History", 0L, ct));
        Assert.False(leaked.Task.IsCompleted);
        await using var anonymous = new HubConnectionBuilder().WithUrl(directUrl).Build();
        var rejected = await Assert.ThrowsAsync<HttpRequestException>(() => anonymous.StartAsync(ct));
        Assert.Equal(System.Net.HttpStatusCode.Unauthorized, rejected.StatusCode);
    }
}
