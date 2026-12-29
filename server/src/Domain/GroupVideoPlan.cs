namespace KitchenTable.Domain;

// Each accepted participant has one connection to every other participant.
// Only the lower numbered endpoint creates an offer, even on simultaneous joins.
public sealed record GroupVideoPlan(HashSet<long> Keep, HashSet<(long, long)> Pairs)
{
    public static GroupVideoPlan Create(long host, IEnumerable<long> joined, IEnumerable<long> ringing)
    {
        var participants = joined.ToHashSet();
        var keep = new HashSet<long>(participants);
        if (participants.Contains(host)) keep.UnionWith(ringing);
        if (keep.Count < 2) keep.Clear();
        var pairs = (from a in participants from b in participants where a < b select (a,b)).ToHashSet();
        return new(keep, pairs);
    }
}
