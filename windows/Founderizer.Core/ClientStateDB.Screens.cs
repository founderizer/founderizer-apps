using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using static Founderizer.Core.StateSqlite;

namespace Founderizer.Core;

public sealed partial class ClientStateDB
{
    private IReadOnlyList<MobileTaskHead>? needTasks;
    private EndedReading? indexedHistory;
    private bool historyLoaded;

    private void ForgetSlices() => needTasks = null;

    /// <summary>A page draw reads through this (the board, the Needs-you lane, the sidebar), on the window's queue, where
    /// an exception ends the app. A full disk or a damaged file gives null, and the screen draws from the reading in
    /// memory, as it does with no file; the next draw tries the file again.</summary>
    private T? Drawn<T>(Func<T?> read) where T : class
    {
        try { return read(); }
        catch (Exception e) when (OwnerStore.CacheFailure(e))
        {
            lock (gate)
                foreach (var s in statements.Values) sqlite3_reset(s);     // no statement that stopped keeps a read open
            return null;
        }
    }

    private void IndexTask(string table, string key, JsonElement v)
    {
        long? parentId = v.TryGetProperty("parent", out var parent) && parent.ValueKind == JsonValueKind.Number ? parent.GetInt64() : null;
        TrackTask(key, parentId, table);
        var s = Prepare($"INSERT OR REPLACE INTO {table}(id,state,body,owner,activity,waiting,parent) VALUES(?,?,?,?,?,?,?)");
        Bind(s, 1, key);
        Bind(s, 2, v.GetProperty("state").GetString()!);
        Bind(s, 3, v.GetRawText());
        Bind(s, 4, v.TryGetProperty("owner", out var owner) ? owner.GetString() ?? "" : "");
        bool Has(string field, out double n)
        {
            n = 0;
            return v.TryGetProperty(field, out var word) && word.ValueKind == JsonValueKind.Number && word.TryGetDouble(out n);
        }
        // ActivityTime: creation for an unstarted task, otherwise last_activity or started.
        double at = Has("started", out var started) ? Has("last_activity", out var last) ? last : started :
            Has("created", out var created) ? created : 0;
        Check(sqlite3_bind_double(s, 5, at));
        if (v.TryGetProperty("waiting_on", out var wait) && wait.ValueKind == JsonValueKind.String) Bind(s, 6, wait.GetString()!);
        if (parentId is { } id) Check(sqlite3_bind_int64(s, 7, id));
        Finish(s);
    }

    private void IndexHistory(EndedReading? history)
    {
        if (historyLoaded && ReferenceEquals(indexedHistory, history)) return;
        var clearBoard = indexedHistory is null || history is null;
        var committed = false;
        HashSet<long>? changed = null;
        Exec("BEGIN IMMEDIATE");
        BeginTxCache(track: !clearBoard);
        try
        {
            var old = indexedHistory?.Tasks.ToDictionary(t => t.Id) ?? [];
            if (clearBoard) Exec("DELETE FROM history");
            foreach (var task in history?.Tasks ?? [])
            {
                if (old.Remove(task.Id, out var prior) && prior == task) continue;
                IndexTask("history", task.Id.ToString(System.Globalization.CultureInfo.InvariantCulture),
                          JsonSerializer.SerializeToElement(task, CoreJson.Default.MobileTaskHead));
            }
            if (history is not null)
                foreach (long id in old.Keys)
                {
                    MarkHeadChanged(id);
                    var s = Prepare("DELETE FROM history WHERE id=?");
                    Check(sqlite3_bind_int64(s, 1, id));
                    Finish(s);
                }
            Exec("COMMIT");
            committed = true;
            changed = txChangedHeads;
        }
        catch
        {
            try { Exec("ROLLBACK"); } catch (System.IO.IOException) { }
            throw;
        }
        finally { EndTxCache(); }
        if (committed)
        {
            if (clearBoard)
            {
                boardReady = false;
                changedHeads.Clear();
            }
            else if (changed is not null && changed.Count > 0)
            {
                changedHeads.UnionWith(changed);
            }
            indexedHistory = history;
            historyLoaded = true;
            ForgetSlices();
        }
    }

    internal sealed record NeedWindow(IReadOnlyList<long> Order, IReadOnlyList<OwnerNeed> Rows);
    private IReadOnlyList<long>? openIds;

    /// <summary>The lane's order and the rows that the page draws. <paramref name="asleep"/>: the open requests that he
    /// set aside for later (owner feature `need_later`), which are not in the lane's order, and whose rows "N later"
    /// lists.</summary>
    internal NeedWindow? VisibleNeeds(StoreState state, IReadOnlySet<long> sent, IReadOnlySet<long> asleep, long? chosen,
                                      IReadOnlyList<long>? oldOrder, int limit) =>
        Drawn(() => ReadNeeds(state, sent, asleep, chosen, oldOrder, limit));

    private NeedWindow? ReadNeeds(StoreState state, IReadOnlySet<long> sent, IReadOnlySet<long> asleep, long? chosen,
                                  IReadOnlyList<long>? oldOrder, int limit)
    {
        lock (gate)
        {
            if (db == 0 || state.Fleet is not { Seq: { } seq } fleet ||
                Cursor is not { } cursor || cursor.Database != fleet.Db || cursor.Seq != seq) return null;
            if (openIds is null)
            {
                var ids = Prepare("SELECT id FROM needs WHERE open=1 ORDER BY id DESC");
                var list = new List<long>();
                int r;
                while ((r = sqlite3_step(ids)) == Row) list.Add(sqlite3_column_int64(ids, 0));
                if (r != Done) Check(r);
                openIds = list;
            }
            var order = sent.Count == 0 && asleep.Count == 0 ? openIds
                : openIds.Where(id => !sent.Contains(id) && !asleep.Contains(id)).ToList();
            var page = order.Take(limit).ToHashSet();
            // The chosen card can be beyond the window. An answer on its way still belongs in the ended section, and a
            // card set aside in the row "N later".
            if (NeedsLane.AtHand(chosen, oldOrder ?? order, order) is { } hand) page.Add(hand);
            page.UnionWith(sent);
            page.UnionWith(asleep);
            var rows = new List<OwnerNeed>();
            foreach (long id in page)
            {
                var q = Prepare("SELECT body FROM needs WHERE id=? AND open=1");
                Check(sqlite3_bind_int64(q, 1, id));
                int r = sqlite3_step(q);
                if (r == Row) rows.Add(JsonSerializer.Deserialize(Text(q, 0), CoreJson.Default.OwnerNeed) ?? throw new JsonException());
                else if (r != Done) Check(r);
                sqlite3_reset(q);
            }
            return new NeedWindow(order, rows);
        }
    }

    // Only heads whose wait, hold or outcome can affect the Needs lane. Keep open tasks in id order so that
    // the names of the waiting agents agree with Activity.NeedWaits on a complete fleet.
    internal IReadOnlyList<MobileTaskHead>? TasksForNeeds(StoreState state) => Drawn(() => ReadTasksForNeeds(state));

    private IReadOnlyList<MobileTaskHead>? ReadTasksForNeeds(StoreState state)
    {
        lock (gate)
        {
            if (db == 0 || state.Fleet is not { Seq: { } seq } fleet ||
                Cursor is not { } cursor || cursor.Database != fleet.Db || cursor.Seq != seq) return null;
            IndexHistory(state.Ended?.Db == fleet.Db ? state.Ended : null);
            if (needTasks is not null) return needTasks;
            const string match = "(waiting IS NOT NULL OR id IN (SELECT task FROM extra WHERE kind IN ('holds','outcomes') AND task IS NOT NULL))";
            var q = Prepare($"SELECT id,body FROM tasks WHERE {match} AND NOT EXISTS " +
                "(SELECT 1 FROM history h WHERE h.id=tasks.id AND tasks.state IN ('completed','failed','rejected','canceled')) " +
                $"UNION ALL SELECT id,body FROM history WHERE {match} AND NOT EXISTS " +
                "(SELECT 1 FROM tasks t WHERE t.id=history.id AND t.state NOT IN ('completed','failed','rejected','canceled')) ORDER BY id");
            var tasks = new List<MobileTaskHead>();
            int result;
            while ((result = sqlite3_step(q)) == Row)
                tasks.Add(JsonSerializer.Deserialize(Text(q, 1), CoreJson.Default.MobileTaskHead) ?? throw new JsonException());
            if (result != Done) Check(result);
            return needTasks = tasks;
        }
    }
}
