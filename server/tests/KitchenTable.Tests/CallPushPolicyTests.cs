using KitchenTable.Domain;
using Xunit;

namespace KitchenTable.Tests;

public class CallPushPolicyTests
{
    [Fact, Trait("Category", "Unit")]
    public void Ring_push_requires_a_current_real_call_between_two_subscribers()
    {
        var now = DateTimeOffset.UtcNow;
        Assert.True(CallPushPolicy.CanRing(100001, 100002, "ringing", now.AddSeconds(-1), now));
        Assert.False(CallPushPolicy.CanRing(100001, 100001, "ringing", now, now));
        Assert.False(CallPushPolicy.CanRing(0, 100002, "ringing", now, now));
        Assert.False(CallPushPolicy.CanRing(100001, 100002, "ended", now, now));
        Assert.False(CallPushPolicy.CanRing(100001, 100002, "ringing", now.AddSeconds(-45), now));
        Assert.False(CallPushPolicy.CanRing(100001, 100002, "ringing", now.AddSeconds(1), now));
    }
}
