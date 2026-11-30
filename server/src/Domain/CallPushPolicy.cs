namespace KitchenTable.Domain;

public static class CallPushPolicy
{
    public static bool CanRing(long caller, long callee, string state,
        DateTimeOffset createdAt, DateTimeOffset now) =>
        caller > 0 && callee > 0 && caller != callee && state == "ringing"
        && createdAt <= now && createdAt.AddSeconds(45) > now;
}
