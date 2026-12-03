namespace KitchenTable.Domain;

public static class RegistrationLimit
{
    public const int PerAddress = 20;
    public const int GlobalDaily = 500;

    public static bool Allowed(bool existing, long count, DateTimeOffset start, DateTimeOffset now) =>
        existing || now >= start.AddHours(1) || count < PerAddress;

    public static bool GlobalAllowed(long count, DateTimeOffset start, DateTimeOffset now) =>
        now >= start.AddDays(1) || count < GlobalDaily;
}

public sealed class RegistrationLimitException(bool global, DateTimeOffset reset) : Exception
{
    public bool Global { get; } = global;
    public DateTimeOffset Reset { get; } = reset;
}
