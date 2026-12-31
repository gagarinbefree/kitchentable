using Google.Cloud.Firestore;
using System.Security.Cryptography;
using System.Text;

namespace KitchenTable.Infrastructure;

public sealed record LinkPacket(long[] Audience, byte[] Data, string? Cipher)
{
    public bool Valid(long owner) => Data is { Length: > 0 } && Audience is { Length: <= 450 }
        && Audience.All(n => n > 0 && n != owner) && Audience.Distinct().Count() == Audience.Length
        && (Cipher == null || Cipher.Length > 0);

    public static bool ValidReply(PhotoTarget target, string? reply) => reply == null ||
        (target.Peer != null ? reply.Length is > 0 and <= 20 && reply.All(char.IsAsciiDigit) :
            (reply.Length == 20 && reply.All(char.IsAsciiLetterOrDigit)) || Guid.TryParseExact(reply, "D", out _));
}

public sealed record PhotoTarget(long? Peer, string? Group, bool Saved = false)
{
    public static bool ValidGroupId(string? id) => id is { Length: > 0 and <= 128 } &&
        id.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_');

    public bool Valid(long owner) => Saved ? owner > 0 && Peer == owner && Group == null :
        Peer.HasValue ? Group == null && Peer > 0 && Peer != owner :
        ValidGroupId(Group) && NewsGroup.CanPublish(Group, owner);
}

public sealed class PhotoRecords(FirestoreDb db)
{
    public DocumentReference Transfer(Guid id) => db.Document($"photoTransfers/{id:D}");
    private DocumentReference Inbox(long owner, Guid id) => db.Document($"subscribers/{owner}/photoInbox/{id:D}");
    private DocumentReference Contact(long owner, long peer) => db.Document($"subscribers/{owner}/contacts/{peer}");
    private static bool Live(DocumentSnapshot group) => group.Exists && !group.ContainsField("deleting") && !group.ContainsField("deleted");
    private static bool Active(DocumentSnapshot member) => member.TryGetValue<string>("state", out var state) && state == "active";

    public async Task<bool> MaySend(long owner, PhotoTarget target, CancellationToken ct)
    {
        if (!target.Valid(owner)) return false;
        if (target.Saved) return true;
        if (target.Peer is long peer)
        {
            var contacts = await db.GetAllSnapshotsAsync([Contact(owner, peer), Contact(peer, owner)], cancellationToken: ct);
            return contacts[0].Exists && !contacts[0].GetValue<bool>("hidden") && contacts[1].Exists;
        }
        var group = db.Document($"groups/{target.Group}");
        var docs = await db.GetAllSnapshotsAsync([group, group.Collection("groupMembers").Document(owner.ToString())], cancellationToken: ct);
        return Live(docs[0]) && Active(docs[1]);
    }

    public Task Publish(long owner, Guid id, PhotoTarget target, int size, string sha, CancellationToken ct,
        int? roundSeconds = null, LinkPacket? link = null, string? replyTo = null, int? voiceSeconds = null, string? fileName = null,
        string? origin = null) =>
        db.RunTransactionAsync(async tx =>
        {
            if (!NewsGroup.CanPublish(target.Group, owner)) throw new PhotoFailure(403);
            if (target.Saved && (!target.Valid(owner) || link != null || replyTo != null))
                throw new PhotoFailure(400);
            var reference = Transfer(id);
            var existing = await tx.GetSnapshotAsync(reference, ct);
            if (existing.Exists)
            {
                if (!Matches(existing, owner, target, size, sha, roundSeconds, link != null, replyTo, voiceSeconds, fileName)) throw new PhotoFailure(409);
                return;
            }
            var body = fileName != null ? "Файл" : link != null ? "Ссылка" : voiceSeconds.HasValue ? "Голосовое сообщение" : roundSeconds.HasValue ? "Видеокружок" : "Фото";
            long[] recipients;
            Dictionary<string,string[]> devices;
            Task<Dictionary<string,string[]>> Targets(long[] peers) =>
                ReadTargets(tx, owner, peers, origin, ct);
            var msg = new Dictionary<string, object>
            {
                ["sender"] = owner,
                ["body"] = body,
                [link == null ? "photoId" : "linkId"] = id.ToString("D"),
                ["sentAt"] = FieldValue.ServerTimestamp
            };
            if (link != null) msg["linkEncrypted"] = link.Cipher != null;
            if (fileName != null)
            {
                msg["fileName"] = fileName;
                msg["fileSize"] = size;
            }
            if (roundSeconds.HasValue) msg["roundSeconds"] = roundSeconds.Value;
            if (voiceSeconds.HasValue) msg["voiceSeconds"] = voiceSeconds.Value;
            if (replyTo != null)
            {
                if (link == null || !LinkPacket.ValidReply(target, replyTo)) throw new PhotoFailure(400);
                msg["replyTo"] = replyTo;
            }
            if (target.Saved)
            {
                recipients = [];
                devices = await Targets(recipients);
                tx.Create(db.Document($"subscribers/{owner}/savedNotes/{id:D}"), msg);
            }
            else if (target.Peer is long peer)
            {
                var counter = db.Document("system/messageCounter");
                var docs = await tx.GetAllSnapshotsAsync([Contact(owner, peer), Contact(peer, owner), counter], cancellationToken: ct);
                if (!docs[0].Exists || docs[0].GetValue<bool>("hidden") || !docs[1].Exists) throw new PhotoFailure(403);
                if (replyTo != null)
                {
                    var source = await tx.GetSnapshotAsync(db.Document($"subscribers/{owner}/messages/{replyTo}"), ct);
                    if (!source.Exists || source.GetValue<long>("sender") != peer || source.GetValue<long>("recipient") != owner)
                        throw new PhotoFailure(403);
                }
                var next = checked(docs[2].GetValue<long>("lastId") + 1);
                devices=await Targets([peer]);
                msg["id"] = next; msg["recipient"] = peer; msg["token"] = id.ToString("D");
                tx.Update(counter, "lastId", next);
                tx.Create(db.Document($"subscribers/{owner}/sent/{id:D}"), new { id = next, recipient = peer, body });
                tx.Create(db.Document($"subscribers/{owner}/messages/{next}"), msg);
                tx.Create(db.Document($"subscribers/{peer}/messages/{next}"), msg);
                tx.Update(Contact(peer, owner), "hidden", false);
                recipients = [peer];
            }
            else
            {
                var group = db.Document($"groups/{target.Group}");
                var header = await tx.GetSnapshotAsync(group, ct);
                if (!Live(header)) throw new PhotoFailure(403);
                var roster = await tx.GetSnapshotAsync(group.Collection("groupMembers").WhereEqualTo("state", "active"), ct);
                var author = roster.Documents.FirstOrDefault(d => d.GetValue<long>("number") == owner);
                if (author == null) throw new PhotoFailure(403);
                if (replyTo != null)
                {
                    var source = await tx.GetSnapshotAsync(group.Collection("messages").Document(replyTo), ct);
                    if (!source.Exists || source.ContainsField("kind") || source.GetValue<long>("sender") == owner ||
                        source.GetValue<Timestamp>("sentAt") < author.GetValue<Timestamp>("joinedAt")) throw new PhotoFailure(403);
                }
                recipients = roster.Documents.Select(d => d.GetValue<long>("number")).Where(n => n != owner).ToArray();
                devices=await Targets(recipients);
                msg["authorName"] = author.GetValue<string>("displayName");
                tx.Create(group.Collection("messages").Document(id.ToString("D")), msg);
            }
            QueueTransfer(tx, owner, id, target, size, sha, recipients, devices, link, replyTo, fileName, roundSeconds, voiceSeconds);
        }, cancellationToken: ct);

    // A note revision has one immutable cover, including when a previous upload is retried.
    public static Guid CoverId(long owner, Guid note, int revision)
    {
        var key = FormattableString.Invariant($"saved-cover/v1/{owner}/{note:D}/{revision}");
        return new Guid(SHA256.HashData(Encoding.UTF8.GetBytes(key)).AsSpan(0, 16), bigEndian: true);
    }

    private async Task<bool> CurrentNote(Transaction tx, long owner, Guid note, int revision, CancellationToken ct)
    {
        var row = await tx.GetSnapshotAsync(db.Document($"subscribers/{owner}/savedNotes/{note:D}"), ct);
        return row.Exists && row.ContainsField("box") && row.TryGetValue<long>("revision", out var current) && current == revision;
    }

    internal Task PublishCover(long owner, Guid note, int revision, int size, string sha, LinkPacket link,
        string origin, CancellationToken ct) => db.RunTransactionAsync(async tx =>
    {
        if (!await CurrentNote(tx, owner, note, revision, ct)) throw new PhotoFailure(409);
        var devices = await ReadTargets(tx, owner, [], origin, ct);
        // Keep the existing encrypted note unchanged. Only the other devices of this owner receive the file.
        QueueTransfer(tx, owner, CoverId(owner, note, revision), new PhotoTarget(owner, null, true),
            size, sha, [], devices, link, null, savedNote: note, revision: revision);
    }, cancellationToken: ct);

    internal async Task<Dictionary<string,string[]>> ReadTargets(Transaction tx, long owner, long[] peers,
        string? origin, CancellationToken ct)
    {
        var rows = await tx.GetAllSnapshotsAsync(peers.Append(owner).Select(n => db.Document($"deviceSets/{n}")),cancellationToken:ct);
        var result = new Dictionary<string,string[]>();
        foreach (var row in rows.Where(row => row.Exists))
        {
            var ids = row.GetValue<string[]>("ids").Where(d=>d!=origin).ToArray();
            if (ids.Length > 0) result[row.Id] = ids;
        }
        return result;
    }

    internal void QueueTransfer(Transaction tx, long owner, Guid id, PhotoTarget target, int size, string sha,
        long[] recipients, Dictionary<string,string[]> devices, LinkPacket? link, string? replyTo,
        string? fileName = null, int? roundSeconds = null, int? voiceSeconds = null,
        Guid? savedNote = null, int revision = 0)
    {
        var reference = Transfer(id);
        var meta = new Dictionary<string, object>
        {
            ["sender"] = owner,
            ["peer"] = target.Peer ?? 0,
            ["group"] = target.Group ?? "",
            ["size"] = size,
            ["sha256"] = sha,
            ["sentAt"] = FieldValue.ServerTimestamp
        };
        if (fileName != null) meta["fileName"] = fileName;
        if (roundSeconds.HasValue) meta["roundSeconds"] = roundSeconds.Value;
        if (voiceSeconds.HasValue) meta["voiceSeconds"] = voiceSeconds.Value;
        if (link != null)
        {
            if (!recipients.ToHashSet().SetEquals(link.Audience)) throw new PhotoFailure(409);
            meta["link"] = true;
            if (savedNote is Guid note)
            {
                meta["savedNote"] = note.ToString("D");
                meta["revision"] = revision;
            }
            if (replyTo != null) meta["replyTo"] = replyTo;
        }
        var pending=devices.ContainsKey(owner.ToString()) ? recipients.Append(owner).ToArray() : recipients;
        foreach (var recipient in pending)
        {
            var entry=new Dictionary<string,object>(meta);
            if (devices.TryGetValue(recipient.ToString(),out var ids)) entry["devices"]=ids;
            tx.Create(Inbox(recipient,id),entry);
        }
        meta = new(meta) { ["total"] = recipients.Length, ["pending"] = pending, ["delivered"] = 0 };
        if (devices.Count>0) meta["devices"]=devices;
        // Pending shrinks after each download. Keep the original audience for recalls after a member leaves.
        if (target.Group != null) meta["recipients"] = recipients;
        tx.Create(reference, meta);
    }

    public static bool Matches(DocumentSnapshot doc, long owner, PhotoTarget target, int size, string sha,
        int? roundSeconds = null, bool link = false, string? replyTo = null, int? voiceSeconds = null, string? fileName = null) =>
        (doc.TryGetValue<string>("fileName", out var name) ? name : null) == fileName &&
        doc.ContainsField("link") == link &&
        (doc.TryGetValue<string>("replyTo", out var source) ? source : null) == replyTo &&
        (doc.TryGetValue<long>("roundSeconds", out var duration) ? duration : 0) == (roundSeconds ?? 0) &&
        (doc.TryGetValue<long>("voiceSeconds", out var spoken) ? spoken : 0) == (voiceSeconds ?? 0) &&
        doc.GetValue<long>("sender") == owner && doc.GetValue<long>("peer") == (target.Peer ?? 0) &&
        doc.GetValue<string>("group") == (target.Group ?? "") && doc.GetValue<long>("size") == size && doc.GetValue<string>("sha256") == sha;

    private async Task<HashSet<long>> Eligible(Transaction tx, DocumentSnapshot transfer, long[] pending, CancellationToken ct)
    {
        if (transfer.TryGetValue<string>("savedNote", out var note) &&
            !await CurrentNote(tx, transfer.GetValue<long>("sender"), Guid.Parse(note), transfer.GetValue<int>("revision"), ct))
            return [];
        var groupId = transfer.GetValue<string>("group");
        if (groupId.Length == 0 || pending.Length == 0) return pending.ToHashSet();
        var group = db.Document($"groups/{groupId}");
        if (!Live(await tx.GetSnapshotAsync(group, ct))) return [];
        var rows = await tx.GetAllSnapshotsAsync(pending.Select(n => group.Collection("groupMembers").Document(n.ToString())), cancellationToken: ct);
        var sent = transfer.GetValue<Timestamp>("sentAt");
        return rows.Where(d => Active(d) && d.GetValue<Timestamp>("joinedAt") <= sent).Select(d => d.GetValue<long>("number")).ToHashSet();
    }

    private static Dictionary<string,string[]> TargetsOf(DocumentSnapshot doc) =>
        doc.TryGetValue<Dictionary<string,string[]>>("devices",out var targets) ? targets : new();

    public Task<bool> CanReceive(long user, Guid id, CancellationToken ct,string? device=null) => db.RunTransactionAsync(async tx =>
    {
        var doc = await tx.GetSnapshotAsync(Transfer(id), ct);
        if (!doc.Exists || ChatDocument.Expired(doc) || !doc.GetValue<long[]>("pending").Contains(user)) return false;
        if (TargetsOf(doc).TryGetValue(user.ToString(),out var ids) && !ids.Contains(device)) return false;
        return (await Eligible(tx, doc, [user], ct)).Contains(user);
    }, cancellationToken: ct);

    // Removing the final pending delivery commits before the file is unlinked. The sweeper retries after a crash.
    public Task<bool> Settle(Guid id, long? ack, CancellationToken ct, string? device=null) => db.RunTransactionAsync(async tx =>
    {
        var reference = Transfer(id);
        var doc = await tx.GetSnapshotAsync(reference, ct);
        if (!doc.Exists) throw new PhotoFailure(404);
        var pending = doc.GetValue<long[]>("pending");
        if (pending.Length > 0 && ChatDocument.Expired(doc))
        {
            foreach (var n in pending) tx.Delete(Inbox(n, id));
            tx.Update(reference, new Dictionary<string, object> { ["pending"] = Array.Empty<long>(), ["expired"] = true });
            return true;
        }
        var eligible = await Eligible(tx, doc, pending, ct);
        var sender = doc.GetValue<long>("sender");
        var devices=TargetsOf(doc);
        var changed = new Dictionary<long,string[]>();
        if (ack == null && devices.Count>0)
        {
            var sets=await tx.GetAllSnapshotsAsync(devices.Keys.Select(n=>db.Document($"deviceSets/{n}")),cancellationToken:ct);
            foreach(var row in sets.Where(s=>s.Exists))
            {
                var keep=devices[row.Id].Intersect(row.GetValue<string[]>("ids")).ToArray();
                if(keep.Length==devices[row.Id].Length) continue;
                if(keep.Length==0) eligible.Remove(long.Parse(row.Id));
                else changed[long.Parse(row.Id)]=keep;
            }
        }
        var revoked = pending.Count(n=>n!=sender && !eligible.Contains(n));
        var delivered=false;
        if(ack is long peer && eligible.Contains(peer))
        {
            if(devices.TryGetValue(peer.ToString(),out var ids))
            {
                if(!ids.Contains(device)) return false;
                if(ids.Length>1) changed[peer]=ids.Where(d=>d!=device).ToArray();
                else delivered=eligible.Remove(peer);
            }
            else delivered=eligible.Remove(peer);
        }
        if (pending.Length!=eligible.Count || changed.Count>0)
        {
            foreach (var n in pending)
            {
                if(!eligible.Contains(n)) { devices.Remove(n.ToString()); tx.Delete(Inbox(n,id)); }
                else if(changed.TryGetValue(n,out var remaining))
                {
                    devices[n.ToString()]=remaining;
                    tx.Update(Inbox(n,id),"devices",remaining);
                }
            }
            tx.Update(reference, new Dictionary<string, object>
            {
                ["devices"] = devices.Count>0 ? devices : FieldValue.Delete,
                ["pending"] = eligible.ToArray(),
                ["total"] = doc.GetValue<long>("total") - revoked,
                ["delivered"] = doc.GetValue<long>("delivered") + (delivered && ack!=sender ? 1 : 0)
            });
        }
        return eligible.Count == 0;
    }, cancellationToken: ct);
}
