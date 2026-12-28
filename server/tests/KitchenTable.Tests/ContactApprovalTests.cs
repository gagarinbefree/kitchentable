using KitchenTable.Domain;
using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class ContactApprovalTests
{
    [Theory, Trait("Category", "Unit")]
    [InlineData(false, "запросил")]
    [InlineData(true, "добавлены")]
    public void Contact_notifications_are_informational(bool added, string expected)
    {
        var mail = ApprovalMail.ContactNotice(added, "Иван (100015)", "Рина (100020)", DateTime.UnixEpoch);
        Assert.Contains("Иван (100015)", mail.Body);
        Assert.Contains("Рина (100020)", mail.Body);
        Assert.Contains(expected, mail.Body);
        Assert.Contains("1970", mail.Body);
        Assert.DoesNotContain("http", mail.Body);
        Assert.DoesNotContain("Отклонить", mail.Body);
    }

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
    public void Only_pending_requests_inside_the_24_hour_window_can_change()
    {
        var start = DateTime.UtcNow;
        var end = start + ContactApprovalPolicy.Lifetime;
        Assert.Equal(start.AddHours(24), end);
        Assert.True(ContactApprovalPolicy.CanDecide("pending", end, end.AddTicks(-1)));
        Assert.False(ContactApprovalPolicy.CanDecide("pending", end, end));
        Assert.False(ContactApprovalPolicy.CanDecide("approved", end, start));
        Assert.False(ContactApprovalPolicy.CanDecide("rejected", end, start));
    }
}
