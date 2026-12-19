using System.Text;
using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public static class ChatDocument
{
    public const int Limit = 20 * 1024 * 1024;
    public const long Quota = 200L * 1024 * 1024;
    private static readonly UTF8Encoding Utf8 = new(false, true);

    public static bool ValidName(string name) =>
        !string.IsNullOrWhiteSpace(name) && name == name.Trim() && !name.EndsWith('.') &&
        !name.Any(c => char.IsControl(c) || "/\\:*?\"<>|".Contains(c) ||
            c is '\u061c' or '\u200e' or '\u200f' or >= '\u2028' and <= '\u202e' or >= '\u2066' and <= '\u2069')
        && Utf8.GetByteCount(name) <= 255;

    // Keep the original display name out of URL logs. Storage uses only the transfer ID.
    public static async Task<string> ReadName(Stream body, CancellationToken ct)
    {
        var buffer = new byte[256];
        var count = await body.ReadAtLeastAsync(buffer, buffer.Length, false, ct);
        if (count < buffer.Length)
        {
            try
            {
                var name = Utf8.GetString(buffer, 0, count);
                if (ValidName(name)) return name;
            }
            catch (DecoderFallbackException) { }
        }
        throw new PhotoFailure(400);
    }

    public static bool Expired(DocumentSnapshot doc) => doc.ContainsField("fileName") &&
        doc.GetValue<Timestamp>("sentAt").ToDateTime() <= DateTime.UtcNow.AddDays(-7);
}
