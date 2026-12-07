using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core.Members;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests.Members;

/// <summary>**The member's store** (the Mac's SharedLinks): several companies at once and their chats, kept through a start
/// of the app with each secret in the secret box only; a later build's link left as it is; Connect and Add device for the
/// screens; Member mode at the start; and the rule that no PC code speaks the old file invite.</summary>
[TestClass]
public sealed class SharedLinksStoreTests
{
    private sealed class Rig : IDisposable
    {
        private readonly TestFolder folder = new();

        public StandInHub Hub { get; } = new();
        public TestClock Clock { get; } = new();
        public MemorySecretBox Box { get; } = new();
        public SharedLinksStore Store { get; private set; }

        public Rig() => Store = Hub.Store(folder.Path, Box, Clock);

        public string Folder => folder.Path;

        public void Restart() => Store = Hub.Store(folder.Path, Box, Clock);

        public MemberLinkView View(Guid link) => Store.Snapshot().Links.Single(view => view.Id == link);

        /// <summary>A code to the company: the join page, Join, the let-in and the right 4 digits.</summary>
        public async Task<(Guid Link, StandInHub.Ask Ask)> Joined(string code, string? company = null)
        {
            Hub.AddCode(code, company: company);
            Store.Joins.Start(code, Clock.Now);
            await Pump.Until(Store, Clock, () => Store.Joins.State(code)?.Stage == SharedLinkCodeStage.Link);
            var link = Store.Joins.State(code)!.Link!.Value;
            Store.Joins.Join(link, "Ana García", Clock.Now);
            await Pump.Until(Store, Clock, () => View(link).Number is not null);
            var ask = Hub.Asks.Last();
            Hub.LetIn(ask);
            await Pump.Until(Store, Clock, () => View(link).Link.Phase == SharedLinkPhase.Checking);
            Store.Joins.Check(link, ask.Check, Clock.Now);
            await Pump.Until(Store, Clock, () => View(link).Link.Agents.Count == 1);
            return (link, ask);
        }

        public void Dispose() => folder.Dispose();
    }

    /// <summary>**Two companies live side by side and come back after a start of the app** (picture 16b): each with its own
    /// name, chat and unread count; a start reads both back from their files and secrets, with what the chats drew. Bug: a
    /// message of one company in the other's chat, a store that keeps one company at a time, or a start that loses a chat
    /// or shows read messages as unread again.</summary>
    [TestMethod]
    public async Task TwoCompaniesLiveSideBySideAndComeBackAfterAStart()
    {
        using var rig = new Rig();
        var (labs, labsAsk) = await rig.Joined("KTPDQXMJ", "Example Labs");
        var (studio, studioAsk) = await rig.Joined("MHRVDJZX", "Example Studio");
        rig.Hub.Write(labsAsk, "atlas", "Hello from Labs");
        rig.Hub.Write(studioAsk, "atlas", "Hello from Studio");
        rig.Hub.Write(studioAsk, "atlas", "And again");
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(labs).Unread == 1 && rig.View(studio).Unread == 2);
        Assert.AreEqual("Hello from Labs", rig.View(labs).Link.Conversations["atlas"].Messages.Single().Text);
        Assert.AreEqual(("Example Labs", "Example Studio"), (rig.View(labs).Link.Company!.Name, rig.View(studio).Link.Company!.Name));
        rig.Store.Drew(labs, "atlas");
        Assert.AreEqual(0, rig.View(labs).Unread);
        rig.Restart();
        var views = rig.Store.Snapshot().Links;
        Assert.AreEqual(2, views.Count);
        Assert.AreEqual((0, 2), (rig.View(labs).Unread, rig.View(studio).Unread));
        Assert.AreEqual("Hello from Studio|And again", string.Join("|", rig.View(studio).Link.Conversations["atlas"].Messages.Select(message => message.Text)));
        Assert.IsTrue(views.All(view => view.Link.Phase == SharedLinkPhase.Active) && rig.Store.HasMemberLinks);
        Assert.IsTrue(rig.Store.Send(studio, "atlas", "After the start").Sent);
        await Pump.Until(rig.Store, rig.Clock, () => studioAsk.Chat.Any(row => row.Text == "After the start"));
        Assert.IsFalse(labsAsk.Chat.Any(row => row.Text == "After the start"));
    }

    /// <summary>**Each secret lives in the secret box only** (windows-app-plan-v2.md, rule 15): the folder of the member's
    /// links holds no byte of a link's <c>K</c>, its salt or <c>r_d</c>, in any form, also while the check runs; the box
    /// holds the link's secret and the code's state under their own names, and a link that the hub ended forgets its
    /// secret. Bug: a key in a JSON file that any program of the user (or a backup) reads.</summary>
    [TestMethod]
    public async Task EachSecretLivesInTheSecretBoxOnly()
    {
        using var rig = new Rig();
        rig.Hub.AddCode("KTPDQXMJ");
        rig.Store.Joins.Start("KTPDQXMJ", rig.Clock.Now);
        await Pump.Until(rig.Store, rig.Clock, () => rig.Store.Joins.State("KTPDQXMJ")?.Stage == SharedLinkCodeStage.Link);
        var link = rig.Store.Joins.State("KTPDQXMJ")!.Link!.Value;
        rig.Store.Joins.Join(link, "Ana García", rig.Clock.Now);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Number is not null);
        var ask = rig.Hub.Asks.Single();
        rig.Hub.LetIn(ask);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Phase == SharedLinkPhase.Checking);
        void NoSecretOnDisk()
        {
            var files = Directory.EnumerateFiles(rig.Folder, "*", SearchOption.AllDirectories).Select(File.ReadAllBytes).ToList();
            Assert.IsGreaterThanOrEqualTo(1, files.Count);
            foreach (var secret in new[] { ask.K, ask.Ts, ask.RD! })
                foreach (var form in new[] { secret, Encoding.ASCII.GetBytes(Convert.ToHexString(secret)), Encoding.ASCII.GetBytes(Convert.ToHexStringLower(secret)),
                                             Encoding.ASCII.GetBytes(Convert.ToBase64String(secret)), Encoding.ASCII.GetBytes(SharedLinkWire.B64u(secret)) })
                    Assert.IsFalse(files.Any(file => file.AsSpan().IndexOf(form) >= 0), "a secret in a file");
        }
        NoSecretOnDisk();
        Assert.IsNotNull(rig.Box.Read("member-links/" + link.ToString("D")));
        Assert.IsNotNull(rig.Box.Read("member-join/" + SharedLinkJoinValues.Lookup("KTPDQXMJ")));
        rig.Store.Joins.Check(link, ask.Check, rig.Clock.Now);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Agents.Count == 1);
        NoSecretOnDisk();
        rig.Hub.End(ask, "ended");
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Phase == SharedLinkPhase.Ended);
        Assert.IsNull(rig.Box.Read("member-links/" + link.ToString("D")), "an ended link forgets its secret");
    }

    /// <summary>**A kept link of a later build's phase stays exactly as it is** (10b, point 7): no row, no request, no read
    /// of its secret, and its folder and its secret are the same bytes after a start and after the writes of another
    /// company; a build that knows the phase reads it as it was. Bug: an older build that deletes a newer build's link, or
    /// runs it and opens the company with no 4 digits.</summary>
    [TestMethod]
    public async Task AKeptLinkOfALaterBuildStaysExactlyAsItIs()
    {
        using var rig = new Rig();
        var later = Guid.NewGuid();
        var place = Path.Combine(rig.Folder, later.ToString("D"));
        Directory.CreateDirectory(place);
        var record = Encoding.UTF8.GetBytes($"{{\"id\":\"{later:D}\",\"phase\":\"verifying\",\"made\":1764590400000,\"from\":\"Sam Rivera\"}}");
        var chat = Encoding.UTF8.GetBytes($"{{\"agent\":\"atlas\",\"id\":\"{Guid.NewGuid():D}\",\"messages\":[]}}");
        File.WriteAllBytes(Path.Combine(place, "link.json"), record);
        File.WriteAllBytes(Path.Combine(place, "c-kept.json"), chat);
        var secret = Encoding.UTF8.GetBytes("{\"inv\":\"AAAA\",\"later\":true}");
        rig.Box.Write("member-links/" + later.ToString("D"), secret);
        rig.Restart();
        Assert.AreEqual(0, rig.Store.Snapshot().Links.Count);
        Assert.IsFalse(SharedLinksStore.HasMemberLinksIn(rig.Folder));
        var (other, _) = await rig.Joined("KTPDQXMJ");
        rig.Store.Send(other, "atlas", "A write of another company");
        await Pump.Run(rig.Store, rig.Clock, 5);
        rig.Restart();
        await Pump.Run(rig.Store, rig.Clock, 5);
        Assert.AreEqual(other, rig.Store.Snapshot().Links.Single().Id);
        CollectionAssert.AreEqual(record, File.ReadAllBytes(Path.Combine(place, "link.json")));
        CollectionAssert.AreEqual(chat, File.ReadAllBytes(Path.Combine(place, "c-kept.json")));
        CollectionAssert.AreEqual(new[] { "c-kept.json", "link.json" }, Directory.EnumerateFiles(place).Select(Path.GetFileName).Order().ToArray());
        CollectionAssert.AreEqual(secret, rig.Box.Read("member-links/" + later.ToString("D")));
    }

    /// <summary>**A chat sends, reads, and counts its unread**: a member's message waits as sending until the hub's answer,
    /// then comes back as a row; an agent's message is unread until the chat drew it, also after a start; a message that
    /// the hub refused keeps its text with its line. Bug: a lost text, a row counted twice, or a badge that never clears.</summary>
    [TestMethod]
    public async Task AChatSendsReadsAndCountsItsUnread()
    {
        using var rig = new Rig();
        var (link, ask) = await rig.Joined("KTPDQXMJ");
        var sent = rig.Store.Send(link, "atlas", "Is the proposal ready?");
        Assert.AreEqual(SharedOutgoingState.Sending, rig.View(link).Link.Conversations["atlas"].Outbox.Single(one => one.Id == sent.Id).State);
        Assert.AreEqual(new SharedSendStart(null, "unknown"), rig.Store.Send(link, "nova", "To an agent that the link does not list"));
        Assert.AreEqual(new SharedSendStart(null, "not_text"), rig.Store.Send(link, "atlas", ""));
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Conversations["atlas"].Outbox.Count == 0);
        rig.Hub.Write(ask, "atlas", "Yes, it is.");
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Unread == 1);
        Assert.AreEqual("Is the proposal ready?|Yes, it is.", string.Join("|", rig.View(link).Link.Conversations["atlas"].Messages.Select(message => message.Text)));
        rig.Restart();
        Assert.AreEqual(1, rig.View(link).Unread, "unread after a start");
        rig.Store.Drew(link, "atlas");
        rig.Restart();
        Assert.AreEqual(0, rig.View(link).Unread, "and drawn after one");
        Assert.AreEqual("Not sent. Atlas (Customer Support) cannot chat now.", SharedLinkWords.English.NotSent("cannot_chat", rig.View(link).Link.Agents.Single().Words));
    }

    /// <summary>**Connect and Add device show their answers to the screens**: Connect of WhatsApp goes with the screens'
    /// language and its answer is the link's Connect (Discord goes nowhere); Add device follows its code, its letters, its
    /// asks, and gives the 4 digits of a right number. Bug: a page that waits for an answer that came, or shows an old
    /// code's state.</summary>
    [TestMethod]
    public async Task ConnectAndAddDeviceShowTheirAnswers()
    {
        using var rig = new Rig();
        var (link, ask) = await rig.Joined("KTPDQXMJ");
        rig.Hub.Other = (_, request) => request.Text("op") switch
        {
            "connect" => "{\"ok\":true,\"code\":\"WA-4821\",\"until\":1800000600}",
            "device_code" => "{\"ok\":true,\"state\":\"making\",\"code_id\":\"aaaaaaaaaaaaaaaa\"}",
            "device_state" => "{\"ok\":true,\"code_id\":\"aaaaaaaaaaaaaaaa\",\"code\":{\"code\":\"HGRQJPKD\",\"until\":1800000600},\"making\":false,\"asks\":[]}",
            "device_join" => "{\"ok\":true,\"confirm\":\"0482\"}",
            _ => null,
        };
        Assert.IsNull(rig.Store.Connect(link, "discord", "atlas", "es"));
        var connect = rig.Store.Connect(link, "whatsapp", "atlas", "es")!;
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Connect?.Answer is not null);
        Assert.AreEqual(("whatsapp", connect, "WA-4821"), (rig.View(link).Connect!.App, rig.View(link).Connect!.Request, rig.View(link).Connect!.Answer!.Text("code")));
        Assert.AreEqual("es", ask.Requests.First(request => request.Text("op") == "connect").Text("lang"));
        rig.Store.DeviceCode(link);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Devices.Code is not null);
        rig.Store.DeviceState(link);
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Devices.Letters is not null);
        Assert.AreEqual("HGRQ-JPKD", SharedLinkTyped.ShownCode(rig.View(link).Devices.Letters!));
        rig.Hub.Event(ask, ("ev", SharedLinkJson.Text("device_asks")), ("code_id", SharedLinkJson.Text("aaaaaaaaaaaaaaaa")), ("ask", SharedLinkJson.Text("q1")),
                      ("kind", SharedLinkJson.Text("pc")));
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Devices.Asks.Count == 1);
        Assert.IsNull(rig.Store.DeviceJoin(link, "q1", "4829137506x"));
        rig.Store.DeviceJoin(link, "q1", "48291 37506");
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Devices.Confirm is not null);
        Assert.AreEqual(("0482", "4829137506"), (rig.View(link).Devices.Confirm, ask.Requests.First(request => request.Text("op") == "device_join").Text("number")));
    }

    /// <summary>**The PC opens in Member mode for a company that it joined**: no folder, or a join page with no press, opens
    /// as before; Join pressed, the check and an active company open in Member mode, by the records alone (no secret is
    /// read at the start); a company that this PC left does not. Bug: a PC that opens on an empty member screen for a code
    /// that the person only looked at, or on the owner's screens with a company waiting.</summary>
    [TestMethod]
    public async Task ThePcOpensInMemberModeForACompanyThatItJoined()
    {
        using var rig = new Rig();
        Assert.IsFalse(SharedLinksStore.HasMemberLinksIn(rig.Folder));
        rig.Hub.AddCode("KTPDQXMJ");
        rig.Store.Joins.Start("KTPDQXMJ", rig.Clock.Now);
        await Pump.Until(rig.Store, rig.Clock, () => rig.Store.Joins.State("KTPDQXMJ")?.Stage == SharedLinkCodeStage.Link);
        var link = rig.Store.Joins.State("KTPDQXMJ")!.Link!.Value;
        Assert.IsFalse(SharedLinksStore.HasMemberLinksIn(rig.Folder), "the join page");
        rig.Store.Joins.Join(link, "Ana García", rig.Clock.Now);
        await Pump.Run(rig.Store, rig.Clock);
        Assert.IsTrue(SharedLinksStore.HasMemberLinksIn(rig.Folder), "Join pressed");
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Number is not null);
        rig.Hub.LetIn(rig.Hub.Asks.Single());
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Phase == SharedLinkPhase.Checking);
        Assert.IsTrue(SharedLinksStore.HasMemberLinksIn(rig.Folder), "the check");
        rig.Store.Leave(link);
        await Pump.Until(rig.Store, rig.Clock, () => rig.Store.Snapshot().Links.Count == 0 && !Directory.Exists(Path.Combine(rig.Folder, link.ToString("D"))));
        Assert.IsFalse(SharedLinksStore.HasMemberLinksIn(rig.Folder), "left");
        Assert.IsNull(rig.Box.Read("member-links/" + link.ToString("D")));
    }

    /// <summary>**The line of a Leave of the company that became this PC's own outlives its row** (B9 10.21, point 1): a
    /// refused Leave of the company becomes this PC's own <c>leave</c>, the link goes whole at the hub's answer, and the
    /// notice with the company's and the owner's names stays through a start until the screen took it. Bug: a page that
    /// has no words to show, as the link that said "left alone" went from the snapshot in the same pass.</summary>
    [TestMethod]
    public async Task TheLineOfALeaveThatBecameThisPcsOwnOutlivesItsRow()
    {
        using var rig = new Rig();
        var (link, _) = await rig.Joined("KTPDQXMJ", "Example Labs");
        rig.Hub.Other = (_, request) => request.Text("op") == "leave_person" ? "{\"ok\":false,\"code\":\"unknown\"}" : null;
        Assert.IsNotNull(rig.Store.LeaveCompany(link));
        await Pump.Until(rig.Store, rig.Clock, () => !Directory.Exists(Path.Combine(rig.Folder, link.ToString("D"))));
        var left = new SharedLinkLeftAlone(link, "Example Labs", "Sam Rivera");
        Assert.AreEqual((0, left), (rig.Store.Snapshot().Links.Count, rig.Store.Snapshot().LeftAlone.Single()));
        rig.Restart();
        Assert.AreEqual(left, rig.Store.Snapshot().LeftAlone.Single(), "through a start");
        rig.Store.TakeLeftAlone(link);
        rig.Restart();
        Assert.AreEqual(0, rig.Store.Snapshot().LeftAlone.Count, "once the screen took it");
    }

    /// <summary>**A start after a Leave of the company's 120 seconds shows its line at once** (B9 10.21, point 1): the app
    /// stopped before the hub answered <c>leave_person</c>, and the first snapshot of the next start, before any pass, has
    /// the notice with the company's and the owner's names, and no row. Bug: a member screen that opens with no row and
    /// no words until the client's first pass.</summary>
    [TestMethod]
    public async Task AStartAfterALeavesTwoMinutesShowsItsLineAtOnce()
    {
        using var rig = new Rig();
        var (link, _) = await rig.Joined("KTPDQXMJ", "Example Labs");
        Assert.IsNotNull(rig.Store.LeaveCompany(link));
        await Pump.Run(rig.Store, rig.Clock); // leave_person goes, and the stand-in hub does not answer it
        Assert.AreEqual(0, rig.Store.Snapshot().LeftAlone.Count, "within the 120 seconds");
        rig.Clock.Pass(SharedLinkEngine.CompanyLeaveWait.TotalSeconds + 1);
        rig.Restart();
        var first = rig.Store.Snapshot();
        Assert.AreEqual(0, first.Links.Count);
        CollectionAssert.AreEqual(new[] { new SharedLinkLeftAlone(link, "Example Labs", "Sam Rivera") }, first.LeftAlone.ToArray(), "before a pass");
    }

    /// <summary>**A box that <c>find</c> gives and that a link reads stays the link's** (10b, point 1: one reader of each
    /// box): the link's wait names it, the codes' wait does not, and the link's messages reach the link. Bug: a platform
    /// that gives a code a company's box, and so two waits on one box and a company whose messages go nowhere.</summary>
    [TestMethod]
    public async Task ABoxThatALinkReadsStaysTheLinksWhenACodeIsGivenIt()
    {
        using var rig = new Rig();
        var (link, ask) = await rig.Joined("KTPDQXMJ");
        rig.Hub.AddCode("MHRVDJZX", box: ask.Keys.BoxDown).Silent = true;
        rig.Store.Joins.Start("MHRVDJZX", rig.Clock.Now);
        await Pump.Run(rig.Store, rig.Clock, 2);
        rig.Hub.Write(ask, "atlas", "Still here");
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Unread == 1, most: 20);
    }

    /// <summary>**A client at rest sleeps once a hold passed**: a pause of the links' wait, and a <c>429</c> of every call,
    /// that ended set no pass for a time that passed, also while the next wait is in flight. Bug: a client that passes
    /// four times a second for as long as the app runs after its first hold (a laptop's battery, and a log line each
    /// pass).</summary>
    [TestMethod]
    public async Task AClientAtRestSleepsOnceAHoldPassed()
    {
        using var rig = new Rig();
        var (link, _) = await rig.Joined("KTPDQXMJ");
        await Pump.Run(rig.Store, rig.Clock, 3);
        rig.Clock.Pass(10);
        var waiting = new TaskCompletionSource<MailboxAnswer>();
        rig.Hub.Gate = (path, _) => path == "/api/link/wait" ? waiting.Task : null;
        rig.Store.Step(rig.Clock.Now);
        Assert.IsGreaterThanOrEqualTo(1, rig.Store.NextPass(rig.Clock.Now).TotalSeconds, "a pause of the links' wait that passed");
        waiting.SetResult(new MailboxAnswer(200, null, "{\"start\":\"s1\",\"messages\":[]}"u8.ToArray()));
        await rig.Store.SettleAsync();
        var held = false;
        rig.Hub.Gate = (path, _) => path == "/api/link/put" && !held && (held = true)
            ? Task.FromResult(new MailboxAnswer(429, "30", "{\"error\":\"busy\"}"u8.ToArray())) : null;
        rig.Store.Send(link, "atlas", "Held");
        rig.Clock.Pass(1);
        await Pump.Run(rig.Store, rig.Clock, 0);
        Assert.IsTrue(held, "the put met the hold");
        rig.Clock.Pass(40);
        await Pump.Run(rig.Store, rig.Clock, 0);
        Assert.IsGreaterThanOrEqualTo(1, rig.Store.NextPass(rig.Clock.Now).TotalSeconds, "a hold of every call that passed");
    }

    /// <summary>**A shorter hold ends no longer one**: a wait's <c>429</c> of 5 seconds that comes after a put's of 600 holds
    /// the calls for the 600. Bug: a client that calls the platform again within seconds of a hold of ten minutes.</summary>
    [TestMethod]
    public async Task AShorterHoldEndsNoLongerOneOfTheLinks()
    {
        using var rig = new Rig();
        var (link, _) = await rig.Joined("KTPDQXMJ");
        await Pump.Run(rig.Store, rig.Clock, 3);
        var gated = new List<(string Path, TaskCompletionSource<MailboxAnswer> Answer)>();
        rig.Hub.Gate = (path, _) =>
        {
            var answer = new TaskCompletionSource<MailboxAnswer>();
            gated.Add((path, answer));
            return answer.Task;
        };
        rig.Clock.Pass(10);
        rig.Store.Send(link, "atlas", "Held");
        rig.Store.Step(rig.Clock.Now);
        Assert.AreEqual("/api/link/put|/api/link/wait", string.Join("|", gated.Select(call => call.Path)), "a put and a wait in flight");
        rig.Hub.Gate = null;
        gated[0].Answer.SetResult(new MailboxAnswer(429, "600", "{}"u8.ToArray()));
        gated[1].Answer.SetResult(new MailboxAnswer(429, "5", "{}"u8.ToArray()));
        await rig.Store.SettleAsync();
        var calls = rig.Hub.Calls.Count;
        rig.Clock.Pass(10);
        await Pump.Run(rig.Store, rig.Clock, 0);
        Assert.AreEqual(calls, rig.Hub.Calls.Count, "no call within the 600 seconds");
    }

    /// <summary>**The app's end stops each call with no fault**: at the end of <see cref="SharedLinksStore.RunAsync"/> a
    /// wait that hangs ends, no fault's pause is counted, and the next start waits at once; the store's end is safe twice
    /// and with a wake after it. Bug: an app whose close waits on a call of 35 seconds, or that leaves a call in flight and
    /// a pause of 5 seconds for each close.</summary>
    [TestMethod]
    public async Task TheAppsEndStopsEachCallWithNoFault()
    {
        using var rig = new Rig();
        await rig.Joined("KTPDQXMJ");
        rig.Clock.Pass(10); // past the pause of the last fast wait
        var hung = 0;
        rig.Hub.Gate = (path, cancel) => path == "/api/link/wait" ? Hang(cancel) : null;
        async Task<MailboxAnswer> Hang(CancellationToken cancel)
        {
            hung++;
            await Task.Delay(Timeout.Infinite, cancel);
            throw new InvalidOperationException("no wait ends by itself here");
        }
        using var end = new CancellationTokenSource();
        var run = rig.Store.RunAsync(end.Token);
        Assert.AreEqual(1, hung, "the first pass waits");
        end.Cancel();
        var settled = Task.WhenAll(run, rig.Store.SettleAsync());
        Assert.AreSame(settled, await Task.WhenAny(settled, Task.Delay(TimeSpan.FromSeconds(10))), "each call ended at the app's end");
        rig.Hub.Gate = null;
        var waits = rig.Hub.Calls.Count(call => call == "wait");
        await Pump.Run(rig.Store, rig.Clock, 0);
        Assert.AreEqual(waits + 1, rig.Hub.Calls.Count(call => call == "wait"), "no fault was counted: the next pass waits at once");
        rig.Store.Dispose();
        rig.Store.Dispose();
        rig.Store.WakeUp();
        await rig.Store.RunAsync(CancellationToken.None);
    }

    /// <summary>**The screens hear of a Connect at its start and of an ask that gave up**: each is a change of the store,
    /// also with no file written. Bug: a Connect page that waits for the store's next change of another kind to show its
    /// start, or a page that waits for ever on an answer that will not come.</summary>
    [TestMethod]
    public async Task TheScreensHearOfAConnectAndOfAnAskThatGaveUp()
    {
        using var rig = new Rig();
        var (link, _) = await rig.Joined("KTPDQXMJ");
        var changes = 0;
        rig.Store.Changed += _ => changes++;
        var connect = rig.Store.Connect(link, "whatsapp", "atlas", "en")!;
        Assert.AreEqual(1, changes, "the Connect's start");
        Assert.AreEqual(connect, rig.View(link).Connect!.Request);
        var asked = rig.Store.ListDevices(link)!;
        await Pump.Run(rig.Store, rig.Clock, 3);
        changes = 0;
        rig.Clock.Pass(SharedLinkEngine.AskWithin.TotalSeconds);
        await Pump.Run(rig.Store, rig.Clock, 0);
        Assert.IsGreaterThan(0, changes, "the ask's end");
        Assert.AreEqual((true, (SharedLinkMessage?)null), (rig.Store.GaveUp(link, asked), rig.Store.Answer(link, asked)));
    }

    /// <summary>**A start reads the links before a Remove or a logo**: the first call after a start finds the kept company.
    /// Bug: Remove pressed as the first act after a start, which does nothing, or a logo that is missing until another
    /// call read the folder.</summary>
    [TestMethod]
    public async Task AStartReadsTheLinksBeforeARemoveOrALogo()
    {
        using var rig = new Rig();
        var (link, ask) = await rig.Joined("KTPDQXMJ");
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).HasLogo);
        rig.Hub.End(ask, "ended");
        await Pump.Until(rig.Store, rig.Clock, () => rig.View(link).Link.Phase == SharedLinkPhase.Ended);
        rig.Restart();
        CollectionAssert.AreEqual(rig.Hub.Png, rig.Store.Logo(link));
        rig.Restart();
        rig.Store.Remove(link);
        Assert.IsFalse(Directory.Exists(Path.Combine(rig.Folder, link.ToString("D"))));
    }

    /// <summary>**The store reads only its own folders, and a leave has no row**: a folder named in another form of its id,
    /// or that links to another place, is no link (not at the start's check either); a link that leaves shows no row also
    /// while its secret cannot be read. Bug: a start in Member mode for a folder that another program linked in, a removal
    /// that follows the link out of the store's folder, or a row of a company that the person left.</summary>
    [TestMethod]
    public void TheStoreReadsOnlyItsOwnFoldersAndALeaveHasNoRow()
    {
        using var folder = new TestFolder();
        using var outside = new TestFolder();
        void Keep(string place, Guid id, SharedLinkPhase phase)
        {
            Directory.CreateDirectory(place);
            File.WriteAllBytes(Path.Combine(place, "link.json"), SharedLinkFiles.EncodeLink(new SharedLink(id, phase, DateTimeOffset.UnixEpoch)));
        }
        var upper = Guid.NewGuid();
        Keep(Path.Combine(folder.Path, upper.ToString("D").ToUpperInvariant()), upper, SharedLinkPhase.Active);
        Assert.IsFalse(SharedLinksStore.HasMemberLinksIn(folder.Path), "an id in upper case");
        var linked = Guid.NewGuid();
        Keep(outside.Path, linked, SharedLinkPhase.Active);
        var made = false;
        try
        {
            Directory.CreateSymbolicLink(Path.Combine(folder.Path, linked.ToString("D")), outside.Path);
            made = true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // a Windows account that may make no link: the folder's name rule above still holds
        }
        if (made) Assert.IsFalse(SharedLinksStore.HasMemberLinksIn(folder.Path), "a folder that links to another place");
        var leaving = Guid.NewGuid();
        Keep(Path.Combine(folder.Path, leaving.ToString("D")), leaving, SharedLinkPhase.Leaving);
        var box = new RefusingBox { RefuseRead = name => name.StartsWith("member-links/", StringComparison.Ordinal) };
        var store = new StandInHub().Store(folder.Path, box, new TestClock());
        Assert.AreEqual(0, store.Snapshot().Links.Count);
    }

    /// <summary>**A kept state that does not read is neither run nor written over** (10b, point 7): a link's secret whose
    /// keys are not 32 bytes shows the link as not answering and sends nothing; a list of lookups that is no list starts
    /// no code and stays as it is; a state's number that is no id, or a text with a lone surrogate, reads softly; a state
    /// with a time past the calendar, or two states of one link, stop no pass; a state whose <c>d</c> or <c>r_d</c> is not
    /// 32 bytes, or whose count of hellos is below none, does not read. Bug: a crash at each start, a new list that drops a
    /// refused state and its count (D183), or a <c>hello</c> or <c>accept</c> from a pair that no key exchange takes.</summary>
    [TestMethod]
    public async Task AKeptStateThatDoesNotReadIsNeitherRunNorWrittenOver()
    {
        using var rig = new Rig();
        var id = Guid.NewGuid();
        Directory.CreateDirectory(Path.Combine(rig.Folder, id.ToString("D")));
        File.WriteAllBytes(Path.Combine(rig.Folder, id.ToString("D"), "link.json"),
                           SharedLinkFiles.EncodeLink(new SharedLink(id, SharedLinkPhase.Active, rig.Clock.Now) { From = "Sam Rivera" }));
        rig.Box.Write("member-links/" + id.ToString("D"), Encoding.UTF8.GetBytes("{\"inv\":\"AAAA\",\"k\":\"AAAA\",\"deviceKey\":\"AAAA\"}"));
        rig.Restart();
        Assert.IsTrue(rig.View(id).Silent, "keys of another length do not read");
        await Pump.Run(rig.Store, rig.Clock, 3);
        Assert.AreEqual(0, rig.Hub.Calls.Count(call => call.StartsWith("put ", StringComparison.Ordinal)), "and nothing goes for them");

        var (code, other) = ("KTPDQXMJ", "MHRVDJZX");
        var (lookup, otherLookup) = (SharedLinkJoinValues.Lookup(code), SharedLinkJoinValues.Lookup(other));
        var ms = rig.Clock.Now.ToUnixTimeMilliseconds();
        string State(string letters, string fields) =>
            $"{{\"lookup\":\"{SharedLinkJoinValues.Lookup(letters)}\",\"code\":\"{letters}\",\"tryFind\":{ms},{fields}}}";
        async Task<SharedLinksStore> Started(string list, params (string Lookup, string Json)[] states)
        {
            var box = new MemorySecretBox();
            box.Write(SharedLinkJoins.IndexName, Encoding.UTF8.GetBytes(list));
            foreach (var (named, json) in states) box.Write("member-join/" + named, Encoding.UTF8.GetBytes(json));
            using var place = new TestFolder();
            var store = rig.Hub.Store(place.Path, box, rig.Clock);
            await Pump.Run(store, rig.Clock, 2);
            CollectionAssert.AreEqual(Encoding.UTF8.GetBytes(list), box.Read(SharedLinkJoins.IndexName), list);
            return store;
        }
        var refused = State(code, $"\"step\":\"ended\",\"firstFind\":{ms},\"numbered\":[5,\"x\",\"{Guid.NewGuid():D}\"],\"line\":{{\"kind\":\"refused\",\"from\":\"\\ud800\"}}");
        foreach (var list in new[] { "{\"lookups\":[]}", "[\"" + lookup })
            Assert.IsNull((await Started(list, (lookup, refused))).Joins.Start(code, rig.Clock.Now), list);
        var soft = await Started($"[\"{lookup}\"]", (lookup, refused));
        Assert.AreEqual(new SharedLinkCodeLine(SharedLinkCodeLineKind.Refused), soft.Joins.Start(code, rig.Clock.Now)!.Line);
        var late = await Started($"[\"{lookup}\"]", (lookup, State(code, "\"step\":\"ended\"").Replace($"\"tryFind\":{ms}", "\"tryFind\":253402300799999")));
        Assert.IsNull(late.Joins.Start(code, rig.Clock.Now), "a time past the calendar does not read");
        var (key, half) = (Convert.ToBase64String(new byte[32]), Convert.ToBase64String(new byte[16]));
        foreach (var fields in new[] { $"\"d\":\"{half}\",\"rD\":\"{key}\"", $"\"d\":\"{key}\",\"rD\":\"{half}\"", $"\"d\":\"{key}\",\"rD\":\"{key}\",\"hellos\":-1" })
            Assert.IsNull((await Started($"[\"{lookup}\"]", (lookup, State(code, "\"step\":\"finding\"," + fields)))).Joins.Start(code, rig.Clock.Now),
                          "a pair of another length, or a count below none, does not read: " + fields);
        var link = Guid.NewGuid();
        var twice = await Started($"[\"{lookup}\",\"{otherLookup}\"]", (lookup, State(code, $"\"step\":\"linked\",\"link\":\"{link:D}\"")),
                                  (otherLookup, State(other, $"\"step\":\"linked\",\"link\":\"{link:D}\"")));
        Assert.AreEqual(new SharedLinkCodeState(SharedLinkCodeStage.Ended), twice.Joins.State(code), "a pass ran: the link is not held");
    }

    /// <summary>**No PC code speaks the old file invite** (a-join-wire.md section 14; the Mac's SharedLinksRuleTests): the
    /// mailbox's switch goes on only while no released client knows design 4's file invite, which has no 4-digit check. So
    /// no line of code under app/windows (but its tests, bin and obj) names its route (<c>/links</c> after a people path,
    /// or "people" and "links" as two parts of one path), the head of its line, or its two labels; a comment may. The
    /// believable bug: a builder of the PC's member side who ports the old invite from round 2.</summary>
    [TestMethod]
    public void NoPcCodeSpeaksTheOldFileInvite()
    {
        var refused = new Regex("people/.{0,80}?/links(?![A-Za-z0-9_])|\"people\".*\"links\"|(?i:fzinvite)|invite (box|key)\"");
        foreach (var form in new[] { "$\"ui/people/{id}/links\"", "Path.Combine(\"people\", id, \"links\")", "if (line.StartsWith(\"fzinvite1.\"))",
                                     "var label = \"invite box\";", "static ReadOnlySpan<byte> Key => \"fz-link/1 invite key\"u8;" })
            Assert.IsTrue(refused.IsMatch(form), form);
        Assert.IsFalse(refused.IsMatch("$\"ui/people/{id}/handles\""));
        var windows = new DirectoryInfo(AppContext.BaseDirectory);
        while (windows is not null && !(windows.Name == "windows" && Directory.Exists(Path.Combine(windows.FullName, "Founderizer.Core")))) windows = windows.Parent;
        Assert.IsNotNull(windows, "the tests run inside app/windows");
        var found = new List<string>();
        var read = 0;
        foreach (var file in Directory.EnumerateFiles(windows.FullName, "*", SearchOption.AllDirectories)
                                      .Where(file => file.EndsWith(".cs", StringComparison.Ordinal) || file.EndsWith(".xaml", StringComparison.Ordinal) ||
                                                     file.EndsWith(".ps1", StringComparison.Ordinal)))
        {
            var parts = Path.GetRelativePath(windows.FullName, file).Split(Path.DirectorySeparatorChar);
            if (parts.Any(part => part is "Tests" or "bin" or "obj" || part.EndsWith(".Tests", StringComparison.Ordinal))) continue;
            read++;
            var (comment, open, close) = file.EndsWith(".ps1", StringComparison.Ordinal) ? ("#", "<#", "#>")
                : file.EndsWith(".xaml", StringComparison.Ordinal) ? ("<!--", "<!--", "-->") : ("//", "/*", "*/");
            var inBlock = false;
            var lines = File.ReadAllText(file).Split('\n');
            for (var i = 0; i < lines.Length; i++)
            {
                var code = lines[i].Trim();
                if (inBlock)
                {
                    inBlock = !code.Contains(close, StringComparison.Ordinal);
                    continue;
                }
                if (code.StartsWith(open, StringComparison.Ordinal))
                {
                    inBlock = !code[open.Length..].Contains(close, StringComparison.Ordinal);
                    continue;
                }
                if (code.StartsWith(comment, StringComparison.Ordinal)) continue;
                if (refused.IsMatch(code)) found.Add($"{Path.GetRelativePath(windows.FullName, file)}:{i + 1}");
            }
        }
        Assert.IsGreaterThan(200, read, "the PC's sources were read");
        Assert.AreEqual("", string.Join(", ", found), "the old file invite: its route, its line or its labels");
    }
}
