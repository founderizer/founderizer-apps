using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using static Founderizer.Core.StateSqlite;

namespace Founderizer.Core;

public sealed partial class ClientStateDB
{
    internal sealed record BoardWindow(IReadOnlyDictionary<ActivityColumn, IReadOnlyList<MobileTaskHead>> Columns,
        IReadOnlyDictionary<ActivityColumn, int> Counts, List<string> Owners, int EndedRest,
        IReadOnlyDictionary<long, OwnerWait> Waits, IReadOnlyDictionary<long, IReadOnlyList<string>> Subtasks);

    private sealed record PageKey(string? Agent, double? After, int Limit, bool Expanded);
    private (PageKey Key, BoardWindow Window)? lastBoard;
    internal sealed record AgentSlice(IReadOnlyList<MobileTaskHead> StatusHeads, string? Doing, double? Moved, string? Action);
    private readonly Dictionary<string, AgentSlice> agentSlices = [];
    private MobileSnapshot? boardSnapshot;
    private bool boardReady;
    private readonly HashSet<long> changedHeads = [];
    private sealed record AgentRules(string Name, string Role, bool HasShell, bool Limited);
    private AgentRules[] boardAgents = [];
    private (bool Limits, bool Outcomes) boardFeatures;

    /// <summary>board_counts: for each lane and owner, its tasks, the ones that ended badly and the open ones.</summary>
    private const string CountsTable = "CREATE TABLE board_counts(lane INTEGER NOT NULL,owner TEXT NOT NULL,n INTEGER NOT NULL," +
                                       "bad INTEGER NOT NULL,open INTEGER NOT NULL,PRIMARY KEY(lane,owner)) WITHOUT ROWID;";

    /// <summary>**The three triggers that keep board_counts**, in one text that the open and each full build of
    /// board_index make them from: an insert, a delete, and an update that moves a task's lane, owner, <c>bad</c> or
    /// <c>open</c>.</summary>
    private const string CountTriggers = """
        CREATE TRIGGER board_count_in AFTER INSERT ON board_index BEGIN
            INSERT INTO board_counts VALUES(new.lane,new.owner,1,new.bad,new.open) ON CONFLICT(lane,owner) DO UPDATE SET n=n+1,bad=bad+excluded.bad,open=open+excluded.open;
        END;
        CREATE TRIGGER board_count_out AFTER DELETE ON board_index BEGIN
            UPDATE board_counts SET n=n-1,bad=bad-old.bad,open=open-old.open WHERE lane=old.lane AND owner=old.owner;
        END;
        CREATE TRIGGER board_count_move AFTER UPDATE OF lane,owner,bad,open ON board_index BEGIN
            UPDATE board_counts SET n=n-1,bad=bad-old.bad,open=open-old.open WHERE lane=old.lane AND owner=old.owner;
            INSERT INTO board_counts VALUES(new.lane,new.owner,1,new.bad,new.open) ON CONFLICT(lane,owner) DO UPDATE SET n=n+1,bad=bad+excluded.bad,open=open+excluded.open;
        END;
        """;

    private const string NoCountTriggers =
        "DROP TRIGGER IF EXISTS board_count_in; DROP TRIGGER IF EXISTS board_count_out; DROP TRIGGER IF EXISTS board_count_move;";

    private void TrackTask(string key, long? parent, string table)
    {
        if (!boardReady || (inTx && txSkipTracking)) return;
        long id = long.Parse(key, CultureInfo.InvariantCulture);
        MarkHeadChanged(id);
        if (parent is { } above) MarkHeadChanged(above);
        var s = Prepare($"SELECT parent FROM {table} WHERE id=? AND parent IS NOT NULL");
        Check(sqlite3_bind_int64(s, 1, id));
        if (sqlite3_step(s) == Row) MarkHeadChanged(sqlite3_column_int64(s, 0));
        sqlite3_reset(s);
    }

    private MobileTaskHead? BoardHead(long id)
    {
        var s = Prepare("SELECT body FROM tasks WHERE id=?1 AND state NOT IN ('completed','failed','rejected','canceled') " +
                        "UNION ALL SELECT body FROM history WHERE id=?1 UNION ALL SELECT body FROM tasks WHERE id=?1 LIMIT 1");
        Check(sqlite3_bind_int64(s, 1, id));
        try
        {
            int r = sqlite3_step(s);
            if (r == Done) return null;
            if (r != Row) Check(r);
            return JsonSerializer.Deserialize(Text(s, 0), CoreJson.Default.MobileTaskHead) ?? throw new JsonException();
        }
        finally { sqlite3_reset(s); }
    }

    private List<MobileTaskHead> WithChildren(IEnumerable<MobileTaskHead> heads)
    {
        var rows = heads.ToDictionary(t => t.Id);
        foreach (var parent in rows.Values.Where(t => t.State == "working" && t.Works == false).Select(t => t.Id).ToArray())
        {
            var s = Prepare("SELECT body FROM tasks WHERE parent=? AND state NOT IN ('completed','failed','rejected','canceled')");
            Check(sqlite3_bind_int64(s, 1, parent));
            int r;
            while ((r = sqlite3_step(s)) == Row)
            {
                var child = JsonSerializer.Deserialize(Text(s, 0), CoreJson.Default.MobileTaskHead) ?? throw new JsonException();
                rows[child.Id] = child;
            }
            if (r != Done) Check(r);
        }
        return rows.Values.ToList();
    }

    /// <summary>**The board index and its counts.** board_index holds each task's place on the board, and it is built anew
    /// at the first draw of each run of the app and after each snapshot (<see cref="boardReady"/>), then kept by the
    /// changed tasks. board_counts holds, for each lane and owner, how many tasks it has, how many ended badly and how many
    /// are open: SQLite's triggers on board_index keep it (an insert, a delete, and an update that moves a task's lane,
    /// owner, <c>bad</c> or <c>open</c>), so a draw reads a few rows in place of counting the lane (R24: a draw does not
    /// grow with the history). The open ones are a column of their own, not the sum of the open lanes: a task that ended
    /// and needs the owner stands in Waiting (<see cref="Activity.Column"/>).
    /// Each open makes board_counts and its triggers anew, and a full build empties both tables, so a file of an older
    /// app (no counts, or counts of an older shape) has the right counts from its first draw on: no count is read before
    /// that build. A full build runs with no trigger: a trigger for each of the history's rows made it about ten times
    /// slower (each delete and each insert ran one), on the window's draw at the start of each run and after each whole
    /// read. It takes the counts in one GROUP BY at its end and makes the triggers again, in its transaction, so a
    /// ROLLBACK keeps them.</summary>
    private void UpdateBoardIndex(MobileSnapshot fleet)
    {
        if (boardReady && changedHeads.Count == 0 && ReferenceEquals(boardSnapshot, fleet)) return;
        var agents = fleet.Agents.Select(a => new AgentRules(a.Name, a.Role, a.Can?.Contains("shell") == true, a.Limit is not null)).ToArray();
        var features = (fleet.Offers(TaskLimit.Feature), fleet.Offers(TaskOutcome.RoutedFeature));
        var rebuild = !boardReady || boardFeatures != features || !boardAgents.SequenceEqual(agents);
        if (!rebuild && changedHeads.Count == 0)
        {
            boardSnapshot = fleet;
            return;
        }
        Exec("BEGIN IMMEDIATE");
        try
        {
            if (rebuild)
            {
                Exec(NoCountTriggers + "DELETE FROM board_index; DELETE FROM board_counts;");
                const string heads = "SELECT body FROM tasks WHERE state NOT IN ('completed','failed','rejected','canceled') " +
                    "UNION ALL SELECT body FROM history WHERE NOT EXISTS (SELECT 1 FROM tasks t WHERE t.id=history.id AND t.state NOT IN ('completed','failed','rejected','canceled')) " +
                    "UNION ALL SELECT body FROM tasks WHERE state IN ('completed','failed','rejected','canceled') AND NOT EXISTS (SELECT 1 FROM history h WHERE h.id=tasks.id)";
                var all = Prepare(heads);
                var batch = new List<MobileTaskHead>(128);
                try
                {
                    int r;
                    while ((r = sqlite3_step(all)) == Row)
                    {
                        batch.Add(JsonSerializer.Deserialize(Text(all, 0), CoreJson.Default.MobileTaskHead) ?? throw new JsonException());
                        if (batch.Count == 128) { Classify(fleet, batch); batch.Clear(); }
                    }
                    if (r != Done) Check(r);
                    Classify(fleet, batch);
                }
                finally { sqlite3_reset(all); }
                Exec("INSERT INTO board_counts SELECT lane,owner,count(*),sum(bad),sum(open) FROM board_index GROUP BY lane,owner;" +
                     CountTriggers);
            }
            else
            {
                var changed = new List<MobileTaskHead>();
                foreach (long id in changedHeads)
                {
                    if (BoardHead(id) is { } head) changed.Add(head);
                    else
                    {
                        var s = Prepare("DELETE FROM board_index WHERE id=?");
                        Check(sqlite3_bind_int64(s, 1, id));
                        Finish(s);
                    }
                }
                Classify(fleet, changed);
            }
            Exec("COMMIT");
        }
        catch
        {
            try { Exec("ROLLBACK"); } catch (System.IO.IOException) { }
            boardReady = false;
            throw;
        }
        lastBoard = null;
        agentSlices.Clear();
        changedHeads.Clear();
        boardSnapshot = fleet;
        boardAgents = agents;
        boardFeatures = features;
        boardReady = true;
    }

    private void Classify(MobileSnapshot fleet, IReadOnlyList<MobileTaskHead> heads)
    {
        var context = fleet with { Tasks = WithChildren(heads), Recent = [] };
        var owner = Activity.OwnerOnly(context);
        var held = fleet.Holds.Where(h => h.State != "released").Select(h => h.Task).ToHashSet();
        var waits = Activity.OwnerWaits(context);
        var children = Activity.SubtaskWaits(context);
        var names = AgentBook.Of(fleet);
        foreach (var head in heads)
        {
            var column = head.Column(held.Contains(head.Id) || TaskLimit.Of(fleet, head) is not null,
                                     owner.Contains(head.Id), children.ContainsKey(head.Id));
            // An update in place, not INSERT OR REPLACE: a REPLACE deletes the old row with no delete trigger (SQLite's
            // recursive_triggers is off), so its count would stay and the new row would count twice.
            var s = Prepare("INSERT INTO board_index VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET " +
                            "lane=excluded.lane,owner=excluded.owner,at=excluded.at,attention=excluded.attention,bad=excluded.bad," +
                            "open=excluded.open,in_work=excluded.in_work,marked=excluded.marked,moved=excluded.moved,doing=excluded.doing");
            Check(sqlite3_bind_int64(s, 1, head.Id));
            Check(sqlite3_bind_int64(s, 2, (long)column));
            Bind(s, 3, head.Owner);
            Check(sqlite3_bind_double(s, 4, head.ActivityTime()));
            Check(sqlite3_bind_int64(s, 5, waits.ContainsKey(head.Id) ? 1 : 0));
            Check(sqlite3_bind_int64(s, 6, head.EndedBadly() ? 1 : 0));
            var mark = TaskMark.Of(head, fleet.Holds, names, limited: false);
            Check(sqlite3_bind_int64(s, 7, head.IsTerminal ? 0 : 1));
            Check(sqlite3_bind_int64(s, 8, mark.InWork ? 1 : 0));
            Check(sqlite3_bind_int64(s, 9, mark.Attention ? 1 : 0));
            Check(sqlite3_bind_double(s, 10, head.LastActivity ?? head.Started ?? head.Created));
            bool doing = !head.IsTerminal && head.State == "working" && head.Works == true && !string.IsNullOrWhiteSpace(head.Doing);
            Check(sqlite3_bind_int64(s, 11, doing ? 1 : 0));
            Finish(s);
        }
    }

    private void TrackDependency(string kind, string key, JsonElement? value)
    {
        if (!boardReady || (inTx && txSkipTracking)) return;
        if (kind is "holds" or "outcomes")
        {
            var old = Prepare("SELECT task FROM extra WHERE kind=? AND key=? AND task IS NOT NULL");
            Bind(old, 1, kind);
            Bind(old, 2, key);
            if (sqlite3_step(old) == Row) MarkHeadChanged(sqlite3_column_int64(old, 0));
            sqlite3_reset(old);
            if (value is { } v && v.TryGetProperty("task", out var id)) MarkHeadChanged(id.GetInt64());
        }
        else if (kind == "needs")
        {
            var refs = new HashSet<string> { "N-" + key };
            void AddQuestion(JsonElement row)
            {
                if (row.TryGetProperty("question", out var q) && q.ValueKind == JsonValueKind.Number)
                    refs.Add("Q-" + q.GetInt64().ToString(CultureInfo.InvariantCulture));
            }
            var old = Prepare("SELECT body FROM needs WHERE id=?");
            Bind(old, 1, key);
            if (sqlite3_step(old) == Row)
            {
                using var doc = JsonDocument.Parse(Text(old, 0));
                AddQuestion(doc.RootElement);
            }
            sqlite3_reset(old);
            if (value is { } row) AddQuestion(row);
            foreach (var reference in refs)
            {
                var ids = Prepare("SELECT id FROM tasks WHERE waiting=?1 UNION SELECT id FROM history WHERE waiting=?1");
                Bind(ids, 1, reference);
                int r;
                while ((r = sqlite3_step(ids)) == Row) MarkHeadChanged(sqlite3_column_int64(ids, 0));
                if (r != Done) Check(r);
            }
        }
    }

    internal AgentSlice? SidebarAgent(StoreState state, string agent) => Drawn(() => ReadSidebarAgent(state, agent));

    private AgentSlice? ReadSidebarAgent(StoreState state, string agent)
    {
        lock (gate)
        {
            if (db == 0 || state.Fleet is not { Seq: { } seq } fleet ||
                Cursor is not { } cursor || cursor.Database != fleet.Db || cursor.Seq != seq) return null;
            IndexHistory(state.Ended?.Db == fleet.Db ? state.Ended : null);
            UpdateBoardIndex(fleet);
            if (agentSlices.TryGetValue(agent, out var saved)) return saved;
            MobileTaskHead? First(string clause)
            {
                var q = Prepare("SELECT id FROM board_index WHERE owner=? AND " + clause + " LIMIT 1");
                Bind(q, 1, agent);
                int r = sqlite3_step(q);
                long id = r == Row ? sqlite3_column_int64(q, 0) : 0;
                sqlite3_reset(q);
                if (r != Row && r != Done) Check(r);
                return r == Done ? null : BoardHead(id);
            }
            var heads = new List<MobileTaskHead>();
            if (First("open=1 AND in_work=1 ORDER BY id") is { } working) heads.Add(working);
            if (First("open=1 AND marked=1 ORDER BY id") is { } waiting) heads.Add(waiting);
            // The owner's open tasks from board_counts: a few rows, not a read of each open task.
            var count = Prepare("SELECT coalesce(sum(open),0) FROM board_counts WHERE owner=?");
            Bind(count, 1, agent);
            var result = sqlite3_step(count);
            if (result != Row) Check(result);
            long n = sqlite3_column_int64(count, 0);
            sqlite3_reset(count);
            var newest = First("open=1 ORDER BY moved DESC,id");
            return agentSlices[agent] = new(heads, newest is null ? null : ChatLine.DoingWords(newest.Title, n),
                newest?.LastActivity ?? newest?.Started ?? newest?.Created, First("doing=1 ORDER BY at DESC,id")?.Doing);
        }
    }

    internal BoardWindow? VisibleBoard(StoreState state, string? agent, double? start, int limit, bool expanded) =>
        Drawn(() => ReadBoard(state, agent, start, limit, expanded));

    private BoardWindow? ReadBoard(StoreState state, string? agent, double? start, int limit, bool expanded)
    {
        lock (gate)
        {
            if (db == 0 || state.Fleet is not { Seq: { } seq } fleet ||
                Cursor is not { } cursor || cursor.Database != fleet.Db || cursor.Seq != seq) return null;
            IndexHistory(state.Ended?.Db == fleet.Db ? state.Ended : null);
            UpdateBoardIndex(fleet);
            var selection = new PageKey(agent, start, limit, expanded);
            if (lastBoard is { } held && held.Key == selection) return held.Window;
            var columns = new Dictionary<ActivityColumn, IReadOnlyList<MobileTaskHead>>();
            var counts = new Dictionary<ActivityColumn, int>();
            var filter = " FROM board_index WHERE lane=?1" + (agent is null ? "" : " AND owner=?2");
            nint Query(string sql, ActivityColumn lane)
            {
                var s = Prepare(sql);
                Check(sqlite3_bind_int64(s, 1, (long)lane));
                if (agent is not null) Bind(s, 2, agent);
                if (start is { } after && sql.Contains("?3", StringComparison.Ordinal)) Check(sqlite3_bind_double(s, 3, after));
                return s;
            }
            // A board of every task, or of one owner, reads its counts from board_counts: a few rows, whatever the history.
            // A board of one period counts two ranges of the lane's index and adds them: the tasks that need the owner,
            // and the others since the period's start. One test of "attention=1 OR at>=?3" would read the whole lane,
            // and the Ended lane holds the whole history.
            var counted = start is null
                ? "SELECT coalesce(sum(n),0),coalesce(sum(bad),0) FROM board_counts WHERE lane=?1" + (agent is null ? "" : " AND owner=?2")
                : "SELECT coalesce(sum(c),0),coalesce(sum(b),0) FROM (SELECT count(*) c,sum(bad) b" + filter + " AND attention=1" +
                  " UNION ALL SELECT count(*),sum(bad)" + filter + " AND attention=0 AND at>=?3)";
            int endedRest = 0;
            foreach (var lane in Enum.GetValues<ActivityColumn>())
            {
                var summary = Query(counted, lane);
                int r = sqlite3_step(summary);
                if (r != Row) Check(r);
                int count = counts[lane] = (int)sqlite3_column_int64(summary, 0);
                if (lane == ActivityColumn.Done) endedRest = count - (int)sqlite3_column_int64(summary, 1);
                sqlite3_reset(summary);
                // Failed results always show in Ended (the partial indexes board_failed and board_owner_failed read them
                // alone). Opening its existing disclosure asks for that period's groups.
                string failedOnly = lane == ActivityColumn.Done && !expanded ? " AND bad=1" : "";
                int most = lane == ActivityColumn.Done ? int.MaxValue : limit;
                var page = new List<MobileTaskHead>();
                // In the index's order: a board of one period reads the tasks that need the owner, then the others since
                // the period's start, each an ordered range of the index, not the whole lane.
                foreach (var range in start is null
                             ? new[] { " ORDER BY attention DESC,at DESC,id DESC LIMIT ?4" }
                             : new[] { " AND attention=1 ORDER BY at DESC,id DESC LIMIT ?4", " AND attention=0 AND at>=?3 ORDER BY at DESC,id DESC LIMIT ?4" })
                {
                    if (page.Count >= most) break;
                    var ids = Query("SELECT id" + filter + failedOnly + range, lane);
                    Check(sqlite3_bind_int64(ids, 4, most - page.Count));
                    while ((r = sqlite3_step(ids)) == Row)
                        if (BoardHead(sqlite3_column_int64(ids, 0)) is { } head) page.Add(head);
                    if (r != Done) Check(r);
                }
                columns[lane] = page;
            }
            var owners = new List<string>();
            // The owners in order, by a skip scan of board_owner: one search for each owner, not a read of each task.
            var names = Prepare("WITH RECURSIVE o(owner) AS (SELECT min(owner) FROM board_index UNION ALL " +
                                "SELECT (SELECT min(owner) FROM board_index WHERE owner>o.owner) FROM o WHERE o.owner IS NOT NULL) " +
                                "SELECT owner FROM o WHERE owner IS NOT NULL ORDER BY owner");
            int step;
            while ((step = sqlite3_step(names)) == Row) owners.Add(Text(names, 0));
            if (step != Done) Check(step);
            var context = fleet with { Tasks = WithChildren(columns[ActivityColumn.Waiting]), Recent = [] };
            var window = new BoardWindow(columns, counts, owners, endedRest, Activity.OwnerWaits(context), Activity.SubtaskWaits(context));
            lastBoard = (selection, window);
            return window;
        }
    }

    /// <summary>**SQLite's work since the last call**: the steps of its virtual machine in each statement that this store
    /// prepared (SQLITE_STMTSTATUS_VM_STEP, each counter set back to 0), and the rows that its writes changed so far,
    /// the triggers' writes included (sqlite3_total_changes). A read of a whole lane or of a whole chat shows as tens of
    /// thousands of steps on every machine, where a time shows it only as a few milliseconds (a test reads this around a
    /// write, a draw or a read).</summary>
    internal (long Steps, long Changes) Work()
    {
        lock (gate)
        {
            long steps = 0;
            foreach (var s in statements.Values) steps += sqlite3_stmt_status(s, 4, 1);
            return (steps, sqlite3_total_changes(db));
        }
    }

    /// <summary>The board's counts as board_counts keeps them, and as a full count of board_index gives them: one line
    /// "lane owner tasks bad open" for each lane and owner that has a task (a test holds the two equal).</summary>
    internal (string Kept, string Counted) BoardCounts()
    {
        lock (gate)
        {
            string Lines(string sql)
            {
                var s = Prepare(sql);
                var lines = new List<string>();
                int r;
                while ((r = sqlite3_step(s)) == Row)
                    lines.Add(string.Create(CultureInfo.InvariantCulture,
                        $"{sqlite3_column_int64(s, 0)} {Text(s, 1)} {sqlite3_column_int64(s, 2)} {sqlite3_column_int64(s, 3)} {sqlite3_column_int64(s, 4)}"));
                if (r != Done) Check(r);
                return string.Join('\n', lines);
            }
            return (Lines("SELECT lane,owner,n,bad,open FROM board_counts WHERE n<>0 OR bad<>0 OR open<>0 ORDER BY lane,owner"),
                    Lines("SELECT lane,owner,count(*),coalesce(sum(bad),0),coalesce(sum(open),0) FROM board_index GROUP BY lane,owner ORDER BY lane,owner"));
        }
    }
}
