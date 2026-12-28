using MediatR;

namespace KitchenTable.Application;

public record ApprovalView(string Id, long Peer, string Status, DateTime ExpiresAt);
public record SubmitApproval(long Scanner, string Digest, long? Number = null) : IRequest<ApprovalView>;
public record SaveContactProfile(long Subscriber, string Name) : IRequest;
public record ModerateSubscriber(string DeviceDigest, long Target, bool? Banned) : IRequest<bool>;
public sealed class SubscriberBannedException : Exception;
public record DecideApproval(string Id, string DeviceDigest, bool Approve) : IRequest<string>;
public sealed class ApprovalFailure(int status, string message) : Exception(message)
{
    public int Status { get; } = status;
}
