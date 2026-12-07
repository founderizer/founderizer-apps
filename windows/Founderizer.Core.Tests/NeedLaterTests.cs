using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>Owner feature `need_later` on the PC (the owner's "Yes, build Later and rename Not now to Skip", 2 December
/// 2026): a card that he set aside is in the row "N later" with its time, not in the lane and not in a count, in the same
/// way as the Mac.</summary>
[TestClass]
public sealed class NeedLaterTests
{
    private const double Now = SampleFleet.Now;     // Friday 13 November 2026, 15:12 UTC
    private static readonly ScreenContext Utc = SampleFleet.Utc;
    private string folder = "";

    [TestInitialize] public void Make() => folder = Directory.CreateTempSubdirectory("need-later-").FullName;
    [TestCleanup]
    public async Task Remove()
    {
        // A store can still end a write in its folder while the folder goes: try again for a second (AnswerHoldTests).
        for (var i = 0; i < 10; i++)
        {
            try { Directory.Delete(folder, recursive: true); break; }
            catch (IOException) { await Task.Delay(100); }
        }
    }

    /// <summary>The Mac's words in <paramref name="file"/> (copied beside the tests), with <paramref name="value"/> for
    /// its Swift value <paramref name="swift"/>: a word of the PC's own is a word that the owner did not approve.</summary>
    private static string Mac(string file, string literal, string swift = "", string value = "")
    {
        var source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", file));
        Assert.IsTrue(source.Contains("\"" + literal + "\"", StringComparison.Ordinal), $"{file} no longer says \"{literal}\"");
        return swift.Length == 0 ? literal : literal.Replace(swift, value);
    }

    /// <summary>A card set aside on the Mac or the iPhone is not in the lane, its count, the pane's count or the taskbar's
    /// count (owner API 1.431), and the list of "1 later" has it in two lines, its title and "Fleet Manager · back at
    /// 16:12", with the hourglass of the work that waits on it; a press on it puts it at hand, with the time after who asks
    /// and the light fill on its line. The PC's indexed reading draws the same page as the reading in memory: a bug that
    /// keeps the card in the indexed lane's order counts it in "Open" and brings it to hand, and one that leaves it out of
    /// the page's rows loses its row. His answer to it takes nothing off the pane's count, which never had it. A taskbar
    /// count of every open card says 2.</summary>
    [TestMethod]
    public void ACardSetAsideIsInTheRowLaterAndInNoCountInBothReadings()
    {
        using var db = new ClientStateDB(folder);
        var body = SampleFleet.Snapshot("fleet");
        body["seq"] = 1;
        body["needs"]![1]!["later_until"] = Now + 3600;
        db.ApplySnapshot(Encoding.UTF8.GetBytes(body.ToJsonString()));
        var memory = SampleFleet.State(SampleFleet.Decode(body), SampleFleet.Clock);
        var indexed = memory with { ScreenDB = db };
        foreach (var s in new[] { memory, indexed })
        {
            var page = Screens.Needs(s, null, null, SampleFleet.Clock, Utc, limit: 1);
            Assert.AreEqual((1, "1", (long?)1), (page.OpenCount, string.Join(",", page.Order), page.AtHand?.Id), "the lane holds request 1 alone");
            Assert.AreEqual(Mac("NeedsBoard.swift", "\\(lane.later.count) later", "\\(lane.later.count)", "1"), page.LaterWords);
            var row = page.Later.Single();
            Assert.AreEqual((2L, "Fleet Manager · back at 16:12", "Orla waits for this", false,
                             "Send the spring sale email on Monday?, Fleet Manager · back at 16:12"),
                            (row.Id, row.Line, row.WaitWords, row.InView, row.Spoken));
            var picked = Screens.Needs(s, 2, page.Order, SampleFleet.Clock, Utc, limit: 1);
            Assert.AreEqual((2L, false, "Fleet Manager · 25 min ago · back at 16:12", true),
                            (picked.AtHand!.Id, picked.AtHand.Ended, picked.AtHand.From, picked.Later.Single().InView),
                            "a press on the row puts the open card at hand");
        }
        Assert.AreEqual("1", Screens.TaskbarCount(memory), "the taskbar counts request 1 alone");
        Assert.AreEqual(Screens.Needs(memory, 2, null, SampleFleet.Clock, Utc, limit: 1),
                        Screens.Needs(indexed, 2, null, SampleFleet.Clock, Utc, limit: 1));
        Assert.AreEqual(1, Screens.Pane(memory, Page.Tasks, SampleFleet.Clock, Utc).NeedsCount);
        var answer = PendingRequest.New(memory.Hub!, "fleet", "founderizer-windows/1", "Send it on Monday", needId: 2);
        Assert.AreEqual(1, Screens.Pane(memory with { Pending = answer }, Page.Tasks, SampleFleet.Clock, Utc).NeedsCount,
                        "his answer to the card set aside leaves request 1 in the count");
    }

    /// <summary>The time of the badge is the Mac's NeedLater.shortTime, in the days of the PC's zone, and the list of "N
    /// later" and the stage say it with the brief's shared words (NeedLater.backAt, T7): "back at 18:00", "back tomorrow
    /// at 09:00", "back Mon 09:00", "back 19 Nov". Bugs that this catches: the days or the hours of UTC, the six days' edge
    /// moved, and words that start with a capital letter after "Fleet Manager · ".</summary>
    [TestMethod]
    public void TheTimeOfARowLaterIsTheMacs()
    {
        double At(int day, int hour, int minute = 0) =>
            (new DateTime(2026, 11, day, hour, minute, 0, DateTimeKind.Utc) - DateTime.UnixEpoch).TotalSeconds;
        Assert.AreEqual("18:00", NeedLater.ShortTime(At(13, 18), Now, Utc));
        Assert.AreEqual(Mac("HubModels.swift", "Tomorrow \\(clock)", "\\(clock)", "09:00"), NeedLater.ShortTime(At(14, 9), Now, Utc));
        Assert.AreEqual("Mon 09:00", NeedLater.ShortTime(At(16, 9), Now, Utc));
        Assert.AreEqual("Thu 15:11", NeedLater.ShortTime(At(19, 15, 11), Now, Utc), "less than six days ahead");
        Assert.AreEqual("19 Nov", NeedLater.ShortTime(At(19, 15, 12), Now, Utc), "six days ahead");
        // UTC+10: 15:12 UTC on Friday is 01:12 on Saturday there
        var east = new ScreenContext(TimeZoneInfo.CreateCustomTimeZone("Example+10", TimeSpan.FromHours(10), "Example+10", "Example+10"),
                                     Utc.Culture);
        Assert.AreEqual("02:12", NeedLater.ShortTime(Now + 3600, Now, east));
        Assert.AreEqual("Tomorrow 09:00", NeedLater.ShortTime(At(14, 23), Now, east));
        Assert.AreEqual("back at 18:00 | back tomorrow at 09:00 | back Mon 09:00 | back 19 Nov",
                        string.Join(" | ", new[] { At(13, 18), At(14, 9), At(16, 9), At(19, 15, 12) }.Select(t => NeedLater.BackAt(t, Now, Utc))));
        Assert.AreEqual("back at 02:12 | back tomorrow at 09:00",
                        $"{NeedLater.BackAt(Now + 3600, Now, east)} | {NeedLater.BackAt(At(14, 23), Now, east)}");
    }

    /// <summary>**The clock's menu is the Mac's NeedLater.choices**, in the PC's days, with the Mac's words, and with the
    /// times of picture 2-later-menu.png (brief M1b): "09:00" for "Tomorrow morning", whose words say the day, and "Mon
    /// 09:00" also for the Monday a week ahead. Bugs that this catches: "This evening" at less than 30 minutes before 18:00,
    /// or not at exactly 30; a "Monday morning" on a Sunday, whose next day is the Monday of "Tomorrow morning"; on a
    /// Monday, a "Monday morning" of today, which is past; on the day before summer time, times of the hours of today's
    /// offset, an hour away from the clock's 09:00; and the badge's words in the menu ("Tomorrow 09:00", "23 Nov").</summary>
    [TestMethod]
    public void TheClocksMenuIsTheMacs()
    {
        static double At(int month, int day, int hour, int minute = 0) =>
            (new DateTime(2026, month, day, hour, minute, 0, DateTimeKind.Utc) - DateTime.UnixEpoch).TotalSeconds;
        string Menu(double now, ScreenContext context) =>
            string.Join(" | ", NeedLater.Choices(now, context).Select(c => c.Spoken));
        var words = new[] { "In 1 hour", "This evening", "Tomorrow morning", "Monday morning" }.Select(w => Mac("HubModels.swift", w)).ToArray();
        // Friday 13 November
        Assert.AreEqual($"{words[0]}, 18:29 | {words[1]}, 18:00 | {words[2]}, 09:00 | {words[3]}, Mon 09:00", Menu(At(11, 13, 17, 29), Utc));
        Assert.AreEqual($"{words[0]}, 18:30 | {words[1]}, 18:00 | {words[2]}, 09:00 | {words[3]}, Mon 09:00", Menu(At(11, 13, 17, 30), Utc));
        Assert.AreEqual($"{words[0]}, 18:31 | {words[2]}, 09:00 | {words[3]}, Mon 09:00", Menu(At(11, 13, 17, 31), Utc));
        Assert.AreEqual("In 1 hour, 11:00 | This evening, 18:00 | Tomorrow morning, 09:00 | Monday morning, Mon 09:00",
                        Menu(At(11, 14, 10), Utc), "a Saturday");
        Assert.AreEqual("In 1 hour, 11:00 | This evening, 18:00 | Tomorrow morning, 09:00", Menu(At(11, 15, 10), Utc),
                        "a Sunday: tomorrow is the Monday");
        Assert.AreEqual("In 1 hour, 11:00 | This evening, 18:00 | Tomorrow morning, 09:00 | Monday morning, Mon 09:00",
                        Menu(At(11, 16, 10), Utc), "a Monday: the next one, a week ahead");
        Assert.AreEqual(At(11, 23, 9), NeedLater.Choices(At(11, 16, 10), Utc)[^1].Until);
        Assert.AreEqual("In 1 hour, 00:30", NeedLater.Choices(At(11, 13, 23, 30), Utc)[0].Spoken, "an hour into tomorrow: the clock alone");
        // An example zone of UTC+1 with summer time from the last Sunday of March, 02:00 (as Central Europe): on Saturday 28
        // March 2026 at noon, 18:00 is 17:00 UTC, and Sunday's and Monday's 09:00 are 07:00 UTC.
        var summer = TimeZoneInfo.AdjustmentRule.CreateAdjustmentRule(DateTime.MinValue.Date, DateTime.MaxValue.Date, TimeSpan.FromHours(1),
            TimeZoneInfo.TransitionTime.CreateFloatingDateRule(new DateTime(1, 1, 1, 2, 0, 0), 3, 5, DayOfWeek.Sunday),
            TimeZoneInfo.TransitionTime.CreateFloatingDateRule(new DateTime(1, 1, 1, 3, 0, 0), 10, 5, DayOfWeek.Sunday));
        var europe = new ScreenContext(TimeZoneInfo.CreateCustomTimeZone("Example+1", TimeSpan.FromHours(1), "Example+1", "Example+1",
                                                                         "Example+2", [summer]), Utc.Culture);
        CollectionAssert.AreEqual(new[] { At(3, 28, 12), At(3, 28, 17), At(3, 29, 7), At(3, 30, 7) },
                                  NeedLater.Choices(At(3, 28, 11), europe).Select(c => c.Until).ToArray());
        Assert.AreEqual(Mac("HubModels.swift", "Back at \\(words)", "\\(words)", "18:00"), NeedLater.BackLabel(At(11, 13, 18), Now, Utc));
        Assert.AreEqual(Mac("HubModels.swift", "Back \\(words)", "\\(words)", "Tomorrow 09:00"), NeedLater.BackLabel(At(11, 14, 9), Now, Utc));
        Assert.AreEqual(NeedLater.ButtonWords, Mac("NeedRequestCard.swift", "Later"));
    }

    /// <summary>**The card that he sets aside at hand leaves the stage, and one that he picks from "N later" stands there**
    /// (the coordinator's verdict, must 1; picture 2-after-later.png): the stage shows the next request, as after an
    /// answer, and a pick of the card from the list during its 5 seconds shows it, with the time of his press after who
    /// asks and in its line of the list, before the reading's time (brief M4). Key L opens the menu only on a card that
    /// is on the screen and shows the clock, and never in a text box (brief B5). Bugs that this catches: the stage keeps
    /// the card that he set aside, open with its clock; the pick bounces to the next card; the reading's 16:12 for his
    /// press's 17:12; and L on a card whose answer is on its way, which shows no clock.</summary>
    [TestMethod]
    public void TheCardSetAsideAtHandLeavesTheStageAndOneThatHePicksStands()
    {
        var body = SampleFleet.Snapshot("fleet");
        body["ui_features"]!.AsArray().Add((JsonNode)NeedLater.Feature);
        body["needs"]![1]!["later_until"] = Now + 3600;
        var read = SampleFleet.State(SampleFleet.Decode(body), SampleFleet.Clock);
        var shown = PendingRequest.New(read.Hub!, "fleet", "PC", "Back at 17:12", needId: 2);
        var s = read with { HeldAnswers = read.HeldAnswers.SetItem(2, new HeldAnswer(2, read.Hub!, "fleet", CardAnswer.Later(Now + 7200), shown, 1)) };
        var left = Screens.Needs(s, 2, [2, 1], SampleFleet.Clock, Utc);
        Assert.AreEqual((1L, (long?)1), (left.AtHand!.Id, left.Choice), "it stood in the lane: the next request comes to hand");
        var picked = Screens.Needs(s, 2, left.Order, SampleFleet.Clock, Utc);
        Assert.AreEqual((2L, false, "Fleet Manager · 25 min ago · back at 17:12", "Fleet Manager · back at 17:12", true),
                        (picked.AtHand!.Id, picked.AtHand.Ended, picked.AtHand.From, picked.Later.Single().Line, picked.Later.Single().InView));
        Assert.AreEqual((true, false, false), (picked.AtHand.LaterKey(shown: true, inText: false),
                        picked.AtHand.LaterKey(shown: false, inText: false), picked.AtHand.LaterKey(shown: true, inText: true)));
        var answering = s with { Pending = PendingRequest.New(read.Hub!, "fleet", "PC", "Send it on Monday", needId: 2) };
        var need = answering.Fleet!.Needs.Single(n => n.Id == 2);
        Assert.IsFalse(Screens.Step(answering, need, [], SampleFleet.Clock, Utc).LaterKey(shown: true, inText: false),
                       "his answer is on its way: no clock, and L opens nothing");
    }

    /// <summary>**A refusal of login text in another scope takes no Later** (the readers' F1 on 7d1588c5bf): the locked
    /// enqueue drops each request with words whose write began before a refusal of login text (OwnerStore.RefusedForScrub),
    /// and a Later's words are the app's own ("Back at 18:00"), which no box held. The bug that this catches: the rule
    /// without its Later clause refused a Later that waited for its turn while a 422 came in another scope, and its card
    /// came back to the lane with no word. His typed words keep the rule. The test holds the rule itself, not a run of the
    /// turn: the fakes cannot hold a scope's turn in a fixed order (that turn is a 100 ms pass of another write of the
    /// card against the Later's own pass, and their order on the test's clock is the thread pool's).</summary>
    [TestMethod]
    public void ARefusalOfLoginTextInAnotherScopeTakesNoLater()
    {
        var hub = new Uri("http://127.0.0.1:9/");
        var later = PendingRequest.New(hub, "fleet", "PC", "Back at 17:12", command: OwnerCommand.Later(2, Now + 3600));
        var typed = PendingRequest.New(hub, "fleet", "PC", "Ship it on Friday.", needId: 2);
        var talk = PendingRequest.New(hub, "fleet", "PC", "Which list?", command: OwnerCommand.Talk(2));
        Assert.AreEqual((false, false), (OwnerStore.RefusedForScrub(later, 1, 2), OwnerStore.RefusedForScrub(later, 2, 2)),
                        "a Later goes after a refusal of login text that came while it waited");
        Assert.AreEqual((true, true, false),
                        (OwnerStore.RefusedForScrub(typed, 1, 2), OwnerStore.RefusedForScrub(talk, 1, 2), OwnerStore.RefusedForScrub(typed, 2, 2)),
                        "his words of before the refusal go nowhere, and his words after it go");
    }

    /// <summary>**A double click on a row of the clock's menu answers nothing on the next card** (the readers' F2 on
    /// 7d1588c5bf): the first click closes the menu and sets the card aside, the next request comes to hand under the
    /// pointer, and the second click fell on its option, which then waited as his answer. So the row's press counts with
    /// the answering controls' presses (WatchPress, as the badge's Undo), and its click is the first of a double click
    /// there (SecondClick); the row itself acts at each click, and the clock stays outside the trackers. Bugs that this
    /// catches: a row that no tracker watches, and a row's click that the tracker does not record.</summary>
    [TestMethod]
    public void ADoubleClickOnARowOfTheClocksMenuAnswersNothingOnTheNextCard()
    {
        var requests = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", "windows", "Pages", "Requests.cs")).Replace("\r\n", "\n");
        var start = requests.IndexOf("    public void OpenLater(", StringComparison.Ordinal);
        var menu = requests[start..requests.IndexOf("    public void WatchPress(", start, StringComparison.Ordinal)];
        Assert.Contains("            WatchPress(row);\n", menu, "the row's press counts with the answering controls' presses");
        var click = menu[menu.IndexOf("row.Click += (_, _) =>", StringComparison.Ordinal)..];
        var recorded = click.IndexOf("_ = SecondClick();", StringComparison.Ordinal);
        Assert.IsTrue(recorded > 0 && recorded < click.IndexOf("answers.Later(s.Id, until);", StringComparison.Ordinal),
                      "the row's click is the first of a double click before it sets the card aside");
        Assert.IsFalse(requests.Contains("WatchPress(later)", StringComparison.Ordinal) || requests.Contains("Watch(later", StringComparison.Ordinal),
                       "the clock stays outside the trackers");
    }

    /// <summary>**A row of the clock's menu sets the card aside with 5 seconds of Undo, as an answer waits** (the Mac's
    /// AnswerHolds.holdLater), and then it goes through the outbox (brief B6). Bugs that this catches: the clock on a hub
    /// that does not take it; the time goes at the press, or Undo sends it all the same; the card stays in the lane, the
    /// pane's count or the taskbar's while it waits; its badge has a check and not the clock, another time, or "answered"
    /// for Narrator; a body that is not the Mac's (a field that the hub refuses, the time as words); a refusal that shows
    /// nothing and keeps the card aside; the clock and the key L on a card whose Later waits refused, whose rows do nothing
    /// (round 2's should 2); a press on the card while the time goes that does nothing (the verdict's should 5); and the
    /// card back in the lane after the hub took it, also between the receipt and the reading that has it, where the hold
    /// went at the receipt (round 2's could 1); and the receipt's time that keeps the card aside after another device
    /// brought it back.</summary>
    [TestMethod]
    public async Task ARowOfTheClocksMenuSetsTheCardAsideWithUndoAndThenGoesOnce()
    {
        using var hub = new FakeHub();
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        var store = new OwnerStore(new StoreSettings
        {
            Folder = Path.Combine(folder, "store"), Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1", Clock = clock,
        });
        try
        {
            await store.ConnectAsync(hub.Address.ToString());
            store.Unlock();
            await store.RefreshAsync();
            NeedsModel Board() => Screens.Needs(store.State, null, null, clock.Now, Utc);
            int Count() => Screens.Pane(store.State, Page.Tasks, clock.Now, Utc).NeedsCount;
            System.Text.Json.JsonElement[] Sent() => hub.Writes.Where(w => w.Path == "/ui/needs/2/later").Select(w => w.Body).ToArray();
            Assert.AreEqual((false, false), (Board().AtHand!.LaterShows, store.HoldLater(2, Now + 3600, Page.Needs, Utc)),
                            "no clock, and nothing waits, on a hub without need_later");
            hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)NeedLater.Feature);
            await store.RefreshAsync();
            Assert.IsTrue(Board().AtHand!.LaterShows);
            var open = Count();

            Assert.IsTrue(store.HoldLater(2, Now + 3600, Page.Needs, Utc));
            var aside = Board();
            Assert.AreEqual((false, "1 later", "Fleet Manager · back at 16:12", open - 1, "1"),
                            (aside.Cards.Any(c => c.Id == 2), aside.LaterWords, aside.Later.Single().Line, Count(), Screens.TaskbarCount(store.State)),
                            "the card left the lane and the counts at once, into the list with its time");
            var badge = AnswerBadgeModel.Of(store.State, store.State.HeldOnAPage()!)!;
            var back = Mac("HubModels.swift", "Back at \\(words)", "\\(words)", "16:12");
            Assert.AreEqual((true, false, back, "Send the spring sale email on Monday?, " + back, back),
                            (badge.Clock, badge.Check, badge.Words, badge.Spoken, badge.Announced));
            clock.Advance(TimeSpan.FromSeconds(4.9));
            await Task.Delay(300);
            Assert.IsTrue(store.Undo(2));
            Assert.AreEqual((true, (string?)null, open), (Board().Cards.Any(c => c.Id == 2), Board().LaterWords, Count()), "Undo brings it back");
            clock.Advance(TimeSpan.FromSeconds(6));
            await Task.Delay(300);
            Assert.AreEqual(0, Sent().Length, "nothing reaches the hub during the 5 seconds, and nothing after Undo");

            // the hub refuses it: the request line names it with the badge's words, and the card is in the lane again
            hub.Refuse = (409, """{"error":"that item is not open"}""");
            Assert.IsTrue(store.HoldLater(2, Now + 3600, Page.Needs, Utc));
            clock.Advance(TimeSpan.FromSeconds(5.1));
            await Until(() => store.State.Pending?.Refusal is not null && store.State.HeldAnswers.IsEmpty, "the refusal");
            var bar = Screens.PendingBar(store.State, clock.Now)!;
            Assert.AreEqual(("\u201cSend the spring sale email on Monday?\u201d: " + back, store.State.Pending!.Refusal, true, (string?)null),
                            (bar.Text, bar.State, Board().Cards.Any(c => c.Id == 2), Board().LaterWords));
            var refused = Screens.Step(store.State, store.State.Fleet!.Needs.Single(n => n.Id == 2), [], clock.Now, Utc);
            Assert.AreEqual((false, false), (refused.LaterShows, refused.LaterKey(shown: true, inText: false)),
                            "its Later waits refused: no clock, and L opens nothing, until Try again or Discard");
            hub.Refuse = null;
            store.DiscardRefused();

            hub.Hold = new ManualResetEventSlim(false);
            Assert.IsTrue(store.HoldLater(2, Now + 3600, Page.Needs, Utc));
            clock.Advance(TimeSpan.FromSeconds(5.1));
            await Until(() => Sent().Length == 2 && store.State.HeldOn(2) is { Leaving: true }, "it goes after 5 seconds");
            Assert.IsNull(store.Hold(2, CardAnswer.Option(0), Page.Needs));
            Assert.IsNotNull(store.State.AnswerHeldOn(2), "his press while the time goes waits with Undo");
            Assert.IsTrue(store.Undo(2));
            // the reading after the receipt waits: the card stays aside from the receipt, also with no hold, as where the
            // write could not take its card's line itself and its wait ended at the receipt
            hub.HoldReads = new ManualResetEventSlim(false);
            hub.Hold.Set();
            await Until(() => store.State.OutboxRequests.Count() == 0 && store.State.LaterTaken.ContainsKey(2), "the receipt");
            var raced = Screens.Needs(store.State with { HeldAnswers = store.State.HeldAnswers.Clear() }, null, null, clock.Now, Utc);
            Assert.AreEqual((false, "1 later"), (raced.Cards.Any(c => c.Id == 2), raced.LaterWords), "no hold, and no reading of it yet");
            hub.HoldReads.Set();
            await Until(() => store.State.HeldAnswers.IsEmpty && Board().LaterWords is not null, "the reading that has it");
            var body = Sent()[^1];
            Assert.AreEqual(("db,request_id,until", Now + 3600), (string.Join(",", body.EnumerateObject().Select(p => p.Name).Order()), body.GetProperty("until").GetDouble()));
            Assert.AreEqual("founderizer-windows/1", hub.Writes.Last(w => w.Path == "/ui/needs/2/later").Seen.Header("X-Fleet-Client"));
            Assert.AreEqual((false, "1 later", open - 1), (Board().Cards.Any(c => c.Id == 2), Board().LaterWords, Count()), "and the hub's reading keeps it aside");
            // another device brings it back: the reading after that shows it in the lane, as nothing of the receipt stays
            hub.Snapshot["needs"]!.AsArray().Single(n => n!["id"]!.GetValue<long>() == 2)!["later_until"] = null;
            await store.RefreshAsync();
            Assert.AreEqual((true, (string?)null, open), (Board().Cards.Any(c => c.Id == 2), Board().LaterWords, Count()), "back from another device");
        }
        finally
        {
            await store.DisposeAsync();
        }
        Assert.AreEqual(2, hub.Writes.Count(w => w.Path.StartsWith("/ui/needs/2", StringComparison.Ordinal)), "the app's end sends nothing again");
    }

    /// <summary>**A Later that the app's end meets is in the outbox, and Try again sends the same request** (the verdict's
    /// must 2): the outbox saves it before it goes, the next start shows it in the request line with its card in "1
    /// later", and Try again sends it with its request id, so the hub, which may have it, takes it once. Bugs that this
    /// catches: a Later that the end of the app cuts and nothing saved; a Try again with a new request id.</summary>
    [TestMethod]
    public async Task ALaterAtTheAppsEndIsSavedAndTryAgainSendsTheSameRequest()
    {
        using var hub = new FakeHub();
        hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)NeedLater.Feature);
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        StoreSettings Settings() => new()
        {
            Folder = Path.Combine(folder, "store"), Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1", Clock = clock,
        };
        var store = new OwnerStore(Settings());
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        hub.Hold = new ManualResetEventSlim(false);
        Assert.IsTrue(store.HoldLater(2, Now + 3600, Page.Needs, Utc));
        await store.DisposeAsync();
        var saved = new Outbox(Path.Combine(folder, "store", "outbox.json")).LoadAll().Single();
        Assert.AreEqual((OwnerCommand.Later(2, Now + 3600), (long?)null), (saved.Command, saved.NeedId), "saved before it went");
        hub.Hold.Set();
        hub.Hold = null;

        await using var again = new OwnerStore(Settings());
        again.Unlock();
        await again.RefreshAsync();
        Assert.AreEqual(("1 later", "\u201cSend the spring sale email on Monday?\u201d: Back at 16:12"),
                        (Screens.Needs(again.State, null, null, clock.Now, Utc).LaterWords, Screens.PendingBar(again.State, clock.Now)?.Text));
        await again.RetryAsync(saved.RequestId);
        var ids = hub.Writes.Where(w => w.Path == "/ui/needs/2/later").Select(w => w.Body.GetProperty("request_id").GetString()).ToArray();
        Assert.IsTrue(ids.Length > 0 && ids.All(id => id == saved.RequestIdText), "each send of it is the same request");
        Assert.AreEqual((0, "1 later"), (again.State.OutboxRequests.Count(), Screens.Needs(again.State, null, null, clock.Now, Utc).LaterWords));
    }

    /// <summary>**A Later keeps its card aside only until its time, also one with no receipt** (round 2's should 1): after
    /// the time the Mac and the iPhone show the card again, and so does the PC, in the lane and the counts; the Later that
    /// did not go leaves the outbox with no line and never goes, at the next reading, or at a Try again whose send meets
    /// the time before a reading does; one that a send carries when its time passes leaves at that send, and its card is
    /// back meanwhile. Bugs that this catches: the card kept in "1 later" after its time, by its request in the outbox or
    /// by its hold; the request line of a Later whose card is back; a Try again that sends a past time, which the hub
    /// refuses (400).</summary>
    [TestMethod]
    public async Task ALaterWithNoReceiptLeavesOnceItsTimePasses()
    {
        using var hub = new FakeHub();
        hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)NeedLater.Feature);
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = new OwnerStore(new StoreSettings
        {
            Folder = Path.Combine(folder, "store"), Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1", Clock = clock,
        });
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        NeedsModel Board() => Screens.Needs(store.State, null, null, clock.Now, Utc);
        int Count() => Screens.Pane(store.State, Page.Tasks, clock.Now, Utc).NeedsCount;
        int Sent() => hub.Writes.Count(w => w.Path == "/ui/needs/2/later");
        var open = Count();
        async Task NoReceipt(double until)
        {
            hub.Refuse = (500, """{"error":"internal"}""");     // no refusal: no receipt
            var sent = Sent();
            Assert.IsTrue(store.HoldLater(2, until, Page.Needs, Utc));
            clock.Advance(TimeSpan.FromSeconds(5.1));
            await Until(() => Sent() == sent + 1 && store.State.HeldAnswers.IsEmpty && store.State.SendError is not null, "a send with no receipt");
            hub.Refuse = null;
            Assert.AreEqual((false, "1 later", open - 1, 1, (string?)null),
                            (Board().Cards.Any(c => c.Id == 2), Board().LaterWords, Count(), store.State.OutboxRequests.Count(), store.State.Pending?.Refusal),
                            "it waits unsent, and its card is aside while its time is ahead");
        }
        void Back(string what) => Assert.AreEqual((true, (string?)null, open, 0, true),
            (Board().Cards.Any(c => c.Id == 2), Board().LaterWords, Count(), store.State.OutboxRequests.Count(), Screens.PendingBar(store.State, clock.Now) is null), what);

        await NoReceipt(Now + 3600);
        hub.Snapshot["time"] = Now + 3600;
        await store.RefreshAsync();
        Back("its time passed at the reading: the card is back, and its Later left with no line");

        await NoReceipt(Now + 3610);
        hub.Snapshot["time"] = Now + 3609;
        await store.RefreshAsync();
        Assert.AreEqual("1 later", Board().LaterWords, "a second before its time");
        clock.Advance(TimeSpan.FromSeconds(2));
        await store.RetryAsync();
        Back("its time passed at the Try again, before a reading said so");
        Assert.AreEqual(2, Sent(), "a past time never goes");

        hub.Hold = new ManualResetEventSlim(false);
        Assert.IsTrue(store.HoldLater(2, Now + 3620, Page.Needs, Utc));
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Sent() == 3 && store.State.IsSendingIn(OutboxScope.Need(2)), "a send that the hub holds");
        hub.Snapshot["time"] = Now + 3620;
        await store.RefreshAsync();
        Assert.AreEqual((true, open), (Board().Cards.Any(c => c.Id == 2), Count()), "its time passed while it goes: the card is back");
        hub.Hold.Set();
        await Until(() => store.State.OutboxRequests.Count() == 0 && store.State.HeldAnswers.IsEmpty, "its receipt");
        Assert.AreEqual((true, open), (Board().Cards.Any(c => c.Id == 2), Count()), "and a receipt of a time that passed keeps it back");
    }

    /// <summary>**The receipt of a Later names its card and this PC** (the verdict's should 9; hub.py need_later_set): a
    /// receipt of another card, or of another client, is no receipt of it, and the request stays to go again. The body is
    /// the hub's `db`, `request_id` and `until`.</summary>
    [TestMethod]
    public void ALatersReceiptMustNameItsCardAndThisPc()
    {
        var request = PendingRequest.New(new Uri("http://192.0.2.10:8765/"), "fleet", "founderizer-windows/1", "Back at 16:12",
                                         command: OwnerCommand.Later(2, Now + 3600));
        byte[] Receipt(long need, string client) => Encoding.UTF8.GetBytes(new JsonObject
        {
            ["ok"] = true, ["request_id"] = request.RequestIdText, ["client"] = client, ["replayed"] = false, ["need"] = need,
            ["later_until"] = Now + 3600,
        }.ToJsonString());
        Assert.AreEqual(2L, HubDecode.CommandReceipt(Receipt(2, "founderizer-windows/1"), request).Need);
        Assert.ThrowsExactly<HubException>(() => HubDecode.CommandReceipt(Receipt(1, "founderizer-windows/1"), request), "another card's");
        Assert.ThrowsExactly<HubException>(() => HubDecode.CommandReceipt(Receipt(2, "founderizer-mac/1"), request), "another client's");
        Assert.AreEqual(("ui/needs/2/later", $$"""{"db":"fleet","request_id":"{{request.RequestIdText}}","until":{{Now + 3600}}}"""),
                        (request.Route, Encoding.UTF8.GetString(request.Body())));
    }

    private static async Task Until(Func<bool> condition, string what)
    {
        for (var i = 0; i < 200 && !condition(); i++) await Task.Delay(25);
        Assert.IsTrue(condition(), what);
    }
}
