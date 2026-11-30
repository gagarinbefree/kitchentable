using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class TurnAccessTests
{
    [Fact, Trait("Category", "Unit")]
    public void Accepts_only_the_installation_key_as_a_bearer_credential()
    {
        Assert.NotNull(TurnAccess.KeyDigest("Bearer " + new string('a', 64)));
        Assert.Null(TurnAccess.KeyDigest("Bearer 100001"));
        Assert.Null(TurnAccess.KeyDigest("Bearer " + new string('z', 64)));
        Assert.Null(TurnAccess.KeyDigest(""));
    }
}
