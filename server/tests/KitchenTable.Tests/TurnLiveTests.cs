using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.AspNetCore.WebUtilities;
using Xunit;

namespace KitchenTable.Tests;

public class TurnLiveTests
{
    [Fact, Trait("Category", "TurnLive")]
    public async Task Minimal_API_preserves_identity_and_has_no_SignalR_endpoint()
    {
        using var http = new HttpClient
        {
            BaseAddress = new Uri(Environment.GetEnvironmentVariable("TURN_TEST_URL")
                ?? throw new InvalidOperationException("Set TURN_TEST_URL."))
        };
        using (var unauthorized = await http.PostAsync("/turn/credentials", null))
            Assert.Equal(HttpStatusCode.Unauthorized, unauthorized.StatusCode);
        using (var signalR = await http.PostAsync("/direct/negotiate?negotiateVersion=1", null))
            Assert.Equal(HttpStatusCode.NotFound, signalR.StatusCode);
        http.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue(
            "Bearer", Convert.ToHexString(RandomNumberGenerator.GetBytes(32)));
        using (var unattested = await http.PostAsync("/turn/credentials", null))
            Assert.Equal(HttpStatusCode.Unauthorized, unattested.StatusCode);
        http.DefaultRequestHeaders.Add("X-Firebase-AppCheck", Environment.GetEnvironmentVariable("KT_TEST_APP_CHECK_TOKEN")
            ?? throw new InvalidOperationException("Set KT_TEST_APP_CHECK_TOKEN for the test Android app."));
        async Task<(long Number, string Token)> Session()
        {
            using var response = await http.PostAsync("/turn/credentials", null);
            response.EnsureSuccessStatusCode();
            using var data = await response.Content.ReadFromJsonAsync<JsonDocument>();
            return (data!.RootElement.GetProperty("number").GetInt64(),
                data.RootElement.GetProperty("firebaseToken").GetString()!);
        }
        var first = await Session();
        var second = await Session();
        Assert.True(first.Number > 100000);
        Assert.Equal(first.Number, second.Number);
        using var claims = JsonDocument.Parse(WebEncoders.Base64UrlDecode(first.Token.Split('.')[1]));
        Assert.Equal(first.Number.ToString(System.Globalization.CultureInfo.InvariantCulture),
            claims.RootElement.GetProperty("uid").GetString());
        Assert.Equal(300, claims.RootElement.GetProperty("exp").GetInt64() - claims.RootElement.GetProperty("iat").GetInt64());
    }
}
