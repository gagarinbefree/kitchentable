using KitchenTable.Domain;
using KitchenTable.Infrastructure;
using System.Text.Json;
using Xunit;

namespace KitchenTable.Tests;

[Trait("Category", "Unit")]
public sealed class GroupVideoTests
{
    [Fact]
    public void Notification_identifies_a_group_before_the_camera_is_enabled()
    {
        using var json = JsonDocument.Parse(WebCallPush.CallPayload(false, DateTimeOffset.UtcNow, groupVideo: true));
        var notice = json.RootElement.GetProperty("notification");
        Assert.Contains("групповой видеозвонок", notice.GetProperty("body").GetString());
        Assert.True(notice.GetProperty("data").GetProperty("groupVideo").GetBoolean());
    }

    [Fact]
    public void Declining_and_missing_members_do_not_interrupt_the_others()
    {
        var room = GroupVideoPlan.Create(1, [1,2,3], [4]);
        Assert.Equal(3, room.Pairs.Count);
        Assert.Contains((1L,2L), room.Pairs);
        Assert.Contains((2L,3L), room.Pairs);
        Assert.DoesNotContain(room.Pairs, edge => edge.Item2 == 4);
        Assert.Contains(4L, room.Keep);
        var remaining = GroupVideoPlan.Create(1, [2,3], [4]);
        Assert.Single(remaining.Pairs);
        Assert.Equal((2L,3L), remaining.Pairs.Single());
        Assert.DoesNotContain(4L, remaining.Keep);
    }

    [Fact]
    public void The_caller_can_wait_but_a_lone_user_does_not_get_stuck()
    {
        Assert.Equal(3, GroupVideoPlan.Create(1,[1],[2,3]).Keep.Count);
        Assert.Empty(GroupVideoPlan.Create(1,[1],[]).Keep);
        Assert.Empty(GroupVideoPlan.Create(1,[2],[3]).Keep);
        Assert.Empty(GroupVideoPlan.Create(1,[],[2,3]).Keep);
    }
}
