using KitchenTable.Infrastructure;
using KitchenTable.Domain;
using Xunit;

namespace KitchenTable.Tests;

public class RegistrationAdmissionTests
{
    [Theory, Trait("Category", "Unit")]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Exhausted_window_rejects_unknown_keys_without_store_access(bool global)
    {
        var now = DateTimeOffset.UtcNow;
        var reset = now.AddMinutes(1);
        var reads = 0;
        var gate = new RegistrationAdmission(() => now);
        Task<long> Lookup(string digest, string ip) => gate.Identify(digest, ip, _ =>
        {
            reads++;
            return Task.FromResult(digest == "last"
                ? new RegistrationResult(42, global ? null : reset, global ? reset : null)
                : new RegistrationResult(42));
        }, default);
        Assert.Equal(42L, await Lookup("existing", "a"));
        Assert.Equal(42L, await Lookup("last", "a"));
        await Assert.ThrowsAsync<RegistrationLimitException>(() => Lookup("new", global ? "b" : "a"));
        await Assert.ThrowsAsync<RegistrationLimitException>(() => Lookup("different", "a"));
        Assert.Equal(2, reads);
        Assert.Equal(42L, await Lookup("existing", "a"));
        if (!global) Assert.Equal(42L, await Lookup("other", "b"));
        now = reset;
        Assert.Equal(42L, await Lookup("new", "a"));
    }
}
