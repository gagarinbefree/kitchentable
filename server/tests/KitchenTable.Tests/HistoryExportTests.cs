using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class HistoryExportTests
{
    [Fact, Trait("Category", "Unit")]
    public void Mirrors_each_message_for_both_participants_with_an_ordered_document_id()
    {
        var message = new DirectMessage
        {
            Id = 42, Sender = 100001, Recipient = 100004, Token = Guid.NewGuid(),
            Body = "Привет", SentAt = DateTimeOffset.Parse("2026-01-01T12:00:00Z")
        };
        var entries = HistoryExport.Entries(message).ToArray();
        Assert.Equal(new long[] { 100001, 100004 }, entries.Select(x => x.Owner));
        Assert.All(entries, entry =>
        {
            Assert.Equal("00000000000000000042", entry.DocumentId);
            Assert.Same(message, entry.Message);
        });
    }
}
