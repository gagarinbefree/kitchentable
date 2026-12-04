using KitchenTable.Domain;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class ContactApprovalTests
{
    [Fact, Trait("Category", "Unit")]
    public async Task Concurrent_mail_notifications_wake_an_idle_worker_and_coalesce_while_it_is_busy()
    {
        using var wakeup = new ApprovalMailWakeup();
        var waiting = wakeup.WaitAsync(TimeSpan.FromSeconds(5), CancellationToken.None);
        wakeup.Notify();
        Assert.True(await waiting);

        Parallel.For(0, 50, _ => wakeup.Notify());
        Assert.True(await wakeup.WaitAsync(TimeSpan.Zero, CancellationToken.None));
        Assert.False(await wakeup.WaitAsync(TimeSpan.Zero, CancellationToken.None));
    }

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
