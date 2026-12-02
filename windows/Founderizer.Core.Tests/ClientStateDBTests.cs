using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

[TestClass]
public sealed class ClientStateDBTests
{
    private string folder = "";

    [TestInitialize] public void Make() => folder = Directory.CreateTempSubdirectory("state-scale-").FullName;
    [TestCleanup] public void Remove() => Directory.Delete(folder, recursive: true);

    private static byte[] Packet(long since, long seq, string changes, string removed = "[]") => Encoding.UTF8.GetBytes(
        $$"""{"db":"fleet","since":{{since}},"seq":{{seq}},"reset":false,"changes":{{changes}},"tombstones":{{removed}}}""");

    private static byte[] History()
    {
        using var buffer = new MemoryStream();
        using (var json = new Utf8JsonWriter(buffer))
        {
            json.WriteStartObject();
            json.WriteString("db", "fleet");
            json.WriteNumber("seq", 1);
            json.WriteStartArray("tasks");
            for (int id = 1; id <= 25_000; ++id)
            {
                json.WriteStartObject();
                json.WriteNumber("id", id);
                json.WriteString("state", "working");
                json.WriteString("title", "Open task");
                json.WriteString("owner", "manager");
                json.WriteString("requester", "manager");
                json.WriteNumber("attempt", 1);
                json.WriteNumber("created", id);
                json.WriteEndObject();
            }
            json.WriteEndArray();
            foreach (var section in new[] { "messages", "reports" })
            {
                json.WriteStartArray(section);
                for (int id = 1; id <= 50_000; ++id)
                {
                    json.WriteStartObject();
                    if (section == "messages") json.WriteString("request_id", $"request-{id}");
                    else json.WriteNumber("id", id);
                    json.WriteString(section == "messages" ? "recipient" : "agent", "manager");
                    json.WriteNumber("created", id);
                    json.WriteString("text", "Fixture line");
                    json.WriteEndObject();
                }
                json.WriteEndArray();
            }
            json.WriteEndObject();
        }
        return buffer.ToArray();
    }

    [TestMethod]
    public void OneTaskAndMessageAtScaleKeepReadsAndWritesWithinTheActiveWindowsBudget()
    {
        long before = GC.GetTotalMemory(forceFullCollection: true);
        using var db = new ClientStateDB(folder);
        db.ApplySnapshot(History());
        Assert.AreEqual((25_000L, 100_000L, 0L, 0L), db.SidebarCounts());
        var fleet = SampleFleet.Decode(SampleFleet.Snapshot("fleet")) with { Seq = 1 };
        var state = SampleFleet.State(fleet, SampleFleet.Clock) with { ScreenDB = db, Screen = PageKind.Tasks };
        // Build the local classification once at bootstrap. Later screen reads select only the visible page.
        _ = Screens.Board(state, ActivityPeriod.All, "manager", SampleFleet.Clock, SampleFleet.Utc, limit: 10, endedOpen: false);
        var writes = new List<double>();
        var pages = new List<double>();
        for (long seq = 2; seq <= 22; seq++)
        {
            var bytes = Packet(seq - 1, seq, $$$"""
                [{"kind":"tasks","key":"1","value":{"id":1,"state":"input-required","title":"Review","owner":"manager","requester":"manager","attempt":1,"created":1}},
                 {"kind":"messages","key":"latest","value":{"request_id":"latest","recipient":"manager","created":100001,"text":"Changed {{{seq}}}"}}]
                """);
            Assert.IsTrue(bytes.Length < 4096);
            long start = Stopwatch.GetTimestamp();
            db.ApplyDelta(bytes);
            var elapsed = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
            start = Stopwatch.GetTimestamp();
            state = state with { Fleet = fleet with { Seq = seq } };
            var board = Screens.Board(state, ActivityPeriod.All, "manager", SampleFleet.Clock, SampleFleet.Utc, limit: 10, endedOpen: false);
            var chat = db.ReadChatWindow("manager", 30);
            var took = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
            if (seq > 2) { writes.Add(elapsed); pages.Add(took); }  // First request also JITs the measuring code.
            Assert.AreEqual(24_999, board.Lanes[(int)ActivityColumn.InProgress].Count);
            Assert.AreEqual(10, board.Lanes[(int)ActivityColumn.InProgress].Cards.Count);
            Assert.AreEqual(1L, board.Lanes[(int)ActivityColumn.Waiting].Cards.Single().Id);
            Assert.AreEqual(30, chat.Count);
            Assert.AreEqual($"Changed {seq}", chat[^1].Text);
        }
        writes.Sort();
        pages.Sort();
        Assert.IsTrue(writes[18] < 2, $"P95 apply {writes[18]} ms");
        Assert.IsTrue(pages[18] < 5, $"P95 active queries {pages[18]} ms");
        Assert.IsTrue(GC.GetTotalMemory(forceFullCollection: true) - before < 65 * 1024 * 1024);
    }

    [TestMethod]
    public void AFailedPacketRollsBackItsFirstWriteAndCursorAndANewGenerationClearsTheOldFleet()
    {
        using (var db = new ClientStateDB(folder))
        {
            db.ApplySnapshot("""{"db":"fleet","seq":10,"needs":[{"id":7,"answer":null}],"agents":[{"name":"manager"}]}"""u8);
            var broken = Packet(10, 11, """[{"kind":"tasks","key":"12","value":{"id":12,"state":"working"}},{"kind":"tasks","key":"13","value":{"id":13}}]""");
            Assert.ThrowsExactly<KeyNotFoundException>(() => db.ApplyDelta(broken));
            Assert.AreEqual(0, db.BoardPage("working").Count);
            Assert.AreEqual(10L, db.Cursor!.Seq);
            Assert.ThrowsExactly<InvalidDataException>(() => db.ApplyDelta(Packet(12, 13, "[]")));
            var removal = Packet(10, 11, "[]", """[{"kind":"needs","key":"7"}]""");
            db.ApplyDelta(removal);
            db.ApplyDelta(removal);
            Assert.AreEqual(0, db.OpenNeeds().Count);
            // A poll and the stream crossed: a delta from before the cursor to past it holds current values.
            db.ApplyDelta(Packet(9, 12, """[{"kind":"tasks","key":"12","value":{"id":12,"state":"working"}}]"""));
            Assert.AreEqual(1, db.BoardPage("working").Count);
            if (!OperatingSystem.IsWindows())
                Assert.AreEqual(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(Path.Combine(folder, "state.sqlite")));
        }
        using var again = new ClientStateDB(folder);
        Assert.AreEqual(new StateCursor("fleet", 12), again.Cursor);
        again.ApplyDelta("""{"db":"second","seq":1,"reset":true,"tasks":[]}"""u8.ToArray());
        Assert.ThrowsExactly<InvalidDataException>(() => again.ApplyDelta(Packet(1, 2, "[]")));
        Assert.AreEqual((0L, 0L, 0L, 0L), again.SidebarCounts());
    }

    [TestMethod]
    public void IndexedScreensKeepTheirCountsOrderHistoryGroupsAndTheChosenRequestOutsideThePage()
    {
        using var db = new ClientStateDB(folder);
        var body = SampleFleet.Snapshot("fleet");
        body["seq"] = 1;
        db.ApplySnapshot(Encoding.UTF8.GetBytes(body.ToJsonString()));
        var fleet = SampleFleet.Decode(body);
        var historical = SampleFleet.Head(309, "Historical task", "pax", "failed", SampleFleet.Now - 50);
        var older = historical.Deserialize(CoreJson.Default.MobileTaskHead)!;
        var legacy = SampleFleet.State(fleet, SampleFleet.Clock) with
        {
            Ended = new EndedReading("fleet", "archive", [.. fleet.Recent, older]),
        };
        var indexed = legacy with { ScreenDB = db };
        foreach (var filter in new string?[] { null, "wren", "pax" })
        {
            var full = Screens.Board(legacy, ActivityPeriod.All, filter, SampleFleet.Clock, SampleFleet.Utc, limit: 1);
            var page = Screens.Board(indexed, ActivityPeriod.All, filter, SampleFleet.Clock, SampleFleet.Utc, limit: 1);
            Assert.AreEqual(full, page);
        }
        var expected = Screens.Needs(legacy, chosen: 1, order: null, SampleFleet.Clock, SampleFleet.Utc, limit: 1);
        var shown = Screens.Needs(indexed, chosen: 1, order: null, SampleFleet.Clock, SampleFleet.Utc, limit: 1);
        Assert.AreEqual(expected, shown);
        Assert.AreEqual(2, shown.OpenCount);
        Assert.AreEqual(1L, shown.AtHand!.Id);
        Assert.AreEqual(Screens.Pane(legacy, Page.Tasks, SampleFleet.Clock, SampleFleet.Utc),
                        Screens.Pane(indexed, Page.Tasks, SampleFleet.Clock, SampleFleet.Utc));
    }

    private static IReadOnlyList<MobileChatItem> Chat(string text) => HubDecode.ChatPage(Encoding.UTF8.GetBytes(
        SampleFleet.ChatPage("fleet", "manager", SampleFleet.Message("first", 1, text)).ToJsonString()), "fleet", "manager").Items;

    /// <summary>A new registered login masks text that the file held: the file and its log keep none of it.</summary>
    [TestMethod]
    public void NewLoginsLeaveNoEarlierTextInTheFileOrItsLog()
    {
        const string login = "Example-Login-Word-731";
        using var db = new ClientStateDB(folder);
        db.ApplySnapshot(Encoding.UTF8.GetBytes($$"""{"db":"fleet","seq":1,"mask":"one","tasks":[{"id":1,"state":"working","title":"{{login}}"}]}"""));
        db.RememberChat("manager", [], Chat(login));
        var masked = db.ApplySnapshot("""{"db":"fleet","seq":2,"mask":"two","tasks":[{"id":1,"state":"working","title":"[masked]"}]}"""u8);
        Assert.AreEqual(KeptRows.Masked, masked);
        Assert.AreEqual(0, db.ReadChatWindow("manager", 30).Count);
        foreach (var name in new[] { "state.sqlite", "state.sqlite-wal" })
        {
            var path = Path.Combine(folder, name);
            if (!File.Exists(path)) continue;
            using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bytes = new byte[file.Length];
            file.ReadExactly(bytes);
            Assert.AreEqual(-1, bytes.AsSpan().IndexOf(Encoding.UTF8.GetBytes(login)), name);
        }
    }

    /// <summary>A snapshot of the same database and logins keeps the chat rows that it does not carry. A page never
    /// replaces a delta's row, which can be newer than it. A reset comes in place of the changes since the cursor (the PC
    /// slept past the journal, the resync): the rows stay, the older ones too, which no page gives again, and a delta's
    /// row gives way to the page that the store reads again, so a message that the hub changed meanwhile is not shown as
    /// it was. A delta after the reset keeps its row again. A snapshot with no `mask` takes every row.</summary>
    [TestMethod]
    public void ASnapshotOfTheSameLoginsKeepsTheChatRowsAndAResetLetsThePageReadAgainReplaceThem()
    {
        using var db = new ClientStateDB(folder);
        db.ApplySnapshot("""{"db":"fleet","seq":1,"mask":"one","tasks":[]}"""u8);
        db.RememberChat("manager", [], Chat("Kept line"));
        Assert.AreEqual(KeptRows.Kept, db.ApplySnapshot("""{"db":"fleet","seq":5,"mask":"one","tasks":[]}"""u8));
        Assert.AreEqual("Kept line", db.ReadChatWindow("manager", 30).Single().Text);
        db.ApplyDelta(Packet(5, 6, """
            [{"kind":"messages","key":"first","value":{"request_id":"first","created":1,"recipient":"manager","text":"Before the sleep"}},
             {"kind":"messages","key":"older","value":{"request_id":"older","created":0.5,"recipient":"manager","text":"An older line"}}]
            """));
        db.RememberChat("manager", [], Chat("A page of before"));
        Assert.AreEqual("Before the sleep", db.ReadChatWindow("manager", 30).Last().Text);
        Assert.AreEqual(KeptRows.Kept,
            db.ApplySnapshot("""{"db":"fleet","seq":900,"mask":"one","reset":true,"tasks":[]}"""u8, reset: true));
        Assert.AreEqual(2, db.ReadChatWindow("manager", 30).Count);
        db.RememberChat("manager", [], Chat("After the sleep"), first: true);
        CollectionAssert.AreEqual(new[] { "An older line", "After the sleep" },
                                  db.ReadChatWindow("manager", 30).Select(i => i.Text).ToArray());
        db.ApplyDelta(Packet(900, 901, """
            [{"kind":"messages","key":"first","value":{"request_id":"first","created":1,"recipient":"manager","text":"Edited after it"}}]
            """));
        db.RememberChat("manager", [], Chat("A page of before the edit"));
        Assert.AreEqual("Edited after it", db.ReadChatWindow("manager", 30).Last().Text);
        Assert.AreEqual(KeptRows.Unknown, db.ApplySnapshot("""{"db":"fleet","seq":901,"tasks":[]}"""u8));
        Assert.AreEqual(0, db.ReadChatWindow("manager", 30).Count);
    }

    private static IReadOnlyList<MobileChatItem> Lines(int from, int to) => HubDecode.ChatPage(Encoding.UTF8.GetBytes(
        SampleFleet.ChatPage("fleet", "manager", Enumerable.Range(from, to - from + 1).Select(Line).ToArray()).ToJsonString()),
        "fleet", "manager").Items;

    private static JsonObject Line(int n) => SampleFleet.Report(n, SampleFleet.Now - 1000 + n, $"Line {n}");

    /// <summary>A chat's last page that begins after every item that the PC holds (it slept while more than a page came):
    /// the items between are on no device, so the older rows go and the page stands alone, as at the iPhone, rather than
    /// a conversation with a hole in it. A last page that joins what the PC holds keeps all of it.</summary>
    [TestMethod]
    public void ALastPageAfterAHoleStandsAloneAndOneThatJoinsKeepsTheOlderRows()
    {
        using var db = new ClientStateDB(folder);
        db.ApplySnapshot("""{"db":"fleet","seq":1,"mask":"one","tasks":[]}"""u8);
        db.RememberChat("manager", [], Lines(1, 40));
        db.RememberChat("manager", [], Lines(11, 40), first: true);
        Assert.AreEqual(40, db.ReadChatWindow("manager", 100).Count);
        db.RememberChat("manager", [], Lines(51, 80), first: true);
        var rows = db.ReadChatWindow("manager", 100);
        Assert.AreEqual(30, rows.Count);
        Assert.AreEqual("Line 51", rows[0].Text);
    }

    /// <summary>A page draw runs on the window's queue, where an exception ends the app: a damaged cache file (here, tables
    /// that another connection dropped) gives each draw read null, and each screen draws the reading in memory.</summary>
    [TestMethod]
    public void ADamagedFileLetsEachScreenDrawTheReadingInMemory()
    {
        using var db = new ClientStateDB(folder);
        var body = SampleFleet.Snapshot("fleet");
        body["seq"] = 1;
        db.ApplySnapshot(Encoding.UTF8.GetBytes(body.ToJsonString()));
        var legacy = SampleFleet.State(SampleFleet.Decode(body), SampleFleet.Clock);
        var indexed = legacy with { ScreenDB = db };
        Assert.AreEqual(0, StateSqlite.sqlite3_open_v2(Path.Combine(folder, "state.sqlite"), out var other, 2 | 4, 0));
        try { Assert.AreEqual(0, StateSqlite.sqlite3_exec(other, "DROP TABLE board_index; DROP TABLE history; DROP TABLE needs;", 0, 0, 0)); }
        finally { StateSqlite.sqlite3_close(other); }
        Assert.IsNull(db.VisibleBoard(indexed, null, null, 10, expanded: false));
        Assert.IsNull(db.SidebarAgent(indexed, legacy.Fleet!.Agents[0].Name));
        Assert.IsNull(db.TasksForNeeds(indexed));
        Assert.IsNull(db.VisibleNeeds(indexed, new HashSet<long>(), null, null, 10));
        Assert.AreEqual(Screens.Board(legacy, ActivityPeriod.All, null, SampleFleet.Clock, SampleFleet.Utc, limit: 1),
                        Screens.Board(indexed, ActivityPeriod.All, null, SampleFleet.Clock, SampleFleet.Utc, limit: 1));
        Assert.AreEqual(Screens.Needs(legacy, chosen: 1, order: null, SampleFleet.Clock, SampleFleet.Utc, limit: 1),
                        Screens.Needs(indexed, chosen: 1, order: null, SampleFleet.Clock, SampleFleet.Utc, limit: 1));
        Assert.AreEqual(Screens.Pane(legacy, Page.Tasks, SampleFleet.Clock, SampleFleet.Utc),
                        Screens.Pane(indexed, Page.Tasks, SampleFleet.Clock, SampleFleet.Utc));
    }

    [TestMethod]
    public void AnEditOrRemovalOfAnOlderMessageChangesTheIndexedChatPage()
    {
        using var db = new ClientStateDB(folder);
        db.ApplySnapshot("""{"db":"fleet","seq":1,"messages":[]}"""u8);
        var page = SampleFleet.ChatPage("fleet", "manager", SampleFleet.Message("first", 1, "Original"),
            SampleFleet.Report(2, 2, "Reply"));
        var received = HubDecode.ChatPage(Encoding.UTF8.GetBytes(page.ToJsonString()), "fleet", "manager");
        db.RememberChat("manager", [], received.Items);
        db.ApplyDelta(Packet(1, 2, """
            [{"kind":"messages","key":"first","value":{"request_id":"first","created":1,"recipient":"manager","text":"Edited"}}]
            """, """[{"kind":"reports","key":"2"}]"""));
        var rows = db.ReadChatWindow("manager", 30);
        Assert.AreEqual(1, rows.Count);
        Assert.AreEqual("Edited", rows[0].Text);
        Assert.AreEqual("message-first", rows[0].Id);
        // A window that still shows the removed report gives it no way back into a chat that the file took; the window
        // of a chat that the file never took (chats.json at a start) goes in with its first page.
        db.RememberChat("manager", received.Items, [], first: true);
        Assert.AreEqual(1, db.ReadChatWindow("manager", 30).Count);
        db.RememberChat("wren", Lines(3, 4), []);
        Assert.AreEqual(2, db.ReadChatWindow("wren", 30).Count);
    }

    [TestMethod]
    public async Task StoreUsesTheAuthenticatedStreamAndRestoresItsCommittedHeadsAtNextLaunch()
    {
        using var hub = new FakeHub();
        hub.Snapshot["seq"] = 1;
        hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)"ui_state_stream");
        var first = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        int delivered = 0;
        var head = SampleFleet.Head(11, "Review complete", "wren", "working", SampleFleet.Now);
        var packet = new JsonObject
        {
            ["db"] = "gen1", ["since"] = 1, ["seq"] = 2, ["time"] = SampleFleet.Now,
            ["token"] = "boot.2.2", ["reset"] = false,
            ["changes"] = new JsonArray(new JsonObject { ["kind"] = "tasks", ["key"] = "11", ["value"] = head }),
            ["tombstones"] = new JsonArray(),
        };
        hub.Gate = seen =>
        {
            if (seen.Target.StartsWith("/ui/stream?", StringComparison.Ordinal))
            {
                if (seen.Header("Authorization") == "Bearer device-key-1" && seen.Target.Contains("since=1", StringComparison.Ordinal)
                    && Interlocked.Exchange(ref delivered, 1) == 0)
                    return LoopbackHub.Raw(200, Encoding.UTF8.GetBytes($": keepalive\n\nevent: delta\ndata: {packet.ToJsonString()}\n\n"),
                                           ("Content-Type", "text/event-stream"));
            }
            if (seen.Target.StartsWith("/ui/state?", StringComparison.Ordinal))
                return LoopbackHub.Json(200, seen.Target.Contains("since=2", StringComparison.Ordinal) ?
                    """{"db":"gen1","seq":2,"reset":false}""" : packet.ToJsonString());
            return null;
        };
        await using (var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") }))
        {
            store.Changed += (_, change) =>
            {
                if (change.After.Fleet?.Tasks.Any(t => t.Title == "Review complete") == true) first.TrySetResult();
            };
            store.ObservePage(PageKind.Tasks);
            await store.ConnectAsync(hub.Address.ToString());
            store.Unlock();                     // the device key, as the window's start takes it
            await store.RefreshAsync();         // the one whole reading, then the stream
            await first.Task.WaitAsync(TimeSpan.FromSeconds(5));
            Assert.AreEqual(1, hub.MobileReads);
            Assert.AreEqual(1, delivered);
            Assert.AreEqual(0, hub.WaitReads);
        }
        await using var reopened = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
        Assert.AreEqual(2L, reopened.State.Fleet!.Seq);
        Assert.AreEqual("Review complete", reopened.State.Fleet.Tasks.Single(t => t.Id == 11).Title);
    }

    /// <summary>The resync of every ten minutes comes in place of the stream's frames that wait (B1 of R24's second reader,
    /// round 5). It was a snapshot that kept the chat rows: the agent's reply in the frame that woke that read went with
    /// the frame, and the open chat, whose page no read took again while it stayed open, never showed it. Now the resync
    /// is a reset, and the open chat's page is read again, with the reply.</summary>
    [TestMethod]
    public async Task AFrameThatWaitsAtTheResyncReachesTheOpenChat()
    {
        using var hub = new FakeHub();
        hub.Snapshot["seq"] = 1;
        hub.Snapshot["mask"] = "one";                   // the same logins at the resync: no reset for new logins
        hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)"ui_state_stream");
        var question = SampleFleet.Message("first", SampleFleet.Now - 100, "Is the deploy done?");
        hub.Chats["manager"] = SampleFleet.ChatPage(hub.Db, "manager", question);
        var frame = new JsonObject
        {
            ["db"] = hub.Db, ["since"] = 1, ["seq"] = 2, ["time"] = SampleFleet.Now, ["token"] = "boot.2.2",
            ["reset"] = false,
            ["changes"] = new JsonArray(new JsonObject
            {
                ["kind"] = "reports", ["key"] = "7",
                ["value"] = new JsonObject
                {
                    ["id"] = 7, ["agent"] = "manager", ["created"] = SampleFleet.Now - 10, ["text"] = "The deploy is done",
                },
            }),
            ["tombstones"] = new JsonArray(),
        };
        var go = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        int streams = 0;
        hub.Gate = seen =>
        {
            if (!seen.Target.StartsWith("/ui/stream?", StringComparison.Ordinal)) return null;
            if (Interlocked.Increment(ref streams) > 1 || !go.Task.Wait(TimeSpan.FromSeconds(10)))
                return LoopbackHub.Json(503, """{"error":"busy"}""");
            return LoopbackHub.Raw(200, Encoding.UTF8.GetBytes($"event: delta\ndata: {frame.ToJsonString()}\n\n"),
                                   ("Content-Type", "text/event-stream"));
        };
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = new OwnerStore(new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore("device-key-1"), Clock = clock,
        });
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        store.OpenChat("manager");
        await store.RefreshAsync();                     // the whole reading and the chat's page: then the stream
        Assert.AreEqual("Is the deploy done?", store.State.Chats["manager"].Items.Single().Text);

        clock.Advance(TimeSpan.FromSeconds(600));       // the resync is due at the frame's read
        var after = (JsonObject)hub.Snapshot.DeepClone();
        after["seq"] = 2;
        hub.Snapshot = after;
        hub.Chats["manager"] = SampleFleet.ChatPage(hub.Db, "manager", question,
                                                    SampleFleet.Report(7, SampleFleet.Now - 10, "The deploy is done"));
        go.SetResult();
        for (var i = 0; i < 200 && !Shows(store.State); i++) await Task.Delay(25);
        Assert.IsTrue(Shows(store.State), "the reply of the frame that waited is in the open chat");
        Assert.AreEqual("The deploy is done", store.State.ScreenDB!.ReadChatWindow("manager", 30).Last().Text);
        Assert.AreEqual(2L, store.State.Fleet!.Seq);

        static bool Shows(StoreState s) =>
            s.Chats.TryGetValue("manager", out var page) && page.Items.Any(i => i.Text == "The deploy is done");
    }

    /// <summary>The resync of every ten minutes keeps what the chats show (A1 and B3 of R24's round-6 readers). It emptied
    /// every chat and took the file's chat rows: the open chat went blank until its page came again, and then held only
    /// the hub's newest 30 items, so the older ones left the screen, the file and "Earlier messages" each ten minutes.
    /// Now the frames that wait go into the file first, and the rows stay: each chat that the PC holds reads its page
    /// again, the open one at once, with the reply of the frame, and the others after it. An edit of an older row, in the
    /// frame or in a delta after the resync, stays, and so does a removal in the frame: no window that still showed the
    /// row gives it back. New logins still take every copy.</summary>
    [TestMethod]
    public async Task TheResyncKeepsEveryItemOfTheChatsAndNewLoginsStillTakeThem()
    {
        using var hub = new FakeHub();
        hub.Snapshot["seq"] = 1;
        hub.Snapshot["mask"] = "one";
        hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)"ui_state_stream");
        JsonObject Page(int from, int to) =>
            SampleFleet.ChatPage(hub.Db, "manager", Enumerable.Range(from, to - from + 1).Select(Line).ToArray());
        string Delta(long since, long seq, params (string Agent, int Id, string Text)[] rows) => new JsonObject
        {
            ["db"] = hub.Db, ["since"] = since, ["seq"] = seq, ["time"] = SampleFleet.Now, ["token"] = $"boot.{seq}.{seq}",
            ["reset"] = false, ["tombstones"] = new JsonArray(),
            ["changes"] = new JsonArray(rows.Select(r => (JsonNode)new JsonObject
            {
                ["kind"] = "reports", ["key"] = $"{r.Id}",
                ["value"] = new JsonObject
                {
                    ["id"] = r.Id, ["agent"] = r.Agent, ["created"] = SampleFleet.Now - 1000 + r.Id, ["text"] = r.Text,
                },
            }).ToArray()),
        }.ToJsonString();
        hub.Chats["manager"] = Page(1, 30);             // the hub's last page: its newest 30 items
        var question = SampleFleet.Message("ask", SampleFleet.Now - 800, "Which order is it?");
        hub.Chats["wren"] = SampleFleet.ChatPage(hub.Db, "wren", question);
        var deltas = new ConcurrentDictionary<long, string>();
        // 45 more in the changes: 75 in all, more than the window of 61 that the open chat shows
        deltas[1] = Delta(1, 2, Enumerable.Range(31, 45).Select(n => ("manager", n, $"Line {n}")).ToArray());
        // The frame that waits at the resync: a reply, an edit of a row older than any page, the removal of another (the
        // answer of an item that is gone, A2 and B4 of round 7), and the reply of another chat
        var waiting = JsonNode.Parse(Delta(2, 3, ("manager", 76, "Line 76"), ("manager", 10, "Line 10, edited"),
                                           ("wren", 300, "Order 1042 is on its way")))!;
        waiting["tombstones"] = new JsonArray(new JsonObject { ["kind"] = "reports", ["key"] = "20" });
        var frame = waiting.ToJsonString();
        var go = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        int streams = 0;
        hub.Gate = seen =>
        {
            if (seen.Target.StartsWith("/ui/stream?", StringComparison.Ordinal))
                return Interlocked.Increment(ref streams) > 1 || !go.Task.Wait(TimeSpan.FromSeconds(10))
                    ? LoopbackHub.Json(503, """{"error":"busy"}""")
                    : LoopbackHub.Raw(200, Encoding.UTF8.GetBytes($"event: delta\ndata: {frame}\n\n"),
                                      ("Content-Type", "text/event-stream"));
            if (!seen.Target.StartsWith("/ui/state?", StringComparison.Ordinal)) return null;
            long since = long.Parse(seen.Target.Split('?', '&').First(p => p.StartsWith("since=", StringComparison.Ordinal))[6..]);
            return LoopbackHub.Json(200, deltas.TryGetValue(since, out var answer) ? answer : Delta(since, since));
        };
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = new OwnerStore(new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore("device-key-1"), Clock = clock,
        });
        var seenGate = new object();
        int phase = 0, fewest = int.MaxValue;
        bool scrubbed = false;
        store.Changed += (_, change) =>
        {
            lock (seenGate)
            {
                if (phase == 1) fewest = Math.Min(fewest, Count(change.After, "manager"));
                if (phase == 2 && !change.After.Chats.ContainsKey("manager")) scrubbed = true;
            }
        };
        async Task Until(Func<StoreState, bool> holds)
        {
            for (var i = 0; i < 200 && !holds(store.State); i++) await Task.Delay(25);
            Assert.IsTrue(holds(store.State));
        }
        List<MobileChatItem> Rows() => store.State.ScreenDB!.ReadChatWindow("manager", 1000);

        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        store.OpenChat("manager");
        await store.RefreshAsync();                     // the whole reading and the open chat's page: then the stream
        await Until(s => Count(s, "wren") == 1 && s.Chats.ContainsKey("orla"));     // the other chats, in the background
        Assert.AreEqual(30, Count(store.State, "manager"));
        await store.RefreshAsync();                     // the changes since the cursor
        Assert.AreEqual(61, Count(store.State, "manager"));
        Assert.AreEqual(75, Rows().Count);

        lock (seenGate) phase = 1;
        clock.Advance(TimeSpan.FromSeconds(600));       // the resync is due at the frame's read
        var after = (JsonObject)hub.Snapshot.DeepClone();
        after["seq"] = 3;
        hub.Snapshot = after;
        hub.Chats["manager"] = Page(47, 76);
        // with a row that no frame named: the silent error of a delta that the resync bounds
        hub.Chats["wren"] = SampleFleet.ChatPage(hub.Db, "wren", question,
                                                 SampleFleet.Report(300, SampleFleet.Now - 700, "Order 1042 is on its way"),
                                                 SampleFleet.Report(301, SampleFleet.Now - 650, "Order 1043 is on its way"));
        go.SetResult();
        await Until(s => s.Chats.TryGetValue("manager", out var page) && page.Items.Any(i => i.Text == "Line 76"));
        Assert.AreEqual(3L, store.State.Fleet!.Seq);
        Assert.AreEqual(75, Rows().Count);
        deltas[3] = Delta(3, 4, ("manager", 77, "Line 77"), ("manager", 5, "Line 5, edited"));
        await store.RefreshAsync();                     // a delta after the resync, also of a row older than any page
        Assert.AreEqual("Line 77", store.State.Chats["manager"].Items[^1].Text);
        Assert.AreEqual(76, Rows().Count);
        Assert.IsFalse(Rows().Concat(store.State.Chats["manager"].Items).Any(i => i.Text == "Line 20"), "the removal stays");
        await Until(s => Count(s, "wren") == 3);       // the chat that the PC held reads its page again
        lock (seenGate)
        {
            phase = 0;
            Assert.AreEqual(61, fewest, "the open chat never shows fewer items than its window after its first draw");
        }
        store.ShowChatItems("manager", 120);            // "Earlier messages": every item is still in the file
        CollectionAssert.AreEqual(Enumerable.Range(1, 77).Where(n => n != 20)
                                      .Select(n => n is 5 or 10 ? $"Line {n}, edited" : $"Line {n}").ToArray(),
                                  store.State.Chats["manager"].Items.Select(i => i.Text).ToArray());

        var masked = (JsonObject)hub.Snapshot.DeepClone();
        masked["seq"] = 5;
        masked["mask"] = "two";
        hub.Snapshot = masked;
        deltas[4] = masked.ToJsonString();              // new logins: the hub answers the cursor with a whole reading
        hub.Chats["manager"] = Page(48, 77);
        lock (seenGate) phase = 2;
        await store.RefreshAsync();
        lock (seenGate) Assert.IsTrue(scrubbed, "new logins take the chats that the window showed");
        Assert.AreEqual("Line 48", store.State.Chats["manager"].Items[0].Text);
        Assert.AreEqual(30, store.State.Chats["manager"].Items.Count);
        Assert.AreEqual(30, Rows().Count);

        static int Count(StoreState s, string agent) => s.Chats.TryGetValue(agent, out var page) ? page.Items.Count : 0;
    }

    /// <summary>A reset that the file cannot take (here another writer holds it) compares no `mask`, and new logins can come
    /// with it: the chats that the window showed go, as with no `mask` (the second reader's note, R24 round 7). The file
    /// closed with it, so no chat waits to be read again at every pass (A3 of round 7). The open chat reads a reply with no
    /// file; when the writer lets go, the next whole reading opens the same file again, which already took the chat: the
    /// reply stays on the screen and goes into the file (A4 of R24's round-8 first reader, B5's second path).</summary>
    [TestMethod]
    public async Task AResetThatTheFileCannotTakeTakesTheChatsAndLeavesNoneToReadAtEachPass()
    {
        using var hub = new FakeHub();
        hub.Snapshot["seq"] = 1;
        hub.Snapshot["mask"] = "one";
        hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)"ui_state_stream");
        hub.Chats["manager"] = SampleFleet.ChatPage(hub.Db, "manager", Line(1));
        int wren = 0, scrubbed = 0;
        hub.Gate = seen =>
        {
            if (seen.Target.StartsWith("/ui/mobile/chat/wren", StringComparison.Ordinal)) Interlocked.Increment(ref wren);
            // the page after a cursor holds only the newer items, as the hub's does
            if (seen.Target.StartsWith("/ui/mobile/chat/manager?", StringComparison.Ordinal) &&
                seen.Target.Split('?', '&').FirstOrDefault(p => p.StartsWith("since=", StringComparison.Ordinal)) is { } after)
            {
                double since = double.Parse(Uri.UnescapeDataString(after[6..]), System.Globalization.CultureInfo.InvariantCulture);
                return LoopbackHub.Json(200, SampleFleet.ChatPage(hub.Db, "manager", hub.Chats["manager"]["items"]!.AsArray()
                    .Select(i => i!.AsObject()).Where(i => i["ts"]!.GetValue<double>() > since).ToArray()).ToJsonString());
            }
            return seen.Target.StartsWith("/ui/stream?", StringComparison.Ordinal) ? LoopbackHub.Json(503, """{"error":"busy"}""") : null;
        };
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = new OwnerStore(new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore("device-key-1"), Clock = clock,
        });
        async Task Holds(string agent)
        {
            for (var i = 0; i < 200 && !store.State.Chats.ContainsKey(agent); i++) await Task.Delay(25);
            Assert.IsTrue(store.State.Chats.ContainsKey(agent));
        }
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        store.OpenChat("manager");
        await store.RefreshAsync();
        await Holds("wren");
        store.Changed += (_, change) => { if (!change.After.Chats.ContainsKey("manager")) Interlocked.Exchange(ref scrubbed, 1); };
        var file = Path.Combine(Directory.GetDirectories(folder, "state-*").Single(), "state.sqlite");
        Assert.AreEqual(0, StateSqlite.sqlite3_open_v2(file, out var other, 2 | 4, 0));
        try
        {
            Assert.AreEqual(0, StateSqlite.sqlite3_exec(other, "BEGIN IMMEDIATE", 0, 0, 0));
            clock.Advance(TimeSpan.FromSeconds(600));   // the resync: a reset, which the file cannot take
            await store.RefreshAsync();
            Assert.AreEqual(1, Volatile.Read(ref scrubbed), "a reset that no mask compared takes the chats");
            Assert.IsNull(store.State.ScreenDB);
            await Holds("wren");                        // read once again, with no file
            int read = Volatile.Read(ref wren);
            for (var i = 0; i < 2; i++)
            {
                await store.RefreshAsync();
                await Task.Delay(100);
            }
            Assert.AreEqual(read, Volatile.Read(ref wren), "no chat is read again at every pass");
            // A reply while the writer still holds the file: the open chat reads it into the window alone
            hub.Chats["manager"] = SampleFleet.ChatPage(hub.Db, "manager", Line(1), Line(31));
            hub.Snapshot["seq"] = 2;
            await store.RefreshAsync();
            Assert.AreEqual("Line 31", store.State.Chats["manager"].Items[^1].Text);
            Assert.IsNull(store.State.ScreenDB);
        }
        finally
        {
            StateSqlite.sqlite3_exec(other, "ROLLBACK", 0, 0, 0);
            StateSqlite.sqlite3_close(other);
        }
        hub.Snapshot["seq"] = 3;
        await store.RefreshAsync();                     // the writer let go: the same file opens again
        Assert.IsNotNull(store.State.ScreenDB);
        Assert.AreEqual("Line 31", store.State.Chats["manager"].Items[^1].Text, "the reply stays on the screen");
        Assert.AreEqual("Line 31", store.State.ScreenDB!.ReadChatWindow("manager", 30)[^1].Text, "and the file holds it");
    }

    /// <summary>The chats read while no file is open (here the hub offers ui_state_stream only from a later reading) hold
    /// their items in the window. The new file that opens then is a reset under the same logins: each chat that the store
    /// holds reads its last page again, which takes what its window shows into the file, so no chat goes blank and the
    /// file holds every item. A delta of another chat that comes before that chat's page is in the file (Wren, B5 of R24's
    /// round-8 second reader) keeps its earlier items: its window was made from the file's one delta row. The page that
    /// is read again brings an edit made while no file was open. The same file that opens again:
    /// <see cref="AResetThatTheFileCannotTakeTakesTheChatsAndLeavesNoneToReadAtEachPass"/>.</summary>
    [TestMethod]
    public async Task AChatReadBeforeTheFileOpensGivesTheFileItsItems()
    {
        using var hub = new FakeHub();
        hub.Snapshot["seq"] = 1;
        hub.Snapshot["mask"] = "one";
        hub.Chats["manager"] = SampleFleet.ChatPage(hub.Db, "manager", Enumerable.Range(1, 30).Select(Line).ToArray());
        JsonObject Wren(int n, string? text = null) => SampleFleet.Report(100 + n, SampleFleet.Now - 300 + n, text ?? $"Wren {n}");
        hub.Chats["wren"] = SampleFleet.ChatPage(hub.Db, "wren", Wren(1), Wren(2), Wren(3));
        var delta = new JsonObject
        {
            ["db"] = hub.Db, ["since"] = 1, ["seq"] = 2, ["time"] = SampleFleet.Now, ["token"] = "boot.2.2", ["reset"] = false,
            ["changes"] = new JsonArray(new JsonObject
            {
                ["kind"] = "reports", ["key"] = "104",
                ["value"] = new JsonObject { ["id"] = 104, ["agent"] = "wren", ["created"] = SampleFleet.Now - 296, ["text"] = "Wren 4" },
            }),
            ["tombstones"] = new JsonArray(),
        }.ToJsonString();
        var wrenWaits = new ManualResetEventSlim(true);    // set: Wren's page goes at once
        hub.Gate = seen =>
        {
            if (seen.Target.StartsWith("/ui/mobile/chat/wren?", StringComparison.Ordinal)) wrenWaits.Wait(TimeSpan.FromSeconds(10));
            if (seen.Target.StartsWith("/ui/state?", StringComparison.Ordinal))
            {
                long since = long.Parse(seen.Target.Split('?', '&').First(p => p.StartsWith("since=", StringComparison.Ordinal))[6..]);
                return LoopbackHub.Json(200, since == 1 ? delta : $$"""
                    {"db":"{{hub.Db}}","since":{{since}},"seq":{{since}},"time":{{SampleFleet.Now}},"token":"boot.2.2","reset":false,"changes":[],"tombstones":[]}
                    """);
            }
            return seen.Target.StartsWith("/ui/mobile/chat/manager?", StringComparison.Ordinal) &&
                   seen.Target.Contains("since=", StringComparison.Ordinal)
                ? LoopbackHub.Json(200, SampleFleet.ChatPage(hub.Db, "manager").ToJsonString()) : null;
        };
        await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
        async Task Until(Func<StoreState, bool> holds)
        {
            for (var i = 0; i < 200 && !holds(store.State); i++) await Task.Delay(25);
            Assert.IsTrue(holds(store.State));
        }
        static string[] Texts(IEnumerable<MobileChatItem> items) => items.Select(i => i.Text).ToArray();
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        store.OpenChat("manager");
        await store.RefreshAsync();                     // no file: the chats' pages and their cursors in memory
        await Until(s => s.Items("wren").Count == 3 && s.Chats.ContainsKey("orla"));     // the other chats, in the background
        Assert.IsNull(store.State.ScreenDB);
        Assert.AreEqual(30, store.State.Chats["manager"].Items.Count);
        hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)"ui_state_stream");
        wrenWaits.Reset();                              // Wren's page, read again, waits: the delta comes before it
        await store.RefreshAsync();                     // the file opens, and the open chat's last page goes into it
        Assert.AreEqual(30, store.State.Chats["manager"].Items.Count);
        Assert.AreEqual(30, store.State.ScreenDB!.ReadChatWindow("manager", 100).Count);
        await store.RefreshAsync();                     // the delta: Wren's next item
        CollectionAssert.AreEqual(new[] { "Wren 1", "Wren 2", "Wren 3", "Wren 4" }, Texts(store.State.Items("wren")),
                                  "the earlier items stay on the screen");
        // Wren's last page, read again because the file opened: the hub's newest items, with an edit of before
        hub.Chats["wren"] = SampleFleet.ChatPage(hub.Db, "wren", Wren(2), Wren(3, "Wren 3, edited"), Wren(4));
        wrenWaits.Set();
        await store.RefreshAsync();
        var all = new[] { "Wren 1", "Wren 2", "Wren 3, edited", "Wren 4" };
        await Until(s => Texts(s.Items("wren")).SequenceEqual(all));
        store.OpenChat("wren");
        await store.RefreshAsync();
        CollectionAssert.AreEqual(all, Texts(store.State.ScreenDB!.ReadChatWindow("wren", 100)), "the file holds every item");
        CollectionAssert.AreEqual(all, Texts(store.State.Items("wren")));
    }

    /// <summary>New logins take the chats that the window shows also while no file is open (Validator B's note of R24's
    /// round 8): the store compares each reading's `mask` with the one before it, as the file compares its own. A new file
    /// that opens later holds no `mask` of before, so only this compare finds new logins of that time.</summary>
    [TestMethod]
    public async Task NewLoginsTakeTheChatsAlsoWhileNoFileIsOpen()
    {
        using var hub = new FakeHub();
        hub.Snapshot["seq"] = 1;
        hub.Snapshot["mask"] = "one";                   // no ui_state_stream: no file
        hub.Chats["manager"] = SampleFleet.ChatPage(hub.Db, "manager", Line(1));
        await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
        int scrubbed = 0;
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        store.OpenChat("manager");
        await store.RefreshAsync();
        Assert.AreEqual("Line 1", store.State.Chats["manager"].Items.Single().Text);
        store.Changed += (_, change) => { if (!change.After.Chats.ContainsKey("manager")) Interlocked.Exchange(ref scrubbed, 1); };
        hub.Snapshot["seq"] = 2;
        await store.RefreshAsync();                     // a reading under the same logins: the chat stays
        Assert.AreEqual(0, Volatile.Read(ref scrubbed));
        hub.Snapshot["mask"] = "two";
        hub.Chats["manager"] = SampleFleet.ChatPage(hub.Db, "manager", Line(2));
        await store.RefreshAsync();
        Assert.AreEqual(1, Volatile.Read(ref scrubbed), "new logins take the chat that no file holds");
        Assert.AreEqual("Line 2", store.State.Chats["manager"].Items.Single().Text);
    }
}
