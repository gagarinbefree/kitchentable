using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading.Channels;

namespace KitchenTable.Infrastructure;

// Keep this schema closed. Never accept arbitrary log messages, URLs or stacks.
public sealed record Diagnostic(string Platform, string Code, string Version, int DurationMs, string Kind)
{
    public bool ValidClient() =>
        Platform is "android" or "windows" or "web" &&
        Code is "uiStalled" or "uiRecovered" or "flutterError" or "unhandled" or
            "transactionSlow" or "transactionFailed" or "connectFailed" or "sendFailed" or
            "callFailed" or "downloadFailed" &&
        Kind is "none" or "timeout" or "network" or "permission" or "firebase" or
                "format" or "state" or "platform" or "other" &&
        DurationMs is >= 0 and <= 86400000 &&
        Version is { Length: <= 24 } && Regex.IsMatch(Version, @"\A[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,8}\z");

    public static Diagnostic Server(string code, string kind, long elapsed = 0) =>
        new("server", code, typeof(Diagnostic).Assembly.GetName().Version!.ToString(),
            (int)Math.Clamp(elapsed, 0, 86400000), kind);
}

public sealed class HawkTarget
{
    private readonly string token;
    private readonly Uri endpoint;

    private HawkTarget(Guid integrationId, Guid secret)
    {
        token = Convert.ToBase64String(JsonSerializer.SerializeToUtf8Bytes(new { integrationId, secret }));
        endpoint = new Uri($"https://{integrationId:D}.k1.hawk.so/");
    }

    public static HawkTarget? Parse(string? value)
    {
        if (string.IsNullOrWhiteSpace(value) || value.Length > 2048) return null;
        value = value.Trim();
        // Hawk Garage Sentry DSN = two concatenated UUIDs without hyphens.
        var match = Regex.Match(value, @"\Ahttps://([a-fA-F0-9]{32})([a-fA-F0-9]{32})@k1\.hawk\.so/0/?\z");
        if (match.Success) return new(Guid.Parse(match.Groups[1].Value), Guid.Parse(match.Groups[2].Value));
        try
        {
            using var json = JsonDocument.Parse(Convert.FromBase64String(value));
            return new(json.RootElement.GetProperty("integrationId").GetGuid(),
                       json.RootElement.GetProperty("secret").GetGuid());
        }
        catch (Exception ex) when (ex is FormatException or JsonException or KeyNotFoundException or InvalidOperationException)
        {
            return null;
        }
    }

    public HttpRequestMessage Request(Diagnostic item) => new(HttpMethod.Post, endpoint)
    {
        Content = JsonContent.Create(new
        {
            token, catcherType = item.Platform == "server" ? "error/dotnet" : "error/flutter",
            payload = new
            {
                title = $"KitchenTable {item.Platform} / {item.Code} ({item.Kind})",
                type = item.Code, release = item.Version,
                context = new { item.Platform, item.DurationMs, item.Kind }
            }
        })
    };
}

public sealed class HawkReporter(IConfiguration config, IHttpClientFactory clients, ILogger<HawkReporter> log)
    : BackgroundService
{
    private readonly Channel<Diagnostic> queue = Channel.CreateBounded<Diagnostic>(64);
    private readonly Dictionary<string, long> recent = [];
    private HawkTarget? target;

    public void Report(Diagnostic item)
    {
        if (target is null) return;
        var now = Environment.TickCount64;
        var key = $"{item.Platform}/{item.Code}/{item.Kind}";
        lock (recent)
        {
            if (recent.TryGetValue(key, out var previous) && now - previous < 60000) return;
            if (recent.Count >= 256) recent.Clear();
            if (queue.Writer.TryWrite(item)) recent[key] = now;
        }
    }

    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        var path = config["Hawk:DsnFile"];
        try
        {
            target = HawkTarget.Parse(string.IsNullOrEmpty(path) ? config["HAWK_DSN"] :
                await File.ReadAllTextAsync(path, ct));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        if (target is null)
        {
            log.LogWarning("Hawk disabled: missing or invalid configuration");
            return;
        }
        log.LogInformation("Hawk enabled");
        Report(Diagnostic.Server("serverStarted", "none"));
        using var client = clients.CreateClient("hawk");
        await foreach (var item in queue.Reader.ReadAllAsync(ct))
        {
            for (int attempt = 0; attempt < 3; attempt++)
            {
                if (attempt > 0) await Task.Delay(TimeSpan.FromSeconds(5 * attempt), ct);
                try
                {
                    using var request = target.Request(item);
                    using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct);
                    if (response.IsSuccessStatusCode)
                    {
                        if (item.Code == "serverStarted") log.LogInformation("Hawk accepted startup event");
                        break;
                    }
                    log.LogWarning("Hawk returned HTTP {Status}", (int)response.StatusCode);
                    if ((int)response.StatusCode < 500 && (int)response.StatusCode != 429) break;
                }
                catch (Exception e) when (e is HttpRequestException or OperationCanceledException)
                {
                    log.LogWarning("Hawk delivery unavailable");
                }
            }
        }
    }
}

public sealed class HawkLogProvider(Action<Diagnostic> report) : ILoggerProvider
{
    public ILogger CreateLogger(string categoryName) => new WorkerLogger(categoryName, report);
    public void Dispose() { }

    private sealed class WorkerLogger(string category, Action<Diagnostic> send) : ILogger
    {
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel level) => level >= LogLevel.Warning &&
            category.StartsWith("KitchenTable.Infrastructure.", StringComparison.Ordinal) &&
            category != typeof(HawkReporter).FullName;
        public void Log<TState>(LogLevel level, EventId id, TState state, Exception? ex,
            Func<TState, Exception?, string> formatter)
        {
            if (IsEnabled(level)) send(Diagnostic.Server(category.Split('.').Last(), ex?.GetType().Name ?? level.ToString()));
        }
    }
}
