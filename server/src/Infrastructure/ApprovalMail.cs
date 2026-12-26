using System.Net;
using System.Net.Mail;
using Google.Cloud.Firestore;

namespace KitchenTable.Infrastructure;

public sealed class ApprovalOptions
{
    public string AdminEmail { get; init; } = "gagarinbefree@gmail.com";
    public string Origin { get; init; } = "https://gagarinbefree.clodocd.com:9443";
    public string GoogleClientId { get; init; } = "733048532247-t3m3vt81ui3ghs5atarmn2806c8qm216.apps.googleusercontent.com";
    public string SmtpHost { get; init; } = "smtp.resend.com";
    public int SmtpPort { get; init; } = 587;
    public string From { get; init; } = "noreply@kitchentable.fvds.ru";
    public string SmtpUser { get; init; } = "resend";
    public string PasswordFile { get; init; } = "";
    public bool Ready => GoogleClientId.Length > 0 && SmtpHost.Length > 0 && From.Length > 0 &&
        (SmtpUser.Length == 0 || File.Exists(PasswordFile)) &&
        Uri.TryCreate(Origin, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps;
}

public sealed class ApprovalMailWakeup : IDisposable
{
    private readonly SemaphoreSlim pending = new(0, 1);

    public void Notify()
    {
        lock (pending)
        {
            if (pending.CurrentCount == 0) pending.Release();
        }
    }

    public Task<bool> WaitAsync(TimeSpan timeout, CancellationToken ct) => pending.WaitAsync(timeout, ct);
    public void Dispose() => pending.Dispose();
}

public sealed class ApprovalMail(FirestoreDb db, ApprovalOptions options, TimeProvider clock,
    ApprovalMailWakeup wakeup, ILogger<ApprovalMail> log) : BackgroundService
{
    private const int BatchSize = 10;
    private static readonly TimeSpan IdleInterval = TimeSpan.FromMinutes(2);
    private static readonly TimeSpan RetryInterval = TimeSpan.FromMinutes(1);

    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            var delay = IdleInterval;
            try
            {
                var due = db.Collection("approvalMail").WhereLessThanOrEqualTo("due", Timestamp.FromDateTimeOffset(clock.GetUtcNow()))
                    .OrderBy("due").Limit(BatchSize);
                var query = due;
                while (true)
                {
                    var page = await query.GetSnapshotAsync(ct);
                    foreach (var item in page.Documents)
                    {
                        try
                        {
                            await Deliver(item.Reference, ct);
                        }
                        catch (Exception error) when (!ct.IsCancellationRequested)
                        {
                            log.LogWarning("Approval mail will retry delivery ({ErrorType})", error.GetType().Name);
                            delay = RetryInterval;
                        }
                    }
                    if (page.Count < BatchSize) break;
                    query = due.StartAfter(page.Documents[^1]);
                }
            }
            catch (Exception error) when (!ct.IsCancellationRequested)
            {
                log.LogWarning("Approval mail will retry queue lookup ({ErrorType})", error.GetType().Name);
                delay = RetryInterval;
            }
            await wakeup.WaitAsync(delay, ct);
        }
    }

    private async Task Deliver(DocumentReference reference, CancellationToken ct)
    {
        var job = await db.RunTransactionAsync(async tx =>
        {
            var doc = await tx.GetSnapshotAsync(reference, ct);
            var now = clock.GetUtcNow().UtcDateTime;
            if (!doc.Exists || doc.GetValue<Timestamp>("due").ToDateTime() > now) return null;
            if (doc.GetValue<Timestamp>("expiresAt").ToDateTime() <= now)
            {
                tx.Delete(reference);
                return null;
            }
            tx.Update(reference, "due", Timestamp.FromDateTime(now.AddMinutes(1)));
            return doc;
        }, cancellationToken: ct);
        if (job is null) return;
        var link = $"{options.Origin.TrimEnd('/')}/contacts/review#{reference.Id}/{job.GetValue<string>("secret")}/";
        using var message = new MailMessage(options.From, options.AdminEmail)
        {
            Subject = "KitchenTable — заявка на добавление абонента",
            Body = !job.ContainsField("scanner") ? "" :
                (job.TryGetValue<bool>("byNumber", out var byNumber) && byNumber
                    ? $"Абонент {job.GetValue<long>("scanner")} просит добавить абонента {job.GetValue<long>("owner")} по номеру без QR-кода.\n"
                    : $"Абонент {job.GetValue<long>("scanner")} отсканировал QR абонента {job.GetValue<long>("owner")}.\n") +
                $"Решение доступно до {job.GetValue<Timestamp>("expiresAt").ToDateTime():HH:mm:ss} UTC.\n\n" +
                $"Подтвердить: {link}approve\n\nОтклонить: {link}reject"
        };
        if (job.TryGetValue<string>("kind",out var kind) && kind == "device")
        {
            message.Subject = $"KitchenTable - восстановление номера {job.GetValue<long>("owner")}";
            message.Body = $"Запрошен доступ к номеру {job.GetValue<long>("owner")}. Заявка {reference.Id[..8]}.\n" +
                "Свяжитесь с владельцем по известному вам каналу и сверьте заявку. " +
                "Одобрение позволит заменить ключ и отключить все прежние устройства.\n" +
                $"Срок до {job.GetValue<Timestamp>("expiresAt").ToDateTime():HH:mm:ss} UTC.\n\n" +
                $"Подтвердить {link}approve/device\n\nОтклонить {link}reject/device";
        }
        message.Headers.Add("Resend-Idempotency-Key", "contact-approval/" + reference.Id);
        using var smtp = new SmtpClient(options.SmtpHost, options.SmtpPort) { EnableSsl = true };
        if (options.SmtpUser.Length > 0)
            smtp.Credentials = new NetworkCredential(options.SmtpUser, (await File.ReadAllTextAsync(options.PasswordFile, ct)).TrimEnd('\r','\n'));
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(20));
        await smtp.SendMailAsync(message, timeout.Token);
        await reference.DeleteAsync(cancellationToken: ct);
    }
}
