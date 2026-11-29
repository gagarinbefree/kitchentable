namespace KitchenTable.Infrastructure;

public static class ContactProjection
{
    public static Dictionary<long, bool> Changes(
        IReadOnlyDictionary<long, bool> previous, IReadOnlyDictionary<long, bool> current)
    {
        return current.Where(pair => !previous.TryGetValue(pair.Key, out var hidden) || hidden != pair.Value)
            .ToDictionary(pair => pair.Key, pair => pair.Value);
    }
}
