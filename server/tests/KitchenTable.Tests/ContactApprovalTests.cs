using KitchenTable.Domain;
using Xunit;

namespace KitchenTable.Tests;

public class ContactApprovalTests
{
    [Fact, Trait("Category", "Unit")]
    public void Only_pending_requests_inside_the_ten_minute_window_can_change()
    {
        var start = DateTime.UtcNow;
        var end = start + ContactApprovalPolicy.Lifetime;
        Assert.Equal(start.AddMinutes(10), end);
        Assert.True(ContactApprovalPolicy.CanDecide("pending", end, end.AddTicks(-1)));
        Assert.False(ContactApprovalPolicy.CanDecide("pending", end, end));
        Assert.False(ContactApprovalPolicy.CanDecide("approved", end, start));
        Assert.False(ContactApprovalPolicy.CanDecide("rejected", end, start));
    }
}
