using KitchenTable.Infrastructure;
using Xunit;

namespace KitchenTable.Tests;

public class ContactExportTests
{
    [Fact, Trait("Category", "Unit")]
    public void Preserves_visibility_for_both_sides()
    {
        var row = new Contact { FirstNumber = 100001, SecondNumber = 100004,
            HiddenByFirst = true, HiddenBySecond = false };
        var documents = ContactExport.Entries(row).ToArray();
        Assert.Equal(new ContactExportEntry(100001, 100004, true), documents[0]);
        Assert.Equal(new ContactExportEntry(100004, 100001, false), documents[1]);
    }
}
