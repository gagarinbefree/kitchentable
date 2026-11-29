namespace KitchenTable.Domain;

// Calls belong to individual live connections. Reconnecting requires a new invitation.
public sealed class VideoCalls
{
    public sealed record Call(Guid Id, long Caller, string From, long Callee, string To, DateTimeOffset RingUntil, bool Accepted = false);
    private readonly object gate = new();
    private readonly Dictionary<long, string> ready = [];
    private readonly Dictionary<Guid, Call> active = [];

    public void Ready(long number, string connection)
    {
        lock (gate) ready[number] = connection;
    }

    public string Start(Guid id, long caller, string connection, long callee)
    {
        lock (gate)
        {
            if (id == Guid.Empty || caller == callee || ready.GetValueOrDefault(caller) != connection ||
                !ready.TryGetValue(callee, out var target) || active.ContainsKey(id) ||
                active.Values.Any(c => c.Caller == caller || c.Callee == caller || c.Caller == callee || c.Callee == callee))
                throw new MessageRuleException("Call unavailable.");
            active.Add(id, new(id, caller, connection, callee, target, DateTimeOffset.UtcNow.AddSeconds(40)));
            return target;
        }
    }

    public string Accept(Guid id, string connection)
    {
        lock (gate)
        {
            if (!active.TryGetValue(id, out var call) || call.To != connection || call.Accepted ||
                call.RingUntil <= DateTimeOffset.UtcNow) throw new MessageRuleException("Call unavailable.");
            active[id] = call with { Accepted = true };
            return call.From;
        }
    }

    public string Peer(Guid id, string connection)
    {
        lock (gate)
        {
            if (!active.TryGetValue(id, out var call) || !call.Accepted ||
                (call.From != connection && call.To != connection)) throw new MessageRuleException("Call unavailable.");
            return call.From == connection ? call.To : call.From;
        }
    }

    public string? End(Guid id, string connection)
    {
        lock (gate)
        {
            if (!active.TryGetValue(id, out var call) || (call.From != connection && call.To != connection)) return null;
            active.Remove(id);
            return connection == call.From ? call.To : call.From;
        }
    }

    public (Guid Id, string Peer)? Disconnect(string connection)
    {
        lock (gate)
        {
            foreach (var number in ready.Where(x => x.Value == connection).Select(x => x.Key).ToArray())
                ready.Remove(number);
            var call = active.Values.FirstOrDefault(c => c.From == connection || c.To == connection);
            if (call == null) return null;
            active.Remove(call.Id);
            return (call.Id, call.From == connection ? call.To : call.From);
        }
    }

    public Call[] Expire(DateTimeOffset now)
    {
        lock (gate)
        {
            var expired = active.Values.Where(c => !c.Accepted && c.RingUntil <= now).ToArray();
            foreach (var call in expired) active.Remove(call.Id);
            return expired;
        }
    }
}
