namespace KitchenTable.Domain;

public static class ContactApprovalPolicy
{
    public static readonly TimeSpan Lifetime = TimeSpan.FromMinutes(10);
    public static bool CanDecide(string state, DateTime expiresAt, DateTime now) =>
        state == "pending" && now < expiresAt;
}
