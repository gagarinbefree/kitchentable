using System.Collections.Concurrent;
using KitchenTable.Domain;

namespace KitchenTable.Infrastructure;

public readonly record struct RegistrationResult(long Number, DateTimeOffset? AddressReset = null,
    DateTimeOffset? GlobalReset = null, string Session = "");

// The index is only an admission hint. Firestore authenticates every accepted request.
public sealed class RegistrationAdmission(Func<DateTimeOffset> now)
{
    private readonly SemaphoreSlim admission = new(1);
    private readonly ConcurrentDictionary<string, byte> known = new(StringComparer.Ordinal);
    private readonly Dictionary<string, DateTimeOffset> addresses = new();
    private DateTimeOffset globalReset;

    // Called during startup, before the HTTP listener starts.
    internal void RememberDevice(string digest) => known.TryAdd(digest, 0);
    internal void RestoreWindow(string? addressHash, DateTimeOffset reset)
    {
        if (addressHash is null) globalReset = reset;
        else addresses[addressHash] = reset;
    }

    public async Task<long> Identify(string digest, string addressHash,
        Func<CancellationToken, Task<RegistrationResult>> lookup, CancellationToken ct)
    {
        if (known.ContainsKey(digest))
        {
            try { return (await lookup(ct)).Number; }
            catch (RegistrationLimitException) { known.TryRemove(digest, out _); throw; }
        }
        await admission.WaitAsync(ct);
        try
        {
            var time = now();
            if (!known.ContainsKey(digest))
            {
                if (globalReset > time) throw new RegistrationLimitException(true, globalReset);
                if (addresses.GetValueOrDefault(addressHash) > time)
                    throw new RegistrationLimitException(false, addresses[addressHash]);
            }
            try
            {
                var result = await lookup(ct);
                known.TryAdd(digest, 0);
                if (result.AddressReset is {} local) CloseLocal(addressHash, local, time);
                if (result.GlobalReset is {} global) globalReset = global;
                return result.Number;
            }
            catch (RegistrationLimitException limit)
            {
                if (limit.Global) globalReset = limit.Reset;
                else CloseLocal(addressHash, limit.Reset, time);
                throw;
            }
        }
        finally { admission.Release(); }
    }

    private void CloseLocal(string addressHash, DateTimeOffset reset, DateTimeOffset time)
    {
        foreach (var key in addresses.Where(p => p.Value <= time).Select(p => p.Key).ToArray())
            addresses.Remove(key);
        addresses[addressHash] = reset;
    }
}
