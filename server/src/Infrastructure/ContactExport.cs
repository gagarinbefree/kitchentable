namespace KitchenTable.Infrastructure;

public sealed record ContactExportEntry(long Owner, long Peer, bool Hidden);

public static class ContactExport
{
    public static IEnumerable<ContactExportEntry> Entries(Contact contact)
    {
        yield return new(contact.FirstNumber, contact.SecondNumber, contact.HiddenByFirst);
        yield return new(contact.SecondNumber, contact.FirstNumber, contact.HiddenBySecond);
    }
}
