using System;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading.Tasks;
using Founderizer.Core.Members;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests.Members;

/// <summary>**The join half, end to end** (a-join-wire.md sections 5, 10 and 10b; the Mac's SharedLinkJoinCalls and
/// SharedLinkJoinRecords): a code that the person types, <c>find</c>, the six <c>hello</c>s, the take of the offer, Join,
/// the number, the check and the company, each against a stand-in of the platform and of the company's hub that seals
/// as the hub does; and what the PC keeps of a code by its lookup through a start of the app (D183). Example names only.</summary>
[TestClass]
public sealed class SharedLinksJoinTests
{
    private const string Code = "KTPDQXMJ";

    private sealed class Rig : IDisposable
    {
        private readonly TestFolder folder = new();

        public StandInHub Hub { get; } = new();
        public TestClock Clock { get; } = new();
        public MemorySecretBox Box { get; } = new();
        public SharedLinksStore Store { get; private set; }

        public Rig() => Store = Hub.Store(folder.Path, Box, Clock);

        public string Folder => folder.Path;

        /// <summary>A start of the app: a new store on the same folder and box.</summary>
        public void Restart() => Store = Hub.Store(folder.Path, Box, Clock);

        public SharedLinkCodeState? State(string code = Code) => Store.Joins.State(code);

        public MemberLinkView View(Guid link) => Store.Snapshot().Links.Single(view => view.Id == link);

        /// <summary>The code typed, to its join page: the link of its taken offer.</summary>
        public async Task<Guid> JoinPage(string code = Code)
        {
            Assert.IsNotNull(Store.Joins.Start(code, Clock.Now));
            await Pump.Until(Store, Clock, () => State(code)?.Stage == SharedLinkCodeStage.Link);
            return State(code)!.Link!.Value;
        }

        /// <summary>Join pressed, to the number's page, and one more pass, in which the join half counts the number.</summary>
        public async Task<StandInHub.Ask> Number(Guid link, string? name = "Ana García")
        {
            Assert.IsNotNull(Store.Joins.Join(link, name, Clock.Now));
            await Pump.Until(Store, Clock, () => View(link).Number is not null);
            await Pump.Run(Store, Clock);
            var ask = Hub.Asks.Last();
            Assert.AreEqual(ask.Number, View(link).Number, "the number on the PC is the number at the hub");
            return ask;
        }

        /// <summary>A code to the company: the join page, Join, the let-in and the right 4 digits.</summary>
        public async Task<(Guid Link, StandInHub.Ask Ask)> Joined(string code = Code)
        {
            var link = await JoinPage(code);
            var ask = await Number(link);
            Hub.LetIn(ask);
            await Pump.Until(Store, Clock, () => View(link).Link.Phase == SharedLinkPhase.Checking);
            Assert.AreEqual(SharedLinkCheckKind.Right, Store.Joins.Check(link, ask.Check, Clock.Now)!.Value.Kind);
            await Pump.Until(Store, Clock, () => View(link).Link.Agents.Count == 1);
            return (link, ask);
        }

        public int Finds(string code = Code) => Hub.Calls.Count(call => call == "find " + SharedLinkJoinValues.Lookup(code));

        public int Hellos(StandInHub.Code code) => Hub.Calls.Count(call => call == "put " + code.Box);

        /// <summary>Passes one second apart until <paramref name="done"/> holds right after a pass's calls: a wait's answer
        /// that the pass took, before the next pass's step of the join half.</summary>
        public async Task Steps(Func<bool> done)
        {
            for (var i = 0; i < 60; i++)
            {
                Store.Step(Clock.Now);
                await Store.SettleAsync();
                if (done()) return;
                Clock.Pass(1);
            }
            Assert.Fail("the store did not get there");
        }

        /// <summary>The kept state of a code, as the secret box holds it.</summary>
        public JsonElement Kept(string code = Code)
        {
            using var document = JsonDocument.Parse(Box.Read("member-join/" + SharedLinkJoinValues.Lookup(code))!);
            return document.RootElement.Clone();
        }

        public void Dispose() => folder.Dispose();
    }

    /// <summary>**A role's code joins the company end to end**: the join page shows the offer's company, role and agents
    /// before the press; Join needs a name that fits; the number on the PC is the hub's; the let-in gives the check, its
    /// right digits the company, and the member's first message reaches the hub and comes back as a row. Bug: any end of
    /// the wire that differs from the hub's (a key, a seal, a field), so a real join never ends.</summary>
    [TestMethod]
    public async Task ARoleCodeJoinsTheCompanyEndToEnd()
    {
        using var rig = new Rig();
        rig.Hub.AddCode(Code);
        var link = await rig.JoinPage();
        var page = rig.View(link);
        Assert.AreEqual((SharedLinkPhase.Waiting, SharedLinkStep.Offered, "Example Labs", "Sales", SharedLinkPurpose.Join, false),
                        (page.Link.Phase, page.Link.Step, page.Link.Company?.Name, page.Link.Role, page.Link.Kind, page.Member));
        Assert.AreEqual("Atlas · Customer Support", page.Link.JoinAgents.Single().Words.Line);
        Assert.IsNull(rig.Store.Joins.Join(link, null, rig.Clock.Now), "a role's code needs a name");
        Assert.IsNull(rig.Store.Joins.Join(link, "Ana 2", rig.Clock.Now), "a name with a digit does not fit");
        var ask = await rig.Number(link);
        Assert.AreEqual("Ana García", ask.Name);
        Assert.IsTrue(rig.Store.HasMemberLinks, "Join pressed: the PC opens in Member mode");
        rig.Hub.LetIn(ask);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Phase == SharedLinkPhase.Checking);
        Assert.AreEqual(3, rig.View(link).ChecksLeft);
        Assert.AreEqual(SharedLinkCheckKind.Right, rig.Store.Joins.Check(link, ask.Check, rig.Clock.Now)!.Value.Kind);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Agents.Count == 1);
        Assert.IsTrue(rig.Store.Send(link, "atlas", "Hello, Atlas").Sent);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Conversations["atlas"] is { Outbox.Count: 0, Messages.Count: 1 });
        Assert.AreEqual(("you", "Hello, Atlas"), (ask.Chat.Single().Who, ask.Chat.Single().Text));
        Assert.AreEqual(new SharedLinkCodeState(SharedLinkCodeStage.Link, link), rig.State());
    }

    /// <summary>**A person's code sends no name, and a device code shows whose devices it joins** (section 5, step 3;
    /// section 9): Join of a person's code sends <c>accept</c> with no <c>name</c>, also when the page gives one; a device
    /// code's link says its kind, so the page names whose devices it joins. Bug: a name typed into a field that goes
    /// nowhere, or a stranger's device code that joins another person's devices with no page that says whose.</summary>
    [TestMethod]
    public async Task APersonsCodeSendsNoNameAndADeviceCodeSaysWhose()
    {
        using var rig = new Rig();
        rig.Hub.AddCode(Code, role: null, person: "Ana García");
        var link = await rig.JoinPage();
        Assert.AreEqual(("Ana García", (string?)null), (rig.View(link).Link.Person, rig.View(link).Link.Role));
        var ask = await rig.Number(link, "Someone Else");
        Assert.IsNull(ask.Name);
        Assert.IsFalse(ask.Requests.Single(request => request.Text("op") == "accept").Has("name"));

        rig.Hub.AddCode("MHRVDJZX", role: null, person: "Ana García", purpose: SharedLinkPurpose.Device);
        var device = await rig.JoinPage("MHRVDJZX");
        Assert.AreEqual(SharedLinkPurpose.Device, rig.View(device).Link.Kind);
        Assert.IsNull((await rig.Number(device, null)).Name);
    }

    /// <summary>**D183: a refused code keeps its pair and sends nothing until 8 days after its first find that found it**,
    /// through a start of the app and the removal of the link's row; a <c>404</c> before that find starts no clock. Bug:
    /// a device that a refused person can make ask again and again (each press a new pair and a new item for the owner),
    /// or a refusal that a code registered after a <c>404</c> outlives by days on one device and not on another.</summary>
    [TestMethod]
    public async Task ARefusedCodeSendsNothingUntilEightDaysAfterItsFirstFoundFind()
    {
        using var rig = new Rig();
        Assert.IsNotNull(rig.Store.Joins.Start(Code, rig.Clock.Now));
        await Pump.Until(rig.Store, rig.Clock, () => rig.State()?.Line == SharedLinkCodeLine.NotNow);
        rig.Clock.Pass(TimeSpan.FromDays(3).TotalSeconds); // the 404 was 3 days before the code was made
        var code = rig.Hub.AddCode(Code);
        var found = rig.Clock.Now;
        var link = await rig.JoinPage();
        var ask = await rig.Number(link);
        rig.Hub.End(ask, "refused");
        await Pump.Until(rig.Store, rig.Clock, () => rig.State()?.Stage == SharedLinkCodeStage.Line);
        Assert.AreEqual(new SharedLinkCodeLine(SharedLinkCodeLineKind.Refused, "Sam Rivera"), rig.State()!.Line);
        Assert.AreEqual("Sam Rivera did not let this PC in.", SharedLinkWords.English.Line(rig.State()!.Line!));
        var (finds, hellos) = (rig.Finds(), rig.Hellos(code));
        rig.Restart();
        await Pump.Run(rig.Store, rig.Clock, 3);
        Assert.AreEqual(SharedLinkCodeLineKind.Refused, rig.Store.Joins.Start(Code, rig.Clock.Now)!.Line!.Kind);
        await Pump.Run(rig.Store, rig.Clock, 10);
        rig.Store.Remove(link);
        Assert.AreEqual(SharedLinkCodeLineKind.Refused, rig.Store.Joins.Start(Code, rig.Clock.Now)!.Line!.Kind, "the row's removal keeps it");
        rig.Clock.Pass((found + TimeSpan.FromDays(8) - rig.Clock.Now).TotalSeconds - 60);
        Assert.AreEqual(SharedLinkCodeLineKind.Refused, rig.Store.Joins.Start(Code, rig.Clock.Now)!.Line!.Kind, "8 days from the 404 are no end");
        await Pump.Run(rig.Store, rig.Clock, 10);
        Assert.AreEqual((finds, hellos, 1), (rig.Finds(), rig.Hellos(code), rig.Hub.Asks.Count), "no find, no hello and no new pair");
        rig.Clock.Pass(120);
        Assert.AreEqual(SharedLinkCodeStage.Finding, rig.Store.Joins.Start(Code, rig.Clock.Now)!.Stage);
        await Pump.Run(rig.Store, rig.Clock, 3);
        Assert.IsGreaterThan(finds, rig.Finds(), "8 days after the first find that found the code: a new state");
    }

    /// <summary>**After the third number of a code a press sends nothing** (section 10): each <c>again</c> (three wrong
    /// numbers) ends a round with its line, and the next press starts a new round with a new pair; after the third number
    /// the line is that of a code that does not work now, and a press sends nothing in the lookup's 8 days. Bug: a party
    /// that makes the owner type number after number for one code.</summary>
    [TestMethod]
    public async Task AfterTheThirdNumberAPressSendsNothing()
    {
        using var rig = new Rig();
        rig.Hub.AddCode(Code);
        for (var round = 1; round <= 3; round++)
        {
            var link = await rig.JoinPage();
            var ask = await rig.Number(link);
            rig.Hub.End(ask, "again");
            await Pump.Until(rig.Store, rig.Clock, () => rig.State()?.Stage == SharedLinkCodeStage.Line);
            Assert.AreEqual(round < 3 ? SharedLinkCodeLine.Again : SharedLinkCodeLine.NotNow, rig.State()!.Line, $"round {round}");
            Assert.IsFalse(rig.Store.Snapshot().Links.Any(view => view.Id == link), "the store removes the link of the round");
        }
        Assert.AreEqual(3, rig.Hub.Asks.Select(ask => Convert.ToHexString(ask.DeviceKey)).Distinct().Count(), "a new pair for each round");
        var finds = rig.Finds();
        Assert.AreEqual(SharedLinkCodeLine.NotNow, rig.Store.Joins.Start(Code, rig.Clock.Now)!.Line);
        await Pump.Run(rig.Store, rig.Clock, 10);
        Assert.AreEqual(finds, rig.Finds());
    }

    /// <summary>**A row that goes before the join half's pass keeps the end that its link said** (D183): Remove of a
    /// refused company right after its refusal came keeps the refused line and its pair, and a press sends nothing; Remove
    /// right after <c>again</c> counts the number that the PC showed. Bug: a Remove pressed in the second after the
    /// refusal, or a store that took the link away first, gives a fresh pair and a new ask for the owner each press, or
    /// a fourth number.</summary>
    [TestMethod]
    public async Task ARowThatGoesBeforeTheJoinHalfsPassKeepsItsEnd()
    {
        using var rig = new Rig();
        var code = rig.Hub.AddCode(Code);
        var link = await rig.JoinPage();
        rig.Hub.End(await rig.Number(link), "refused");
        await rig.Steps(() => rig.View(link).Link.Phase == SharedLinkPhase.Refused);
        rig.Store.Remove(link);
        Assert.AreEqual(new SharedLinkCodeLine(SharedLinkCodeLineKind.Refused, "Sam Rivera"), rig.Store.Joins.Start(Code, rig.Clock.Now)!.Line);
        var hellos = rig.Hellos(code);
        await Pump.Run(rig.Store, rig.Clock, 5);
        Assert.AreEqual((hellos, 1), (rig.Hellos(code), rig.Hub.Asks.Count), "no hello and no new pair");
        Assert.IsTrue(rig.Kept().TryGetProperty("d", out _), "the refused state keeps its pair");

        const string Other = "MHRVDJZX";
        rig.Hub.AddCode(Other);
        var again = await rig.JoinPage(Other);
        var ask = rig.Hub.Asks.Last();
        rig.Hub.Gate = (path, _) =>
        {
            if (path == "/api/link/wait" && ask.State == "waiting") rig.Hub.End(ask, "again"); // in the wait of the accept's answer
            return null;
        };
        Assert.IsNotNull(rig.Store.Joins.Join(again, "Ana García", rig.Clock.Now));
        await rig.Steps(() => rig.View(again).Link.Phase == SharedLinkPhase.Again);
        rig.Store.Remove(again);
        Assert.AreEqual(SharedLinkCodeLine.Again, rig.State(Other)!.Line);
        Assert.AreEqual(1, rig.Kept(Other).GetProperty("numbered").GetArrayLength(), "the number that the PC showed counts");
    }

    /// <summary>**Two codes that the platform gave one box each take their own offer** (section 5, step 2): the join half
    /// reads each message of the box with each try of that box, not with the first one alone. Bug: a code whose box is
    /// another code's never joins while the first one waits with no offer.</summary>
    [TestMethod]
    public async Task TwoCodesOfOneBoxEachTakeTheirOwnOffer()
    {
        using var rig = new Rig();
        var box = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(16));
        rig.Hub.AddCode(Code, box: box).Silent = true;
        rig.Hub.AddCode("MHRVDJZX", box: box);
        rig.Store.Joins.Start(Code, rig.Clock.Now);
        Assert.IsNotNull(rig.Store.Joins.Start("MHRVDJZX", rig.Clock.Now));
        await Pump.Until(rig.Store, rig.Clock, () => rig.State("MHRVDJZX")?.Stage == SharedLinkCodeStage.Link, most: 30);
        Assert.AreEqual(SharedLinkCodeStage.Finding, rig.State()!.Stage);
    }

    /// <summary>A host of the join half that holds no link, for a test of the join half alone.</summary>
    private sealed class NoLinks : ISharedLinkJoinHost
    {
        public SharedLinkHeld Held(Guid id) => new(SharedLinkHeldKind.Missing);
        public Guid? Adopt(SharedLinkJoin join, DateTimeOffset now, Guid id) => null;
        public string? AskWaiting(Guid id, System.Collections.Generic.IReadOnlyList<(string Key, SharedLinkJson Value)> fields, DateTimeOffset now) => null;
        public SharedLinkCheck? Confirm(Guid id, string typed, DateTimeOffset now) => null;
        public void Leave(Guid id, DateTimeOffset now) { }
        public void Remove(Guid id) { }
        public void WakeUp() { }
    }

    /// <summary>**A shorter hold ends no longer one, and a new try starts with no hold or box of the old one** (section
    /// 10): a <c>429</c> of 30 seconds after one of 600 keeps the line of a code that does not work now; a press after the
    /// try's end shows no line of a hold that passed, and names no box before its own <c>find</c>. Bug: a stranger's short
    /// hold that clears the line of a long one, or a new try that shows an old line or waits on an old box.</summary>
    [TestMethod]
    public void AShorterHoldEndsNoLongerOneAndANewTryStartsClean()
    {
        var clock = new TestClock();
        var joins = new SharedLinkJoins(new MemorySecretBox(), new NoLinks(), "pc");
        var lookup = SharedLinkJoinValues.Lookup(Code);
        var box = new string('b', 32);
        joins.Start(Code, clock.Now);
        joins.Tick(clock.Now);
        CollectionAssert.AreEqual(new[] { lookup }, joins.TakeFinds(clock.Now).ToArray());
        joins.Found(lookup, new SharedLinkFound(box), clock.Now);
        var held = new System.Collections.Generic.HashSet<string> { box };
        joins.Held(held, 600, clock.Now);
        joins.Held(held, 30, clock.Now);
        Assert.AreEqual(SharedLinkCodeLine.NotNow, joins.State(Code)!.Line, "the long hold's line stands");
        clock.Pass(TimeSpan.FromHours(23).TotalSeconds);
        joins.Tick(clock.Now);
        Assert.AreEqual(SharedLinkCodeStage.Line, joins.State(Code)!.Stage, "the try ended by time");
        Assert.AreEqual(SharedLinkCodeStage.Finding, joins.Start(Code, clock.Now)!.Stage, "a new try, with no line of the old hold");
        Assert.AreEqual(0, joins.Boxes().Count, "and no box before its find");
    }

    /// <summary>**The hold of a code's box wakes the client at its end** (section 10): a <c>429</c> of the codes' wait in
    /// the minute after the sixth <c>hello</c> takes the box out of the wait, and the join half's next time is the hold's
    /// end, so the box is read again before the try ends; a hold that passed is no time. Bug: a client that sleeps to the
    /// try's end with the box out of every wait, so an offer that came during the hold is never read.</summary>
    [TestMethod]
    public void TheHoldOfACodesBoxWakesTheClientAtItsEnd()
    {
        var clock = new TestClock();
        var joins = new SharedLinkJoins(new MemorySecretBox(), new NoLinks(), "pc");
        var (lookup, box) = (SharedLinkJoinValues.Lookup(Code), new string('b', 32));
        joins.Start(Code, clock.Now);
        joins.Tick(clock.Now);
        for (var hello = 0; hello < SharedLinkJoins.HellosMost; hello++)
        {
            if (hello > 0) clock.Pass(SharedLinkJoins.HelloGaps[hello - 1].TotalSeconds);
            CollectionAssert.AreEqual(new[] { lookup }, joins.TakeFinds(clock.Now).ToArray());
            joins.Found(lookup, new SharedLinkFound(box), clock.Now);
            Assert.AreEqual(1, joins.TakeHellos(clock.Now).Count);
        }
        var sixth = clock.Now;
        clock.Pass(10);
        joins.Held(new System.Collections.Generic.HashSet<string> { box }, 30, clock.Now);
        Assert.AreEqual(0, joins.WaitBoxes(clock.Now).Count, "the held box is out of the wait");
        Assert.AreEqual(sixth.AddSeconds(40), joins.NextDue(clock.Now), "the hold's end, before the try's");
        clock.Pass(30);
        Assert.AreEqual(sixth + SharedLinkJoins.HelloGaps[SharedLinkJoins.HellosMost - 1], joins.NextDue(clock.Now), "a hold that passed is no time");
        Assert.AreEqual(1, joins.WaitBoxes(clock.Now).Count, "the box is in the wait again");
    }

    /// <summary>A host whose first read of the link is the gap of another thread's pass: the hub ended the link, and that
    /// pass ends the code's try (and zeroes its pair) before Join's change.</summary>
    private sealed class EndedInTheGap(SharedLink waiting, TestClock clock) : ISharedLinkJoinHost
    {
        private SharedLink? ended;

        public SharedLinkJoins? Joins { get; set; }
        public int Accepts { get; private set; }

        public SharedLinkHeld Held(Guid id)
        {
            if (ended is not null) return new(SharedLinkHeldKind.Link, ended);
            ended = waiting.Clone();
            ended.Phase = SharedLinkPhase.Ended;
            Joins!.Tick(clock.Now);
            return new(SharedLinkHeldKind.Link, waiting);
        }

        public Guid? Adopt(SharedLinkJoin join, DateTimeOffset now, Guid id) => null;
        public string? AskWaiting(Guid id, System.Collections.Generic.IReadOnlyList<(string Key, SharedLinkJson Value)> fields, DateTimeOffset now)
        {
            Accepts++;
            return "r1";
        }
        public SharedLinkCheck? Confirm(Guid id, string typed, DateTimeOffset now) => null;
        public void Leave(Guid id, DateTimeOffset now) { }
        public void Remove(Guid id) { }
        public void WakeUp() { }
    }

    /// <summary>**A Join whose try a pass ends in the same moment sends no <c>accept</c>** (section 5, step 3): the value
    /// is read with the code's state under its lock, and the press counts only while the code still holds the link. Bug: a
    /// Join pressed as the hub ended the ask, whose <c>accept</c> carries the 32 zero bytes of the pair that the pass
    /// zeroed, or that marks an ended try as pressed.</summary>
    [TestMethod]
    public async Task AJoinWhoseTryAPassEndsInTheSameMomentSendsNoAccept()
    {
        using var rig = new Rig();
        rig.Hub.AddCode(Code);
        var link = await rig.JoinPage();
        var host = new EndedInTheGap(rig.View(link).Link, rig.Clock);
        var joins = new SharedLinkJoins(rig.Box, host, "pc");
        host.Joins = joins;
        Assert.IsNull(joins.Join(link, "Ana García", rig.Clock.Now));
        Assert.AreEqual((0, new SharedLinkCodeState(SharedLinkCodeStage.Ended)), (host.Accepts, joins.State(Code)));
    }

    /// <summary>**A take that the box does not keep is undone whole** (section 5, step 2): while the box refuses the list of
    /// lookups, the code takes no offer, the store holds no link, and the take comes again once the box keeps it. Bug: an
    /// undo that goes back to the take's own bytes, so a page shows a join whose offer the box never kept.</summary>
    [TestMethod]
    public async Task ATakeThatTheBoxDoesNotKeepIsUndoneWhole()
    {
        using var folder = new TestFolder();
        var (hub, clock) = (new StandInHub(), new TestClock());
        var box = new RefusingBox { RefuseWrite = name => name == SharedLinkJoins.IndexName };
        var store = hub.Store(folder.Path, box, clock);
        hub.AddCode(Code);
        Assert.IsNotNull(store.Joins.Start(Code, clock.Now));
        await Pump.Run(store, clock, 5);
        Assert.AreEqual(1, hub.Asks.Count, "the hub made its offer");
        Assert.AreEqual((SharedLinkCodeStage.Finding, 0), (store.Joins.State(Code)!.Stage, store.Snapshot().Links.Count));
        box.RefuseWrite = _ => false;
        await Pump.Until(store, clock, () => store.Joins.State(Code)?.Stage == SharedLinkCodeStage.Link);
        Assert.AreEqual(1, hub.Asks.Count, "the same offer, for the same pair");
    }

    /// <summary>**Six hellos go at 0, 5, 15, 35, 75 and 135 seconds, and the try ends 60 seconds after the sixth**
    /// (section 10), each after its own <c>find</c>; each hello is sealed anew. Bug: a hello each pass (the code's box full
    /// for every device), a try that waits for ever on a code whose offers a party holds back, or a repeat of the same
    /// bytes, which the hub drops.</summary>
    [TestMethod]
    public async Task SixHellosGoAtTheirPaceAndTheTryEnds()
    {
        using var rig = new Rig();
        var code = rig.Hub.AddCode(Code);
        code.Silent = true;
        var start = rig.Clock.Now;
        rig.Store.Joins.Start(Code, start);
        var times = new System.Collections.Generic.List<double>();
        for (var second = 0; second <= 200; second++)
        {
            var before = rig.Hellos(code);
            for (var pass = 0; pass < 2; pass++) // the find's answer, then the hello, in the same second
            {
                rig.Store.Step(rig.Clock.Now);
                await rig.Store.SettleAsync();
            }
            if (rig.Hellos(code) > before) times.Add((rig.Clock.Now - start).TotalSeconds);
            if (second == 194) Assert.AreEqual(SharedLinkCodeStage.Finding, rig.State()!.Stage);
            rig.Clock.Pass(1);
        }
        CollectionAssert.AreEqual(new double[] { 0, 5, 15, 35, 75, 135 }, times.ToArray());
        Assert.AreEqual(SharedLinkCodeLine.NotNow, rig.State()!.Line);
    }

    /// <summary>**A try with no offer ends 23 hours after its first find** (section 10), and a <c>503</c> with no
    /// Retry-After is a fault that waits and asks again, never an end of the code before that. The end's line stays at
    /// the passes after it, and a press starts a new try. Bug: a code that ends at the first fault of the platform, a
    /// device code's lookup that the device holds past its one day of rest, or a line that the next pass takes away
    /// with the state a quarter of a second after it showed.</summary>
    [TestMethod]
    public async Task ATryWithNoOfferEndsAfterTwentyThreeHours()
    {
        using var rig = new Rig();
        rig.Hub.FindAnswers[SharedLinkJoinValues.Lookup(Code)] = new MailboxAnswer(503, null, Encoding.UTF8.GetBytes("{\"error\":\"off\"}"));
        rig.Store.Joins.Start(Code, rig.Clock.Now);
        await Pump.Run(rig.Store, rig.Clock, (int)TimeSpan.FromHours(23).TotalMinutes / 10 - 1, gap: 600);
        Assert.AreEqual(SharedLinkCodeStage.Finding, rig.State()!.Stage);
        Assert.IsGreaterThan(100, rig.Finds(), "it asked again after each fault");
        rig.Clock.Pass(600); // 23 hours after the try's first find
        rig.Store.Step(rig.Clock.Now);
        await rig.Store.SettleAsync();
        Assert.AreEqual(SharedLinkCodeLine.NotNow, rig.State()!.Line);
        await Pump.Run(rig.Store, rig.Clock, 3, gap: 3600);
        Assert.AreEqual(SharedLinkCodeLine.NotNow, rig.State()?.Line, "the line stays at the next passes");
        Assert.AreEqual(SharedLinkCodeStage.Finding, rig.Store.Joins.Start(Code, rig.Clock.Now)!.Stage, "a press starts a new try");
    }

    /// <summary>**Back on the join page sends <c>leave</c> in the ask's box at once** (section 10), so that the place is
    /// free; the try ends with no line, and the store takes the link away at the hub's answer. Bug: a device that does not
    /// go on but holds one of the code's places for 120 seconds or for ever.</summary>
    [TestMethod]
    public async Task BackOnTheJoinPageSendsLeaveAtOnce()
    {
        using var rig = new Rig();
        rig.Hub.AddCode(Code);
        var link = await rig.JoinPage();
        rig.Store.Joins.Back(link, rig.Clock.Now);
        rig.Store.Step(rig.Clock.Now);
        await rig.Store.SettleAsync();
        Assert.AreEqual("leave", rig.Hub.Asks.Single().Ops.Last(), "in the same second");
        await Pump.Run(rig.Store, rig.Clock, 3);
        Assert.AreEqual(0, rig.Store.Snapshot().Links.Count);
        Assert.AreEqual(new SharedLinkCodeState(SharedLinkCodeStage.Ended), rig.State());
    }

    /// <summary>**A start of the app goes on where the join was** (10b, points 4 and 7): Join pressed with no answer sends
    /// <c>accept</c> again with the same value and name, and its answer shows the number; a wrong value of the check is
    /// counted through a start; a second press changes nothing. Bug: a lost answer that leaves the person on a page with no
    /// number for ever, a count of wrong values that a restart sets back to 3, or a second press whose name the repeat
    /// sends with the first press's value.</summary>
    [TestMethod]
    public async Task AStartOfTheAppGoesOnWhereTheJoinWas()
    {
        using var rig = new Rig();
        rig.Hub.AddCode(Code);
        var link = await rig.JoinPage();
        rig.Hub.Asks.Single().DropAccept = true;
        Assert.IsNotNull(rig.Store.Joins.Join(link, "Ana García", rig.Clock.Now));
        Assert.IsNull(rig.Store.Joins.Join(link, "Someone Else", rig.Clock.Now), "a second press changes nothing");
        await Pump.Run(rig.Store, rig.Clock, 3);
        var ask = rig.Hub.Asks.Single();
        var first = ask.Requests.First(request => request.Text("op") == "accept");
        Assert.IsNull(rig.View(link).Number);
        ask.DropAccept = false;
        rig.Restart();
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Number is not null);
        var again = ask.Requests.Last(request => request.Text("op") == "accept");
        Assert.AreEqual((first.Text("value"), "Ana García"), (again.Text("value"), again.Text("name")));
        rig.Hub.LetIn(ask);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Phase == SharedLinkPhase.Checking);
        var wrong = ask.Check == "0000" ? "0001" : "0000";
        Assert.AreEqual(new SharedLinkCheck(SharedLinkCheckKind.Wrong, 2), rig.Store.Joins.Check(link, wrong, rig.Clock.Now));
        rig.Restart();
        await Pump.Run(rig.Store, rig.Clock);
        Assert.AreEqual((SharedLinkPhase.Checking, 2), (rig.View(link).Link.Phase, rig.View(link).ChecksLeft));
        Assert.AreEqual(SharedLinkCheckKind.Right, rig.Store.Joins.Check(link, ask.Check, rig.Clock.Now)!.Value.Kind);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Phase == SharedLinkPhase.Active);
    }

    /// <summary>**A hold of one code's find holds only that code** (the readers' MUST 2 of D183): a <c>429</c> with a long
    /// Retry-After shows the line of a code that does not work now and holds that code's find, while a company of the PC
    /// goes on: its messages go. After the hold the code asks again by itself. Bug: a stranger who holds a code stops
    /// every chat of the PC.</summary>
    [TestMethod]
    public async Task AHoldOfOneCodesFindHoldsOnlyThatCode()
    {
        using var rig = new Rig();
        rig.Hub.AddCode(Code);
        var (link, ask) = await rig.Joined();
        const string Other = "MHRVDJZX";
        rig.Hub.FindAnswers[SharedLinkJoinValues.Lookup(Other)] = new MailboxAnswer(429, "600", Encoding.UTF8.GetBytes("{\"error\":\"busy\"}"));
        rig.Store.Joins.Start(Other, rig.Clock.Now);
        await Pump.Run(rig.Store, rig.Clock, 2);
        Assert.AreEqual(new SharedLinkCodeState(SharedLinkCodeStage.Line, Line: SharedLinkCodeLine.NotNow), rig.State(Other));
        var finds = rig.Finds(Other);
        Assert.IsTrue(rig.Store.Send(link, "atlas", "Still here").Sent);
        await Pump.Until(rig.Store, rig.Clock, () => ask.Chat.Any(row => row.Text == "Still here"));
        Assert.AreEqual(finds, rig.Finds(Other));
        rig.Hub.FindAnswers.Remove(SharedLinkJoinValues.Lookup(Other));
        rig.Clock.Pass(600);
        await Pump.Run(rig.Store, rig.Clock, 2);
        Assert.IsGreaterThan(finds, rig.Finds(Other), "it asks again by itself after the hold");
    }

    /// <summary>**No text of a join's state names its secrets**: a code's state, a try, a link's secrets, the seam of the
    /// join, the link's keys and the offer print no <c>d</c>, no <c>r_d</c>, no <c>K</c>, no salt and no code, in hex,
    /// base64 or b64u; a link's view prints no number, and its devices neither the letters of a device code nor the 4
    /// digits. Bug: a log line or a test's message that carries <c>r_d</c> (with it a reader of the log knows the check's
    /// digits), a code that a reader could join with, or a record's own text that prints each of its values.</summary>
    [TestMethod]
    public void NoTextOfAJoinsStateNamesItsSecrets()
    {
        var (d, rD, k, inv) = (RandomNumberGenerator.GetBytes(32), RandomNumberGenerator.GetBytes(32), RandomNumberGenerator.GetBytes(32), RandomNumberGenerator.GetBytes(32));
        var state = new SharedLinkJoinCode(SharedLinkJoinValues.Lookup(Code), Code) { D = d, RD = rD, Offer = Encoding.UTF8.GetBytes("{\"t\":\"offer\"}") };
        var record = new SharedLinkJoinTry(Guid.NewGuid()) { Pressed = true, Value = SharedLinkWire.B64u(rD), Name = "Ana García" };
        state.Tries.Add(record);
        var join2 = SharingVectors.Join2;
        var offer = SharedLinkOffer.Parse(Encoding.UTF8.GetBytes(SharingVectors.Text(join2, "offer_json")), SharingVectors.Hex(join2, "device_key"), SharingVectors.Hex(join2, "commit"))!;
        var texts = new object[] { state, record, new SharedLinkSecrets(inv, k, d, rD), new SharedLinkJoin(inv, k, d, rD, "Sam Rivera", DateTimeOffset.UnixEpoch),
                                   SharedLinkWire.LinkKeys(inv, k), offer }.Select(one => one.ToString()!).ToList();
        foreach (var secret in new[] { d, rD, k, inv, offer.Value })
            foreach (var form in new[] { Convert.ToHexString(secret), Convert.ToHexStringLower(secret), Convert.ToBase64String(secret), SharedLinkWire.B64u(secret) })
                Assert.IsFalse(texts.Any(text => text.Contains(form, StringComparison.Ordinal)), form);
        Assert.IsFalse(texts.Any(text => text.Contains(Code, StringComparison.Ordinal) || text.Contains("KTPD-QXMJ", StringComparison.Ordinal)));
        Assert.Contains("value: kept", texts[1]);
        var devices = new SharedLinkDevices { Code = "aaaaaaaaaaaaaaaa", Letters = "HGRQJPKD", Confirm = "0482" };
        var view = new MemberLinkView(new SharedLink(new Guid("11111111-2222-3333-5555-666666666666"), SharedLinkPhase.Waiting, DateTimeOffset.UnixEpoch),
                                      false, "4829137506", 0, devices, null, false, false);
        foreach (var text in new[] { view.ToString(), devices.ToString() })
            foreach (var value in new[] { "4829137506", "HGRQJPKD", "0482" })
                Assert.DoesNotContain(value, text);
    }
}
