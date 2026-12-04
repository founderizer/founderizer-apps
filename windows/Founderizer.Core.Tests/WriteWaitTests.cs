using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>A press of the owner is never lost with no word (the window session's scripted run of slice 1.4: the first
/// Pause made no hold). The window draws a change after the store made it, so a press can come while the store cannot
/// write: such a write waits for the write before it, or for the read that comes, and then goes; a write that cannot go
/// for a lasting reason gives the owner's words. The reading that turns old by time alone raises its change then.</summary>
[TestClass]
public sealed class WriteWaitTests
{
    private string folder = "";
    private FakeHub hub = null!;

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-writes-").FullName;
        hub = new FakeHub();
    }

    [TestCleanup]
    public void Remove()
    {
        hub.Hold?.Set();
        hub.HoldReads?.Set();
        hub.Dispose();
        Directory.Delete(folder, recursive: true);
    }

    private async Task<OwnerStore> Store(IStoreClock? clock = null, HubClientOptions? options = null)
    {
        var store = new OwnerStore(new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1",
            Clock = clock ?? SystemClock.Shared, Client = options ?? new HubClientOptions(),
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

    [TestMethod]
    public async Task APauseThatComesWhileTheGuidanceWaitsForItsReceiptGoesAfterIt()
    {
        await using var store = await Store();
        hub.Hold = new ManualResetEventSlim(false);
        var guidance = store.GuideAsync(12, "Test the checkout on Windows too.");
        await Until(() => hub.Writes.Count == 1 && store.State.Sending, "the guidance is at the hub, and its receipt is on its way");
        Assert.IsTrue(Screens.Task(store.State, 12, DateTimeOffset.UtcNow, SampleFleet.Utc) is null or { Controls.Enabled: false },
                      "the model draws Pause off now; a window that has not drawn it yet still shows it on");
        var pause = store.ControlAsync(12, TaskControl.Pause);
        await Task.Delay(300);
        Assert.IsFalse(pause.IsCompleted, "the press waits for the write before it");
        hub.Hold.Set();
        var guided = await guidance;
        Assert.IsNull(guided, guided);
        Assert.IsNull(await pause, "the press went");
        CollectionAssert.AreEqual(new[] { "/ui/tasks/12/steer", "/ui/tasks/12/control" }, hub.Writes.Select(w => w.Path).ToArray());
        Assert.AreEqual("pause", hub.Writes.Last().Body.GetProperty("action").GetString());
        Assert.IsNull(store.State.Pending);
    }

    /// <summary>A write whose receipt does not come holds its own scope only (R23): while Nova's first message waits, the
    /// answer to request 7 and a message to Atlas reach the hub and come back confirmed, and Nova's second message waits
    /// behind her first, then goes after it.</summary>
    [TestMethod]
    public async Task AWriteThatWaitsForItsReceiptHoldsOnlyItsOwnScope()
    {
        hub.Snapshot["agents"]!.AsArray().Add(SampleFleet.Agent("nova", "worker", "Research"));
        hub.Snapshot["agents"]!.AsArray().Add(SampleFleet.Agent("atlas", "worker", "Sales"));
        hub.Snapshot["needs"]!.AsArray().Add(SampleFleet.Need(7, "Ship the release today?", "Its tests passed.", "manager",
                                                              SampleFleet.Now - 600, "Ship it", "Wait"));
        await using var store = await Store();
        hub.Hold = new ManualResetEventSlim(false);
        hub.Holds = body => body.TryGetProperty("text", out var text) && text.GetString() == "First to Nova.";
        var first = store.SendMessageAsync("nova", "First to Nova.");
        await Until(() => hub.Writes.Count == 1, "Nova's first message is at the hub");
        var second = store.SendMessageAsync("nova", "Second to Nova.");
        var answer = store.AnswerAsync(7, "Ship it today.");
        var atlas = store.SendMessageAsync("atlas", "Hello Atlas.");
        Assert.IsNull(await answer, "the answer to request 7 went");
        Assert.IsNull(await atlas, "the message to Atlas went");
        await Task.Delay(200);
        Assert.IsFalse(first.IsCompleted || second.IsCompleted, "Nova's messages wait");
        CollectionAssert.AreEquivalent(new[] { "First to Nova.", "Ship it today.", "Hello Atlas." }, Words());
        hub.Hold.Set();
        Assert.IsNull(await first);
        Assert.IsNull(await second);
        CollectionAssert.AreEqual(new[] { "First to Nova.", "Second to Nova." },
                                  hub.Writes.Where(w => w.Body.TryGetProperty("recipient", out var to) && to.GetString() == "nova")
                                      .Select(w => w.Body.GetProperty("text").GetString()).ToArray());
        Assert.IsNull(store.State.Pending);

        string?[] Words() => hub.Writes.Select(w => (w.Body.TryGetProperty("text", out var text) ? text : w.Body.GetProperty("answer")).GetString()).ToArray();
    }

    // Three receipts share the hub's gate. One has its own gate so the test can free exactly one slot.
    private async Task<Task<string?>[]> FillSendSlots(OwnerStore store, ManualResetEventSlim one, bool holdFirstNova = false)
    {
        hub.Hold = new ManualResetEventSlim(false);
        hub.Holds = body =>
        {
            if (!body.TryGetProperty("text", out var text)) return true;
            if (text.GetString() == "Free this slot.")
            {
                one.Wait(TimeSpan.FromSeconds(15));
                return false;
            }
            return text.GetString() == "Hold this slot." || holdFirstNova && text.GetString() == "First to Nova.";
        };
        var slots = new[] { store.SendMessageAsync("manager", "Free this slot."), store.SendMessageAsync("orla", "Hold this slot."),
                            store.ControlAsync(12, TaskControl.Pause), store.ControlAsync(13, TaskControl.Pause) };
        await Until(() => store.State.SendingScopes.Count == Outbox.MaxConcurrentScopes, "all slots are in use");
        return slots;
    }

    /// <summary>A message whose receipt was lost, and that a read finds in its chat, lets the message behind it go
    /// (R23, the readers' round 2): Nova's first message reaches the hub, and its answer does not come in time, while
    /// her second waits behind it; the next read finds the first in Nova's chat and ends it, and the second goes by
    /// itself, after it, once. The bug that this stops: the read ended the first and left the second in the outbox with
    /// no send and no Try again, and every later message to Nova waited behind it.</summary>
    [TestMethod]
    public async Task AMessageThatAReadConfirmsAfterItsReceiptWasLostLetsTheNextOneGo()
    {
        hub.Snapshot["agents"]!.AsArray().Add(SampleFleet.Agent("nova", "worker", "Research"));
        await using var store = await Store();
        hub.Hold = new ManualResetEventSlim(false);
        hub.Holds = body => body.TryGetProperty("text", out var text) && text.GetString() == "First to Nova.";
        var first = store.SendMessageAsync("nova", "First to Nova.");
        await Until(() => hub.Writes.Count == 1, "Nova's first message is at the hub");
        var second = store.SendMessageAsync("nova", "Second to Nova.");
        await Until(() => store.State.OutboxLanes.GetValueOrDefault(OutboxScope.Chat("nova"))?.Count == 2, "the second waits behind the first");
        hub.Refuse = (200, "{}"); // the connection ends without a valid receipt
        hub.Hold.Set();
        Assert.AreEqual("Your hub did not confirm it. Sending it again does not send it twice.", await first);
        Assert.IsNotNull(await second, "the second message's caller heard that it went");
        hub.Refuse = null;
        var sent = hub.Writes.Single().Body.GetProperty("request_id").GetString()!;
        using var one = new ManualResetEventSlim(false);
        var slots = await FillSendSlots(store, one);
        try
        {
            store.SetDraft("nova", "First to Nova.");
            // **a scope that never empties gives its slot up to the one that waits in line** (R23's readers of round 4):
            // the manager's has more behind the head that frees the slot
            var more = store.SendMessageAsync("manager", "More for the manager.");
            await Until(() => store.State.OutboxLanes.GetValueOrDefault(OutboxScope.Chat("manager"))?.Count == 2, "the manager's has more");
            hub.Chats["nova"] = SampleFleet.ChatPage(hub.Db, "nova", SampleFleet.Message(sent, SampleFleet.Now + 1, "First to Nova."));
            await store.RefreshAsync();
            Assert.AreEqual("Second to Nova.", store.State.PendingIn(OutboxScope.Chat("nova"))?.Text);
            Assert.IsTrue(store.State.IsSendingIn(OutboxScope.Chat("nova")), "the successor in line shows as stalled");
            Assert.AreEqual("First to Nova.", store.State.Drafts.GetValueOrDefault("nova"));
            one.Set();
            Assert.IsNull(await more);
            await Until(() => store.State.PendingIn(OutboxScope.Chat("nova")) is null &&
                              !store.State.IsSendingIn(OutboxScope.Chat("nova")) &&
                              !store.State.IsSendingIn(OutboxScope.Chat("manager")), "one free slot took the successor");
            Assert.AreEqual(3, store.State.ActiveScopeCount);
        }
        finally { one.Set(); hub.Hold!.Set(); }
        await Task.WhenAll(slots);
        await Until(() => store.State.OutboxLanes.IsEmpty && !store.State.Sending, "the outbox emptied");
        CollectionAssert.AreEqual(new[] { "First to Nova.", "Second to Nova." }, hub.Writes
            .Where(w => w.Body.TryGetProperty("recipient", out var to) && to.GetString() == "nova")
            .Select(w => w.Body.GetProperty("text").GetString()).ToArray());
        CollectionAssert.AreEqual(new[] { "Second to Nova.", "More for the manager." }, hub.Writes
            .Select(w => w.Body.TryGetProperty("text", out var text) ? text.GetString() : null)
            .Where(text => text is "Second to Nova." or "More for the manager.").ToArray(), "the busy scope kept its slot");
    }

    /// <summary>**Four chats that never empty never keep his new message to a fifth waiting** (R23's first reader of round
    /// 5): each busy chat has a message at the hub whose receipt waits and one more behind it, and gets a new one after
    /// each that went. His message to Nova, whose chat holds nothing, is saved at once and waits in line for a slot, and
    /// goes after at most one request of each busy chat; his later messages to them go after it. Before, Nova's chat took
    /// no write while every slot was taken, and the four never gave one up: it waited for ever.</summary>
    [TestMethod]
    public async Task ANewMessageToAFifthChatGoesAfterAtMostOneRequestOfEachBusyChat()
    {
        foreach (var agent in new[] { "atlas", "sage", "nova" })
            hub.Snapshot["agents"]!.AsArray().Add(SampleFleet.Agent(agent, "worker", "Research"));
        await using var store = await Store();
        var busy = new[] { "manager", "orla", "atlas", "sage" };
        var receipts = new ConcurrentDictionary<string, ManualResetEventSlim>();
        hub.Holds = body =>
        {
            if (body.TryGetProperty("text", out var text) && receipts.TryGetValue(text.GetString()!, out var receipt))
                receipt.Wait(TimeSpan.FromSeconds(15));
            return false;
        };
        var count = 0;
        var lines = busy.ToDictionary(agent => agent, _ => new Queue<string>());
        var sends = new List<Task<string?>>();
        void Supply(string agent)
        {
            var words = $"{agent} {++count}.";
            receipts[words] = new ManualResetEventSlim(false);
            lines[agent].Enqueue(words);
            sends.Add(store.SendMessageAsync(agent, words));
        }
        string?[] Arrived() => hub.Writes.Select(w => w.Body.TryGetProperty("text", out var t) ? t.GetString() : null).ToArray();
        try
        {
            foreach (var agent in busy) Supply(agent);
            await Until(() => hub.Writes.Count == 4 && store.State.SendingScopes.Count == Outbox.MaxConcurrentScopes,
                        "each busy chat's message is at the hub");
            foreach (var agent in busy) Supply(agent);
            await Until(() => busy.All(a => store.State.OutboxLanes.GetValueOrDefault(OutboxScope.Chat(a))?.Count == 2),
                        "each busy chat has one more behind it");
            var pressed = hub.Writes.Count;
            var toNova = store.SendMessageAsync("nova", "Hello Nova.");
            await Until(() => store.State.OutboxLanes.GetValueOrDefault(OutboxScope.Chat("nova"))?.Count == 1,
                        "his message to the fifth chat was not saved while every slot was taken");
            Assert.IsTrue(store.State.IsSendingIn(OutboxScope.Chat("nova")) && !toNova.IsCompleted, "it waits in line");
            for (var round = 0; round < 8 && !Arrived().Contains("Hello Nova."); round++)
            {
                var agent = busy[round % busy.Length];
                var before = hub.Writes.Count;
                receipts[lines[agent].Dequeue()].Set();   // its message at the hub gets its receipt
                Supply(agent);                            // and the chat gets one more
                await Until(() => hub.Writes.Count > before, "the slot that a receipt freed sent nothing");
            }
            var arrived = Arrived();
            var nova = Array.IndexOf(arrived, "Hello Nova.");
            Assert.IsTrue(nova >= 0, "his message to the fifth chat never went");
            foreach (var agent in busy)
                Assert.IsTrue(arrived[pressed..nova].Count(t => t?.StartsWith(agent + " ", StringComparison.Ordinal) == true) <= 1,
                              $"{agent} sent more than one request after his Send to Nova and before it");
            Assert.IsNull(await toNova);
        }
        finally
        {
            foreach (var receipt in receipts.Values) receipt.Set();
        }
        foreach (var send in sends) Assert.IsNull(await send);
        await Until(() => store.State.OutboxLanes.IsEmpty && !store.State.Sending, "the outbox emptied");
    }

    /// <summary>**His typed answer whose wait ended while it could not go never goes after a refusal of login text**
    /// (R23's readers of round 4): its hold ended, it waited (for a slot then; here for a current reading, since a wait
    /// for a slot saves it at once, in line), a 422 of another scope took the drafts meanwhile, and when it could go its
    /// words went into the outbox and to the hub. So the refusal ends its wait, and the locked enqueue refuses words of
    /// before the refusal.</summary>
    [TestMethod]
    public async Task ATypedAnswerThatWaitsNeverGoesAfterARefusalOfLoginText()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        using var one = new ManualResetEventSlim(false);
        var slots = await FillSendSlots(store, one);
        try
        {
            store.SetAnswerDraft(2, "Ship it on Friday.");
            store.Hold(2, CardAnswer.Typed);
            // its wait ends on a reading that turned old: it waits for the read that the send's end makes
            clock.Advance(StoreState.CurrentFor + TimeSpan.FromSeconds(1));
            await Until(() => store.State.HeldAnswers.TryGetValue(2, out var held) && held.Leaving &&
                              !store.State.CanWrite(OutboxScope.Need(2), clock.Now), "its wait ended, and it waits");
            hub.Refuse = (422, """{"error":"text matches a registered login"}""");
            one.Set();   // the head that frees a slot is refused for login text
            await Until(() => store.State.AnswerDrafts.IsEmpty && !store.State.IsSendingIn(OutboxScope.Chat("manager")),
                        "the refusal came, and its slot is free");
            hub.Refuse = null;
            for (var i = 0; i < 20; i++) { clock.Advance(TimeSpan.FromMilliseconds(300)); await Task.Delay(20); }
            Assert.IsTrue(store.State.HeldAnswers.IsEmpty, "the answer still waits with its words");
            Assert.IsFalse(store.State.OutboxRequests.Any(r => r.NeedId == 2), "its words went into the outbox after the refusal");
            Assert.IsFalse(File.ReadAllText(Path.Combine(folder, "outbox.json")).Contains("Ship it on Friday."));
        }
        finally { one.Set(); hub.Hold!.Set(); }
        await Task.WhenAll(slots);
        Assert.IsFalse(hub.Writes.Any(w => w.Path == "/ui/needs/2"), "the answer went after the refusal");
    }

    /// <summary>A file goes with the message that carries it only (R23): while Nova's first message with a file waits
    /// for its receipt, his second message to her goes behind it with no file, and the file goes once. The bug that
    /// this stops: the box hid the file of the message on its way, but the next Send took every file of the box that is
    /// on the hub, so the second message carried the first one's file again.</summary>
    [TestMethod]
    public async Task AFileOnItsWayWithAMessageGoesWithThatMessageOnly()
    {
        hub.Snapshot["agents"]!.AsArray().Add(SampleFleet.Agent("nova", "worker", "Research"));
        await using var store = await Store();
        Assert.IsNull(await store.AddFileAsync("agent:nova", "note.txt", "a note for Nova"u8.ToArray()));
        using var one = new ManualResetEventSlim(false);
        var slots = await FillSendSlots(store, one, holdFirstNova: true);
        var first = store.SendMessageAsync("nova", "First to Nova.");
        var second = store.SendMessageAsync("nova", "Second to Nova.");
        Assert.IsFalse(first.IsCompleted || second.IsCompleted, "both sends captured the staged file while waiting");
        one.Set();
        try
        {
            await Until(() => store.State.OutboxLanes.GetValueOrDefault(OutboxScope.Chat("nova"))?.Count == 2,
                        "both requests are saved while the first still owns the file");
            hub.Hold!.Set();
            Assert.IsNull(await first);
            Assert.IsNull(await second);
        }
        finally { hub.Hold!.Set(); }
        await Task.WhenAll(slots);
        CollectionAssert.AreEqual(new[] { 1, 0 }, hub.Writes
            .Where(w => w.Body.TryGetProperty("recipient", out var to) && to.GetString() == "nova")
            .Select(w => w.Body.TryGetProperty("attachments", out var files) ? files.GetArrayLength() : 0).ToArray(),
            "the second message carried the first one's file again");
    }

    /// <summary>A send lets its scope go before its last read, and only its own claim: a message that comes while that
    /// read runs starts a send of its own and goes at once, and the end of the send before it changes nothing of it.</summary>
    [TestMethod]
    public async Task AMessageThatComesWhileTheSendBeforeItReadsGoesWithASendOfItsOwn()
    {
        await using var store = await Store();
        hub.HoldReads = new ManualResetEventSlim(false);
        var reads = hub.MobileReads;
        var first = store.SendMessageAsync("manager", "First.");
        await Until(() => store.State.OutboxLanes.IsEmpty && hub.MobileReads > reads, "the first message's receipt came, and its read waits");
        hub.Hold = new ManualResetEventSlim(false);
        var second = store.SendMessageAsync("manager", "Second.");
        await Until(() => hub.Writes.Count == 2, "the second message went at once");
        hub.HoldReads.Set();
        Assert.IsNull(await first);
        Assert.IsTrue(store.State.IsSendingIn(OutboxScope.Chat("manager")), "its send still holds the chat");
        Assert.IsFalse(second.IsCompleted, "and its caller waits for its receipt");
        hub.Hold.Set();
        Assert.IsNull(await second);
    }

    /// <summary>A write goes only to the hub that the PC reads, with that hub's key: a message that waited behind one on
    /// its way when the owner changed the hub goes nowhere, and its caller hears that the connection changed.</summary>
    [TestMethod]
    public async Task AWriteThatWaitedWhenTheHubChangedGoesNowhere()
    {
        await using var store = await Store();
        using var other = new FakeHub();
        hub.Hold = new ManualResetEventSlim(false);
        var first = store.SendMessageAsync("manager", "First.");
        await Until(() => hub.Writes.Count == 1, "the first message is at the hub");
        var second = store.SendMessageAsync("manager", "Second.");
        await Until(() => store.State.OutboxLanes.GetValueOrDefault(OutboxScope.Chat("manager"))?.Count == 2, "the second waits");
        await store.ConnectAsync(other.Address.ToString());
        Assert.AreEqual(StoreState.ConnectionChanged, await second);
        hub.Hold.Set();
        Assert.IsNull(await first, "the first message reached its own hub");
        Assert.AreEqual(1, hub.Writes.Count, "the message behind it did not go to the hub before");
        Assert.IsTrue(other.Writes.IsEmpty, "nor to the new hub");
        await Until(() => store.State.OutboxLanes.IsEmpty && !store.State.Sending, "nothing waits");
    }

    /// <summary>The owner, 18 November 2026: "If I click done, I want to send it directly! not paste it into the text
    /// input!". A quick reply of a request with no options is his answer at once; one that comes while all four concurrency
    /// slots are occupied is saved at once and waits in line for a slot (R23's first reader of round 5), its words still in
    /// the box, and goes when a slot opens; one that comes on a reading that turned old waits in the box, and words that he
    /// changed while it waited stay in the box and do not go.</summary>
    [TestMethod]
    public async Task AQuickReplyAnswersAtOnceOrWaitsForTheWriteBeforeItAndWordsHeChangedStay()
    {
        var needs = hub.Snapshot["needs"]!.AsArray();
        needs.Add(SampleFleet.Need(3, "Is the deploy done?", "The release waits on it.", "manager", SampleFleet.Now - 600));
        needs.Add(SampleFleet.Need(4, "Can I restart the hub?", "It takes a minute.", "manager", SampleFleet.Now - 500));
        needs.Add(SampleFleet.Need(5, "Shall I renew the domain?", "It ends in a week.", "manager", SampleFleet.Now - 400));
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        string? Answer(long need) => hub.Writes.Where(w => w.Path == $"/ui/needs/{need}")
                                                .Select(w => w.Body.GetProperty("answer").GetString()).SingleOrDefault();

        // the reading turns old, while no send or read runs: the reply waits in the box for the next read, and he changes
        // its words meanwhile
        clock.Advance(StoreState.CurrentFor + TimeSpan.FromSeconds(1));
        store.Reply(5, "Tell me more");
        store.SetAnswerDraft(5, "Tell me more about the price");
        await store.RefreshAsync();
        for (var i = 0; i < 10; i++) { clock.Advance(TimeSpan.FromMilliseconds(300)); await Task.Delay(20); }
        Assert.IsNull(Answer(5), "words that he changed while it waited do not go");
        Assert.AreEqual("Tell me more about the price", store.State.AnswerDrafts[5]);

        store.Reply(3, "Done");
        Assert.AreEqual(3L, store.State.Pending?.NeedId, "the press itself took the outbox, with no second press");
        await Until(() => Answer(3) is not null && store.State.Pending is null, "its receipt came");
        Assert.AreEqual("Done", Answer(3));

        // Occupy all 4 concurrent scope slots (`Chat("manager")`, `Chat("orla")`, `Task(12)`, `Task(13)`).
        hub.Hold = new ManualResetEventSlim(false);
        var slot1 = store.SendMessageAsync("manager", "First.");
        var slot2 = store.SendMessageAsync("orla", "Check status.");
        var slot3 = store.ControlAsync(12, TaskControl.Pause);
        var slot4 = store.ControlAsync(13, TaskControl.Pause);
        await Until(() => store.State.SendingScopes.Count == Outbox.MaxConcurrentScopes, "all 4 concurrency slots busy");
        store.Reply(4, "Not now");
        await Until(() => store.State.HasPendingAnswer(4) && store.State.IsSendingIn(OutboxScope.Need(4)),
                    "the reply is saved, and waits in line for a slot");
        Assert.AreEqual("Not now", store.State.AnswerDrafts[4], "the words stand in the box while the press waits");
        Assert.IsNull(Answer(4), "nothing goes while all 4 concurrency slots are occupied");
        hub.Hold.Set();
        foreach (var slot in new[] { slot1, slot2, slot3, slot4 }) Assert.IsNull(await slot);
        await Until(() => Answer(4) is not null && !store.State.Sending, "the reply that waited went");
        Assert.AreEqual("Not now", Answer(4));
        Assert.IsNull(Answer(5), "words that he changed while it waited went later");
    }

    [TestMethod]
    public async Task APressThatCannotGoForALastingReasonGivesTheOwnersWordsWithoutBlockingOtherScopes()
    {
        await using var store = await Store(options: new HubClientOptions { RequestTimeout = TimeSpan.FromSeconds(1) });
        // A stalled write in `Task(12)` blocks follow-up writes in `Task(12)` with SavedRequestWaits while leaving
        // `Need(1)` and `Chat("orla")` unblocked once the hub answers again!
        hub.Silent = true;
        var pause = store.ControlAsync(12, TaskControl.Pause);
        await Until(() => hub.Writes.Count == 1, "the task pause is at the hub");
        Assert.AreEqual("Your hub did not confirm it. Sending it again does not send it twice.", await pause);
        Assert.AreEqual(StoreState.SavedRequestWaits, await store.GuideAsync(12, "And on Windows."),
                        "a follow-up in the same stalled scope says SavedRequestWaits at once");
        Assert.AreEqual(1, hub.Writes.Count, "nothing of the follow-up in Task(12) went");

        // Unrelated scopes (`Chat("orla")` and `Need(1)`) proceed immediately without head-of-line blocking!
        hub.Silent = false;
        await store.RefreshAsync();
        Assert.IsNull(await store.SendMessageAsync("orla", "Can you verify the release?"));
        Assert.IsNull(await store.AnswerAsync(1, "Refund it now"));
        Assert.AreEqual(3, hub.Writes.Count, "both independent scopes completed while Task(12) stayed stalled");
        Assert.AreEqual(OutboxScope.Task(12), store.State.Pending?.Scope, "Task(12) remains in PendingBar for Retry");

        // The hub that does not answer: the connection line's words.
        var held = store.State with { Pending = null, OutboxLanes = System.Collections.Immutable.ImmutableDictionary<OutboxScope, ValueList<PendingRequest>>.Empty, ReadError = HubException.NoAnswer(new IOException("no route")) };
        Assert.AreEqual(new WriteHold(false, "Your hub did not answer. Check that its server is on."), held.HoldsWrites(DateTimeOffset.UtcNow));
        Assert.AreEqual(new WriteHold(true, null), (held with { ReadError = null, Sending = true }).HoldsWrites(DateTimeOffset.UtcNow));
        Assert.AreEqual(new WriteHold(false, "Cannot save this request. Nothing was sent."),
                        (held with { StorageError = "Cannot save this request. Nothing was sent." }).HoldsWrites(DateTimeOffset.UtcNow));
    }

    [TestMethod]
    public async Task AWriteOnAReadingThatTurnedOldWaitsForTheReadThatRunsAndGoesAfterIt()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.SetFront(true);
        await Until(() => store.State.Front && !store.State.Refreshing && store.State.CanWrite(clock.Now), "in front, read");
        // The front loop's next read comes and gets no answer yet: the reading turns old while it runs.
        hub.HoldReads = new ManualResetEventSlim(false);
        clock.Advance(TimeSpan.FromSeconds(50));
        await Until(() => store.State.Refreshing, "a read runs");
        Assert.IsFalse(store.State.CanWrite(clock.Now), "the reading is old");
        Assert.AreEqual(new WriteHold(true, null), store.State.HoldsWrites(clock.Now), "a read comes: the press waits for it");
        var pause = store.ControlAsync(12, TaskControl.Pause);
        for (var i = 0; i < 10; i++) { clock.Advance(TimeSpan.FromMilliseconds(100)); await Task.Delay(20); }
        Assert.IsFalse(pause.IsCompleted);
        Assert.AreEqual(0, hub.Writes.Count, "nothing goes on an old reading");
        hub.HoldReads.Set();
        for (var i = 0; i < 200 && !pause.IsCompleted; i++) { clock.Advance(TimeSpan.FromMilliseconds(100)); await Task.Delay(20); }
        Assert.IsNull(await pause, "the press went after the read answered");
        Assert.AreEqual("/ui/tasks/12/control", hub.Writes.Single().Path);
        store.SetFront(false);
    }

    /// <summary>Bug (implicit state machine audit, item 203): a write that waited for a read polled the clock with no
    /// cancel, so the store's end left it waiting for ever on a clock that no longer moved, with its caller's task never
    /// done. The store's end now ends that wait: nothing goes, and the caller hears it.</summary>
    [TestMethod]
    public async Task TheStoresEndEndsAWriteThatWaitsForARead()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        var store = await Store(clock);
        store.SetFront(true);
        await Until(() => store.State.Front && !store.State.Refreshing && store.State.CanWrite(clock.Now), "in front, read");
        hub.HoldReads = new ManualResetEventSlim(false);
        clock.Advance(TimeSpan.FromSeconds(50));
        await Until(() => store.State.Refreshing, "a read runs, with no answer yet");
        Assert.AreEqual(new WriteHold(true, null), store.State.HoldsWrites(clock.Now), "a read comes: the press waits");
        var pause = store.ControlAsync(12, TaskControl.Pause);
        await Task.Delay(100);
        Assert.IsFalse(pause.IsCompleted, "it waits for the read");
        _ = store.DisposeAsync();
        Assert.AreSame(pause, await Task.WhenAny(pause, Task.Delay(TimeSpan.FromSeconds(5))), "the store's end ends the wait");
        Assert.IsNull(await pause);
        Assert.AreEqual(0, hub.Writes.Count, "nothing went");
    }

    /// <summary>Bug (item 202): the first second of a return to the front ended on the clock of an earlier return, so a
    /// window that went behind and came back within a second drew its reading as old before its own first second ended.
    /// Each return holds its own first second.</summary>
    [TestMethod]
    public async Task AnEarlierReturnToTheFrontLeavesTheFirstSecondOfALaterOne()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        hub.HoldReads = new ManualResetEventSlim(false);        // no read ends the first second: only its clock
        store.SetFront(true);
        Assert.IsTrue(store.State.FirstReadWaits);
        store.SetFront(false);
        clock.Advance(TimeSpan.FromMilliseconds(600));
        store.SetFront(true);
        clock.Advance(TimeSpan.FromMilliseconds(500));          // the first return's second is over, not the second's
        await Task.Delay(200);
        Assert.IsTrue(store.State.FirstReadWaits, "the second return's first second still runs");
        clock.Advance(TimeSpan.FromMilliseconds(600));
        await Until(() => !store.State.FirstReadWaits, "it ends at its own second");
        store.SetFront(false);
        hub.HoldReads.Set();
    }

    /// <summary>Bug (item 217): two reads of one message file at once (its tile and Save) took it out of the files read
    /// now at the end of the first, so its tile said nothing while the second still read it.</summary>
    [TestMethod]
    public async Task TwoReadsOfOneFileKeepItReadingUntilTheLastEnds()
    {
        var bytes = "a picture"u8.ToArray();
        var file = new MessageAttachment(7, "photo.png", "image/png", bytes.Length,
                                         Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(bytes)), SampleFleet.Now);
        var first = new ManualResetEventSlim(false);
        var reads = 0;
        hub.Gate = seen =>
        {
            if (!seen.Target.StartsWith("/ui/attachments/7", StringComparison.Ordinal)) return null;
            if (Interlocked.Increment(ref reads) == 1) first.Wait(TimeSpan.FromSeconds(10));
            return LoopbackHub.Raw(200, bytes, ("Content-Type", "image/png"));
        };
        await using var store = await Store();
        var one = store.FileAsync(file);
        await Until(() => reads == 1, "the first read waits at the hub");
        CollectionAssert.AreEqual(bytes, await store.FileAsync(file), "a second read ends first");
        Assert.IsTrue(store.State.FilesReading.Contains(7), "the first read still runs");
        first.Set();
        CollectionAssert.AreEqual(bytes, await one);
        Assert.IsFalse(store.State.FilesReading.Contains(7));
    }

    /// <summary>The connection line's words and its one action come from one cause (<see cref="StoreState.Problem"/>, item
    /// 215): the key first, then the hub's refusal of the key, then the hub's own refusal, then no answer.</summary>
    [TestMethod]
    public void TheLineSaysOneCauseWithItsOwnAction()
    {
        var old = DateTimeOffset.UtcNow;
        var s = new StoreState { Hub = new Uri("http://127.0.0.1:1/"), Key = KeyState.InHand, Fleet = null };
        var refused = HubException.InvalidResponse("the hub", "refused", null);
        Assert.AreEqual(ConnectionProblem.None, s.Problem);
        var auth = s with { AuthProblem = "key_mismatch", ReadError = refused, ReadWasRefused = true };
        Assert.AreEqual(ConnectionProblem.KeyRefused, auth.Problem, "the hub's refusal of the key goes before its own words");
        Assert.AreEqual(new ConnectionLine(auth.UnavailableWords(old)!, true), Screens.Line(auth, old));
        var hubRefused = s with { ReadError = refused, ReadWasRefused = true };
        Assert.AreEqual((ConnectionProblem.HubRefused, false), (hubRefused.Problem, Screens.Line(hubRefused, old)!.ActionIsSettings));
        var locked = auth with { Key = KeyState.Locked };
        Assert.AreEqual((ConnectionProblem.KeyLocked, true, true), (locked.Problem, locked.KeyIsHeldBack, Screens.Line(locked, old)!.ActionIsSettings));
        Assert.AreEqual(locked.KeyWords, locked.UnavailableWords(old));
        Assert.IsFalse(locked.ReadCanCome);
        Assert.AreEqual(ConnectionProblem.KeyRefused, (locked with { Hub = null }).Problem, "with no hub the key holds nothing back");
        Assert.IsNull(Screens.Line(locked with { Hub = null }, old), "and no line stands");
    }

    /// <summary>**A message and a guidance read their box's draft in the turn that puts them in the outbox** (the readers of
    /// win-keep-words): his Send of a message and of a guidance wait for the read of a reading that turned old, and he
    /// types more in both boxes meanwhile; each carries its box's words as they are when it goes in the outbox, and each
    /// box's draft is empty then. The bug that this catches: words read at the press, or after the files went up again but
    /// outside the turn, so the old words go, the draft keeps the new ones, and his next Send sends the old words again.
    /// (The second read under the enqueue's lock has no test: no wait stands between the turn's read and that lock, so no
    /// test can put a key there.)</summary>
    [TestMethod]
    public async Task AMessageAndAGuidanceTakeTheWordsTypedWhileTheyWaitForTheirTurn()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.SetFront(true);
        await Until(() => store.State.Front && !store.State.Refreshing && store.State.CanWrite(clock.Now), "in front, read");
        hub.HoldReads = new ManualResetEventSlim(false);
        clock.Advance(TimeSpan.FromSeconds(50));
        await Until(() => store.State.Refreshing, "a read runs");
        store.SetDraft("manager", "Here it is");
        store.SetGuidanceDraft(12, "Test the checkout");
        var message = store.SendMessageAsync("manager");
        var guidance = store.GuideAsync(12);
        for (var i = 0; i < 10; i++) { clock.Advance(TimeSpan.FromMilliseconds(100)); await Task.Delay(20); }
        Assert.IsFalse(message.IsCompleted || guidance.IsCompleted, "both wait for the read");
        store.SetDraft("manager", "Here it is, with the plan.");
        store.SetGuidanceDraft(12, "Test the checkout on Windows too.");
        hub.HoldReads.Set();
        for (var i = 0; i < 200 && !(message.IsCompleted && guidance.IsCompleted); i++)
        {
            clock.Advance(TimeSpan.FromMilliseconds(100));
            await Task.Delay(20);
        }
        Assert.IsTrue(message.IsCompleted && guidance.IsCompleted, "both went after the read");
        Assert.IsNull(await message);
        Assert.IsNull(await guidance);
        string? Text(string path) => hub.Writes.Single(w => w.Path == path).Body.GetProperty("text").GetString();
        Assert.AreEqual(("Here it is, with the plan.", "Test the checkout on Windows too."), (Text("/ui/messages"), Text("/ui/tasks/12/steer")));
        Assert.AreEqual((0, 0), (store.State.Drafts.Count, store.State.GuidanceDrafts.Count), "the outbox has his words: both drafts are empty");
        store.SetFront(false);
    }

    /// <summary>**Two Sends of one draft give one message, and a Send after the take goes at once** (the readers' round 2 of
    /// win-keep-words, which took the window's one-Send gate away). The bugs that this catches: a Queue that does not take
    /// the draft when the outbox has the message, so a second press while it waits for the hub's receipt sends the same
    /// words again; and a store that holds his next words until that receipt. (A draft read at the press and not in the
    /// turn is AMessageAndAGuidanceTakeTheWordsTypedWhileTheyWaitForTheirTurn's to catch.)</summary>
    [TestMethod]
    public async Task TwoSendsOfOneDraftGiveOneMessageAndASendAfterTheTakeGoesAtOnce()
    {
        await using var store = await Store();
        hub.Hold = new ManualResetEventSlim(false);
        try
        {
            store.SetDraft("manager", "ok");
            var first = store.SendMessageAsync("manager");
            var second = store.SendMessageAsync("manager");
            await Until(() => hub.Writes.Count == 1, "his message is at the hub, which holds its receipt");
            Assert.IsTrue(second.IsCompleted, "the second press found the draft taken, and sent nothing");
            Assert.IsNull(await second);
            store.SetDraft("manager", "thanks");
            var third = store.SendMessageAsync("manager");
            await Until(() => store.State.OutboxLanes.GetValueOrDefault(OutboxScope.Chat("manager"))?.Count == 2,
                        "his new words are in the outbox before the first one's receipt");
            Assert.IsFalse(store.State.Drafts.ContainsKey("manager"));
            hub.Hold.Set();
            Assert.IsNull(await first);
            Assert.IsNull(await third);
            CollectionAssert.AreEqual(new[] { "ok", "thanks" }, hub.Writes.Select(w => w.Body.GetProperty("text").GetString()).ToArray());
        }
        finally
        {
            hub.Hold.Set();
        }
    }

    [TestMethod]
    public async Task TheReadingThatTurnsOldRaisesItsChangeAtThatMoment()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.OpenChat("manager");
        store.SetDraft("manager", "Hello.");
        await store.RefreshAsync();
        await Task.Delay(300);
        Assert.IsTrue(Screens.Chat(store.State, "manager", clock.Now, SampleFleet.Utc).Composer.CanSend);
        var changes = new ConcurrentQueue<StoreChange>();
        store.Changed += (_, change) => changes.Enqueue(change);
        clock.Advance(TimeSpan.FromSeconds(40));
        await Task.Delay(100);
        Assert.IsTrue(store.State.CanWrite(clock.Now));
        clock.Advance(TimeSpan.FromSeconds(6));
        await Until(() => !changes.IsEmpty, "a change at the moment the reading turned old");
        var change = changes.Last();
        Assert.IsTrue(change.Parts.HasFlag(StoreParts.Chat), change.Parts.ToString());
        Assert.IsFalse(Screens.Chat(change.After, "manager", clock.Now, SampleFleet.Utc).Composer.CanSend,
                       "the window draws Send off with that change");
    }
}

/// <summary>A clock that moves only when a test moves it; its delays end then.</summary>
internal sealed class ManualClock(DateTimeOffset start) : IStoreClock
{
    private readonly object gate = new();
    private DateTimeOffset now = start;
    private double up = 1000;
    private readonly List<(double At, TaskCompletionSource Done)> waits = [];

    public DateTimeOffset Now { get { lock (gate) return now; } }
    public double Uptime { get { lock (gate) return up; } }

    public Task Delay(TimeSpan delay, CancellationToken cancel)
    {
        var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (gate) waits.Add((up + delay.TotalSeconds, done));
        if (cancel.CanBeCanceled) cancel.Register(() => done.TrySetCanceled(cancel));
        return done.Task;
    }

    public void Advance(TimeSpan by)
    {
        List<TaskCompletionSource> due;
        lock (gate)
        {
            now += by;
            up += by.TotalSeconds;
            due = waits.Where(w => w.At <= up).Select(w => w.Done).ToList();
            waits.RemoveAll(w => w.At <= up);
        }
        foreach (var d in due) d.TrySetResult();
    }
}
