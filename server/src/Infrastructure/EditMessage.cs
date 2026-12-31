using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public sealed record EditMessage(string Id, string? Group, long Revision, string? Body = null,
    string? Cipher = null, Guid? LinkId = null, JsonElement? Link = null)
{
    private static bool AutoId(string id) => id.Length == 20 && id.All(char.IsAsciiLetterOrDigit);

    internal static void ValidateTarget(string id, string? group)
    {
        if (string.IsNullOrEmpty(id)) throw new PhotoFailure(400);
        if (group == null)
        {
            if (id.Length > 20 || !long.TryParse(id, NumberStyles.None, CultureInfo.InvariantCulture, out var n) ||
                n <= 0 || (id != n.ToString(CultureInfo.InvariantCulture) && id != n.ToString("D20", CultureInfo.InvariantCulture)))
                throw new PhotoFailure(400);
        }
        else if (!AutoId(group) || !(AutoId(id) || Guid.TryParseExact(id, "D", out _))) throw new PhotoFailure(400);
    }

    public void Validate()
    {
        ValidateTarget(Id, Group);
        if (Revision < 0 || Revision >= int.MaxValue) throw new PhotoFailure(400);
        if ((Body != null ? 1 : 0) + (Cipher != null ? 1 : 0) + (Link != null ? 1 : 0) != 1 ||
            Link.HasValue != LinkId.HasValue || LinkId == Guid.Empty ||
            (Body != null && (string.IsNullOrWhiteSpace(Body) || Body.Length > 2000)) ||
            Cipher is {Length: 0 or > 950000}) throw new PhotoFailure(400);
    }

    private static void CheckCipher(string cipher, HashSet<long> audience)
    {
        try
        {
            using var document = JsonDocument.Parse(cipher);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("v", out var v) ||
                v.ValueKind != JsonValueKind.Number || !v.TryGetInt32(out var version) || version != 1 ||
                !root.TryGetProperty("boxes", out var boxes) || boxes.ValueKind != JsonValueKind.Object ||
                root.EnumerateObject().Count() != 2) throw new PhotoFailure(400);
            var expected = audience.Select(n => n.ToString(CultureInfo.InvariantCulture)).ToHashSet();
            foreach (var box in boxes.EnumerateObject())
            {
                if (!expected.Remove(box.Name)) throw new PhotoFailure(409);
                if (box.Value.ValueKind != JsonValueKind.String || !box.Value.TryGetBytesFromBase64(out var bytes) ||
                    bytes.Length is <= 40 or > 32040) throw new PhotoFailure(400);
            }
            if (expected.Count != 0) throw new PhotoFailure(409);
        }
        catch (JsonException) { throw new PhotoFailure(400); }
    }

    public async Task Execute(FirestoreDb db, long owner, string origin, PhotoFiles disk, CancellationToken ct)
    {
        Validate();
        var records = new PhotoRecords(db);
        LinkPacket? packet = null;
        byte[]? bytes = null;
        string? sha = null;
        if (Link is { } json)
        {
            bytes = Encoding.UTF8.GetBytes(json.GetRawText());
            if (bytes.Length > PhotoFiles.MaxLinkSize) throw new PhotoFailure(413);
            try { packet = json.Deserialize<LinkPacket>(JsonSerializerOptions.Web); }
            catch (JsonException) { throw new PhotoFailure(400); }
            if (packet == null || !packet.Valid(owner)) throw new PhotoFailure(400);
            sha = Convert.ToHexStringLower(SHA256.HashData(bytes));
        }
        var gate = LinkId is Guid id ? disk.Gate(id) : null;
        if (gate != null) await gate.WaitAsync(ct);
        bool staged = false;
        try
        {
            if (LinkId is Guid key)
            {
                if ((await records.Transfer(key).GetSnapshotAsync(ct)).Exists || File.Exists(disk.Ready(owner, key)))
                    throw new PhotoFailure(409);
                await disk.SaveLink(owner, key, bytes!, ct);
                staged = true;
            }
            var result = await db.RunTransactionAsync(async tx =>
            {
                var path = Group == null ? $"subscribers/{owner}" : $"groups/{Group}";
                var message = await tx.GetSnapshotAsync(db.Document($"{path}/messages/{Id}"), ct);
                if (!message.Exists) throw new PhotoFailure(404);
                if (message.GetValue<long>("sender") != owner || message.ContainsField("photoId") ||
                    message.ContainsField("kind")) throw new PhotoFailure(403);
                long Version(DocumentSnapshot doc) => doc.TryGetValue<long>("revision", out var r) ? r : 0;
                if (Version(message) != Revision) throw new PhotoFailure(409);
                var protectedText = message.ContainsField("cipher") || (message.ContainsField("linkId") &&
                    (!message.TryGetValue<bool>("linkEncrypted", out var encrypted) || encrypted));
                if (protectedText && Cipher == null && packet?.Cipher == null) throw new PhotoFailure(409);

                var copies = new List<DocumentReference> { message.Reference };
                var audience = new HashSet<long> { owner };
                var sentAt = message.GetValue<Timestamp>("sentAt");
                DocumentReference? sent = null;
                long? peer = null;
                if (Group == null)
                {
                    peer = message.GetValue<long>("recipient");
                    var other = await tx.GetSnapshotAsync(db.Document($"subscribers/{peer}/messages/{Id}"), ct);
                    if (!other.Exists || other.GetValue<long>("sender") != owner ||
                        other.GetValue<long>("recipient") != peer || Version(other) != Revision ||
                        other.GetValue<long>("id") != message.GetValue<long>("id")) throw new PhotoFailure(409);
                    copies.Add(other.Reference);
                    audience.Add(peer.Value);
                    if (message.TryGetValue<string>("token", out var token))
                    {
                        var proof = await tx.GetSnapshotAsync(db.Document($"{path}/sent/{token}"), ct);
                        if (proof.TryGetValue<long>("id", out var original) && original == message.GetValue<long>("id"))
                            sent = proof.Reference;
                    }
                }
                else
                {
                    var group = db.Document(path);
                    var doc = await tx.GetSnapshotAsync(group, ct);
                    if (!doc.Exists || doc.ContainsField("deleting") || doc.ContainsField("deleted")) throw new PhotoFailure(403);
                    var roster = await tx.GetSnapshotAsync(group.Collection("groupMembers").WhereEqualTo("state", "active"), ct);
                    audience = roster.Documents.Where(m => m.GetValue<Timestamp>("joinedAt") <= sentAt)
                        .Select(m => m.GetValue<long>("number")).ToHashSet();
                    if (!audience.Contains(owner)) throw new PhotoFailure(403);
                }

                if ((Cipher ?? packet?.Cipher) is string cipher) CheckCipher(cipher, audience);
                var recipients = audience.Where(n => n != owner).ToArray();
                var devices = new Dictionary<string, string[]>();
                if (LinkId is Guid transfer)
                {
                    if (!recipients.ToHashSet().SetEquals(packet!.Audience) ||
                        (await tx.GetSnapshotAsync(records.Transfer(transfer), ct)).Exists) throw new PhotoFailure(409);
                    devices = await records.ReadTargets(tx, owner, recipients, origin, ct);
                }
                // Finish reads before writing any copies or retiring the previous link.
                var old = await DeleteMessage.RevokePhoto(tx, db, message, ct, audience);
                if (old is Guid previous)
                    foreach (var user in audience)
                        tx.Set(db.Document($"subscribers/{user}/removals/p{previous:D}"), new { photoId = previous.ToString("D") });
                if (LinkId is Guid next)
                    records.QueueTransfer(tx, owner, next, new(peer, Group), bytes!.Length, sha!, recipients,
                        devices, packet, message.TryGetValue<string>("replyTo", out var reply) ? reply : null);

                var patch = new Dictionary<string,object>
                {
                    ["revision"] = Revision + 1, ["editedAt"] = FieldValue.ServerTimestamp,
                    ["body"] = Body ?? (packet != null ? "Ссылка" : "Обновите KitchenTable для чтения сообщения"),
                    ["cipher"] = (object?)Cipher ?? FieldValue.Delete,
                    ["linkId"] = (object?)LinkId?.ToString("D") ?? FieldValue.Delete,
                    ["linkEncrypted"] = packet == null ? FieldValue.Delete : packet.Cipher != null
                };
                foreach (var copy in copies) tx.Update(copy, patch);
                if (sent != null) tx.Update(sent, "body", FieldValue.Delete);
                if (Group == null)
                {
                    var number = message.GetValue<long>("id");
                    foreach (var user in audience)
                        tx.Set(db.Document($"subscribers/{user}/removals/e{number}"),
                            new { editedId = number, revision = Revision + 1 });
                }
                return (old, empty: recipients.Length == 0 && !devices.ContainsKey(owner.ToString()));
            }, cancellationToken: ct);
            if (result.old is Guid previousId) File.Delete(disk.Ready(owner, previousId));
            if (result.empty && LinkId is Guid unused) File.Delete(disk.Ready(owner, unused));
        }
        catch (PhotoFailure)
        {
            if (staged) File.Delete(disk.Ready(owner, LinkId!.Value));
            throw;
        }
        finally { gate?.Release(); }
    }
}
