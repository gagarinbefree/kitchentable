using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class ContactProjectionTests
{
    [Fact, Trait("Category", "Unit")]
    public void Plans_only_new_or_changed_visibility()
    {
        var previous = new Dictionary<long, bool> { [7] = false, [8] = true };
        var current = new Dictionary<long, bool> { [7] = false, [8] = false, [9] = true };
        var changed = ContactProjection.Changes(previous, current);
        Assert.Equal(new[] { 8L, 9L }, changed.Keys.Order());
        Assert.False(changed[8]);
        Assert.True(changed[9]);
    }
}
