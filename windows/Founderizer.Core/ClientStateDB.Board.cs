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

    private void TrackTask(string key, long? parent, string table)
    {
        if (!boardReady) return;
        long id = long.Parse(key, CultureInfo.InvariantCulture);
        changedHeads.Add(id);
        if (parent is { } above) changedHeads.Add(above);
        var s = Prepare($"SELECT parent FROM {table} WHERE id=? AND parent IS NOT NULL");
        Check(sqlite3_bind_int64(s, 1, id));
        if (sqlite3_step(s) == Row) changedHeads.Add(sqlite3_column_int64(s, 0));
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

    private void UpdateBoardIndex(MobileSnapshot fleet)
    {
        if (boardReady && changedHeads.Count == 0 && ReferenceEquals(boardSnapshot, fleet)) return;
        var agents = fleet.Agents.Select(a => new AgentRules(a.Name, a.Role, a.Can?.Contains("shell") == true, a.Limit is not null)).ToArray();
        var features = (fleet.Offers(TaskLimit.Feature), fleet.Offers(TaskOutcome.RoutedFeature));
        if (boardFeatures != features || !boardAgents.SequenceEqual(agents)) boardReady = false;
        boardSnapshot = fleet;
        if (boardReady && changedHeads.Count == 0) return;
        Exec("BEGIN IMMEDIATE");
        try
        {
            if (!boardReady)
            {
                Exec("DELETE FROM board_index");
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
            lastBoard = null;
            agentSlices.Clear();
            changedHeads.Clear();
            boardAgents = agents;
            boardFeatures = features;
            boardReady = true;
        }
        catch { Exec("ROLLBACK"); boardReady = false; throw; }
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
            var s = Prepare("INSERT OR REPLACE INTO board_index VALUES(?,?,?,?,?,?,?,?,?,?,?)");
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
        if (!boardReady) return;
        if (kind is "holds" or "outcomes")
        {
            var old = Prepare("SELECT task FROM extra WHERE kind=? AND key=? AND task IS NOT NULL");
            Bind(old, 1, kind);
            Bind(old, 2, key);
            if (sqlite3_step(old) == Row) changedHeads.Add(sqlite3_column_int64(old, 0));
            sqlite3_reset(old);
            if (value is { } v && v.TryGetProperty("task", out var id)) changedHeads.Add(id.GetInt64());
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
                while ((r = sqlite3_step(ids)) == Row) changedHeads.Add(sqlite3_column_int64(ids, 0));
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
            var count = Prepare("SELECT count(*) FROM board_index WHERE owner=? AND open=1");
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
            var filter = " FROM board_index WHERE lane=?1" + (agent is null ? "" : " AND owner=?2") +
                         (start is null ? "" : " AND (attention=1 OR at>=?3)");
            nint Query(string sql, ActivityColumn lane)
            {
                var s = Prepare(sql);
                Check(sqlite3_bind_int64(s, 1, (long)lane));
                if (agent is not null) Bind(s, 2, agent);
                if (start is { } after) Check(sqlite3_bind_double(s, 3, after));
                return s;
            }
            int endedRest = 0;
            foreach (var lane in Enum.GetValues<ActivityColumn>())
            {
                var summary = Query("SELECT count(*),coalesce(sum(bad),0)" + filter, lane);
                int r = sqlite3_step(summary);
                if (r != Row) Check(r);
                int count = counts[lane] = (int)sqlite3_column_int64(summary, 0);
                if (lane == ActivityColumn.Done) endedRest = count - (int)sqlite3_column_int64(summary, 1);
                sqlite3_reset(summary);
                string failedOnly = lane == ActivityColumn.Done && !expanded ? " AND bad=1" : "";
                var ids = Query("SELECT id" + filter + failedOnly + " ORDER BY attention DESC,at DESC,id DESC LIMIT ?4", lane);
                // Failed results always show in Ended. Opening its existing disclosure asks for that period's groups.
                Check(sqlite3_bind_int64(ids, 4, lane == ActivityColumn.Done ? int.MaxValue : limit));
                var page = new List<MobileTaskHead>();
                while ((r = sqlite3_step(ids)) == Row)
                    if (BoardHead(sqlite3_column_int64(ids, 0)) is { } head) page.Add(head);
                if (r != Done) Check(r);
                columns[lane] = page;
            }
            var owners = new List<string>();
            var names = Prepare("SELECT DISTINCT owner FROM board_index ORDER BY owner");
            int step;
            while ((step = sqlite3_step(names)) == Row) owners.Add(Text(names, 0));
            if (step != Done) Check(step);
            var context = fleet with { Tasks = WithChildren(columns[ActivityColumn.Waiting]), Recent = [] };
            var window = new BoardWindow(columns, counts, owners, endedRest, Activity.OwnerWaits(context), Activity.SubtaskWaits(context));
            lastBoard = (selection, window);
            return window;
        }
    }
}
