using KitchenTable.Domain;
using Xunit;

namespace KitchenTable.Tests;

[Trait("Category", "Unit")]
public class VideoCallTests
{
    [Fact]
    public void Only_the_invited_connection_can_accept_and_exchange_signals()
    {
        var calls = new VideoCalls();
        calls.Ready(1, "a");
        calls.Ready(2, "b");
        calls.Ready(3, "c");
        var id = Guid.NewGuid();
        Assert.Equal("b", calls.Start(id, 1, "a", 2));
        Assert.Throws<MessageRuleException>(() => calls.Start(Guid.NewGuid(), 3, "c", 2));
        Assert.Throws<MessageRuleException>(() => calls.Peer(id, "a"));
        Assert.Throws<MessageRuleException>(() => calls.Accept(id, "c"));
        Assert.Throws<MessageRuleException>(() => calls.Accept(id, "a"));
        Assert.Equal("a", calls.Accept(id, "b"));
        Assert.Equal("b", calls.Peer(id, "a"));
        Assert.Throws<MessageRuleException>(() => calls.Peer(id, "c"));
        Assert.Null(calls.End(id, "c"));
        Assert.Equal("a", calls.Disconnect("b")?.Peer);
        Assert.Throws<MessageRuleException>(() => calls.Peer(id, "a"));
        Assert.Throws<MessageRuleException>(() => calls.Start(Guid.NewGuid(), 1, "a", 2));
    }

    [Fact]
    public void Unanswered_calls_expire_and_release_both_participants()
    {
        var calls = new VideoCalls();
        calls.Ready(1, "a");
        calls.Ready(2, "b");
        var id = Guid.NewGuid();
        calls.Start(id, 1, "a", 2);
        Assert.Equal(id, Assert.Single(calls.Expire(DateTimeOffset.UtcNow.AddMinutes(1))).Id);
        Assert.Throws<MessageRuleException>(() => calls.Accept(id, "b"));
        Assert.Equal("a", calls.Start(Guid.NewGuid(), 2, "b", 1));
    }
}
