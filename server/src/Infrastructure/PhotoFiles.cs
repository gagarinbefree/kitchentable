using System.Security.Cryptography;

namespace KitchenTable.Infrastructure;

public sealed class PhotoFailure(int status) : Exception
{
    public int Status { get; } = status;
}

public sealed class PhotoFiles(string root)
{
    public const int MaxSize = 10 * 1024 * 1024;
    public const int ChunkSize = 512 * 1024;
    public string Root { get; } = Path.GetFullPath(root);
    private readonly SemaphoreSlim[] locks = Enumerable.Range(0, 64).Select(_ => new SemaphoreSlim(1)).ToArray();
    public SemaphoreSlim Gate(Guid id) => locks[(uint)id.GetHashCode() % locks.Length];
    public string Ready(long owner, Guid id) => Path.Combine(Root, $"{owner}-{id:D}.photo");
    private string Partial(long owner, Guid id) => Path.ChangeExtension(Ready(owner, id), ".part");

    public async Task<long> Append(long owner, Guid id, long offset, byte[] data, int size, CancellationToken ct)
    {
        if (size is <= 0 or > MaxSize || data.Length is <= 0 or > ChunkSize ||
            offset < 0 || offset > size - data.Length) throw new PhotoFailure(400);
        Directory.CreateDirectory(Root);
        var ready = new FileInfo(Ready(owner, id));
        if (ready.Exists) return ready.Length;
        var file = new FileInfo(Partial(owner, id));
        long length = file.Exists ? file.Length : 0;
        if (length != offset) return length;
        // Leave space for other services and limit unfinished or undelivered photos per installation.
        if (new DriveInfo(Root).AvailableFreeSpace < 512L * 1024 * 1024 ||
            (offset == 0 && Directory.EnumerateFiles(Root, $"{owner}-*").Take(257).Count() >= 256))
            throw new PhotoFailure(507);
        await using var stream = new FileStream(file.FullName, FileMode.OpenOrCreate, FileAccess.Write, FileShare.None);
        stream.Position = offset;
        try { await stream.WriteAsync(data, ct); stream.Flush(true); }
        catch { stream.SetLength(offset); throw; }
        return stream.Length;
    }

    public async Task Seal(long owner, Guid id, int size, string hash, CancellationToken ct)
    {
        var ready = Ready(owner, id);
        var partial = Partial(owner, id);
        var path = File.Exists(ready) ? ready : partial;
        if (!File.Exists(path) || new FileInfo(path).Length != size) throw new PhotoFailure(409);
        bool valid;
        await using (var stream = File.OpenRead(path))
        {
            var header = new byte[12];
            var count = await stream.ReadAtLeastAsync(header, 12, false, ct);
            stream.Position = 0;
            var digest = Convert.ToHexStringLower(await SHA256.HashDataAsync(stream, ct));
            valid = count >= 12 && hash == digest && (
                header.AsSpan(0, 8).SequenceEqual(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 }) ||
                (header[0] == 255 && header[1] == 216 && header[2] == 255) ||
                (header.AsSpan(0, 4).SequenceEqual("RIFF"u8) && header.AsSpan(8, 4).SequenceEqual("WEBP"u8)));
        }
        if (!valid)
        {
            if (path == partial) File.Delete(partial);
            throw new PhotoFailure(422);
        }
        if (path == partial) File.Move(partial, ready);
    }
}
