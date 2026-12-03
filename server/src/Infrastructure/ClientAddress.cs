using System.Net;

namespace KitchenTable.Infrastructure;

public static class ClientAddress
{
    public static string Get(HttpContext context, IPAddress? trustedGateway)
    {
        var remote = context.Connection.RemoteIpAddress;
        if (remote is not null && remote.IsIPv4MappedToIPv6) remote = remote.MapToIPv4();
        if (trustedGateway is not null && trustedGateway.IsIPv4MappedToIPv6) trustedGateway = trustedGateway.MapToIPv4();
        if (remote is not null && remote.Equals(trustedGateway) &&
            IPAddress.TryParse(context.Request.Headers["X-Forwarded-For"].ToString(), out var client))
        {
            return (client.IsIPv4MappedToIPv6 ? client.MapToIPv4() : client).ToString();
        }
        return remote?.ToString() ?? "unknown";
    }
}
