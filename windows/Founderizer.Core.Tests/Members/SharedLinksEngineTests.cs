using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using Founderizer.Core.Members;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests.Members;

/// <summary>One link's engine and the hub's side of its boxes: the puts that the engine wants, opened as the hub opens
/// them, and the hub's answers sealed as the hub seals them.</summary>
internal sealed class EngineRig
{
    private int ids;
    private DateTimeOffset putAt;

    public EngineRig(SharedLinkPurpose kind = SharedLinkPurpose.Join)
    {
        RD = RandomNumberGenerator.GetBytes(32);
        var join = new SharedLinkJoin(RandomNumberGenerator.GetBytes(32), RandomNumberGenerator.GetBytes(32), RandomNumberGenerator.GetBytes(32), RD,
                                      "Sam Rivera", Clock.Now)
        {
            First = new SharedAgentName("Atlas", "Customer Support"), Lookup = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(16)),
            Company = new SharedLinkCompany("Example Labs", "0011223344556677", null), Role = "Sales", Kind = kind,
            Agents = [new SharedLinkJoinAgent(new SharedAgentName("Atlas", "Customer Support"), null)],
        };
        Engine = SharedLinkEngine.Adopt(join, Clock.Now, Guid.NewGuid(), () => "r" + ++ids)!;
    }

    public TestClock Clock { get; } = new();
    public SharedLinkEngine Engine { get; set; }
    public byte[] RD { get; }
    public SharedLinkKeys Keys => Engine.Secrets.Keys;
    /// <summary>The sealed bytes of each put that went, in their order.</summary>
    public List<byte[]> Bytes { get; } = [];

    /// <summary>The puts that the engine wants now, each at least a second after the one before, opened.</summary>
    public List<SharedLinkMessage> Drain()
    {
        var opened = new List<SharedLinkMessage>();
        while (true)
        {
            var at = putAt > Clock.Now ? putAt : Clock.Now;
            if (Engine.TakePut(at) is not { } put) return opened;
            putAt = at + SharedLinkEngine.PutGap;
            Assert.AreEqual(Keys.BoxUp, put.Box);
            Bytes.Add(put.Data);
            opened.Add(SharedLinkWire.Open(Keys.Up, put.Data)!);
        }
    }

    /// <summary>The ops of the puts that the engine wants now.</summary>
    public string Ops() => string.Join(",", Drain().Select(request => request.Text("op")));

    /// <summary>The hub's answer to a request: its id and these fields, sealed with <c>k_down</c>.</summary>
    public void Answer(SharedLinkMessage request, params (string Key, SharedLinkJson Value)[] fields) =>
        Down(SharedLinkJson.Object([("id", SharedLinkJson.Text(request.Text("id")!)), .. fields]));

    public void Down(SharedLinkJson message) => Engine.Received(SharedLinkWire.Seal(Keys.Down, message.Written), Clock.Now);

    /// <summary>An end that comes with <c>k_end</c>.</summary>
    public void End(string state) =>
        Engine.Received(SharedLinkWire.Seal(Keys.End, SharedLinkJson.Object([("state", SharedLinkJson.Text(state))]).Written), Clock.Now);

    /// <summary>The time passes by <paramref name="seconds"/>, and the engine's tick runs.</summary>
    public void Pass(double seconds)
    {
        Clock.Pass(seconds);
        Engine.Tick(Clock.Now);
    }

    public string Check => SharedLinkJoinDigits.Check(Engine.Secrets.Inv, Engine.Secrets.K, RD);

    /// <summary>The engine from its start to the phase checking: the join page, Join, the hub's answer, the let-in.</summary>
    public void ToChecking(long? checkLeft = 3600)
    {
        Engine.Start(Clock.Now);
        Drain();
        var accept = Engine.AskWaiting("accept", [("value", SharedLinkJson.Text(SharedLinkWire.B64u(RD)))], Clock.Now)!;
        Answer(Drain().Single(request => request.Text("id") == accept), ("ok", SharedLinkJson.Flag(true)), ("state", SharedLinkJson.Text("waiting")));
        Pass(5);
        List<(string, SharedLinkJson)> active = [("state", SharedLinkJson.Text("active"))];
        if (checkLeft is { } left) active.Add(("check_left", SharedLinkJson.Number(left)));
        Answer(Drain().Single(request => request.Text("op") == "list"), [.. active]);
        Assert.AreEqual(SharedLinkPhase.Checking, Engine.Link.Phase);
    }

    /// <summary>The engine from its start to the phase active, with the agent Atlas.</summary>
    public void ToActive()
    {
        ToChecking();
        Assert.AreEqual(SharedLinkCheckKind.Right, Engine.Confirm(Check, Clock.Now)!.Value.Kind);
        AnswerActiveList(Drain().Single(request => request.Text("op") == "list"));
        Drain();
    }

    public void AnswerActiveList(SharedLinkMessage list, string company = "Example Labs") =>
        Answer(list, ("state", SharedLinkJson.Text("active")), ("db", SharedLinkJson.Text("g1")),
               ("agents", SharedLinkJson.List([SharedLinkJson.Object([("agent", SharedLinkJson.Text("atlas")), ("name", SharedLinkJson.Text("Atlas")),
                   ("role", SharedLinkJson.Text("Customer Support")), ("newest", SharedLinkJson.Number(0))])])),
               ("company", SharedLinkJson.Object([("name", SharedLinkJson.Text(company))])));
}

/// <summary>**One link's engine** (a-join-wire.md 5b, 9, 9b, 10 and 10b; the Mac's SharedLinkEngine): from the join page to
/// the company, the check and its ends, the owed <c>leave</c>, Leave of the company, Connect and Add device, each driven
/// with a clock of the test and the hub's own seals.</summary>
[TestClass]
public sealed class SharedLinksEngineTests
{
    private static (string, SharedLinkJson) Ok => ("ok", SharedLinkJson.Flag(true));

    /// <summary>**The join goes from the join page to the company through the check** (10b, points 3, 4 and 7): the join
    /// page asks <c>list</c> and the logo; Join sends <c>accept</c> with <c>r_d</c> and sets the step accepted; the number
    /// shows only at the hub's answer and is the hub's; the let-in gives the phase checking, in which nothing goes; the
    /// right digits make the link active and forget <c>r_d</c>, its bytes zeroed. Bug: a number shown before the answer,
    /// a request sent while checking (a false hub learns that the device is there), or <c>r_d</c> kept after the check,
    /// also in memory, where a dump of the process shows it.</summary>
    [TestMethod]
    public void TheJoinGoesFromTheJoinPageToTheCompanyThroughTheCheck()
    {
        var rig = new EngineRig();
        rig.Engine.Start(rig.Clock.Now);
        Assert.AreEqual("list,logo", rig.Ops());
        var accept = rig.Engine.AskWaiting("accept", [("value", SharedLinkJson.Text(SharedLinkWire.B64u(rig.RD)))], rig.Clock.Now);
        Assert.AreEqual((SharedLinkPhase.Waiting, SharedLinkStep.Accepted), (rig.Engine.Link.Phase, rig.Engine.Link.Step));
        var sent = rig.Drain().Single();
        Assert.AreEqual(("accept", SharedLinkWire.B64u(rig.RD), accept), (sent.Text("op"), sent.Text("value"), sent.Text("id")));
        Assert.IsNull(rig.Engine.Number, "no number before the hub's answer");
        rig.Answer(sent, Ok, ("state", SharedLinkJson.Text("waiting")));
        Assert.AreEqual(SharedLinkJoinDigits.Number(rig.Engine.Secrets.Inv, rig.Engine.Secrets.K, rig.RD), rig.Engine.Number);
        rig.Pass(5);
        rig.Answer(rig.Drain().Single(), ("state", SharedLinkJson.Text("active")), ("check_left", SharedLinkJson.Number(3600)));
        Assert.AreEqual((SharedLinkPhase.Checking, rig.Clock.Now.AddSeconds(3600)), (rig.Engine.Link.Phase, rig.Engine.Link.CheckUntil));
        Assert.IsNull(rig.Engine.Number);
        rig.Pass(120);
        Assert.AreEqual("", rig.Ops(), "nothing goes while the person types the digits");
        var rD = rig.Engine.Secrets.RD!;
        Assert.AreEqual(SharedLinkCheckKind.Right, rig.Engine.Confirm(rig.Check[..2] + " " + rig.Check[2..], rig.Clock.Now)!.Value.Kind);
        Assert.AreEqual((SharedLinkPhase.Active, (byte[]?)null, true, (DateTimeOffset?)null),
                        (rig.Engine.Link.Phase, rig.Engine.Secrets.RD, rig.Engine.Secrets.Checked, rig.Engine.Link.CheckUntil));
        Assert.IsTrue(rD.All(b => b == 0), "and its bytes are zeroed");
        rig.AnswerActiveList(rig.Drain().Single());
        Assert.AreEqual("atlas", rig.Engine.Link.Agents.Single().Agent);
        Assert.AreEqual("work", rig.Ops());
    }

    /// <summary>**While its link waits, an ask sends exactly one <c>accept</c>** (10b, point 4): no other op; none while
    /// one is pending or after its answer; and the step is accepted from the first send, also when the answer is lost.
    /// No op of an active link goes while it waits. Bug: an <c>accept</c> whose answer was lost leaves the link offered,
    /// and its wait's end then gives failed with no <c>leave</c> while the hub holds an active link.</summary>
    [TestMethod]
    public void AWaitingLinkSendsExactlyOneAccept()
    {
        var rig = new EngineRig();
        rig.Engine.Start(rig.Clock.Now);
        rig.Drain();
        Assert.IsNull(rig.Engine.AskWaiting("logo", [], rig.Clock.Now));
        Assert.IsNull(rig.Engine.Ask("devices", [], rig.Clock.Now), "no op of an active link while it waits");
        Assert.IsNull(rig.Engine.Connect("whatsapp", "atlas", "en", rig.Clock.Now));
        Assert.IsNotNull(rig.Engine.AskWaiting("accept", [], rig.Clock.Now));
        Assert.IsNull(rig.Engine.AskWaiting("accept", [], rig.Clock.Now), "one pending");
        Assert.AreEqual(SharedLinkStep.Accepted, rig.Engine.Link.Step, "accepted at the first send, with no answer");
        var lost = rig.Drain().Single();
        rig.Pass(5);
        var again = rig.Drain().Single(request => request.Text("op") == "accept");
        Assert.AreEqual(lost.Text("id"), again.Text("id"), "the same request goes again");
        rig.Answer(again, Ok, ("state", SharedLinkJson.Text("waiting")));
        Assert.IsNull(rig.Engine.AskWaiting("accept", [], rig.Clock.Now), "answered");
    }

    /// <summary>**Nothing that the other end sends after the press of Join shows before the check is right** (10b, points 4
    /// and 6; 5b): a logo answer that comes after the press is dropped, also for a request that went before it; a
    /// <c>list</c> with another company changes neither the waiting row nor the check page; only an active link takes the
    /// company. Bug: a false hub that knows the 4 digits from <c>accept</c> on draws them into a picture or a name.</summary>
    [TestMethod]
    public void NothingOfTheOtherEndShowsFromThePressUntilTheCheck()
    {
        var png = ("png", SharedLinkJson.Text(Convert.ToBase64String(StandInHub.Png64())));
        var before = new EngineRig();
        before.Engine.Start(before.Clock.Now);
        before.Answer(before.Drain().Single(request => request.Text("op") == "logo"), Ok, png);
        Assert.AreEqual("0011223344556677", before.Engine.LogosToKeep.Single().Value, "a logo of the join page, before the press");
        var rig = new EngineRig();
        rig.Engine.Start(rig.Clock.Now);
        var logo = rig.Drain().Single(request => request.Text("op") == "logo");
        rig.Engine.AskWaiting("accept", [], rig.Clock.Now);
        rig.Answer(logo, Ok, png);
        Assert.AreEqual((0, (string?)null), (rig.Engine.LogosToKeep.Count, rig.Engine.Link.Logo));
        var accept = rig.Drain().Single(request => request.Text("op") == "accept");
        rig.Answer(accept, Ok, ("state", SharedLinkJson.Text("waiting")));
        rig.Pass(5);
        rig.Answer(rig.Drain().Single(), ("state", SharedLinkJson.Text("waiting")), ("company", SharedLinkJson.Object([("name", SharedLinkJson.Text("Call 5551234"))])));
        Assert.AreEqual("Example Labs", rig.Engine.Link.Company!.Name);
        rig.Pass(5);
        rig.Answer(rig.Drain().Single(), ("state", SharedLinkJson.Text("active")), ("company", SharedLinkJson.Object([("name", SharedLinkJson.Text("Call 5551234"))])));
        Assert.AreEqual((SharedLinkPhase.Checking, "Example Labs"), (rig.Engine.Link.Phase, rig.Engine.Link.Company!.Name));
        rig.Engine.Confirm(rig.Check, rig.Clock.Now);
        rig.AnswerActiveList(rig.Drain().Single(), "Example Labs Two");
        Assert.AreEqual("Example Labs Two", rig.Engine.Link.Company!.Name);
    }

    /// <summary>**The third wrong value of the check ends the try with <c>why</c> wrong** (5b, 9b): a value of another form
    /// counts nothing; each wrong one says how many are left and is kept in the secrets; the third makes the link leave,
    /// and its <c>leave</c> says <c>"why":"wrong"</c>. Bug: unlimited tries (a person guesses the 4 digits), a count that a
    /// typing slip spends, or a leave with no cause, so the hub never tells the owner.</summary>
    [TestMethod]
    public void TheThirdWrongValueLeavesWithWrong()
    {
        var rig = new EngineRig();
        rig.ToChecking();
        var wrong = ((int.Parse(rig.Check, CultureInfo.InvariantCulture) + 1) % 10000).ToString("D4", CultureInfo.InvariantCulture);
        Assert.AreEqual(SharedLinkCheckKind.NotTheForm, rig.Engine.Confirm("12a4", rig.Clock.Now)!.Value.Kind);
        Assert.AreEqual(SharedLinkCheckKind.NotTheForm, rig.Engine.Confirm("123", rig.Clock.Now)!.Value.Kind);
        Assert.AreEqual(new SharedLinkCheck(SharedLinkCheckKind.Wrong, 2), rig.Engine.Confirm(wrong, rig.Clock.Now));
        Assert.AreEqual(new SharedLinkCheck(SharedLinkCheckKind.Wrong, 1), rig.Engine.Confirm(wrong, rig.Clock.Now));
        Assert.AreEqual(2, rig.Engine.Secrets.Wrong);
        Assert.AreEqual(SharedLinkCheckKind.Third, rig.Engine.Confirm(wrong, rig.Clock.Now)!.Value.Kind);
        Assert.AreEqual((SharedLinkPhase.Leaving, SharedLinkCause.Wrong), (rig.Engine.Link.Phase, rig.Engine.Link.LeaveWhy));
        var leave = rig.Drain().Single();
        Assert.AreEqual(("leave", "wrong"), (leave.Text("op"), leave.Text("why")));
        Assert.IsNull(rig.Engine.Confirm(rig.Check, rig.Clock.Now), "no value after the third");
    }

    /// <summary>**The check ends by time** (5b): its end is the let-in's time plus <c>check_left</c>, 604,800 seconds with
    /// none and at most; at that end the link leaves with <c>why</c> time. The wait's 8 days end no check. Bug: a check
    /// that lives for ever, a hub that gives a longer one, or a wait's end that ends a check.</summary>
    [TestMethod]
    public void TheCheckEndsByTimeWithItsDefaultAndItsCap()
    {
        foreach (var (given, life) in new (long?, long)[] { (null, 604_800), (999_999, 604_800), (60, 60) })
        {
            var rig = new EngineRig();
            rig.ToChecking(given);
            var start = rig.Clock.Now;
            Assert.AreEqual(start.AddSeconds(life), rig.Engine.Link.CheckUntil, $"{given}");
            rig.Pass(life - 1);
            Assert.AreEqual(SharedLinkPhase.Checking, rig.Engine.Link.Phase, $"{given}: the wait's 8 days end no check");
            rig.Pass(1);
            Assert.AreEqual((SharedLinkPhase.Leaving, SharedLinkCause.Time), (rig.Engine.Link.Phase, rig.Engine.Link.LeaveWhy), $"{given}");
            Assert.AreEqual("time", rig.Drain().Single().Text("why"));
        }
    }

    /// <summary>**A wait's 8 days end it as its step says** (10b, point 8): in the step offered (no <c>accept</c> went, so
    /// no let-in exists) the link fails and sends nothing; in the step accepted it owes a <c>leave</c> with <c>why</c>
    /// time. Bug: a device whose ask the owner let in sends no leave, and the hub keeps an active link with its licence.</summary>
    [TestMethod]
    public void AWaitsEightDaysEndItAsItsStepSays()
    {
        var offered = new EngineRig();
        offered.Engine.Start(offered.Clock.Now);
        offered.Drain();
        offered.Pass(SharedLinkJoin.WaitDays.TotalSeconds);
        Assert.AreEqual(SharedLinkPhase.Failed, offered.Engine.Link.Phase);
        Assert.AreEqual("", offered.Ops());
        var accepted = new EngineRig();
        accepted.Engine.Start(accepted.Clock.Now);
        accepted.Engine.AskWaiting("accept", [], accepted.Clock.Now);
        accepted.Drain();
        accepted.Pass(SharedLinkJoin.WaitDays.TotalSeconds);
        Assert.AreEqual((SharedLinkPhase.Leaving, SharedLinkCause.Time), (accepted.Engine.Link.Phase, accepted.Engine.Link.LeaveWhy));
        Assert.AreEqual("leave", accepted.Ops());
        var late = new EngineRig();
        late.Engine.Start(late.Clock.Now);
        late.Engine.AskWaiting("accept", [], late.Clock.Now);
        late.Drain();
        late.Pass(TimeSpan.FromDays(7.5).TotalSeconds);
        late.Answer(late.Drain().First(request => request.Text("op") == "list"), ("state", SharedLinkJson.Text("active")));
        late.Pass(TimeSpan.FromDays(1).TotalSeconds);
        Assert.AreEqual(SharedLinkPhase.Checking, late.Engine.Link.Phase, "a let-in late in the wait: its 8 days end no check");
    }

    /// <summary>**An owed <c>leave</c> goes at the request's pace for an hour, then once an hour, and at each start; 30
    /// days after the press the link is left** (10b, point 8); it takes no event meanwhile. Bug: a put each few seconds
    /// for 30 days, a leave that a start of the app forgets, or one that never ends after the hub forgot the ask.</summary>
    [TestMethod]
    public void AnOwedLeaveGoesAtItsPaceAndEndsAfterThirtyDays()
    {
        var rig = new EngineRig();
        rig.ToActive();
        var press = rig.Clock.Now;
        rig.Engine.Leave(press);
        var times = new List<double>();
        for (var second = 0; second <= 4 * 3600; second++)
        {
            if (second > 0) rig.Pass(1);
            times.AddRange(rig.Drain().Select(_ => (rig.Clock.Now - press).TotalSeconds));
        }
        CollectionAssert.AreEqual(new double[] { 0, 5, 15, 35, 75, 135 }, times.Take(6).ToArray());
        var afterHour = times.Where(time => time >= 3600).ToList();
        Assert.IsTrue(afterHour.Zip(afterHour.Skip(1)).All(pair => pair.Second - pair.First == 3600), string.Join(",", afterHour));
        Assert.IsLessThanOrEqualTo(4, afterHour.Count);
        rig.Down(SharedLinkJson.Object([("ev", SharedLinkJson.Text("news")), ("agent", SharedLinkJson.Text("atlas")), ("n", SharedLinkJson.Number(9))]));
        Assert.AreEqual("", rig.Ops(), "a leaving link takes no event");
        rig.Engine = SharedLinkEngine.Kept(rig.Engine.Link, rig.Engine.Secrets);
        rig.Engine.Start(rig.Clock.Now);
        Assert.AreEqual("leave", rig.Ops(), "a start sends it at once");
        rig.Clock.Pass((press + SharedLinkEngine.LeaveDays - rig.Clock.Now).TotalSeconds);
        rig.Engine.Tick(rig.Clock.Now);
        Assert.AreEqual(SharedLinkPhase.Left, rig.Engine.Link.Phase);
    }

    /// <summary>**A leaving link ends at the hub's word** (10b, point 8): the answer of its <c>leave</c>, or <c>ended</c>,
    /// <c>refused</c> or <c>again</c> with <c>k_end</c>; a waiting link takes <c>refused</c> and <c>again</c> as its own
    /// ends, and an active one <c>ended</c>. Bug: a leave sent for 30 days to an ask that the hub refused.</summary>
    [TestMethod]
    public void ALeavingLinkEndsAtTheHubsWord()
    {
        foreach (var state in new[] { "refused", "again", "ended" })
        {
            var rig = new EngineRig();
            rig.Engine.Start(rig.Clock.Now);
            rig.Engine.Leave(rig.Clock.Now);
            rig.End(state);
            Assert.AreEqual(SharedLinkPhase.Left, rig.Engine.Link.Phase, state);
            Assert.AreEqual("", rig.Ops(), state);
        }
        foreach (var (state, phase) in new[] { ("refused", SharedLinkPhase.Refused), ("again", SharedLinkPhase.Again), ("ended", SharedLinkPhase.Failed) })
        {
            var rig = new EngineRig();
            rig.Engine.Start(rig.Clock.Now);
            rig.End(state);
            Assert.AreEqual(phase, rig.Engine.Link.Phase, state);
        }
        var active = new EngineRig();
        active.ToActive();
        active.End("ended");
        Assert.AreEqual(SharedLinkPhase.Ended, active.Engine.Link.Phase);
        var answered = new EngineRig();
        answered.ToActive();
        answered.Engine.Leave(answered.Clock.Now);
        answered.Answer(answered.Drain().Single(), Ok, ("state", SharedLinkJson.Text("ended")));
        Assert.AreEqual(SharedLinkPhase.Left, answered.Engine.Link.Phase);
    }

    /// <summary>**An owed <c>leave</c> that the hub refused goes on, and a leaving link takes no late answer of a message
    /// that a new generation dropped** (10b, point 8): a <c>leave</c> answered with no end goes again as a new request at its
    /// pace; the <c>ok</c> of a dropped message asks no <c>read</c> once the link leaves. Bug: a leave that one refusal
    /// stops until the next start, so the hub keeps the device's link; or a leaving link that still asks the hub.</summary>
    [TestMethod]
    public void AnOwedLeaveGoesOnAfterARefusalAndAsksNothingElse()
    {
        var rig = new EngineRig();
        rig.ToActive();
        rig.Engine.Send("atlas", "Lost on the way", rig.Clock.Now);
        var sent = rig.Drain().Single(request => request.Text("op") == "send");
        rig.Engine.Start(rig.Clock.Now);
        rig.Pass(1);
        rig.Answer(rig.Drain().Single(request => request.Text("op") == "list"), ("state", SharedLinkJson.Text("active")), ("db", SharedLinkJson.Text("g2")),
                   ("agents", SharedLinkJson.List([SharedLinkJson.Object([("agent", SharedLinkJson.Text("atlas")), ("name", SharedLinkJson.Text("Atlas")),
                       ("role", SharedLinkJson.Text("Customer Support")), ("newest", SharedLinkJson.Number(0))])])));
        rig.Drain();
        rig.Engine.Leave(rig.Clock.Now);
        var leave = rig.Drain().Single();
        rig.Answer(sent, Ok, ("n", SharedLinkJson.Number(1)));
        rig.Answer(leave, ("ok", SharedLinkJson.Flag(false)), ("code", SharedLinkJson.Text("unknown")));
        Assert.AreEqual(SharedLinkPhase.Leaving, rig.Engine.Link.Phase);
        rig.Pass(5);
        var again = rig.Drain();
        Assert.AreEqual("leave", string.Join(",", again.Select(request => request.Text("op"))), "no read, and the leave again");
        Assert.AreNotEqual(leave.Text("id"), again.Single().Text("id"), "as a new request, which the hub answers anew");
        rig.Answer(again.Single(), Ok, ("state", SharedLinkJson.Text("ended")));
        Assert.AreEqual(SharedLinkPhase.Left, rig.Engine.Link.Phase);
    }

    /// <summary>**A request with no answer goes again with its id, sealed anew** (the 27 November fix of REPLAY_KEEP): the
    /// hub drops bytes equal to ones that it opened in the last 120 seconds, so each send has a new nonce and new bytes.
    /// Bug: a repeat of the same bytes, which the hub never answers.</summary>
    [TestMethod]
    public void ARequestWithNoAnswerGoesAgainSealedAnew()
    {
        var rig = new EngineRig();
        rig.Engine.Start(rig.Clock.Now);
        var first = rig.Drain().Single(request => request.Text("op") == "list");
        var firstBytes = rig.Bytes[0];
        rig.Pass(5);
        var again = rig.Drain().Single(request => request.Text("op") == "list");
        Assert.AreEqual(first.ToString(), again.ToString(), "the same request");
        Assert.IsFalse(firstBytes.AsSpan(0, 12).SequenceEqual(rig.Bytes[^1].AsSpan(0, 12)), "with a new nonce");
        Assert.IsFalse(firstBytes.AsSpan().SequenceEqual(rig.Bytes[^1]), "and new bytes");
    }

    /// <summary>**Leave of the company becomes this PC's own <c>leave</c> after 120 seconds with no answer, or at a
    /// refusal, with true words** (B9 10.21, point 1): <c>leave_person</c> goes with the PC's time; its answer
    /// <c>ended</c> ends the link; a <c>late</c> goes again once with the hub's time. Bug: a press that does nothing while
    /// the hub does not serve the op, or a page that says the person left the company when only this PC did.</summary>
    [TestMethod]
    public void LeaveOfTheCompanyFallsBackToThisPcsOwnLeave()
    {
        var silent = new EngineRig();
        silent.ToActive();
        Assert.IsNotNull(silent.Engine.LeaveCompany(silent.Clock.Now));
        var asked = silent.Drain().Single();
        Assert.AreEqual(("leave_person", silent.Clock.Now.ToUnixTimeSeconds()), (asked.Text("op"), asked.Whole("at")));
        Assert.IsNull(silent.Engine.LeaveCompany(silent.Clock.Now), "one at a time");
        silent.Pass(119);
        Assert.AreEqual((SharedLinkPhase.Active, false), (silent.Engine.Link.Phase, silent.Engine.Link.LeftAlone));
        silent.Drain();
        silent.Pass(1);
        Assert.AreEqual((SharedLinkPhase.Leaving, true, (SharedLinkCause?)null), (silent.Engine.Link.Phase, silent.Engine.Link.LeftAlone, silent.Engine.Link.LeaveWhy));
        var own = silent.Drain().Single();
        Assert.AreEqual(("leave", (string?)null), (own.Text("op"), own.Text("why")));

        var refused = new EngineRig();
        refused.ToActive();
        refused.Engine.LeaveCompany(refused.Clock.Now);
        refused.Answer(refused.Drain().Single(), ("ok", SharedLinkJson.Flag(false)), ("code", SharedLinkJson.Text("unknown")));
        Assert.AreEqual((SharedLinkPhase.Leaving, true), (refused.Engine.Link.Phase, refused.Engine.Link.LeftAlone));

        var late = new EngineRig();
        late.ToActive();
        late.Engine.LeaveCompany(late.Clock.Now);
        late.Answer(late.Drain().Single(), ("ok", SharedLinkJson.Flag(false)), ("code", SharedLinkJson.Text("late")), ("now", SharedLinkJson.Number(1_800_000_000)));
        var second = late.Drain().Single();
        Assert.AreEqual(("leave_person", 1_800_000_000L), (second.Text("op"), second.Whole("at")));
        late.Answer(second, Ok, ("state", SharedLinkJson.Text("ended")));
        Assert.AreEqual((SharedLinkPhase.Left, false), (late.Engine.Link.Phase, late.Engine.Link.LeftAlone));
    }

    /// <summary>**A Leave of the company goes on through a start of the app, and the company's end is its end** (B9 10.21,
    /// point 1): a start within the 120 seconds sends <c>leave_person</c> again and keeps the press's time; a start after
    /// them is this PC's own <c>leave</c> at once; an <c>ended</c> of the company while the Leave is asked takes the link
    /// away whole, with no "No longer shared". Bug: a press whose Leave a restart forgets for good, or a page that says
    /// the company ended a share that the person left.</summary>
    [TestMethod]
    public void ALeaveOfTheCompanyGoesOnThroughAStart()
    {
        var rig = new EngineRig();
        rig.ToActive();
        var press = rig.Clock.Now;
        rig.Engine.LeaveCompany(press);
        rig.Drain();
        rig.Clock.Pass(30);
        rig.Engine = SharedLinkEngine.Kept(rig.Engine.Link.Clone(), rig.Engine.Secrets);
        rig.Engine.Start(rig.Clock.Now);
        rig.Engine.Tick(rig.Clock.Now);
        var again = rig.Drain().Single(request => request.Text("op") == "leave_person");
        Assert.AreEqual(press.ToUnixTimeSeconds(), again.Whole("at"));
        rig.End("ended");
        Assert.AreEqual(SharedLinkPhase.Left, rig.Engine.Link.Phase, "the company's end of a Leave that it served");

        var late = new EngineRig();
        late.ToActive();
        late.Engine.LeaveCompany(late.Clock.Now);
        late.Clock.Pass(121);
        late.Engine = SharedLinkEngine.Kept(late.Engine.Link.Clone(), late.Engine.Secrets);
        late.Engine.Start(late.Clock.Now);
        Assert.AreEqual((SharedLinkPhase.Leaving, true), (late.Engine.Link.Phase, late.Engine.Link.LeftAlone));
        Assert.AreEqual("leave", late.Ops());
    }

    /// <summary>**A <c>device_remove</c> of a wrong clock goes once more with the time moved** (section 9, <c>at</c>): its
    /// <c>late</c> sends it again with the hub's time, the page sees only that one's answer under the first id, and a
    /// second <c>late</c> is the answer. Bug: a device whose clock is off can never end another of its devices, or a page
    /// that shows a <c>late</c> that the app heals itself.</summary>
    [TestMethod]
    public void ADeviceRemoveOfAWrongClockGoesOnceMore()
    {
        var rig = new EngineRig();
        rig.ToActive();
        var id = rig.Engine.DeviceRemove("0123456789abcdef", rig.Clock.Now)!;
        var first = rig.Drain().Single();
        var late = ("code", SharedLinkJson.Text("late"));
        rig.Answer(first, ("ok", SharedLinkJson.Flag(false)), late, ("now", SharedLinkJson.Number(first.Whole("at")!.Value + 3600)));
        Assert.IsFalse(rig.Engine.Answers.ContainsKey(id), "nothing new for the page");
        var second = rig.Drain().Single();
        Assert.AreEqual(("device_remove", "0123456789abcdef", first.Whole("at") + 3600), (second.Text("op"), second.Text("ref"), second.Whole("at")));
        rig.Answer(second, ("ok", SharedLinkJson.Flag(false)), late, ("now", SharedLinkJson.Number(1)));
        Assert.AreEqual("late", rig.Engine.Answers[id].Text("code"), "a second late is the answer, under the first id");
        Assert.AreEqual("", rig.Ops());
    }

    /// <summary>**Connect offers WhatsApp and Telegram only, and sends the language of the app's screens** (B9 10.21, points
    /// 2 and 3): Discord and an agent that the link does not list send nothing; <c>lang</c> is <c>es</c> for Spanish
    /// screens and <c>en</c> for each other. Bug: a Discord row at the launch, or the hub's chat sentences in English to a
    /// person whose app is in Spanish.</summary>
    [TestMethod]
    public void ConnectOffersWhatsAppAndTelegramInTheScreensLanguage()
    {
        var rig = new EngineRig();
        rig.ToActive();
        Assert.IsNull(rig.Engine.Connect("discord", "atlas", "en", rig.Clock.Now));
        Assert.IsNull(rig.Engine.Connect("whatsapp", "nova", "en", rig.Clock.Now));
        rig.Engine.Connect("whatsapp", "atlas", SharedLinkWords.Language(CultureInfo.GetCultureInfo("es-ES")), rig.Clock.Now);
        rig.Engine.Connect("telegram", "atlas", SharedLinkWords.Language(CultureInfo.GetCultureInfo("fr-FR")), rig.Clock.Now);
        var sent = rig.Drain();
        Assert.AreEqual("connect whatsapp atlas es|connect telegram atlas en",
                        string.Join("|", sent.Select(request => $"{request.Text("op")} {request.Text("app")} {request.Text("agent")} {request.Text("lang")}")));
        Assert.AreEqual("en", SharedLinkWords.Language(CultureInfo.GetCultureInfo("en-US")));
        Assert.IsNull(rig.Engine.RemoveHandle("discord", rig.Clock.Now));
        Assert.IsNotNull(rig.Engine.RemoveHandle("telegram", rig.Clock.Now));
        Assert.AreEqual("telegram", rig.Drain().Single().Text("app"));
    }

    /// <summary>**Add device follows the newest code and gives the 4 digits** (section 9): the answer of the newest of
    /// <c>device_code</c> and <c>device_state</c> by the order in which they went decides the code (a late answer of an
    /// older one changes nothing); <c>device_state</c> gives the letters and the code's asks with their wrong numbers; an
    /// event of another code changes nothing; only a typed text of a number's form goes, as 10 digits; a right number's
    /// answer gives the new device's 4 digits, which a new code takes away. Bug: the Back-and-again of Add device that
    /// shows the old code's end or its 4 digits, an ask that came before the code was known and never shows, or a typing
    /// slip that spends one of the 3 tries.</summary>
    [TestMethod]
    public void AddDeviceFollowsTheNewestCodeAndGivesTheFourDigits()
    {
        var rig = new EngineRig();
        rig.ToActive();
        rig.Engine.DeviceCode(rig.Clock.Now);
        rig.Engine.DeviceState(rig.Clock.Now);
        var sent = rig.Drain();
        var (made, state) = (sent.Single(request => request.Text("op") == "device_code"), sent.Single(request => request.Text("op") == "device_state"));
        rig.Answer(state, Ok, ("code_id", SharedLinkJson.Text("bbbbbbbbbbbbbbbb")),
                   ("code", SharedLinkJson.Object([("code", SharedLinkJson.Text("KTPDQXMJ")), ("until", SharedLinkJson.Number(1_800_000_600))])));
        rig.Answer(made, Ok, ("state", SharedLinkJson.Text("making")), ("code_id", SharedLinkJson.Text("aaaaaaaaaaaaaaaa")));
        Assert.AreEqual(("bbbbbbbbbbbbbbbb", "KTPDQXMJ", 1_800_000_600L), (rig.Engine.Devices.Code, rig.Engine.Devices.Letters, rig.Engine.Devices.Until));
        SharedLinkJson Ev(string ev, string code) => SharedLinkJson.Object([("ev", SharedLinkJson.Text(ev)), ("code_id", SharedLinkJson.Text(code)),
                                                                            ("ask", SharedLinkJson.Text("ask1")), ("kind", SharedLinkJson.Text("pc"))]);
        rig.Down(Ev("device_asks", "aaaaaaaaaaaaaaaa"));
        Assert.AreEqual(0, rig.Engine.Devices.Asks.Count, "an event of another code");
        rig.Down(Ev("device_asks", "bbbbbbbbbbbbbbbb"));
        Assert.AreEqual(new SharedDeviceAsk("ask1", "pc"), rig.Engine.Devices.Asks.Single());
        Assert.IsNull(rig.Engine.DeviceJoin("ask1", "12345 6789", rig.Clock.Now), "9 digits count nothing");
        rig.Engine.DeviceJoin("ask1", "12345 67890", rig.Clock.Now);
        var join = rig.Drain().Single();
        Assert.AreEqual(("device_join", "ask1", "1234567890"), (join.Text("op"), join.Text("ask"), join.Text("number")));
        rig.Answer(join, Ok, ("confirm", SharedLinkJson.Text("0482")));
        Assert.AreEqual("0482", rig.Engine.Devices.Confirm);
        rig.Down(SharedLinkJson.Object([("ev", SharedLinkJson.Text("device_ended")), ("code_id", SharedLinkJson.Text("bbbbbbbbbbbbbbbb")), ("why", SharedLinkJson.Text("done"))]));
        Assert.AreEqual(("done", (string?)null, (string?)null), (rig.Engine.Devices.Ended, rig.Engine.Devices.Code, rig.Engine.Devices.Letters));
        rig.Engine.DeviceState(rig.Clock.Now);
        rig.Answer(rig.Drain().Single(), Ok, ("code_id", SharedLinkJson.Text("cccccccccccccccc")), ("code", SharedLinkJson.Null), ("making", SharedLinkJson.Flag(false)),
                   ("asks", SharedLinkJson.List([SharedLinkJson.Object([("ask", SharedLinkJson.Text("ask2")), ("kind", SharedLinkJson.Text("mac")), ("wrong", SharedLinkJson.Number(1))]),
                                                 SharedLinkJson.Object([("kind", SharedLinkJson.Text("pc"))])])));
        Assert.AreEqual(("cccccccccccccccc", (string?)null), (rig.Engine.Devices.Code, rig.Engine.Devices.Confirm), "a new code: no 4 digits of the old one");
        Assert.AreEqual(new SharedDeviceAsk("ask2", "mac", 1), rig.Engine.Devices.Asks.Single());
    }

    /// <summary>**A kept link reads as its secrets say** (10b, point 7): a record that still says checking while its secret
    /// says the digits were right (the app stopped between the two writes) is active. Bug: a person who typed the right
    /// digits must type them again, after <c>r_d</c> was forgotten, and can never join.</summary>
    [TestMethod]
    public void AKeptCheckWithItsRightDigitsIsActive()
    {
        var rig = new EngineRig();
        rig.ToChecking();
        var secrets = rig.Engine.Secrets.Clone();
        secrets.RD = null;
        secrets.Checked = true;
        var kept = SharedLinkEngine.Kept(rig.Engine.Link.Clone(), secrets);
        Assert.AreEqual((SharedLinkPhase.Active, (DateTimeOffset?)null), (kept.Link.Phase, kept.Link.CheckUntil));
    }

    /// <summary>**A kept record of a phase that this build does not know, or of none, does not decode** (10b, point 7): an
    /// older build installed over a newer one must never run a link in a later phase (it would ask <c>list</c>, hear
    /// active and open the company with no 4 digits). A known phase reads with its fields. Bug: an unknown phase read as
    /// waiting, as round 2 read it.</summary>
    [TestMethod]
    public void AKeptRecordOfAnUnknownPhaseDoesNotDecode()
    {
        var rig = new EngineRig();
        var record = Encoding.UTF8.GetString(SharedLinkFiles.EncodeLink(rig.Engine.Link));
        Assert.Contains("\"phase\":\"waiting\"", record);
        var read = SharedLinkFiles.DecodeLink(Encoding.UTF8.GetBytes(record));
        Assert.AreEqual((rig.Engine.Link.Id, SharedLinkPhase.Waiting, SharedLinkStep.Offered, "Example Labs"), (read.Id, read.Phase, read.Step, read.Company!.Name));
        foreach (var later in new[] { record.Replace("\"phase\":\"waiting\"", "\"phase\":\"verifying\""), record.Replace("\"phase\":\"waiting\",", ""),
                                      record.Replace("\"phase\":\"waiting\"", "\"phase\":3"), record.Replace("\"phase\":\"waiting\"", "\"phase\":\"Waiting\"") })
            Assert.ThrowsExactly<SharedLinkPhaseUnknownException>(() => SharedLinkFiles.DecodeLink(Encoding.UTF8.GetBytes(later)), later[..60]);
    }
}
