using System.Globalization;
using KitchenTable.Application;
using KitchenTable.Domain;
using KitchenTable.Infrastructure;
using MediatR;
using Microsoft.AspNetCore.SignalR;

namespace KitchenTable.Hubs;

public sealed partial class DirectHub(ISender mediator, VideoCalls calls, IConfiguration configuration, FirebaseSubscriberTokens firebase, FirestoreContactProjection projection, ILogger<DirectHub> logger) : Hub
{
    public long MyNumber() => long.Parse(Context.UserIdentifier!, CultureInfo.InvariantCulture);

    public string FirebaseToken() => firebase.ForSubscriber(MyNumber())
        ?? throw new HubException("Firebase sign-in is unavailable.");

    public async Task<List<long>> Contacts()
    {
        var owner = MyNumber();
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(Context.ConnectionAborted);
            timeout.CancelAfter(TimeSpan.FromSeconds(5));
            await projection.Sync(owner, timeout.Token);
        }
        catch (Exception error) when (!Context.ConnectionAborted.IsCancellationRequested)
        {
            logger.LogWarning(error, "Could not synchronize test Firebase contacts.");
        }
        return await mediator.Send(new ListContacts(owner), Context.ConnectionAborted);
    }
    public Task<string> CreateInvite() => mediator.Send(new CreateContactInvite(MyNumber()), Context.ConnectionAborted);

    public Task<long> PreviewInvite(string token) => Resolve(new PreviewContactInvite(MyNumber(), token));

    public async Task<long> AcceptInvite(string token)
    {
        var owner = await Resolve(new AcceptContactInvite(MyNumber(), token));
        await Clients.Users(Context.UserIdentifier!, owner.ToString(CultureInfo.InvariantCulture)).SendAsync("ContactsChanged");
        return owner;
    }

    public async Task HideContact(long peer)
    {
        var changed = await mediator.Send(new HideContact(MyNumber(), peer), Context.ConnectionAborted);
        if (changed)
            await Clients.User(Context.UserIdentifier!).SendAsync("ContactsChanged");
    }

    private async Task<long> Resolve(IRequest<long> request)
    {
        try { return await mediator.Send(request, Context.ConnectionAborted); }
        catch (MessageRuleException error) { throw new HubException(error.Message, error); }
    }

    public async Task<List<DirectRow>> History(long after)
    {
        var owner = MyNumber();
        var history = await mediator.Send(new ReadInbox(owner, after), Context.ConnectionAborted);
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(Context.ConnectionAborted);
            timeout.CancelAfter(TimeSpan.FromSeconds(5));
            await projection.SyncHistory(owner, timeout.Token);
        }
        catch (Exception error) when (!Context.ConnectionAborted.IsCancellationRequested)
        {
            logger.LogWarning(error, "Could not synchronize test Firebase history.");
        }
        return history;
    }

    public async Task<long> SendTo(long recipient, Guid token, string? text)
    {
        var sender = MyNumber();
        long id;
        try { id = await mediator.Send(new SendDirect(sender, recipient, token, text), Context.ConnectionAborted); }
        catch (MessageRuleException error) { throw new HubException(error.Message, error); }
        await Clients.Users(Context.UserIdentifier!, recipient.ToString(CultureInfo.InvariantCulture)).SendAsync("MessagesAvailable");
        return id;
    }
}
