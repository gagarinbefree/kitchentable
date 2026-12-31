using SkiaSharp;

namespace KitchenTable.Infrastructure;

internal static class PreviewCover
{
    internal const int MaxSourceBytes = 1024 * 1024;
    private const int MaxBytes = 300 * 1024;
    private const int LegacyBytes = 192 * 1024;
    // Keep at most one decoded source bitmap in memory across preview requests.
    private static readonly SemaphoreSlim Encoder = new(1);

    internal static async Task<byte[]?> Prepare(byte[] bytes, bool largeCovers, CancellationToken ct)
    {
        if (bytes.Length > MaxSourceBytes) return null;
        int limit = largeCovers ? MaxBytes : LegacyBytes;
        if (bytes.Length <= limit) return bytes;

        await Encoder.WaitAsync(ct);
        try
        {
            using var data = SKData.CreateCopy(bytes);
            using var codec = SKCodec.Create(data);
            if (codec == null) return null;
            var (width, height) = (codec.Info.Width, codec.Info.Height);
            if (width is <= 0 or > 8192 || height is <= 0 or > 8192 || (long)width * height > 8_000_000)
                return null;

            using var bitmap = new SKBitmap(width, height, SKColorType.Bgra8888, SKAlphaType.Premul);
            if (codec.GetPixels(bitmap.Info, bitmap.GetPixels()) != SKCodecResult.Success) return null;
            using var image = SKImage.FromBitmap(bitmap);
            foreach (var side in new[] { 960, 640 })
            {
                ct.ThrowIfCancellationRequested();
                double scale = Math.Min(1d, (double)side / Math.Max(width, height));
                int w = Math.Max(1, (int)Math.Round(width * scale));
                int h = Math.Max(1, (int)Math.Round(height * scale));
                using var output = new SKBitmap(w, h, SKColorType.Bgra8888, SKAlphaType.Opaque);
                using (var canvas = new SKCanvas(output))
                {
                    canvas.Clear(SKColors.White);
                    canvas.DrawImage(image, new SKRect(0, 0, w, h), new SKSamplingOptions(SKFilterMode.Linear));
                }
                foreach (var quality in new[] { 88, 70, 50 })
                {
                    ct.ThrowIfCancellationRequested();
                    using var jpeg = output.Encode(SKEncodedImageFormat.Jpeg, quality);
                    if (jpeg != null && jpeg.Size <= limit) return jpeg.ToArray();
                }
                if (Math.Max(width, height) <= 640) break;
            }
            return null;
        }
        finally { Encoder.Release(); }
    }
}
