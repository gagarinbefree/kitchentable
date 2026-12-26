using MediatR;

namespace KitchenTable.Application;

public record ApprovalView(string Id, long Peer, string Status, DateTime ExpiresAt);
public record SubmitApproval(long Scanner, string Digest, long? Number = null) : IRequest<ApprovalView>;
public record SaveContactProfile(long Subscriber, string Name) : IRequest;
public record DecideApproval(string Id, string Secret, bool Approve) : IRequest<string>;
public sealed class ApprovalFailure(int status, string message) : Exception(message)
{
    public int Status { get; } = status;
}
