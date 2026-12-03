using System.Net;
using KitchenTable.Domain;
using KitchenTable.Infrastructure;
using Microsoft.AspNetCore.Http;
using Xunit;

namespace KitchenTable.Tests;

public class RegistrationLimitTests
{
    [Fact, Trait("Category", "Unit")]
    public void Quota_allows_existing_identity_and_limits_only_new_registrations()
    {
        var now = DateTimeOffset.Parse("2026-12-03T10:00:00Z");
        Assert.True(RegistrationLimit.Allowed(true, 99, now, now));
        Assert.True(RegistrationLimit.Allowed(false, 19, now, now));
        Assert.False(RegistrationLimit.Allowed(false, 20, now, now));
        Assert.True(RegistrationLimit.Allowed(false, 20, now.AddHours(-1), now));
    }

    [Fact, Trait("Category", "Unit")]
    public void Only_the_trusted_gateway_can_provide_the_forwarded_client_address()
    {
        var context = new DefaultHttpContext();
        context.Connection.RemoteIpAddress = IPAddress.Parse("192.0.2.3");
        context.Request.Headers["X-Forwarded-For"] = "198.51.100.1";
        Assert.Equal("192.0.2.3", ClientAddress.Get(context, IPAddress.Parse("192.0.2.4")));
        Assert.Equal("198.51.100.1", ClientAddress.Get(context, IPAddress.Parse("192.0.2.3")));
        context.Request.Headers["X-Forwarded-For"] = "198.51.100.1, 198.51.100.2";
        Assert.Equal("192.0.2.3", ClientAddress.Get(context, IPAddress.Parse("192.0.2.3")));
    }
}
