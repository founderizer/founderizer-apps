using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using static Founderizer.Core.Tests.SampleFleet;

namespace Founderizer.Core.Tests;

/// <summary>His answer on a card waits 5 seconds with Undo before it goes (the owner's "Yes, 5 seconds (Recommended)" of
/// 21 November 2026; the Mac's AnswerHolds): nothing reaches the hub during the wait, it goes once when the wait ends or
/// at the app's end, and Undo opens the card as it was. **The Mac's F12 since Founderizer 0.1.482, as main has it**
/// (602a5ae22, 4eab9ccd7, dc201e335, 5725e49dd, 821835521, d8c21972a): one held answer for the whole app, the card
/// completes at once, and its one Undo stands where he gave it. Example names only.</summary>
[TestClass]
public sealed class AnswerHoldTests
{
    private string folder = "";
    private FakeHub hub = null!;
    /// <summary>The manager's chat, where the sample's two requests stand.</summary>
    private static readonly Page InChat = Page.Chat("manager");

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-holds-").FullName;
        hub = new FakeHub();
    }

    [TestCleanup]
    public async Task Remove()
    {
        hub.Hold?.Set();
        hub.Dispose();
        // A store can still end a write in its folder while the folder goes: try again for a second (NeedPicturesTests).
        for (var i = 0; i < 10; i++)
        {
            try { Directory.Delete(folder, recursive: true); break; }
            catch (IOException) { await Task.Delay(100); }
        }
    }

    private async Task<OwnerStore> Store(ManualClock clock)
    {
        var store = new OwnerStore(new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1", Clock = clock,
        });
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        return store;
    }

    private static async Task Until(Func<bool> condition, string what)
    {
        for (var i = 0; i < 200 && !condition(); i++) await Task.Delay(25);
        Assert.IsTrue(condition(), what);
    }

    /// <summary>The bodies of his answers to <paramref name="need"/> that reached the hub.</summary>
    private System.Text.Json.JsonElement[] Answers(long need) =>
        hub.Writes.Where(w => w.Path == $"/ui/needs/{need}").Select(w => w.Body).ToArray();

    /// <summary>The hub's reading has the request answered, as the hub writes it once it took his answer.</summary>
    private void Answered(long id, string answer)
    {
        var needs = hub.Snapshot["needs"]!.AsArray();
        var need = needs.Single(n => n!["id"]!.GetValue<long>() == id)!.AsObject();
        needs.Remove(need);
        need["answer"] = answer;
        need["answered"] = Now;
        need["answered_by"] = "owner";
        hub.Snapshot["answered_needs"]!.AsArray().Add(need);
    }

    private static RequestCard Card(OwnerStore store, long need) =>
        Screens.Card(store.State, store.State.Fleet!.Needs.Concat(store.State.Fleet.AnsweredNeeds ?? []).First(n => n.Id == need), [],
                     DateTimeOffset.UtcNow, Utc);

    /// <summary>Bugs that this catches: the answer goes at the press, or never; Undo still stands, and takes the answer
    /// back, after it went; the app's end sends an answer again that the wait sent. So: the card stands folded with his
    /// answer and Undo, with no mark, and the hub has nothing at 4.9 seconds; the answer goes once at 5 seconds, as the
    /// option's press went before (its index); then the card shows it on its way with no Undo, Undo does nothing, and
    /// the app's end sends nothing more.</summary>
    [TestMethod]
    public async Task AnAnswerWaitsFiveSecondsWithUndoAndThenGoesOnce()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        var store = await Store(clock);
        try
        {
            store.Hold(1, CardAnswer.Option(1), InChat);
            var held = Card(store, 1);
            Assert.AreEqual((true, true, false, "Offer a 20% voucher", "Undo"), (held.Folded, held.Holds, held.ShowsCheck, held.AnswerWords, held.UndoWords),
                            "folded, with his answer and Undo, and no mark");
            clock.Advance(TimeSpan.FromSeconds(4.9));
            await Task.Delay(300);
            Assert.AreEqual(0, hub.Writes.Count, "nothing reaches the hub during the 5 seconds");
            Assert.IsTrue(Card(store, 1).Holds);

            hub.Hold = new ManualResetEventSlim(false);
            clock.Advance(TimeSpan.FromSeconds(0.2));
            await Until(() => Answers(1).Length == 1, "the answer is at the hub after 5 seconds");
            Assert.AreEqual(1, Answers(1).Single().GetProperty("choice").GetInt32(), "the option that he pressed");
            var going = Card(store, 1);
            Assert.AreEqual((true, false), (going.Folded, going.Holds), "on its way, with no Undo");
            Assert.IsFalse(store.Undo(1), "Undo after the wait ended takes nothing back");
            Assert.AreEqual((true, false), (Card(store, 1).Folded, Card(store, 1).Holds), "and leaves the card folded");
            // (this hub keeps the request open after its receipt: a second send of the answer would be taken)
            hub.Hold.Set();
            await Until(() => store.State is { Pending: null, Sending: false, HeldAnswers.IsEmpty: true },
                        "its receipt came, and nothing waits any more");
        }
        finally
        {
            await store.DisposeAsync();
        }
        await Task.Delay(300);
        Assert.AreEqual(1, hub.Writes.Count, "the app's end sends nothing again");
    }

    /// <summary>Bugs that this catches: Undo leaves the card folded, or opens it with his ticks or his typed words lost, or
    /// puts the words of a quick reply in the place of his own; the request at hand in Needs you stays at hand while his
    /// answer waits (the Mac's rule of 0.1.435, which F12 replaced), or comes back to hand when the reading folds it; the
    /// answer still goes after Undo. So, for an option, ticks, his typed words and a quick reply: the card opens again with
    /// what he had; on Needs you his answer takes the request away at once and the next one comes to hand, which the page
    /// keeps (NeedsModel.Choice), and Undo brings it back at hand; the hub gets only the answers that he did not take
    /// back, each in its own words.</summary>
    [TestMethod]
    public async Task UndoOpensTheCardAsItWasAndSendsNothing()
    {
        var needs = hub.Snapshot["needs"]!.AsArray();
        needs[0]!["multi"] = true;
        needs.Add(Need(3, "Is the deploy done?", "The release waits on it.", "manager", Now - 600));
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        NeedsModel Board(long? chosen) => Screens.Needs(store.State, chosen, null, clock.Now, Utc);

        // an option, on the request at hand in Needs you, which he chose
        Assert.AreEqual(3L, Board(null).AtHand?.Id, "the newest request is at hand");
        Assert.AreEqual(2L, Board(2).AtHand?.Id);
        store.Hold(2, CardAnswer.Option(0), Page.Needs);
        var left = Board(2);
        Assert.AreEqual(3L, left.AtHand?.Id, "his answer took it away at once, and the next one is at hand");
        Assert.AreEqual(3L, left.Choice, "which the page keeps as its choice");
        Assert.IsFalse(left.Cards.Any(c => c.Id == 2), "and it left the lane");
        Assert.IsTrue(store.Undo(2));
        Assert.AreEqual(2L, Board(2).AtHand?.Id, "Undo brings it back at hand");
        Assert.IsFalse(Board(2).AtHand!.Ended, "open");
        var open = Card(store, 2);
        Assert.AreEqual((false, false), (open.Folded, open.Holds), "the card is open again, with its options");

        // ticks: they come back as he had them
        store.Hold(1, CardAnswer.Ticked([2, 0]), InChat);
        Assert.AreEqual("Refund it; Say no, politely", Card(store, 1).AnswerWords);
        Assert.IsTrue(store.Undo(1));
        var ticks = Card(store, 1);
        Assert.IsFalse(ticks.Folded);
        CollectionAssert.AreEqual(new[] { 0, 2 }, ticks.Options.Ticked.ToArray(), "his ticks again");
        Assert.AreNotEqual(0L, ticks.Answer.Given, "the box takes them once");

        // his typed words: the box emptied at Send, and Undo gives them back
        store.SetAnswerDraft(2, "Ask Marketing for the subject line first");
        store.Hold(2, CardAnswer.Typed, InChat);
        store.SetAnswerDraft(2, "");
        var words = Card(store, 2);
        Assert.AreEqual((true, true, false, "Ask Marketing for the subject line first"),
                        (words.Folded, words.Holds, words.ShowsCheck, words.AnswerWords), "his words, with no check");
        var given = words.Answer.Given;
        Assert.IsTrue(store.Undo(2));
        var back = Card(store, 2);
        Assert.AreEqual(("Ask Marketing for the subject line first", false), (back.Answer.Draft, back.Folded));
        Assert.AreNotEqual(given, back.Answer.Given, "the box loads them again");

        // a quick reply: his own words stay in the box
        store.SetAnswerDraft(3, "It looks");
        store.Hold(3, CardAnswer.Reply("Done"), InChat);
        var reply = Card(store, 3);
        Assert.AreEqual((true, "Done"), (reply.Holds, reply.AnswerWords));
        Assert.AreEqual(2L, Board(null).AtHand?.Id, "an answer in a chat takes its request out of Needs you too");
        Assert.IsTrue(store.Undo(3));
        Assert.AreEqual(("It looks", false), (Card(store, 3).Answer.Draft, Card(store, 3).Folded));

        clock.Advance(TimeSpan.FromSeconds(10));
        await Task.Delay(400);
        Assert.AreEqual(0, hub.Writes.Count, "nothing that he took back went");

        // the answers that he did not take back go, each on its path; the request that left stays away when the reading
        // folds it, at the choice that the page kept
        store.Hold(3, CardAnswer.Reply("Done"), Page.Needs);
        var kept = Board(3).Choice;
        Assert.AreEqual(2L, kept, "the request under it is the page's choice now");
        hub.Hold = new ManualResetEventSlim(false);
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Answers(3).Length == 1, "the quick reply is at the hub");
        Assert.AreEqual("Done", Answers(3).Single().GetProperty("answer").GetString());
        Answered(3, "Done");
        hub.Hold.Set();
        await Until(() => store.State is { Pending: null, Sending: false, HeldAnswers.IsEmpty: true }, "its receipt came");
        await store.RefreshAsync();
        Assert.AreEqual(2L, Board(kept).AtHand?.Id, "and it stays there once the reading has the answer");
        store.Hold(1, CardAnswer.Ticked([2, 0]), InChat);
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Answers(1).Length == 1 && store.State.HeldAnswers.IsEmpty, "the ticks went");
        CollectionAssert.AreEqual(new[] { 0, 2 }, Answers(1).Single().GetProperty("choices").EnumerateArray().Select(e => e.GetInt32()).ToArray());
    }

    /// <summary>Bug that this catches: each request kept a hold of its own (the Mac's rule of 0.1.435), so a second answer
    /// left the first one waiting with an Undo of its own, and two answers waited at the app's end. So (the Mac's F12, one
    /// held answer for the whole app): his answer on another card sends the one before it at once, before its 5 seconds,
    /// only the newest waits, and Undo is for that one only.</summary>
    [TestMethod]
    public async Task ASecondAnswerSendsTheFirstAtOnce()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.Hold(1, CardAnswer.Option(1), InChat);
        Assert.AreEqual(0, hub.Writes.Count, "the first waits");
        store.Hold(2, CardAnswer.Option(0), Page.Needs);
        await Until(() => Answers(1).Length == 1, "the second answer sends the first at once, with no time gone by");
        Assert.AreEqual(1, Answers(1).Single().GetProperty("choice").GetInt32());
        Assert.AreEqual(0, Answers(2).Length, "the second waits its 5 seconds");
        Assert.IsFalse(store.Undo(1), "the first has no Undo any more");
        Assert.AreEqual(2L, store.State.HeldOnAPage()?.Need, "one answer waits, the newest");
        Assert.IsFalse(Card(store, 1).Holds);
        // the first answer's receipt, before the clock moves: a press whose wait ends while the store cannot write waits
        // for it on this test's clock, which then moves no more
        await Until(() => store.State is { Pending: null, Sending: false }, "the first answer's receipt came");
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Answers(2).Length == 1 && store.State.HeldAnswers.IsEmpty, "the second goes after its wait");
    }

    /// <summary>Bug that this catches: his quick reply on a card whose box still sends a file is no answer yet (its words
    /// wait in the box for the file, with the caret), yet it sent the answer that waits on another card at once, so that
    /// answer lost its Undo for nothing. So: such a reply leaves the other answer waiting, with its Undo.</summary>
    [TestMethod]
    public async Task AReplyThatWaitsForAFileLeavesTheOtherAnswerWaiting()
    {
        using var upload = new ManualResetEventSlim();
        hub.Gate = seen =>
        {
            if (seen.Method == "POST" && seen.Target.StartsWith("/ui/attachments", StringComparison.Ordinal)) upload.Wait(TimeSpan.FromSeconds(20));
            return null;
        };
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.Hold(1, CardAnswer.Option(1), InChat);
        byte[] png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D];
        var adding = store.AddFileAsync("need:2", "example.png", png);
        await Until(() => store.State.FilesWait("need:2"), "the file goes up");
        Assert.AreEqual("Send it on Monday", store.Hold(2, CardAnswer.Reply("Send it on Monday"), Page.Needs), "the words stay in the box");
        upload.Set();
        Assert.IsNull(await adding);
        // a send that the reply started would go now that the file went up (a write waits for the one before it)
        await Task.Delay(500);
        Assert.AreEqual(0, Answers(1).Length, "the answer that waits was not sent");
        Assert.AreEqual(1L, store.State.HeldOnAPage()?.Need, "and it keeps its Undo");
    }

    /// <summary>Bugs that this catches (the Mac's 5725e49dd, 821835521 and d8c21972a, the owner's words of 26 November
    /// 2026: Undo "should be somewhere in the same area where I just clicked the card"): a chat's card shows Undo for an
    /// answer given on Needs you, so one answer has two Undos; the badge stands under the request at hand for an answer
    /// given in a chat, or in the pane on the page where he gave it; the pane's count stays while the request is away, or
    /// does not come back after Undo. So: an answer on Needs you has its badge under the request at hand and in the pane
    /// on every other page, and the chat's card stands folded with its check; an answer in the chat has Undo on its card's
    /// line and the pane's badge on Needs you; the count is one less while it waits, and Undo of the pane's badge (or
    /// Ctrl+Z) gives the hold back for the window to open its page.</summary>
    [TestMethod]
    public async Task TheOneUndoStandsWhereHeAnswered()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        PaneModel Pane(Page page) => Screens.Pane(store.State, page, clock.Now, Utc);
        Assert.AreEqual(2, Pane(Page.Tasks).NeedsCount);

        store.Hold(2, CardAnswer.Option(0), Page.Needs);
        var board = Screens.Needs(store.State, null, null, clock.Now, Utc);
        Assert.IsNotNull(board.Badge, "on Needs you the badge stands under the request at hand");
        Assert.AreEqual((2L, true, "Send it on Monday", Page.Needs), (board.Badge!.Need, board.Badge.Check, board.Badge.Words, board.Badge.Place),
                        "with the check of a press and his answer's words");
        Assert.AreEqual(1L, board.AtHand?.Id);
        var chat = Card(store, 2);
        Assert.AreEqual((true, false, true), (chat.Folded, chat.Holds, chat.ShowsCheck), "the chat's card: folded with its check, no Undo");
        Assert.IsNull(Pane(Page.Needs).Badge, "no second badge on the page where he answered");
        Assert.AreEqual(2L, Pane(InChat).Badge?.Need, "the pane has it on every other page");
        Assert.AreEqual(2L, Pane(Page.Tasks).Badge?.Need);
        Assert.AreEqual(1, Pane(Page.Tasks).NeedsCount, "the count is one less while it waits");

        var undone = store.UndoOnAPage();
        Assert.AreEqual(2L, undone?.Need, "Undo of the pane's badge takes it back");
        Assert.AreEqual(Page.Needs, undone?.Place, "and gives its page");
        Assert.AreEqual(2, Pane(Page.Tasks).NeedsCount, "the count is back");
        Assert.IsNull(Pane(Page.Tasks).Badge, "and no badge stands");
        Assert.IsFalse(Card(store, 2).Folded);

        store.Hold(1, CardAnswer.Option(1), InChat);
        Assert.IsTrue(Card(store, 1).Holds, "an answer in the chat has Undo on its card's line");
        Assert.IsNull(Screens.Needs(store.State, null, null, clock.Now, Utc).Badge, "and none under the request at hand");
        Assert.IsNull(Pane(InChat).Badge, "nor in the pane of that chat");
        Assert.AreEqual(1L, Pane(Page.Needs).Badge?.Need, "the pane has it on Needs you");
        Assert.AreEqual(InChat, store.UndoOnAPage()?.Place);
        Assert.IsNull(store.UndoOnAPage(), "nothing more to take back");
        clock.Advance(TimeSpan.FromSeconds(10));
        await Task.Delay(300);
        Assert.AreEqual(0, hub.Writes.Count, "nothing that he took back went");
    }

    /// <summary>Bug that this catches (the review of round 1, as the Mac's round 1): held ticks and typed words whose wait
    /// ends while the store cannot write for a cause that a write takes as lasting (here a reading that is no longer
    /// current) went nowhere, and their cards opened with no ticks and an empty box. So each stays folded on its way and
    /// goes once the store can write, as an option's press does; the receipt takes the words out of the draft. One after
    /// the other: a second answer would send the first at once (one held answer for the whole app).</summary>
    [TestMethod]
    public async Task HeldTicksAndWordsWaitUntilTheStoreCanWrite()
    {
        hub.Snapshot["needs"]![0]!["multi"] = true;
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        async Task WaitsForTheStore(long need, string what)
        {
            clock.Advance(TimeSpan.FromSeconds(50));        // the wait ends, on a reading older than 45 seconds
            await Task.Delay(400);
            Assert.IsFalse(store.State.CanWrite(clock.Now));
            Assert.AreEqual(0, Answers(need).Length, $"{what}: nothing goes on an old reading");
            Assert.AreEqual((true, false), (Card(store, need).Folded, Card(store, need).Holds), $"{what}: folded, on its way, with no Undo");
            await store.RefreshAsync();
            for (var i = 0; i < 100 && !(Answers(need).Length == 1 && store.State is { HeldAnswers.IsEmpty: true, Sending: false }); i++)
            {
                clock.Advance(TimeSpan.FromMilliseconds(300));
                await Task.Delay(30);
            }
            Assert.AreEqual(1, Answers(need).Length, $"{what}: it went once the store could write");
        }
        store.Hold(1, CardAnswer.Ticked([2, 0]), InChat);
        await WaitsForTheStore(1, "the ticks");
        CollectionAssert.AreEqual(new[] { 0, 2 }, Answers(1).Single().GetProperty("choices").EnumerateArray().Select(e => e.GetInt32()).ToArray());
        store.SetAnswerDraft(2, "Send it on Tuesday instead");
        store.Hold(2, CardAnswer.Typed, InChat);
        store.SetAnswerDraft(2, "");
        await WaitsForTheStore(2, "his words");
        Assert.AreEqual("Send it on Tuesday instead", Answers(2).Single().GetProperty("answer").GetString());
        Assert.IsFalse(store.State.AnswerDrafts.ContainsKey(2), "the receipt took the words out of the draft");
    }

    /// <summary>Bug that this catches (the review of round 1): typed words that wait lived only in memory: the box that
    /// empties at his Send wrote an empty draft into the store and its file, so a crash, a kill or the app's end in the 5
    /// seconds lost them, and so did an answer that could not go at the app's end. So the draft and its file keep them
    /// while they wait, and after an app's end at which another write was on its way, the next start has them.</summary>
    [TestMethod]
    public async Task TypedWordsStayInTheDraftWhileTheyWait()
    {
        const string words = "Send it on Tuesday instead";
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        var store = await Store(clock);
        store.SetAnswerDraft(2, words);
        store.Hold(2, CardAnswer.Typed, InChat);
        store.SetAnswerDraft(2, "");                     // the box empties at his Send
        Assert.AreEqual(words, store.State.AnswerDrafts.GetValueOrDefault(2), "the draft keeps them");
        StringAssert.Contains(File.ReadAllText(Path.Combine(folder, "drafts.json")), words, "and its file, for a crash or a kill");
        hub.Hold = new ManualResetEventSlim(false);
        _ = store.SendMessageAsync("manager", "Is the banner ready?");
        await Until(() => hub.Writes.Count == 1, "another write waits for its receipt");
        await store.DisposeAsync();
        Assert.AreEqual(0, Answers(2).Length, "the answer could not go in this run");
        hub.Hold.Set();
        await using var next = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1"), Clock = clock });
        Assert.AreEqual(words, next.State.AnswerDrafts.GetValueOrDefault(2), "the next start has his words in the box");
    }

    /// <summary>Bugs that this catches (the review of round 1): the ticks that Undo gave back went only to the view that
    /// showed the card open before (a chat row that the list uses for another card, or the next request at hand, took
    /// none), or went again to each view that showed the card later. So the next view that shows the card ticks them,
    /// whichever it is, once (the Mac's restoredTicks(of:)); a draw with nothing new loads nothing; an Undo of his words
    /// loads the words and leaves the view's ticks.</summary>
    [TestMethod]
    public async Task TheTicksOfAnUndoGoToTheNextViewThatShowsTheCardOnce()
    {
        hub.Snapshot["needs"]![0]!["multi"] = true;
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        var row = new AnswerBoxLoad();
        var other = Card(store, 2);
        row.Show(2, other.Options, other.Answer);           // a row that showed another card
        store.Hold(1, CardAnswer.Ticked([2, 0]));
        Assert.IsTrue(store.Undo(1));
        var one = Card(store, 1);
        var (load, ticks) = row.Show(1, one.Options, one.Answer);
        CollectionAssert.AreEqual(new[] { 0, 2 }, ticks?.ToArray(), "the view that shows the card next ticks them");
        Assert.AreEqual("", load);
        var again = row.Show(1, one.Options, one.Answer);
        Assert.IsTrue(again.Load is null && again.Ticks is null, "another draw loads nothing");
        store.TicksShown(1, one.Answer.Given);
        var later = Card(store, 1);
        Assert.AreEqual((0, one.Answer.Given), (later.Options.Ticked.Count, later.Answer.Given), "once");
        Assert.AreEqual(0, new AnswerBoxLoad().Show(1, later.Options, later.Answer).Ticks?.Count, "a view that shows it later ticks none");

        store.SetAnswerDraft(1, "Refund half of it");
        store.Hold(1, CardAnswer.Typed);
        Assert.IsTrue(store.Undo(1));
        var words = Card(store, 1);
        var back = row.Show(1, words.Options, words.Answer);
        Assert.IsTrue(back.Load == "Refund half of it" && back.Ticks is null, "his words, and the view keeps its ticks");
    }

    /// <summary>Bug that this catches (the review of round 1): a quick reply that waits for nothing (here on a card whose
    /// file did not go up; it was a key request's before PC piece U5d, which takes no answer by its route now) puts its words
    /// into the store's draft, and the box kept its old words, so a later Send sent words that the box did not show. So the
    /// store says which words the box shows now; a held reply leaves his own words in both.</summary>
    [TestMethod]
    public async Task AQuickReplyThatIsNotHeldStandsInTheBoxAsInTheDraft()
    {
        var needs = hub.Snapshot["needs"]!.AsArray();
        needs.Add(Need(3, "Is the deploy done?", "The release waits on it.", "manager", Now - 600));
        needs.Add(Need(4, "Is the price list final?", "The import reads it tonight.", "manager", Now - 500));
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.SetAnswerDraft(3, "It looks");
        Assert.IsNull(store.Hold(3, CardAnswer.Reply("Done")), "held: the box keeps what it shows");
        Assert.AreEqual("It looks", store.State.AnswerDrafts.GetValueOrDefault(3));
        store.SetAnswerDraft(4, "It looks");
        hub.RefuseUpload = (503, """{"error": "the hub is busy"}""");
        Assert.IsNotNull(await store.AddFileAsync("need:4", "plan.md", "# Plan"u8.ToArray()), "the file did not go up");
        Assert.AreEqual("Not now", store.Hold(4, CardAnswer.Reply("Not now")), "not held: the box shows the reply's words");
        Assert.AreEqual("Not now", store.State.AnswerDrafts.GetValueOrDefault(4), "the draft that a Send sends");
        await Until(() => store.State is { Pending: null, Sending: false }, "no write waits");
    }

    /// <summary>Bugs that this catches: his typed answer that waited its 5 seconds and did not go (here a file of its box
    /// that did not go up) stays on its way with no end, because its write tries again every 250 ms (WritableAsync); or
    /// it leaves the card open with the empty box of his Send while the draft keeps his words, so he types them again or
    /// a later Send sends words that the box does not show. So: an answer that did not go ends its wait and gives its
    /// words back to the card's box (AnswerBoxModel.Given), as an Undo does, and they are the draft's.</summary>
    [TestMethod]
    public async Task AHeldAnswerThatDidNotGoGivesItsWordsBackToTheBox()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        hub.RefuseUpload = (503, """{"error": "the hub is busy"}""");
        Assert.IsNotNull(await store.AddFileAsync("need:2", "plan.md", "# Plan"u8.ToArray()), "the file did not go up");
        var row = new AnswerBoxLoad();
        var before = Card(store, 2);
        row.Show(2, before.Options, before.Answer);
        store.SetAnswerDraft(2, "Send it on Monday with the plan");
        store.Hold(2, CardAnswer.Typed, Page.Needs);
        store.SetAnswerDraft(2, "");
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => store.State.HeldAnswers.IsEmpty, "the wait ended, and the answer did not go");
        Assert.AreEqual(0, Answers(2).Length, "nothing went");
        var after = Card(store, 2);
        Assert.AreEqual("Send it on Monday with the plan", row.Show(2, after.Options, after.Answer).Load, "the box gets his words back");
        Assert.AreEqual("Send it on Monday with the plan", store.State.AnswerDrafts.GetValueOrDefault(2), "and they are the draft's");
    }

    /// <summary>Bug that this catches: an answer that waits is lost when the app ends (the window closes, or an update's
    /// restart) before its 5 seconds end. So the app's end sends it at once: the hub has it, or the outbox keeps it for
    /// the next start.</summary>
    [TestMethod]
    public async Task TheAppsEndSendsAnAnswerThatWaits()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        var store = await Store(clock);
        store.SetAnswerDraft(2, "Send it on Tuesday instead");
        store.Hold(2, CardAnswer.Typed);
        store.SetAnswerDraft(2, "");
        await store.DisposeAsync();
        await Task.Delay(300);
        var kept = new Outbox(Path.Combine(folder, "outbox.json")).Load();
        var atHub = Answers(2).Select(w => w.GetProperty("answer").GetString()).ToArray();
        Assert.IsTrue(atHub.SequenceEqual(new[] { "Send it on Tuesday instead" }) || kept is { NeedId: 2, Text: "Send it on Tuesday instead" },
                      $"the hub has it ({atHub.Length}) or the outbox keeps it ({kept?.Text})");
    }

    /// <summary>At the app's end each held answer goes, also when one before it throws: the others still go, and the
    /// first throw goes on after them (the owner's held answers are not lost behind one that failed).</summary>
    [TestMethod]
    public void AtTheEndEachHeldAnswerGoesAlsoWhenOneBeforeItThrows()
    {
        var released = new List<long>();
        Assert.ThrowsExactly<InvalidOperationException>(() => OwnerStore.ReleaseEach(new long[] { 11, 12, 13 }, need =>
        {
            released.Add(need);
            if (need == 11) throw new InvalidOperationException("the first");
        }));
        CollectionAssert.AreEqual(new long[] { 11, 12, 13 }, released);
    }

    /// <summary>**The store's dispose with a held answer that throws** (the window's Closed): its result is a task that is
    /// faulted at once, before any wait (by our reading of the code, not measured, a throw that waited for the chats' read
    /// could come after the process ended, and its line would then be lost), and never a throw of the call itself (a
    /// caller that discards the task lets nothing out); the other held answer still goes; and the store still ends.</summary>
    [TestMethod]
    public async Task TheDisposeThrowsAHeldAnswersFaultAtOnceAndTheStoreStillEnds()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        var store = await Store(clock);
        store.SetAnswerDraft(2, "Send it on Tuesday instead");
        store.Hold(2, CardAnswer.Typed);
        store.SetAnswerDraft(2, "");
        store.Hold(1, CardAnswer.Option(1));
        store.ReleaseFault = need => need == 1 ? new InvalidOperationException("the first") : null;
        var ending = store.DisposeAsync();
        Assert.IsTrue(ending.IsCompleted && ending.IsFaulted, "faulted at once");
        Assert.IsInstanceOfType<InvalidOperationException>(ending.AsTask().Exception!.InnerException);
        bool Went() =>
            Answers(2).Select(w => w.GetProperty("answer").GetString()).SequenceEqual(new[] { "Send it on Tuesday instead" }) ||
            new Outbox(Path.Combine(folder, "outbox.json")).Load() is { NeedId: 2, Text: "Send it on Tuesday instead" };
        await Until(Went, "the other answer went: the hub has it or the outbox keeps it");
        var reads = hub.MobileReads;
        await store.RefreshAsync();
        Assert.AreEqual(reads, hub.MobileReads, "the store ended: it reads nothing more");
    }

    /// <summary>A Changed handler that throws during the dispose (after the store counts as disposed, its throw comes out of
    /// the step that changed the state, here the end of an accepted task's checked outputs): the throw is the result's,
    /// faulted at once, and each later step still runs: a press that waits for the store (its reading is no longer
    /// current) ends, as the cancel of the press waits makes it; and the dispose's rest ends. The bug that this catches:
    /// the later steps share the outputs' step (or follow it with no step of their own), so that its throw skips them,
    /// and a press's wait runs on after the store ended.</summary>
    [TestMethod]
    public async Task AThrowOfALaterStepOfTheDisposeStopsNoOtherStep()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        var store = await Store(clock);
        hub.Tasks[8] = FourthSetTests.TaskPageJson(8, "completed", accepted: 1);
        hub.Artifacts[8] = [("outputs/T-8/certificate.txt", "text/plain", "Certificate of the example shop\n"u8.ToArray())];
        store.OpenTask(8);
        await store.RefreshAsync();
        await Until(() => store.State.TaskPages.TryGetValue(8, out var p) && p.Task.Accepted == 1, "the task's page");
        var changes = 0;
        store.Changed += (_, _) => Interlocked.Increment(ref changes);
        await store.ListOutputsAsync();
        Assert.IsTrue(store.State.Outputs is { Listed: true } && changes > 0, "a screen shows the outputs that the dispose ends");
        clock.Advance(StoreState.CurrentFor + TimeSpan.FromSeconds(1));
        store.Press(2, 0);
        Assert.IsTrue(store.State.WaitingPresses.ContainsKey(2), "a press waits: the reading is no longer current");
        var thrown = 0;
        store.Changed += (_, _) =>
        {
            if (Interlocked.Exchange(ref thrown, 1) == 0) throw new NotSupportedException("a page's change");
        };
        var ending = store.DisposeAsync();
        Assert.IsTrue(ending.IsCompleted && ending.IsFaulted, "faulted at once");
        Assert.IsInstanceOfType<NotSupportedException>(ending.AsTask().Exception!.InnerException);
        Assert.AreEqual(1, thrown, "the outputs' end threw");
        await Until(() => !store.State.WaitingPresses.ContainsKey(2), "a later step ran: the press's wait ended");
        Assert.IsNotNull(store.Ending, "the rest of the dispose started");
        Assert.IsTrue(store.Ending.Wait(TimeSpan.FromSeconds(10)), "and ended");
        Assert.IsFalse(hub.Writes.Any(w => w.Path == "/ui/needs/2"), "the press never went");
        var reads = hub.MobileReads;
        await store.RefreshAsync();
        Assert.AreEqual(reads, hub.MobileReads, "the store ended");
    }
}
