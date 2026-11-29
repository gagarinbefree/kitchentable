using KitchenTable.Domain;
using MediatR;

namespace KitchenTable.Application;

public sealed record InviteToVideo(Guid Id, long Caller, string Connection, long Callee) : IRequest<string>;

public sealed class VideoInvitationHandler(IContactStore contacts, VideoCalls calls) : IRequestHandler<InviteToVideo, string>
{
    public async Task<string> Handle(InviteToVideo request, CancellationToken ct)
    {
        if (!(await contacts.List(request.Caller, ct)).Contains(request.Callee) ||
            !(await contacts.List(request.Callee, ct)).Contains(request.Caller))
            throw new MessageRuleException("Call unavailable.");
        return calls.Start(request.Id, request.Caller, request.Connection, request.Callee);
    }
}
