using System.Globalization;

namespace KitchenTable.Infrastructure;

public sealed record HistoryExportEntry(long Owner, string DocumentId, DirectMessage Message);

public static class HistoryExport
{
    public static IEnumerable<HistoryExportEntry> Entries(DirectMessage message)
    {
        var id = message.Id.ToString("D20", CultureInfo.InvariantCulture);
        yield return new(message.Sender, id, message);
        yield return new(message.Recipient, id, message);
    }
}
