using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core.Members;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests.Members;

/// <summary>**The mailbox's client, on the member's side** (agent-sharing-spec.md 4.1 and 4.2; a-join-wire.md section 4):
/// the address it calls, how it reads each answer, and what the client keeps of each box.</summary>
[TestClass]
public sealed class SharedLinksMailboxTests
{
    private static readonly string Box = new('a', 32);
    private static readonly Dictionary<string, long> Boxes = new(StringComparer.Ordinal) { [Box] = 0 };

    /// <summary>A transport whose answer the test gives.</summary>
    private sealed class Scripted(Func<CancellationToken, Task<MailboxAnswer>> answer) : ISharedLinksMailboxTransport
    {
        public Task<MailboxAnswer> PostAsync(Uri address, byte[] body, int most, TimeSpan time, CancellationToken cancel) => answer(cancel);
    }

    private static SharedLinksMailboxClient Client(Func<CancellationToken, Task<MailboxAnswer>> answer) =>
        new(new Scripted(answer), "https://example.com/");

    private static SharedLinksMailboxClient Client(MailboxAnswer answer) => Client(_ => Task.FromResult(answer));

    private static MailboxAnswer Json(int status, string body, string? retryAfter = null) => new(status, retryAfter, Encoding.UTF8.GetBytes(body));

    /// <summary>**The client calls only HTTPS, and reads each answer strictly**: no plain HTTP but to a test's loopback, no
    /// user (also an empty one before <c>@</c>), query or fragment; <c>own</c> only for JSON <c>true</c>; a <c>429</c>,
    /// and a <c>503</c> with a Retry-After, hold for their seconds, and a <c>503</c> with none is a refusal; a body past
    /// the call's bytes is no answer. Bug: a channel that sends the boxes to another host, a message that a stranger put
    /// read as the hub's, or a <c>503</c> of a proxy that ends a code.</summary>
    [TestMethod]
    public async Task TheClientCallsOnlyHttpsAndReadsEachAnswerStrictly()
    {
        var transport = new Scripted(_ => Task.FromResult(Json(200, "{}")));
        foreach (var bad in new[] { "http://example.com/", "https://user@example.com/", "https://@example.com/", "https://example.com/?a=1",
                                    "https://example.com/#a", "ftp://example.com/" })
            Assert.ThrowsExactly<ArgumentException>(() => new SharedLinksMailboxClient(transport, bad), bad);
        Assert.ThrowsExactly<ArgumentException>(() => SharedLinksMailboxClient.Loopback(transport, "http://example.com/"));
        Assert.IsNotNull(SharedLinksMailboxClient.Loopback(transport, "http://127.0.0.1:1/"));

        var data = Convert.ToBase64String(new byte[40]);
        string Message(int n, string own) => $"{{\"box\":\"{Box}\",\"n\":{n},\"data\":\"{data}\",\"own\":{own}}}";
        var wait = await Client(Json(200, $"{{\"start\":\"s1\",\"messages\":[{Message(1, "true")},{Message(2, "1")},{Message(3, "\"true\"")}]}}")).WaitAsync(Boxes);
        CollectionAssert.AreEqual(new[] { true, false, false }, wait.Messages.Select(message => message.Own).ToArray());

        async Task<(MailboxFailureKind, int)> Failed(MailboxAnswer answer)
        {
            var failure = await Assert.ThrowsExactlyAsync<SharedLinksMailboxFailure>(() => Client(answer).WaitAsync(Boxes));
            return (failure.Kind, failure.Seconds);
        }
        Assert.AreEqual((MailboxFailureKind.Held, 30), await Failed(Json(429, "{}", "30")));
        Assert.AreEqual((MailboxFailureKind.Held, SharedLinksMailboxClient.RetryDefault), await Failed(Json(503, "{}", "soon")));
        Assert.AreEqual((MailboxFailureKind.Refused, 0), await Failed(Json(503, "{\"error\":\"off\"}")));
        Assert.AreEqual((MailboxFailureKind.Closed, 0), await Failed(Json(404, "{\"error\":\"closed\"}")));
        Assert.AreEqual((MailboxFailureKind.NoAnswer, 0), await Failed(new MailboxAnswer(200, null, new byte[SharedLinksMailboxClient.WaitReadMost + 1])));
        var find = await Assert.ThrowsExactlyAsync<SharedLinksMailboxFailure>(() => Client(Json(429, "{}", "100000")).FindAsync(Box));
        Assert.AreEqual((MailboxFailureKind.Held, SharedLinksMailboxClient.FindHoldMost), (find.Kind, find.Seconds));
        Assert.IsNull(await Client(Json(404, "{\"error\":\"unknown\"}")).FindAsync(Box), "a 404 is no code");
    }

    /// <summary>**The app's end is no answer of the mailbox**: the caller's cancel throws its own
    /// <see cref="OperationCanceledException"/>; a call whose time ran out, and a transport that the app's end disposed,
    /// are no answer. Bug: each close of the app counted as a fault of the platform, with its pause at the next start.</summary>
    [TestMethod]
    public async Task TheAppsEndIsNoAnswerOfTheMailbox()
    {
        using var end = new CancellationTokenSource();
        var call = Client(async cancel =>
        {
            await Task.Delay(Timeout.Infinite, cancel);
            return Json(200, "{}");
        }).WaitAsync(Boxes, cancel: end.Token);
        end.Cancel();
        await Assert.ThrowsAsync<OperationCanceledException>(() => call);
        foreach (var thrown in new Exception[] { new OperationCanceledException(), new ObjectDisposedException("transport") })
            Assert.AreEqual(MailboxFailureKind.NoAnswer,
                            (await Assert.ThrowsExactlyAsync<SharedLinksMailboxFailure>(() => Client(_ => Task.FromException<MailboxAnswer>(thrown)).WaitAsync(Boxes))).Kind,
                            thrown.GetType().Name);
    }

    /// <summary>**What the client keeps of a box goes when no link or code reads it**: its <c>after</c> and its closed state.
    /// Bug: a client that keeps a state of each box that it ever read, for as long as the app runs.</summary>
    [TestMethod]
    public void WhatTheClientKeepsOfABoxGoesWithIt()
    {
        var now = DateTimeOffset.UnixEpoch;
        var boxes = new SharedLinkBoxes();
        var other = new string('b', 32);
        boxes.Took(new MailboxWait("s1", [], new Dictionary<string, long> { [Box] = 7 }, new HashSet<string> { other }), [Box, other], now);
        CollectionAssert.AreEquivalent(new[] { Box, other }, boxes.Known.ToArray());
        boxes.Forget(Box);
        boxes.Forget(other);
        Assert.AreEqual((0, (DateTimeOffset?)null, 0L), (boxes.Known.Count(), boxes.ClosedSince(other), boxes.ToWait([Box], now)[Box]));
    }
}
