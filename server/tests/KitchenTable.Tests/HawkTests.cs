using KitchenTable.Infrastructure;
using System.Text.Json;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Extensions.Configuration;
using Xunit;

[Trait("Category", "Unit")]
public sealed class HawkTests
{
    private static readonly string Key = new('a',64);

    private sealed class Collector : HttpMessageHandler, IHttpClientFactory
    {
        public readonly List<string> Bodies = [];
        public readonly TaskCompletionSource Done = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public HttpClient CreateClient(string name) => new(this, false);
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            var body = await request.Content!.ReadAsStringAsync(ct);
            Bodies.Add(body);
            if (body.Contains("uiRecovered")) Done.TrySetResult();
            return new(System.Net.HttpStatusCode.OK);
        }
    }

    [Fact]
    public async Task RepeatedReportsAreCoalescedByTheWorker()
    {
        using var collector = new Collector();
        var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["HAWK_DSN"] = $"https://{Key}@k1.hawk.so/0"
        }).Build();
        using var reporter = new HawkReporter(config, collector, NullLogger<HawkReporter>.Instance);
        await reporter.StartAsync(default);
        try
        {
            // Wait for the worker to finish reading its configuration.
            for (var n = 0; n < 100 && collector.Bodies.Count == 0; n++) await Task.Delay(20);
            for (var n = 0; n < 1000; n++)
                reporter.Report(new("windows", "uiStalled", "1.0.125", 5200, "none"));
            reporter.Report(new("windows", "uiRecovered", "1.0.125", 8300, "none"));
            await collector.Done.Task.WaitAsync(TimeSpan.FromSeconds(5));
            Assert.Equal(3, collector.Bodies.Count);
            Assert.Contains("serverStarted", collector.Bodies[0]);
            Assert.Contains("uiStalled", collector.Bodies[1]);
        }
        finally { await reporter.StopAsync(default); }
    }
    [Fact]
    public async Task ValidDsnUsesOnlyTheHawkCollector()
    {
        var target = HawkTarget.Parse($"https://{Key}@k1.hawk.so/0")!;
        using var request = target.Request(new("windows","uiRecovered","1.0.125",8200,"none"));
        Assert.Equal($"https://{Guid.Parse(Key[..32])}.k1.hawk.so/", request.RequestUri!.AbsoluteUri);
        var body = await request.Content!.ReadAsStringAsync();
        using var data = JsonDocument.Parse(body);
        var token = data.RootElement.GetProperty("token").GetString();
        Assert.NotNull(HawkTarget.Parse(token));
        Assert.Contains("uiRecovered", body);
        Assert.Contains("8200", body);
        Assert.DoesNotContain(Key, body);
        Assert.Null(HawkTarget.Parse($"https://{Key}@k1.hawk.so.example.org/0"));
        Assert.Null(HawkTarget.Parse($"http://{Key}@k1.hawk.so/0"));
        Assert.Null(HawkTarget.Parse("invalid"));
    }

    [Fact]
    public void ClientCannotSupplyFreeTextOrImpersonateServer()
    {
        var item = new Diagnostic("android","sendFailed","1.0.123",100,"timeout");
        Assert.True(item.ValidClient());
        Assert.False((item with { Platform = "server" }).ValidClient());
        Assert.False((item with { Code = "message contents" }).ValidClient());
        Assert.False((item with { Version = "Bearer token" }).ValidClient());
        Assert.False((item with { Kind = "device name" }).ValidClient());
        Assert.False((item with { DurationMs = -10 }).ValidClient());
    }

    [Fact]
    public void WorkerNeverFormatsLogOrExceptionMessage()
    {
        Diagnostic? captured = null;
        var provider = new HawkLogProvider(item => captured = item);
        var log = provider.CreateLogger("KitchenTable.Infrastructure.CallPushWorker");
        log.LogWarning(new InvalidOperationException("credential"),"secret message");
        Assert.NotNull(captured);
        Assert.DoesNotContain("credential", JsonSerializer.Serialize(captured));
        Assert.DoesNotContain("secret", JsonSerializer.Serialize(captured));
        Assert.Contains("CallPushWorker",captured.Code);
        captured = null;
        provider.CreateLogger("System.Net.Http").LogError("not forwarded");
        Assert.Null(captured);
    }
}
