using System.Security.Cryptography;
using System.Text;
using KitchenTable.Application;
using KitchenTable.Domain;
using Microsoft.AspNetCore.SignalR;

namespace KitchenTable.Hubs;

public sealed partial class DirectHub
{
    public void VideoReady() => calls.Ready(MyNumber(), Context.ConnectionId);

    public async Task VideoStart(Guid id, long recipient)
    {
        string target;
        try { target = await mediator.Send(new InviteToVideo(id, MyNumber(), Context.ConnectionId, recipient), Context.ConnectionAborted); }
        catch (MessageRuleException e) { throw new HubException(e.Message, e); }
        await Clients.Client(target).SendAsync("VideoEvent", new { id, kind = "ring", peer = MyNumber() });
    }

    public async Task VideoAccept(Guid id)
    {
        var peer = calls.Accept(id, Context.ConnectionId);
        await Clients.Client(peer).SendAsync("VideoEvent", new { id, kind = "accepted" });
    }

    public object[] VideoIce(Guid id)
    {
        calls.Peer(id, Context.ConnectionId);
        var host = configuration["Turn:Host"];
        var secret = configuration["Turn:Secret"];
        if (string.IsNullOrWhiteSpace(host) || string.IsNullOrWhiteSpace(secret)) return [];
        var username = $"{DateTimeOffset.UtcNow.AddHours(12).ToUnixTimeSeconds()}:{MyNumber()}";
        var credential = Convert.ToBase64String(HMACSHA1.HashData(Encoding.UTF8.GetBytes(secret), Encoding.UTF8.GetBytes(username)));
        return [new { urls = new[] { $"stun:{host}" } },
                new { urls = new[] { $"turn:{host}?transport=udp", $"turn:{host}?transport=tcp" }, username, credential }];
    }

    public async Task VideoSignal(Guid id, string kind, string data)
    {
        if (kind is not ("offer" or "answer" or "ice") || string.IsNullOrEmpty(data) ||
            data.Length > (kind == "ice" ? 4096 : 49152)) throw new HubException("Invalid video signal.");
        var peer = calls.Peer(id, Context.ConnectionId);
        await Clients.Client(peer).SendAsync("VideoEvent", new { id, kind, data });
    }

    public async Task VideoEnd(Guid id)
    {
        if (calls.End(id, Context.ConnectionId) is { } peer)
            await Clients.Client(peer).SendAsync("VideoEvent", new { id, kind = "ended" });
    }

    public override async Task OnDisconnectedAsync(Exception? exception)
    {
        if (calls.Disconnect(Context.ConnectionId) is { } call)
            await Clients.Client(call.Peer).SendAsync("VideoEvent", new { id = call.Id, kind = "ended" });
        await base.OnDisconnectedAsync(exception);
    }
}

public sealed class RingTimeout(VideoCalls calls, IHubContext<DirectHub> hub) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(2));
        while (await timer.WaitForNextTickAsync(ct))
            foreach (var call in calls.Expire(DateTimeOffset.UtcNow))
                await hub.Clients.Clients(call.From, call.To).SendAsync("VideoEvent", new { id = call.Id, kind = "timeout" }, ct);
    }
}
