using System.Buffers.Binary;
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
    // Link packets include two Base64 layers and group key envelopes.
    public const int MaxLinkSize = 768 * 1024;
    public string Root { get; } = Path.GetFullPath(root);
    private readonly SemaphoreSlim[] locks = Enumerable.Range(0, 64).Select(_ => new SemaphoreSlim(1)).ToArray();
    public SemaphoreSlim Gate(Guid id) => locks[(uint)id.GetHashCode() % locks.Length];
    private readonly SemaphoreSlim[] budgets = Enumerable.Range(0, 64).Select(_ => new SemaphoreSlim(1)).ToArray();
    internal SemaphoreSlim Budget(long owner) => budgets[(uint)owner % budgets.Length];
    public string Ready(long owner, Guid id, bool document = false) =>
        Path.Combine(Root, $"{owner}-{id:D}" + (document ? ".file" : ".photo"));
    private string Partial(long owner, Guid id, bool document = false) =>
        Path.ChangeExtension(Ready(owner, id), document ? ".upload" : ".part");

    public async Task SaveLink(long owner, Guid id, byte[] bytes, CancellationToken ct)
    {
        if (bytes.Length is 0 or > MaxLinkSize) throw new PhotoFailure(413);
        Directory.CreateDirectory(Root);
        var ready = Ready(owner, id);
        if (File.Exists(ready))
        {
            if (!(await File.ReadAllBytesAsync(ready, ct)).SequenceEqual(bytes)) throw new PhotoFailure(409);
            return;
        }
        var part = Partial(owner, id);
        File.Delete(part);
        await AppendCore(owner, id, 0, bytes, bytes.Length, false, ct);
        File.Move(part, ready);
    }

    public async Task<long> Append(long owner, Guid id, long offset, byte[] data, int size, CancellationToken ct, bool document = false)
    {
        if (size <= 0 || size > (document ? ChatDocument.Limit : MaxSize) || data.Length is <= 0 or > ChunkSize ||
            offset < 0 || offset > size - data.Length) throw new PhotoFailure(400);
        Directory.CreateDirectory(Root);
        // File gates protect individual IDs. A second lock serializes quota checks across IDs.
        var budget = document ? Budget(owner) : null;
        if (budget != null) await budget.WaitAsync(ct);
        try { return await AppendCore(owner, id, offset, data, size, document, ct); }
        finally { budget?.Release(); }
    }

    private async Task<long> AppendCore(long owner, Guid id, long offset, byte[] data, int size, bool document, CancellationToken ct)
    {
        var ready = new FileInfo(Ready(owner, id, document));
        if (ready.Exists) return ready.Length;
        var file = new FileInfo(Partial(owner, id, document));
        long length = file.Exists ? file.Length : 0;
        if (length != offset) return length;
        if (document)
        {
            long used = 0;
            foreach (var item in new DirectoryInfo(Root).EnumerateFiles($"{owner}-*"))
                if (item.Extension is ".file" or ".upload" or ".device") used += item.Length;
            if (used - length + size > ChatDocument.Quota)
            {
                if (file.Exists) file.Delete();
                throw new PhotoFailure(413);
            }
        }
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

    // Bounded signature checks for CameraX and MediaRecorder. Never decode on the VPS.
    private static bool VideoContainer(ReadOnlySpan<byte> data)
    {
        if (data.Length < 20) return false;
        if (data[4..8].SequenceEqual("ftyp"u8))
            return data.IndexOf("moov"u8) >= 0 && data.IndexOf("vide"u8) >= 0 && data.IndexOf("mdat"u8) >= 0;
        return data.StartsWith(new byte[] { 0x1a, 0x45, 0xdf, 0xa3 }) &&
            data[..Math.Min(128, data.Length)].IndexOf("webm"u8) >= 0 &&
            (data.IndexOf("V_VP"u8) >= 0 || data.IndexOf("V_AV1"u8) >= 0 || data.IndexOf("V_MPEG4"u8) >= 0);
    }

    // Voice clips use a canonical 44-byte WAV header, mono PCM16 at 16 kHz.
    private static bool VoiceHeader(ReadOnlySpan<byte> header, int size, int seconds)
    {
        int samples = size - 44;
        return seconds is >= 1 and <= 60 && samples >= 3200 && samples % 2 == 0
            && (samples + 31999) / 32000 == seconds
            && header[..4].SequenceEqual("RIFF"u8)
            && BinaryPrimitives.ReadInt32LittleEndian(header[4..]) == size - 8
            && header[8..16].SequenceEqual("WAVEfmt "u8)
            && BinaryPrimitives.ReadInt32LittleEndian(header[16..]) == 16
            && BinaryPrimitives.ReadInt16LittleEndian(header[20..]) == 1
            && BinaryPrimitives.ReadInt16LittleEndian(header[22..]) == 1
            && BinaryPrimitives.ReadInt32LittleEndian(header[24..]) == 16000
            && BinaryPrimitives.ReadInt32LittleEndian(header[28..]) == 32000
            && BinaryPrimitives.ReadInt16LittleEndian(header[32..]) == 2
            && BinaryPrimitives.ReadInt16LittleEndian(header[34..]) == 16
            && header[36..40].SequenceEqual("data"u8)
            && BinaryPrimitives.ReadInt32LittleEndian(header[40..]) == samples;
    }

    public async Task Seal(long owner, Guid id, int size, string hash, CancellationToken ct, bool video = false, int? voiceSeconds = null, bool document = false)
    {
        if (size <= 0 || size > (document ? ChatDocument.Limit : MaxSize) ||
            (document && (video || voiceSeconds.HasValue))) throw new PhotoFailure(400);
        var ready = Ready(owner, id, document);
        var partial = Partial(owner, id, document);
        var path = File.Exists(ready) ? ready : partial;
        if (!File.Exists(path) || new FileInfo(path).Length != size) throw new PhotoFailure(409);
        bool valid;
        await using (var stream = File.OpenRead(path))
        {
            var header = new byte[voiceSeconds.HasValue ? 44 : 12];
            var count = await stream.ReadAtLeastAsync(header, header.Length, false, ct);
            stream.Position = 0;
            var digest = Convert.ToHexStringLower(await SHA256.HashDataAsync(stream, ct));
            if (document) valid = hash == digest;
            else if (voiceSeconds is int seconds)
                valid = !video && count == 44 && hash == digest && VoiceHeader(header, size, seconds);
            else if (video)
            {
                stream.Position = 0;
                var data = new byte[size];
                await stream.ReadExactlyAsync(data, ct);
                valid = hash == digest && VideoContainer(data);
            }
            else valid = count >= 12 && hash == digest && (
                header.AsSpan(0, 8).SequenceEqual(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 }) ||
                (header[0] == 255 && header[1] == 216 && header[2] == 255) ||
                (header.AsSpan(0, 4).SequenceEqual("RIFF"u8) && header.AsSpan(8, 4).SequenceEqual("WEBP"u8)));
        }
        if (!valid)
        {
            if (path == partial) File.Delete(partial);
            throw new PhotoFailure(422);
        }
        if (path == partial)
        {
            var budget = document ? Budget(owner) : null;
            if (budget != null) await budget.WaitAsync(ct);
            try { File.Move(partial, ready); }
            finally { budget?.Release(); }
        }
    }
}
