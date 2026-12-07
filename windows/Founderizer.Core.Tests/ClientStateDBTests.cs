using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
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

    /// <summary>A fleet's history: <paramref name="tasks"/> open tasks of the manager; <paramref name="ended"/> ended
    /// tasks of the manager and of a tester, five of them failed at every size (each failed task shows in Ended, by its
    /// design); and <paramref name="lines"/> messages and as many reports in the manager's chat. Each task's time is its
    /// id, long ago, so no task is of this week.</summary>
    private static byte[] History(int tasks, int ended, int lines)
    {
        using var buffer = new MemoryStream();
        using (var json = new Utf8JsonWriter(buffer))
        {
            json.WriteStartObject();
            json.WriteString("db", "fleet");
            json.WriteNumber("seq", 1);
            json.WriteStartArray("tasks");
            for (int id = 1; id <= tasks + ended; ++id)
            {
                json.WriteStartObject();
                json.WriteNumber("id", id);
                json.WriteString("state", id <= tasks ? "working" : id - tasks <= 5 ? "failed" : "completed");
                json.WriteString("title", id <= tasks ? "Open task" : "Ended task");
                json.WriteString("owner", id <= tasks || id % 2 == 0 ? "manager" : "tester");
                json.WriteString("requester", "manager");
                json.WriteNumber("attempt", 1);
                json.WriteNumber("created", id);
                json.WriteEndObject();
            }
            json.WriteEndArray();
            foreach (var section in new[] { "messages", "reports" })
            {
                json.WriteStartArray(section);
                for (int id = 1; id <= lines; ++id)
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

    /// <summary>One measure of a run: the time of each kept step, and SQLite's steps in it (<see cref="ClientStateDB.Work"/>).
    /// The times are sorted at the run's end.</summary>
    private sealed record Measure(List<double> Times, List<long> Steps)
    {
        public double Median => (Times[9] + Times[10]) / 2;
        public double P95 => Times[18];
        public override string ToString() =>
            string.Create(CultureInfo.InvariantCulture, $"median {Median:F2} ms, P95 {P95:F2} ms, {Steps.Max()} SQLite steps");
    }

    /// <summary>A run on one history: its four measures, and the rows that a full build of the board changed on a full
    /// index, with the number of its tasks.</summary>
    private sealed record Run(Measure Apply, Measure All, Measure Week, Measure Chat, long Rebuilt, long Tasks);

    /// <summary>**The 21 steps of the active windows on a history** (<see cref="History"/>): a delta of one task and one
    /// message, then the manager's board of every period and of this week, and the chat's window, each step checked for
    /// what it shows. The first step also compiles the measuring code, so its numbers are not kept: 20 of each. Then a
    /// full build of the board on its full index (a new agent changes the rules of every task). The process's memory stays
    /// bounded while the history is open.</summary>
    private static Run Steps(string folder, int tasks, int ended, int lines, long before)
    {
        using var db = new ClientStateDB(folder);
        db.ApplySnapshot(History(tasks, ended, lines));
        Assert.AreEqual(((long)tasks + ended, 2L * lines, 0L, 0L), db.SidebarCounts());
        var fleet = SampleFleet.Decode(SampleFleet.Snapshot("fleet")) with { Seq = 1 };
        var state = SampleFleet.State(fleet, SampleFleet.Clock) with { ScreenDB = db, Screen = PageKind.Tasks };
        // Build the local classification once at bootstrap. Later screen reads select only the visible page.
        _ = Screens.Board(state, ActivityPeriod.All, "manager", SampleFleet.Clock, SampleFleet.Utc, limit: 10, endedOpen: false);
        var run = new Run(new([], []), new([], []), new([], []), new([], []), 0, tasks + ended);
        T Measured<T>(Measure into, bool kept, Func<T> work)
        {
            _ = db.Work();
            long start = Stopwatch.GetTimestamp();
            var result = work();
            var took = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
            var steps = db.Work().Steps;
            if (kept) { into.Times.Add(took); into.Steps.Add(steps); }
            return result;
        }
        for (long seq = 2; seq <= 22; seq++)
        {
            var bytes = Packet(seq - 1, seq, $$$"""
                [{"kind":"tasks","key":"1","value":{"id":1,"state":"input-required","title":"Review","owner":"manager","requester":"manager","attempt":1,"created":1}},
                 {"kind":"messages","key":"latest","value":{"request_id":"latest","recipient":"manager","created":100001,"text":"Changed {{{seq}}}"}}]
                """);
            Assert.IsTrue(bytes.Length < 4096);
            bool kept = seq > 2;
            Measured(run.Apply, kept, () => { db.ApplyDelta(bytes); return 0; });
            state = state with { Fleet = fleet with { Seq = seq } };
            var board = Measured(run.All, kept, () =>
                Screens.Board(state, ActivityPeriod.All, "manager", SampleFleet.Clock, SampleFleet.Utc, limit: 10, endedOpen: false));
            var week = Measured(run.Week, kept, () =>
                Screens.Board(state, ActivityPeriod.Week, "manager", SampleFleet.Clock, SampleFleet.Utc, limit: 10, endedOpen: false));
            var chat = Measured(run.Chat, kept, () => db.ReadChatWindow("manager", 30));
            Assert.AreEqual(tasks - 1, board.Lanes[(int)ActivityColumn.InProgress].Count);
            Assert.AreEqual(10, board.Lanes[(int)ActivityColumn.InProgress].Cards.Count);
            Assert.AreEqual(1L, board.Lanes[(int)ActivityColumn.Waiting].Cards.Single().Id);
            Assert.AreEqual(0, week.Lanes[(int)ActivityColumn.InProgress].Count, "no open task moved this week");
            Assert.AreEqual(30, chat.Count);
            Assert.AreEqual($"Changed {seq}", chat[^1].Text);
        }
        foreach (var measure in new[] { run.Apply, run.All, run.Week, run.Chat }) measure.Times.Sort();
        // A new agent changes the rules of every task, so the next draw builds board_index anew on its full index.
        var helper = fleet with { Seq = 22, Agents = [.. fleet.Agents, fleet.Agents[0] with { Name = "helper" }] };
        long changes = db.Work().Changes;
        _ = Screens.Board(state with { Fleet = helper }, ActivityPeriod.All, "manager", SampleFleet.Clock, SampleFleet.Utc, limit: 10, endedOpen: false);
        run = run with { Rebuilt = db.Work().Changes - changes };
        Assert.IsTrue(GC.GetTotalMemory(forceFullCollection: true) - before < 65 * 1024 * 1024);
        return run;
    }

    /// <summary>**An update and the active windows' reads do not grow with the history** (R24's client half): the apply of
    /// a delta of one task and one message, the manager's board of every period (with each agent's line that it shows:
    /// its first working task, its first marked one, its open count, its newest task) and of this week, and the chat's
    /// window do about the same work on a history of 25,000 open tasks, 25,000 ended ones and 100,000 messages and reports
    /// as on one of 250, 250 and 1,000, in the same run. The work is SQLite's own count of steps (the same on every
    /// machine and under any load): the large history's at most 1.5 times the small one's plus 500, where a read of a
    /// whole lane, of an owner's open tasks or of a chat adds tens of thousands. The time is only a guard: its P95 under
    /// 20 ms for a write and 50 ms for a read, which only a collapse passes (a ratio of times failed on a lane machine,
    /// whose B-tree depth and page reads add about 2.4 ms to a bounded draw). The test prints each median and P95. A full build of the board on a full index changes each task's row of
    /// board_index twice (its delete and its insert) and the counts once for each lane and owner: a trigger for each row
    /// would double that. The bugs that this catches: a read of the active windows that reads the whole history (a
    /// count of every row, a range with an OR that the index cannot bound, a read of the failed tasks with no index of
    /// its own, a first task of an owner that an index of other columns sorts from all of them), and a full build that
    /// runs the counts' triggers for each row. The small history runs twice, and its
    /// second run counts: the first compiles each path.</summary>
    [TestMethod]
    public void OneTaskAndMessageAtScaleKeepReadsAndWritesWithinTheActiveWindowsBudget()
    {
        long before = GC.GetTotalMemory(forceFullCollection: true);
        _ = Steps(Path.Combine(folder, "warm"), 250, 250, 500, before);
        var small = Steps(Path.Combine(folder, "small"), 250, 250, 500, before);
        var large = Steps(Path.Combine(folder, "large"), 25_000, 25_000, 50_000, before);
        foreach (var (what, big, little, guard) in new[]
                 {
                     ("apply", large.Apply, small.Apply, 20.0),
                     ("board", large.All, small.All, 50.0),
                     ("board of this week", large.Week, small.Week, 50.0),
                     ("chat", large.Chat, small.Chat, 50.0),
                 })
        {
            var said = $"{what}: {big} on the large history; {little} on the small one";
            Console.WriteLine(said);
            Assert.IsTrue(big.Steps.Max() <= 1.5 * little.Steps.Max() + 500, said);
            Assert.IsTrue(big.P95 < guard, said);
        }
        Console.WriteLine($"a full build on a full index changed {large.Rebuilt} rows for {large.Tasks} tasks");
        Assert.IsTrue(large.Rebuilt <= 2 * large.Tasks + 100, $"a full build changed {large.Rebuilt} rows for {large.Tasks} tasks");
    }

    /// <summary>**Every count that the board shows is the full count of its lane, and the sidebar's number of an agent's
    /// open tasks is the full count of them** (R24: the counts of board_counts, which SQLite's triggers on board_index
    /// keep, in place of a count at each draw), for every task, for one owner and for another: after the first build, a
    /// new task, a task that moves to another lane, one that moves to another owner, one that ends badly, one that opens
    /// again in the same lane, one that goes, and a fresh snapshot. A task that ended and needs the owner (a stop that was
    /// not confirmed) stands in Waiting and is not open. The file begins with board_counts and its triggers in the shape
    /// of a build before the column <c>open</c>. The bugs that this catches: a trigger that misses one kind of change, so
    /// a lane's number or an agent's open count drifts from its tasks; a task written with INSERT OR REPLACE, whose delete
    /// fires no trigger, so it counts twice; the counts of an earlier build that stay after a new one; and an older shape
    /// of board_counts that CREATE IF NOT EXISTS keeps, so its reads of <c>open</c> or its writes fail.</summary>
    [TestMethod]
    public void TheBoardsCountsAreItsFullCountsAfterEachKindOfChange()
    {
        static string Task(long id, string state, string owner) =>
            $$"""{"id":{{id}},"state":"{{state}}","title":"Task {{id}}","owner":"{{owner}}","requester":"manager","attempt":1,"created":{{id}}}""";
        static byte[] Snapshot(int tasks) => Encoding.UTF8.GetBytes("""{"db":"fleet","seq":1,"tasks":[""" + string.Join(",",
            Enumerable.Range(1, tasks).Select(i => Task(i, (i % 4) switch { 0 => "working", 1 => "input-required", 2 => "completed", _ => "failed" },
                                                     i % 3 == 0 ? "tester" : "manager"))) + "]}");
        // A file of a build before the column `open`: board_counts with two counts, and its triggers.
        using (new ClientStateDB(folder)) { }
        Assert.AreEqual(0, StateSqlite.sqlite3_open_v2(Path.Combine(folder, "state.sqlite"), out var older, 2 | 4, 0));
        try
        {
            Assert.AreEqual(0, StateSqlite.sqlite3_exec(older, """
                DROP TRIGGER IF EXISTS board_count_in; DROP TRIGGER IF EXISTS board_count_out;
                DROP TRIGGER IF EXISTS board_count_move; DROP TABLE IF EXISTS board_counts;
                CREATE TABLE board_counts(lane INTEGER NOT NULL,owner TEXT NOT NULL,n INTEGER NOT NULL,bad INTEGER NOT NULL,PRIMARY KEY(lane,owner)) WITHOUT ROWID;
                CREATE TRIGGER board_count_in AFTER INSERT ON board_index BEGIN
                    INSERT INTO board_counts VALUES(new.lane,new.owner,1,new.bad) ON CONFLICT(lane,owner) DO UPDATE SET n=n+1,bad=bad+excluded.bad;
                END;
                CREATE TRIGGER board_count_out AFTER DELETE ON board_index BEGIN
                    UPDATE board_counts SET n=n-1,bad=bad-old.bad WHERE lane=old.lane AND owner=old.owner;
                END;
                CREATE TRIGGER board_count_move AFTER UPDATE OF lane,owner,bad ON board_index BEGIN
                    UPDATE board_counts SET n=n-1,bad=bad-old.bad WHERE lane=old.lane AND owner=old.owner;
                    INSERT INTO board_counts VALUES(new.lane,new.owner,1,new.bad) ON CONFLICT(lane,owner) DO UPDATE SET n=n+1,bad=bad+excluded.bad;
                END;
                """, 0, 0, 0));
        }
        finally { StateSqlite.sqlite3_close(older); }
        using var db = new ClientStateDB(folder);
        // Task 2 ended (completed) and its stop was not confirmed: it waits on the owner, and it is not open.
        var fleet = SampleFleet.Decode(SampleFleet.Snapshot("fleet")) with { Seq = 1, Holds = [new TaskHold(1, 2, "pause", "not_confirmed", 1)] };
        var state = SampleFleet.State(fleet, SampleFleet.Clock) with { ScreenDB = db, Screen = PageKind.Tasks };
        long seq = 1;
        void Holds(string after)
        {
            state = state with { Fleet = fleet with { Seq = seq } };
            foreach (var agent in new string?[] { null, "manager", "tester" })
            {
                var window = db.VisibleBoard(state, agent, null, 10, false);
                Assert.IsNotNull(window, after);
                var (kept, counted) = db.BoardCounts();
                Assert.AreEqual(counted, kept, after);
                var lines = counted.Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(l => l.Split(' ')).ToArray();
                foreach (var lane in Enum.GetValues<ActivityColumn>())
                    Assert.AreEqual(lines.Where(l => int.Parse(l[0], CultureInfo.InvariantCulture) == (int)lane && (agent is null || l[1] == agent))
                                         .Sum(l => int.Parse(l[2], CultureInfo.InvariantCulture)),
                                    window.Counts[lane], $"{after}: {agent ?? "every owner"}, {lane}");
                if (agent is null) continue;
                // The sidebar's line of the agent: its newest open task, then "+" the number of its other open tasks.
                int open = lines.Where(l => l[1] == agent).Sum(l => int.Parse(l[4], CultureInfo.InvariantCulture));
                Assert.IsGreaterThan(1, open, after);
                StringAssert.EndsWith(db.SidebarAgent(state, agent)!.Doing!, $"\u00b7 +{open - 1}", $"{after}: {agent}'s open tasks");
            }
        }
        void Change(string after, string changes, string removed = "[]")
        {
            db.ApplyDelta(Packet(seq, seq + 1, changes, removed));
            seq++;
            Holds(after);
        }
        db.ApplySnapshot(Snapshot(24));
        Holds("the first build");
        Assert.IsGreaterThanOrEqualTo(6, db.BoardCounts().Kept.Split('\n').Length, "both owners in each lane");
        Assert.Contains($"{(int)ActivityColumn.Waiting} manager 5 0 4", db.BoardCounts().Kept, "task 2 waits on the owner and is not open");
        Change("a new task", $$"""[{"kind":"tasks","key":"25","value":{{Task(25, "working", "tester")}}}]""");
        Change("a task to another lane", $$"""[{"kind":"tasks","key":"4","value":{{Task(4, "input-required", "manager")}}}]""");
        Change("a task to another owner", $$"""[{"kind":"tasks","key":"8","value":{{Task(8, "working", "tester")}}}]""");
        Change("a task that ends badly", $$"""[{"kind":"tasks","key":"16","value":{{Task(16, "failed", "manager")}}}]""");
        Change("a task that opens again in the same lane", $$"""[{"kind":"tasks","key":"2","value":{{Task(2, "input-required", "manager")}}}]""");
        Change("a task that goes", "[]", """[{"kind":"tasks","key":"20"}]""");
        db.ApplySnapshot(Snapshot(12));
        seq = 1;
        Holds("a fresh snapshot");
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
        Assert.IsNull(db.VisibleNeeds(indexed, new HashSet<long>(), new HashSet<long>(), null, null, 10));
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

    [TestMethod]
    public void RolledBackSnapshotLeavesInMemoryHistoryCacheConsistent()
    {
        // CLI-06: ApplySnapshot mutates history cache only after SQLite COMMIT so a rollback never poisons
        // indexedHistory / historyLoaded and skips clearing rolled-back history rows.
        using var db = new ClientStateDB(Path.Combine(folder, "state-rollback"));
        var snap1 = SampleFleet.Snapshot(db: "db1");
        snap1["seq"] = 1;
        snap1["mask"] = "m1";
        var snapBytes = Encoding.UTF8.GetBytes(snap1.ToJsonString());
        db.ApplySnapshot(snapBytes);
        var fleet1 = HubDecode.Snapshot(snapBytes);
        var baseline = db.VisibleBoard(new StoreState { Fleet = fleet1, Ended = null }, null, null, 50, expanded: true);
        Assert.IsNotNull(baseline);
        var baseDone = baseline.Counts[ActivityColumn.Done];

        var endedTask = new MobileTaskHead(900, "Old ended task", "completed", "manager", "manager", 1, 10);
        var stateWithEnded = new StoreState { Fleet = fleet1, Ended = new EndedReading("db1", "archive", [endedTask]) };
        var board1 = db.VisibleBoard(stateWithEnded, null, null, 50, expanded: true);
        Assert.IsNotNull(board1);
        Assert.AreEqual(baseDone + 1, board1.Counts[ActivityColumn.Done]);
        Assert.IsTrue(board1.Columns[ActivityColumn.Done].Any(t => t.Id == 900));

        // Malformed snapshot for db2 triggers DELETE FROM history inside the transaction then throws and rolls back.
        var broken = Encoding.UTF8.GetBytes("""{"db":"db2","seq":2,"tasks":"not-an-array"}""");
        Assert.ThrowsExactly<JsonException>(() => db.ApplySnapshot(broken));
        Assert.AreEqual(new StateCursor("db1", 1), db.Cursor);

        // Passing Ended = null must NOT short-circuit on poisoned (indexedHistory == null && historyLoaded == true);
        // it must clear the rolled-back history row from SQLite.
        var stateNoEnded = new StoreState { Fleet = fleet1, Ended = null };
        var board2 = db.VisibleBoard(stateNoEnded, null, null, 50, expanded: true);
        Assert.IsNotNull(board2);
        Assert.AreEqual(baseDone, board2.Counts[ActivityColumn.Done], "rolled-back history must be cleared when Ended becomes null");
        Assert.IsFalse(board2.Columns[ActivityColumn.Done].Any(t => t.Id == 900));
    }

    [TestMethod]
    public void ApplyDeltaRollbackTombstoneOrderAndMaskChangeStayConsistent()
    {
        // CLI-06: (1) rolled-back ApplyDelta leaves caches intact and resets tx state, (2) tombstones run before
        // changes so a key in both keeps its new value, (3) header/mask delta wipes history/rows/chats and caches.
        using var db = new ClientStateDB(Path.Combine(folder, "state-delta-hardening"));
        var snap = SampleFleet.Snapshot(db: "db1");
        snap["seq"] = 1;
        snap["mask"] = "m1";
        var snapBytes = Encoding.UTF8.GetBytes(snap.ToJsonString());
        db.ApplySnapshot(snapBytes);
        var fleet1 = HubDecode.Snapshot(snapBytes);
        var endedTask = new MobileTaskHead(901, "Archived task", "completed", "manager", "manager", 1, 10);
        var withEnded = new StoreState { Fleet = fleet1, Ended = new EndedReading("db1", "archive", [endedTask]) };
        var b0 = db.VisibleBoard(withEnded, null, null, 50, expanded: true);
        Assert.IsNotNull(b0);
        Assert.IsTrue(b0.Columns[ActivityColumn.Done].Any(t => t.Id == 901));

        // 1. Rolled-back delta (throws during changes after tombstone) must not corrupt cursor or caches.
        var badDelta = Encoding.UTF8.GetBytes("""{"db":"db1","since":1,"seq":2,"reset":false,"tombstones":[{"kind":"tasks","key":"1"}],"changes":[{"kind":"tasks","key":"2"}]}""");
        Assert.ThrowsExactly<KeyNotFoundException>(() => db.ApplyDelta(badDelta));
        Assert.AreEqual(new StateCursor("db1", 1), db.Cursor);

        // 2. Same key in both tombstones and changes: tombstones run first, so new value stays present.
        var replacedJson = JsonSerializer.Serialize(new MobileTaskHead(777, "Replaced", "working", "manager", "manager", 1, 2), CoreJson.Default.MobileTaskHead);
        var bothDelta = Encoding.UTF8.GetBytes($$"""{"db":"db1","since":1,"seq":2,"reset":false,"tombstones":[{"kind":"tasks","key":"777"}],"changes":[{"kind":"tasks","key":"777","value":{{replacedJson}}}]}""");
        db.ApplyDelta(bothDelta);
        Assert.AreEqual(new StateCursor("db1", 2), db.Cursor);
        var bBoth = db.VisibleBoard(new StoreState { Fleet = fleet1 with { Seq = 2 }, Ended = withEnded.Ended }, null, null, 50, expanded: true);
        Assert.IsNotNull(bBoth);
        Assert.IsTrue(bBoth.Columns[ActivityColumn.InProgress].Any(t => t.Id == 777), "tombstones must run before changes");

        // 3. Header/mask change inside ApplyDelta must clear history, rows, and chats and reset caches.
        db.RememberChat("manager", [], Chat("Secret message before mask change"));
        Assert.AreEqual(1, db.ReadChatWindow("manager", 30).Count);
        var maskDelta = Encoding.UTF8.GetBytes("""{"db":"db1","since":2,"seq":3,"reset":false,"tombstones":[],"changes":[{"kind":"header","key":"mask","value":"m2"}]}""");
        db.ApplyDelta(maskDelta);
        Assert.AreEqual(0, db.ReadChatWindow("manager", 30).Count, "mask change in delta must clear cached chat rows");
        var bAfterMask = db.VisibleBoard(new StoreState { Fleet = fleet1 with { Seq = 3 }, Ended = null }, null, null, 50, expanded: true);
        Assert.IsNotNull(bAfterMask);
        Assert.IsFalse(bAfterMask.Columns[ActivityColumn.Done].Any(t => t.Id == 901), "mask change in delta must wipe history");
    }
}
