using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>The store against a hub on 127.0.0.1 (MobileStore's rules): the read with its ETag, a new generation, the
/// open chat and its merge, the seen marks, the writes through the outbox with their receipts and refusals, enrollment,
/// Connect, what it keeps between launches, the wait, and the changes that it raises.</summary>
[TestClass]
public sealed class StoreTests
{
    private string folder = "";
    private FakeHub hub = null!;

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-store-").FullName;
        hub = new FakeHub();
    }

    [TestCleanup]
    public void Remove()
    {
        hub.Dispose();
        Directory.Delete(folder, recursive: true);
    }

    private async Task<OwnerStore> Store(string? key = "device-key-1", HubClientOptions? options = null, HttpMessageHandler? handler = null)
    {
        var settings = new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore(key), ClientLabel = "founderizer-windows/1",
            Client = options ?? new HubClientOptions(),
        };
        var store = handler is null ? new OwnerStore(settings) : new OwnerStore(settings, new HubClient(handler, settings.Client));
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        return store;
    }

    /// <summary>**A Needs-you item that a reading left out is one line of update.log, once in a run of the app**
    /// (<see cref="StoreSettings.LeftOut"/>; FleetCore's SoftList logs each row that it leaves out): the bad row stands in
    /// each reading while it lasts, and the other items show. The bugs: a line at each read, every 10 seconds, for as long
    /// as the hub keeps the row; or no trace at all of a question that the owner does not see.</summary>
    [TestMethod]
    public async Task ALeftOutItemIsOneLineOfTheLogOnceInARun()
    {
        var lines = new ConcurrentQueue<string>();
        var bad = SampleFleet.Need(7, "Pay the invoice?", "w", "manager", SampleFleet.Now, "Yes");
        bad["raised"] = "soon";
        hub.Snapshot["needs"]!.AsArray().Add(bad);
        await using var store = new OwnerStore(new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore("device-key-1"), LeftOut = lines.Enqueue,
        });
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        CollectionAssert.AreEqual(new long[] { 1, 2 }, store.State.Fleet!.Needs.Select(n => n.Id).ToArray(), "the other items show");
        hub.Snapshot["token"] = "boot.1.2";
        await store.RefreshAsync();
        Assert.AreEqual("boot.1.2", store.State.Fleet!.Token, "a second reading, with the same bad row");
        CollectionAssert.AreEqual(new[] { "Left out row 2 of needs (id 7): its field raised does not decode. The hub keeps the row." },
                                  lines.ToArray());
    }

    [TestMethod]
    public async Task AReadKeepsTheFleetAndAnUnchangedFleetIsA304()
    {
        await using var store = await Store();
        var s = store.State;
        Assert.AreEqual("gen1", s.Fleet!.Db);
        Assert.IsTrue(s.AnswersWrites(DateTimeOffset.UtcNow));
        Assert.AreEqual(KeyState.InHand, s.Key);
        var fleet = s.Fleet;
        await store.RefreshAsync();
        Assert.AreSame(fleet, store.State.Fleet, "a 304 keeps the reading");
        Assert.IsTrue(hub.Server.Received.Any(r => r.Target == "/ui/mobile?db=gen1" && r.Header("If-None-Match") is not null));
        Assert.IsTrue(hub.Server.Received.All(r => r.Target.StartsWith("/ui/owner/enroll") || r.Header("Authorization") == "Bearer device-key-1"));
    }

    [TestMethod]
    public async Task ANewGenerationForgetsTheChatsAndReadsAgain()
    {
        hub.Chats["manager"] = SampleFleet.ChatPage("gen1", "manager", SampleFleet.Report(5, SampleFleet.Now - 480, "Yes."));
        await using var store = await Store();
        store.OpenChat("manager");
        await store.RefreshAsync();
        Assert.AreEqual(1, store.State.Items("manager").Count);
        hub.Snapshot = SampleFleet.Snapshot(db: "gen2");
        hub.Chats.Clear();
        store.OpenChat(null);
        await store.RefreshAsync();
        for (var i = 0; i < 50 && store.State.Fleet?.Db != "gen2"; i++) await Task.Delay(50);
        Assert.AreEqual("gen2", store.State.Fleet!.Db);
        Assert.AreEqual(0, store.State.Items("manager").Count);
    }

    [TestMethod]
    public async Task TheOpenChatIsReadFirstAndItsPagesMergeByItem()
    {
        var mine = Guid.NewGuid().ToString("D");
        hub.Chats["wren"] = SampleFleet.ChatPage("gen1", "wren",
            SampleFleet.Report(4, SampleFleet.Now - 2400, "I answered 23 tickets today."),
            SampleFleet.Message(mine, SampleFleet.Now - 60, "Which order is it?"));
        await using var store = await Store();
        store.OpenChat("wren");
        await store.RefreshAsync();
        Assert.AreEqual(2, store.State.Items("wren").Count);
        hub.Chats["wren"] = SampleFleet.ChatPage("gen1", "wren",
            SampleFleet.Message(mine, SampleFleet.Now - 60, "Which order is it? (corrected)"),
            SampleFleet.Report(6, SampleFleet.Now - 30, "Order 1042.", inReplyTo: mine));
        await store.RefreshAsync();
        var items = store.State.Items("wren");
        Assert.AreEqual(3, items.Count);
        Assert.AreEqual("Which order is it? (corrected)", items[1].Text, "a held item takes the hub's newest version");
        Assert.AreEqual("report-6", items[2].Id);
        var chatRead = hub.Server.Received.ToList().FindIndex(r => r.Target.StartsWith("/ui/mobile/chat/wren"));
        var mobileRead = hub.Server.Received.ToList().FindLastIndex(r => r.Target.StartsWith("/ui/mobile?"));
        Assert.IsTrue(chatRead >= 0 && mobileRead > chatRead, "the open chat goes before the fleet on a known generation");
    }

    [TestMethod]
    public async Task ANewHubTakesItsRepliesAsSeenAndALaterReplyIsNew()
    {
        await using var store = await Store();
        Assert.IsFalse(store.State.HasNewReply("manager"));
        var snapshot = SampleFleet.Snapshot();
        snapshot["agents"]![0]!["last"] = SampleFleet.Preview(SampleFleet.Now + 10, "agent", "A new reply.");
        hub.Snapshot = snapshot;
        await store.RefreshAsync();
        Assert.IsTrue(store.State.HasNewReply("manager"));
        store.OpenChat("manager");
        Assert.IsFalse(store.State.HasNewReply("manager"));
        Assert.IsTrue(File.Exists(Path.Combine(folder, "seen.json")));
    }

    [TestMethod]
    public async Task AMessageGoesThroughTheOutboxAndItsReceiptClearsIt()
    {
        await using var store = await Store();
        store.SetDraft("wren", "  Which order is it?  ");
        await store.SendMessageAsync("wren");
        Assert.IsTrue(hub.Writes.TryDequeue(out var write));
        Assert.AreEqual("/ui/messages", write.Path);
        Assert.AreEqual("Which order is it?", write.Body.GetProperty("text").GetString());
        Assert.AreEqual("wren", write.Body.GetProperty("recipient").GetString());
        Assert.AreEqual("founderizer-windows/1", write.Seen.Header("X-Fleet-Client"));
        var s = store.State;
        Assert.IsNull(s.Pending);
        Assert.IsNull(s.SendError);
        Assert.IsFalse(s.Drafts.ContainsKey("wren"));
        Assert.IsNotNull(s.Delivered, "the bubble stays until the chat holds the message");
        Assert.IsNull(new Outbox(Path.Combine(folder, "outbox.json")).Load());
        // The chat's read that brings the message lets the delivered one go.
        hub.Chats["wren"] = SampleFleet.ChatPage("gen1", "wren",
            SampleFleet.Message(s.Delivered!.RequestIdText, SampleFleet.Now, "Which order is it?"));
        store.OpenChat("wren");
        await store.RefreshAsync();
        Assert.IsNull(store.State.Delivered);
    }

    [TestMethod]
    public async Task ARefusalKeepsTheRequestUntilItIsDiscardedAndGivesTheWordsBack()
    {
        await using var store = await Store();
        hub.Refuse = (403, """{"error":"wren is in setup"}""");
        store.SetDraft("wren", "Hello");
        await store.SendMessageAsync("wren");
        var s = store.State;
        Assert.AreEqual("Not sent: Wren is in setup.", s.Pending!.Refusal);
        Assert.AreEqual("Not sent: Wren is in setup.", s.SendError);
        Assert.IsFalse(s.CanWrite(OutboxScope.Chat("wren"), DateTimeOffset.UtcNow), "wren's scope waits until Discard");
        Assert.IsTrue(s.CanWrite(OutboxScope.Chat("manager"), DateTimeOffset.UtcNow), "unrelated scopes stay writable");
        store.DiscardRefused();
        Assert.IsNull(store.State.Pending);
        Assert.AreEqual("Hello", store.State.Drafts["wren"]);
    }

    [TestMethod]
    public async Task AWriteWithNoAnswerWaitsAndARetrySendsTheSameNumber()
    {
        await using var store = await Store(options: new HubClientOptions { RequestTimeout = TimeSpan.FromMilliseconds(400) });
        hub.Silent = true;
        store.SetDraft("manager", "Start the sale.");
        await store.SendMessageAsync("manager");
        var waiting = store.State.Pending!;
        Assert.AreEqual("Your hub did not confirm it. Sending it again does not send it twice.", store.State.SendError);
        hub.Silent = false;
        await store.RefreshAsync();
        Assert.IsTrue(store.State.CanRetry(DateTimeOffset.UtcNow));
        await store.RetryAsync();
        Assert.IsNull(store.State.Pending);
        var ids = hub.Writes.Select(w => w.Body.GetProperty("request_id").GetString()).Distinct().ToList();
        CollectionAssert.AreEqual(new[] { waiting.RequestIdText }, ids);
    }

    [TestMethod]
    public async Task RegisteredLoginTextTakesTheWordsAndTheDraftsOffThePc()
    {
        // (and the words of a field of Needs clarification, which the hub does not name either)
        hub.Snapshot["ui_features"]!.AsArray().Add((System.Text.Json.Nodes.JsonNode)NeedClarify.Feature);
        hub.Snapshot["needs"]![0]!["clarify"] = true;
        await using var store = await Store();
        // (a Pause of task 12 waits for its receipt meanwhile, and the refused message waits at the hub until it is set)
        hub.Hold = new ManualResetEventSlim(false);
        hub.Holds = body => !body.TryGetProperty("text", out _);
        using var refusal = new ManualResetEventSlim(false);
        hub.Gate = seen => seen.Method == "POST" && System.Text.Encoding.UTF8.GetString(seen.Body).Contains("hunter2")
            ? refusal.Wait(TimeSpan.FromSeconds(20)) ? LoopbackHub.Json(422, """{"error":"text matches a registered login"}""") : null
            : null;
        var pause = store.ControlAsync(12, TaskControl.Pause);
        for (var i = 0; i < 200 && hub.Writes.IsEmpty; i++) await Task.Delay(25);
        store.SetDraft("manager", "the password is hunter2");
        store.SetAnswerDraft(1, "and hunter2");
        store.OpenClarify(1);
        store.SetClarifyDraft(1, "or hunter2");
        var refused = store.SendMessageAsync("manager");
        var behind = store.SendMessageAsync("manager", "One more line.");
        await Task.Delay(200);
        refusal.Set();
        Assert.AreEqual("The hub refused registered login text. The text and the drafts are gone from this PC.", await behind,
                        "the message behind it in its chat never went, and its caller hears so");
        Assert.IsNotNull(await refused);
        var s = store.State;
        Assert.AreEqual("", s.Pending!.Text);
        Assert.IsNotNull(s.Pending.Refusal);
        Assert.AreEqual(0, s.Drafts.Count + s.AnswerDrafts.Count + s.ClarifyDrafts.Count);
        var kept = File.ReadAllText(Path.Combine(folder, "outbox.json"));
        Assert.IsFalse(kept.Contains("hunter2") || kept.Contains("One more line."));
        Assert.IsFalse(File.ReadAllText(Path.Combine(folder, "drafts.json")).Contains("hunter2"));
        // the Pause of another scope stays, and its receipt takes it out
        Assert.IsNull(s.OutboxLanes[OutboxScope.Task(12)].Single().Refusal);
        hub.Hold.Set();
        Assert.IsNull(await pause);
        Assert.IsFalse(store.State.OutboxLanes.ContainsKey(OutboxScope.Task(12)));
        Assert.AreEqual(1, hub.Writes.Count, "nothing of the chat went after the refused message");
    }

    /// <summary>A press answers its request by its option's number, also while a message of a chat waits for its receipt:
    /// that message holds its own chat only (R23), and waits for Try again.</summary>
    [TestMethod]
    public async Task APressAnswersARequestAlsoWhileAMessageWaitsForItsReceipt()
    {
        await using var store = await Store();
        hub.Silent = true;
        var options = new HubClientOptions { RequestTimeout = TimeSpan.FromMilliseconds(300) };
        await using var slow = await Store(options: options);
        slow.SetDraft("manager", "first");
        await slow.SendMessageAsync("manager");                         // a request waits now
        hub.Silent = false;
        slow.Press(2, 0);
        for (var i = 0; i < 40 && hub.Writes.All(w => w.Path != "/ui/needs/2"); i++) await Task.Delay(100);
        var answer = hub.Writes.First(w => w.Path == "/ui/needs/2");
        Assert.AreEqual(0, answer.Body.GetProperty("choice").GetInt32());
        Assert.IsFalse(answer.Body.TryGetProperty("answer", out _));
        Assert.AreEqual(OutboxScope.Chat("manager"), slow.State.Pending?.Scope, "the message still waits");
    }

    [TestMethod]
    public async Task EnrollmentKeepsTheKeyAndReadsThisPc()
    {
        var keys = new MemoryKeyStore();
        await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = keys });
        Assert.AreEqual(PageKind.AddThisPc, Screens.FirstPage(store.State).Kind);
        await store.ConnectAsync(hub.Address.ToString());
        Assert.AreEqual("A code is eight characters, as the Mac app shows it (XXXX-XXXX).", await store.EnrollAsync("ABC"));
        Assert.IsNull(await store.EnrollAsync("abcd-efgh"));
        Assert.AreEqual("device-key-1", keys.Read());
        Assert.AreEqual(KeyState.InHand, store.State.Key);
        Assert.AreEqual("pc", store.State.Device!.Device);
        Assert.IsNull(store.ForgetKey());
        Assert.AreEqual(KeyState.None, store.State.Key);
        Assert.IsNull(keys.Read());
    }

    [TestMethod]
    public async Task ConnectTakesOnlyAHubAddress()
    {
        await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore() });
        Assert.AreEqual("Enter an HTTP or HTTPS hub address without a path or login.", await store.ConnectAsync("hub/path"));
        Assert.AreEqual("Enter an HTTP or HTTPS hub address without a path or login.", store.State.AddressError);
        Assert.IsTrue(store.State.HasNoHub);
        Assert.IsNull(await store.ConnectAsync(hub.Address.ToString()));
        Assert.AreEqual(hub.Address, store.State.Hub);
        Assert.IsNull(store.State.AddressError);
    }

    [TestMethod]
    public async Task TheStoreKeepsItsReadingChatsSeenMarksDraftsAndWriteBetweenLaunches()
    {
        // an AI session's message keeps its hand (owner feature message_hands): after a launch it is no bubble of his
        var ai = SampleFleet.Message("0b5f6c8e-1111-4222-8333-0000000000a1", SampleFleet.Now - 500, "Is the sale ready?");
        ai["hand"] = "tool";
        ai["runtime"] = "claude-code";
        hub.Chats["manager"] = SampleFleet.ChatPage("gen1", "manager", ai, SampleFleet.Report(5, SampleFleet.Now - 480, "Yes."));
        await using (var first = await Store())
        {
            first.OpenChat("manager");
            await first.RefreshAsync();
            first.SetDraft("orla", "Send it");
            hub.Refuse = (403, """{"error":"no"}""");
            first.SetDraft("theo", "Ship it");
            await first.SendMessageAsync("theo");
        }
        await using var second = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
        var s = second.State;
        Assert.AreEqual(hub.Address, s.Hub);
        Assert.AreEqual("gen1", s.Fleet!.Db);
        Assert.AreEqual(2, s.Items("manager").Count);
        Assert.AreEqual("tool", s.Items("manager")[0].Hand);
        Assert.AreEqual("claude-code", s.Items("manager")[0].Runtime);
        Assert.AreEqual("report-5", s.Items("manager")[1].Id);
        Assert.AreEqual("Send it", s.Drafts["orla"]);
        Assert.AreEqual("Ship it", s.Pending!.Text);
        Assert.IsNotNull(s.Pending.Refusal);
        Assert.IsNotNull(s.SeenContext);
        Assert.AreEqual(KeyState.Locked, s.Key, "a launch holds the key back until the window is in front");
        Assert.IsNull(s.LastRead, "a launch has read nothing yet");
        Assert.IsFalse(s.ShowsCurrent(DateTimeOffset.UtcNow));
    }

    [TestMethod]
    public async Task InFrontTheStoreWaitsOnTheHubAndAWakeReadsAgain()
    {
        await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
        await store.ConnectAsync(hub.Address.ToString());
        store.SetFront(true);
        for (var i = 0; i < 50 && hub.WaitReads == 0; i++) await Task.Delay(50);
        Assert.IsTrue(hub.WaitReads > 0, "the store waits on GET /ui/wait in front");
        var reads = hub.MobileReads;
        hub.WaitToken = "boot.2.1";                                  // the state count moved: a wake
        for (var i = 0; i < 60 && hub.MobileReads == reads; i++) await Task.Delay(50);
        Assert.IsTrue(hub.MobileReads > reads, "a wake reads the fleet again");
        store.SetFront(false);
        // Behind, the open app keeps its key and its wait, so that a new request notifies (decision D4); a start still
        // holds the key back until the window is in front.
        Assert.AreEqual(KeyState.InHand, store.State.Key);
    }

    [TestMethod]
    public async Task EachChangeSaysWhichRowsChangedAndComesInOrder()
    {
        var changes = new ConcurrentQueue<StoreChange>();
        await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
        store.Changed += (_, change) => changes.Enqueue(change);
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        var versions = changes.Select(c => c.After.Version).ToList();
        CollectionAssert.AreEqual(versions.Order().ToList(), versions, "the changes come in order");
        Assert.IsTrue(changes.Any(c => c.Fleet && c.Agents.Contains("manager") && c.Needs.Contains(2) && c.Tasks.Contains(13)));
        changes.Clear();
        var snapshot = SampleFleet.Snapshot();
        snapshot["agents"]![4]!["last"] = SampleFleet.Preview(SampleFleet.Now + 5, "agent", "Sent.");
        hub.Snapshot = snapshot;
        await store.RefreshAsync();
        var fleetChange = changes.First(c => c.Fleet);
        Assert.IsTrue(fleetChange.Agents.Contains("orla"));
        Assert.IsFalse(fleetChange.Needs.Contains(1), "a request that did not change is not named");
        var before = Screens.Pane(fleetChange.Before, Page.Needs, SampleFleet.Clock, SampleFleet.Utc);
        var after = Screens.Pane(fleetChange.After, Page.Needs, SampleFleet.Clock, SampleFleet.Utc);
        var rows = RowDiff.Of(before.Agents, after.Agents, r => r.Key);
        CollectionAssert.AreEqual(new[] { "orla" }, rows.Changed.ToArray());
        Assert.IsFalse(rows.Moved);
    }

    [TestMethod]
    public async Task AFileGoesUpBeforeItsMessageAndComesBackFromThePcsOwnCopy()
    {
        await using var store = await Store();
        var bytes = "a note"u8.ToArray();
        // A hub before the feature text_files (owner API 1.361) keeps the rule of before: a name of no type of the
        // table does not go, also when its bytes are text.
        Assert.AreEqual("This hub takes images, PDF, ZIP, text, Markdown, CSV and JSON.",
                        await store.AddFileAsync("agent:manager", "tool.exe", bytes));
        Assert.AreEqual("This hub takes images, PDF, ZIP, text, Markdown, CSV and JSON.",
                        await store.AddFileAsync("agent:manager", "check.py", "print(1)\n"u8.ToArray(), "text/x-python"));
        Assert.IsNull(await store.AddFileAsync("agent:manager", "note.txt", bytes));
        // And its answer must name the type that went (a hub with text_files names the file's own).
        var hash = Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(bytes));
        hub.Gate = seen => seen.Method == "POST" && seen.Target.StartsWith("/ui/attachments", StringComparison.Ordinal)
            ? LoopbackHub.Json(200, $$"""{"id":8,"name":"other.txt","mime":"text/markdown","size":{{bytes.Length}},"sha256":"{{hash}}","created":1.0}""")
            : null;
        Assert.AreEqual("The file that came back is not the file that the hub named.", await store.AddFileAsync("need:2", "other.txt", bytes));
        hub.Gate = null;
        var staged = store.State.Staged["agent:manager"].Single();
        Assert.AreEqual("note.txt", staged.File!.Name);
        CollectionAssert.AreEqual(bytes, await store.FileAsync(staged.File));
        await store.SendMessageAsync("manager", "");
        var write = hub.Writes.Last();
        Assert.AreEqual(7, write.Body.GetProperty("attachments")[0].GetInt64());
        Assert.IsFalse(store.State.Staged.ContainsKey("agent:manager"), "a file that went leaves its composer");
    }

    /// <summary>**The X of a file that goes up takes it out at once and stops its upload** (the Mac's removeStaged, the
    /// iPhone's theXStopsAnUpload of e557464c3e). The bug: the X did nothing while the file went up, so the file, and the
    /// composer's Send with it, held for up to a file's whole limit (10 minutes) on a slow link; or the stopped upload
    /// shows failure words on a file that he took out himself. **Also when the cancel ends the upload at once, on its own
    /// thread** (<see cref="UploadEndsOnItsCancel"/>): the X stopped the upload before the file left the box, so the
    /// upload's end found the file and gave it "Not sent. The hub connection changed." (a flaky failure of this test in a
    /// whole run, 3 December 2026; with this upload, every time).</summary>
    [TestMethod]
    public async Task TheXOfAFileThatGoesUpTakesItOutAndStopsItsUpload()
    {
        // (5 s with no data: an upload that the X did not stop ends there, before the wait of 10 s below)
        var uploads = new UploadEndsOnItsCancel();
        await using var store = await Store(options: new HubClientOptions { FileIdle = TimeSpan.FromSeconds(5) }, handler: uploads);
        var adding = store.AddFileAsync("agent:manager", "note.txt", "a note"u8.ToArray());
        await uploads.Arrived.Task.WaitAsync(TimeSpan.FromSeconds(10));
        var file = store.State.Staged["agent:manager"].Single();
        Assert.IsTrue(store.State.Uploading.Contains(file.RequestId), "the file goes up");
        var clock = Stopwatch.StartNew();
        store.RemoveFile("agent:manager", file.RequestId);
        Assert.IsTrue(adding.IsCompleted, "the X's cancel ended the upload on its own thread, before the X returned");
        Assert.IsFalse(store.State.Staged.ContainsKey("agent:manager"), "the X takes the file out at once");
        var words = await adding.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.IsTrue(clock.Elapsed < TimeSpan.FromSeconds(1), $"the upload ended after {clock.Elapsed.TotalSeconds:0.0} s");
        Assert.IsNull(words, "no failure words for a file that he took out");
        Assert.AreEqual((true, false, (string?)null),
                        (store.State.Uploading.IsEmpty, store.State.Staged.ContainsKey("agent:manager"), store.State.FileError),
                        "the stopped upload puts nothing back");
    }

    /// <summary>The hub's answers, but an upload waits for its cancel, and then ends at once on the thread of the cancel:
    /// the cancel's own call runs the rest of the upload before it returns (no continuation of it goes to another thread).
    /// <see cref="Arrived"/> says that an upload waits.</summary>
    private sealed class UploadEndsOnItsCancel() : DelegatingHandler(HubClient.NewHandler(new HubClientOptions()))
    {
        public TaskCompletionSource Arrived { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            if (request.Method != HttpMethod.Post || request.RequestUri?.AbsolutePath != "/ui/attachments") return base.SendAsync(request, cancel);
            var answer = new TaskCompletionSource<HttpResponseMessage>();
            cancel.Register(() => answer.TrySetCanceled(cancel));
            Arrived.TrySetResult();
            return answer.Task;
        }
    }

    /// <summary>**A change of hub stops an upload to the hub of before** (the Mac's forgetFilesOfAnotherFleet): its number
    /// would name a file of no fleet that this PC reads now. The bug: the upload holds on for up to a file's whole limit,
    /// or its answer marks the file as on a hub that this PC left. The file stays, says that it did not go, and Send again
    /// takes it to the hub of now.</summary>
    [TestMethod]
    public async Task AChangeOfHubStopsAnUploadAndItsFileStaysForSendAgain()
    {
        // (5 s with no data: an upload that the change did not stop ends there, before the wait of 10 s below)
        await using var store = await Store(options: new HubClientOptions { FileIdle = TimeSpan.FromSeconds(5) });
        hub.SilentUploads = true;
        var adding = store.AddFileAsync("agent:manager", "note.txt", "a note"u8.ToArray());
        for (var i = 0; i < 500 && store.State.Uploading.IsEmpty; i++) await Task.Delay(10);
        using var other = new FakeHub();
        Assert.IsNull(await store.ConnectAsync(other.Address.ToString()));
        Assert.AreEqual(StoreState.ConnectionChanged, await adding.WaitAsync(TimeSpan.FromSeconds(10)));
        var file = store.State.Staged["agent:manager"].Single();
        Assert.AreEqual(((MessageAttachment?)null, StoreState.ConnectionChanged), (file.File, file.Failure));
        Assert.IsTrue(Screens.Chip(store.State, file).ShowsSendAgain);
    }

    [TestMethod]
    public async Task TheCommandsOfATaskAndARequestGoWithTheirFeatures()
    {
        await using var store = await Store();
        await store.ControlAsync(12, TaskControl.Pause);
        var control = hub.Writes.Last();
        Assert.AreEqual("/ui/tasks/12/control", control.Path);
        Assert.AreEqual("pause", control.Body.GetProperty("action").GetString());
        Assert.IsNull(store.State.Pending);
        var snapshot = SampleFleet.Snapshot();
        snapshot["ui_features"] = new JsonArray("mobile");
        hub.Snapshot = snapshot;
        await store.RefreshAsync();
        var count = hub.Writes.Count;
        await store.ControlAsync(12, TaskControl.Stop);
        Assert.AreEqual(count, hub.Writes.Count, "a hub without the feature gets no command");
    }
}
