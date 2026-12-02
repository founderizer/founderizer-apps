using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;

namespace Founderizer.Core;

public sealed partial class OwnerStore
{
    private readonly object stateGate = new();
    private ClientStateDB? stateDB;
    // The stream's frames that no read applied yet, in their order: each one is applied, never one in place of another.
    private readonly List<(Uri Hub, byte[] Body)> streamFrames = [];
    private const int FramesHeld = 64;          // more waiting: they go, and the next read takes the changes from the cursor
    // The resync: a whole reading at least this often bounds a silent error of a delta, and a row that only time changes.
    private const double WholeEvery = 600;
    private double lastWholeRead = double.NegativeInfinity;
    private string? windowAgent;
    private readonly HashSet<string> indexedChats = new();
    // The chats that a reset of the same logins left to read again, other than the open one (ReadChangedChats).
    private readonly HashSet<string> chatsAgain = new();
    private int pageEpoch;
    private int windowSize = Screens.EarlierStep;
    private const string StateStreamFeature = "ui_state_stream";

    private string StateFolder(Uri hub) => Path.Combine(settings.Folder, "state-" +
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(hub.AbsoluteUri)))[..32]);

    public void ObservePage(PageKind page) =>
        Update(x => x.Screen == page ? x : x with { Screen = page, SelectedNeed = null, LaneLimit = 60,
                                                    BoardPeriod = ActivityPeriod.Week, BoardAgent = null, EndedOpen = false });

    public void ObserveBoard(ActivityPeriod period, string? agent, int limit, bool endedOpen) =>
        Update(x => x.BoardPeriod == period && x.BoardAgent == agent && x.LaneLimit == limit && x.EndedOpen == endedOpen
            ? x : x with { BoardPeriod = period, BoardAgent = agent, LaneLimit = limit, EndedOpen = endedOpen });

    public void ObserveNeeds(long? chosen, int limit) =>
        Update(x => x.SelectedNeed == chosen && x.LaneLimit == limit ? x : x with { SelectedNeed = chosen, LaneLimit = limit });

    private void CloseStateDB()
    {
        lock (stateGate)
        {
            stateDB?.Dispose();
            stateDB = null;
            streamFrames.Clear();
            indexedChats.Clear();
            chatsAgain.Clear();
        }
    }

    private bool HoldsIndexedChat(string agent)
    {
        lock (stateGate) return indexedChats.Contains(agent);
    }

    /// <summary>The chat follows the cursor, and its page is still to read in this cache (at its first read, or after a
    /// reset): the read reads it again after the reading.</summary>
    private bool ReadsChatAgain(string agent)
    {
        lock (stateGate) return stateDB is not null && !indexedChats.Contains(agent);
    }

    private bool ChatAgain(string agent)
    {
        lock (stateGate) return chatsAgain.Contains(agent);
    }

    /// <summary>A reset under new logins, or under no `mask`: the file's chat rows went, and every copy outside it goes
    /// (the chats, the task pages, their records and chats.json), since it can hold text that the hub masks now.</summary>
    private void ResetCursorPages()
    {
        chatsCancel?.Cancel();
        lock (stateGate)
        {
            indexedChats.Clear();
            chatsAgain.Clear();
            chatCursor.Clear();
            Interlocked.Increment(ref pageEpoch);
        }
        chatsReadAt.Clear();
        taskCursor.Clear();
        lock (timelines) timelines.Clear();
        Remove("chats.json");
        Update(x => x with
        {
            Chats = ImmutableDictionary<string, ChatPageState>.Empty,
            TaskPages = ImmutableDictionary<long, TaskPageState>.Empty,
        });
    }

    /// <summary>A reset under the same logins (the resync, a gap past the journal, a file that opens in a running store):
    /// the frames and the changes that it came in place of can have changed a chat, and a file that opens holds none of
    /// what the store read with no file, so each chat that the store holds reads its last page again, the open one in
    /// this read and the others one after another (ReadChangedChats), as at the iPhone's resync. What the window shows
    /// stays: the chats, which each page joins, the task pages and their records, which read on from their cursors. The
    /// cursors and the epoch move together under the lock that a chat read takes for both (ReadChatAsync), so a page
    /// asked for before is not stored, and none after is asked for from an old cursor. With no file, no page goes into one
    /// (RememberChatWindow), so no chat waits to be read again at every pass.</summary>
    private void ReadPagesAgain()
    {
        var held = State.Chats.Keys;
        lock (stateGate)
        {
            indexedChats.Clear();
            chatsAgain.Clear();
            if (stateDB is not null) chatsAgain.UnionWith(held);
            chatCursor.Clear();
            Interlocked.Increment(ref pageEpoch);
        }
    }

    private void RemoveStateFolder(Uri hub)
    {
        try
        {
            string path = StateFolder(hub);
            foreach (var name in new[] { "state.sqlite-wal", "state.sqlite-shm", "state.sqlite" })
                File.Delete(Path.Combine(path, name));
            Directory.Delete(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private MobileSnapshot RestoreState(Uri hub, MobileSnapshot previous)
    {
        if (previous.Seq is null || !previous.Offers(StateStreamFeature) || previous.LeavesNeedsOut) return previous;
        lock (stateGate)
        {
            try
            {
                stateDB = new ClientStateDB(StateFolder(hub));
                if (stateDB.Cursor is { } cursor && cursor.Database == previous.Db && cursor.Seq >= previous.Seq)
                {
                    lastWholeRead = clock.Uptime;       // the kept file is a reading: the resync counts from it
                    return stateDB.RestoreMobile().Snapshot;
                }
            }
            catch (Exception e) when (CacheFailure(e)) { }
            CloseStateDB();
            return previous;
        }
    }

    internal static bool CacheFailure(Exception e) => e is IOException or UnauthorizedAccessException or
        DllNotFoundException or EntryPointNotFoundException or JsonException or InvalidOperationException or
        KeyNotFoundException or HubException or InvalidDataException;

    // A scratch disk failure can never prevent the authorized mobile reading from reaching the existing screens.
    // A reset that no file takes (the cache closes, or fails) compares no `mask`, and new logins can come with it: as with
    // no `mask` (Unknown), every copy outside the file goes.
    // Opened: the file opened at this reading in a running store (B5 of R24's round-8 second reader, A4 of the first).
    // The reading comes in place of every change since the file's cursor, or since none for a new file, while the store
    // read chats with no file: so it is a reset. The file's chat rows give way to the next page, as at the resync, under
    // the logins that its `mask` compares; the chats that the window shows go in with each chat's next page (table chats
    // goes), and each held chat reads its page again (ReadPagesAgain). A new file holds no `mask` of before: the logins
    // of the readings that came with no file compare (Logins).
    private (KeptRows Kept, bool Opened) SaveStateSnapshot(Uri hub, SnapshotReading reading)
    {
        var uncompared = reading.ResetsCursor ? KeptRows.Unknown : KeptRows.Kept;
        lock (stateGate)
        {
            lastWholeRead = clock.Uptime;
            if (disposed || State.Hub != hub)
            {
                CloseStateDB();
                return (KeptRows.Kept, false);
            }
            var logins = Logins(reading);
            if (reading.Snapshot.Seq is null || !reading.Snapshot.Offers(StateStreamFeature) || reading.Snapshot.LeavesNeedsOut)
            {
                CloseStateDB();
                return (Worse(uncompared, logins), false);
            }
            bool opened = stateDB is null;
            try
            {
                stateDB ??= new ClientStateDB(StateFolder(hub));
                bool compares = opened && stateDB.Cursor?.Database == reading.Snapshot.Db;
                var kept = stateDB.ApplySnapshot(reading.Body, reset: reading.ResetsCursor || compares, opened: opened);
                // The chat rows went, or give way to the next page: a page that a read asked for before can be older than
                // them, and is read again (RememberChatWindow compares the epoch under this lock).
                if (reading.ResetsCursor || opened || kept != KeptRows.Kept) Interlocked.Increment(ref pageEpoch);
                return (Worse(kept, logins), opened);
            }
            catch (Exception e) when (CacheFailure(e)) { CloseStateDB(); }
            return (Worse(uncompared, logins), false);
        }
    }

    // The `mask` of the last whole reading of its database that the store took, with a file or with none: the logins
    // that the copies outside the file were read under. At a start, the `mask` of the reading that snapshot.json keeps.
    private (string Database, string? Mask)? readingMask;

    /// <summary>A reading's logins against those of the reading before it (<see cref="readingMask"/>): new ones, or none
    /// where there were, take every copy outside the file, as the file's own `mask` does (Validator B's note of R24's
    /// round 8). Also while no file is open (a reading that leaves a need out, a cache that failed) and when a new file
    /// opens, which holds no `mask` of before. A store that saw no `mask` of the database (a hub that sends none, a start
    /// with no reading kept) compares nothing, as before.</summary>
    private KeptRows Logins(SnapshotReading reading)
    {
        if (reading.Snapshot.Seq is null) return KeptRows.Kept;          // a hub with no cursor sends no `mask`
        var (database, mask) = ClientStateDB.SnapshotHead(reading.Body);
        var before = readingMask;
        readingMask = database is { } named ? (named, mask) : null;
        if (before is not { } last || last.Mask is not { } held || last.Database != database) return KeptRows.Kept;
        return mask is null ? KeptRows.Unknown : mask != held ? KeptRows.Masked : KeptRows.Kept;
    }

    private static KeptRows Worse(KeptRows kept, KeptRows logins) => kept != KeptRows.Kept ? kept : logins;

    /// <summary>The next reading on the cursor path: the stream's frames that wait, each in its order, or the changes since
    /// the cursor held. A frame that starts after the cursor (a frame that went, or one before the stream's restart) is
    /// a gap: the changes since the cursor come in its place, and a whole reading only when the hub answers with one.
    /// At least every <see cref="WholeEvery"/> seconds, a whole reading after them, which is a reset: the frames' chat
    /// rows are in the file then, whatever their age, and each chat's page is read again, which each delta's row gives
    /// way to, as at the iPhone's resync (<see cref="ReadPagesAgain"/>).</summary>
    private async Task<SnapshotReading?> StateReadingAsync(Uri hub, MobileSnapshot? previous, string? database, string? tag)
    {
        ClientStateDB? cache;
        StateCursor? cursor;
        var pending = new Queue<byte[]>();
        bool resync;
        lock (stateGate)
        {
            cache = stateDB;
            cursor = cache?.Cursor;
            foreach (var frame in streamFrames)
                if (frame.Hub == hub) pending.Enqueue(frame.Body);
            streamFrames.Clear();
            resync = clock.Uptime - lastWholeRead >= WholeEvery;
        }
        if (previous is null || cache is null || cursor is null || previous.Db != cursor.Database || previous.Seq != cursor.Seq)
            return await client.SnapshotAsync(hub, key, database, tag);

        // The chats' windows after the frames that went into the file, also on a whole reading after them: the window
        // shows what the file holds from the reading on, a row that a frame took out too.
        var chats = new Dictionary<string, ValueList<MobileChatItem>>();
        SnapshotReading? WithWindows(SnapshotReading? reading) =>
            reading is null || chats.Count == 0 ? reading : reading with { ChatWindows = chats };
        try
        {
            bool asked = pending.Count == 0;
            if (asked) pending.Enqueue(await client.StateDeltaAsync(hub, key, cursor, CancellationToken.None));
            MobileSnapshot? next = previous;
            var tasks = new HashSet<long>();
            bool applied = false;
            while (pending.TryDequeue(out var packet))
            {
                using var document = JsonDocument.Parse(packet);
                var delta = document.RootElement;
                if (delta.TryGetProperty("schema_version", out _))
                {
                    if (!delta.TryGetProperty("recent", out _) || !delta.TryGetProperty("seq", out _))
                        return WithWindows(await ReadFreshMobileAsync(hub));
                    return WithWindows(new SnapshotReading(HubDecode.Snapshot(packet), null, packet) { ResetsCursor = true });
                }
                StateCursor? gap = null;
                lock (stateGate)
                {
                    if (disposed || stateDB != cache || State.Hub != hub) return null;
                    var held = cache.Cursor ?? throw new InvalidDataException("Missing state cursor.");
                    if (delta.GetProperty("db").GetString() == held.Database && delta.GetProperty("seq").GetInt64() <= held.Seq &&
                        !delta.GetProperty("reset").GetBoolean()) continue;       // a replay, or a frame that only wakes
                    if (delta.GetProperty("since").GetInt64() > held.Seq) gap = held;
                    else
                    {
                        if (next is not null)
                        {
                            next = MobilePatch(next, delta);
                            if (next?.TaskChanges is { } changed) tasks.UnionWith(changed.Tasks);
                        }
                        cache.ApplyDelta(delta);
                        if (ChangedChatWindows(State, cache, delta) is { } windows)
                            foreach (var (agent, items) in windows) chats[agent] = items;
                        applied = true;
                    }
                }
                if (gap is null) continue;
                if (asked) throw new InvalidDataException("The changes since the cursor do not start at it.");
                asked = true;
                pending.Clear();
                pending.Enqueue(await client.StateDeltaAsync(hub, key, gap, CancellationToken.None));
            }
            if (resync) return WithWindows(await ReadFreshMobileAsync(hub));
            if (!applied) return null;
            lock (stateGate)
            {
                if (disposed || stateDB != cache || State.Hub != hub) return null;
                var reading = next is null ? cache.RestoreMobile()
                    : new SnapshotReading(next with { TaskChanges = (new WeakReference<MobileSnapshot>(previous), tasks) }, null, []);
                return reading with { Body = [], ChatWindows = chats.Count == 0 ? null : chats };
            }
        }
        catch (Exception e) when (e is IOException or JsonException or InvalidDataException or KeyNotFoundException or
                                      InvalidOperationException or FormatException or HubException { Status: 404 })
        {
            // A cursor read that is no delta from the cursor, a hub rollback or a corrupt file must rebase the
            // projection and cursor together. A 401/403 does not reach this path: it keeps the normal key/refusal handling.
            return WithWindows(await ReadFreshMobileAsync(hub));
        }
    }

    private async Task<SnapshotReading?> ReadFreshMobileAsync(Uri hub)
    {
        var reading = await client.SnapshotAsync(hub, key, null, null);
        return reading is null ? null : reading with { ResetsCursor = true };
    }

    private static T Decode<T>(JsonElement v, JsonTypeInfo<T> type) where T : class =>
        v.Deserialize(type) ?? throw new JsonException();

    // Open tasks and open needs are immutable sorted lists. Changing one head retains the other branches of the list.
    private static IReadOnlyList<T> ReplaceHead<T>(IReadOnlyList<T> rows, long key, T? value, Func<T, long> id) where T : class
    {
        var list = rows as ImmutableList<T> ?? rows.OrderBy(id).ToImmutableList();
        int lo = 0, hi = list.Count;
        while (lo < hi)
        {
            int mid = lo + (hi - lo) / 2;
            if (id(list[mid]) < key) lo = mid + 1;
            else hi = mid;
        }
        if (lo < list.Count && id(list[lo]) == key)
            return value is null ? list.RemoveAt(lo) : list.SetItem(lo, value);
        return value is null ? list : list.Insert(lo, value);
    }

    // A delta that starts at or before the reading's sequence and ends after it: its heads are current values.
    private static MobileSnapshot? MobilePatch(MobileSnapshot previous, JsonElement delta)
    {
        if (delta.GetProperty("db").GetString() != previous.Db || delta.GetProperty("since").GetInt64() > previous.Seq ||
            delta.GetProperty("seq").GetInt64() <= previous.Seq || delta.GetProperty("reset").GetBoolean())
            throw new InvalidDataException("Stale mobile cursor.");

        var next = previous with
        {
            Seq = delta.GetProperty("seq").GetInt64(), Time = delta.GetProperty("time").GetDouble(),
            Token = delta.GetProperty("token").GetString(),
        };
        bool rebuild = false;
        var taskChanges = new HashSet<long>();
        foreach (var section in new[] { "changes", "tombstones" })
        {
            foreach (var item in delta.GetProperty(section).EnumerateArray())
            {
                var kind = item.GetProperty("kind").GetString();
                if (kind == "header") { rebuild = true; continue; }
                if (kind is not ("tasks" or "needs" or "holds" or "outcomes")) continue;
                long id = long.Parse(item.GetProperty("key").GetString()!, CultureInfo.InvariantCulture);
                var value = section == "changes" ? item.GetProperty("value") : default;
                if (kind == "tasks")
                {
                    taskChanges.Add(id);
                    var head = section == "changes" ? Decode(value, CoreJson.Default.MobileTaskHead) : null;
                    next = next with { Tasks = ReplaceHead(next.Tasks, id, head?.IsTerminal == true ? null : head, x => x.Id) };
                }
                else if (kind == "holds")
                {
                    var hold = section == "changes" ? Decode(value, CoreJson.Default.TaskHold) : null;
                    next = next with { Holds = ReplaceHead(next.Holds, id, hold, x => x.Id) };
                }
                else if (kind == "outcomes")
                {
                    var outcome = section == "changes" ? Decode(value, CoreJson.Default.TaskOutcome) : null;
                    next = next with { Outcomes = ReplaceHead(next.Outcomes, id, outcome, x => x.Id) };
                }
                else
                {
                    var need = section == "changes" ? Decode(value, CoreJson.Default.OwnerNeed) : null;
                    if (need is not null && !HubDecode.SecretIsObject(need)) throw new JsonException();
                    next = next with { Needs = ReplaceHead(next.Needs, id, need is { IsOpen: false } ? null : need, x => x.Id) };
                }
            }
        }
        if (delta.TryGetProperty("recent", out var recent))
            next = next with { Recent = recent.EnumerateArray().Select(v => Decode(v, CoreJson.Default.MobileTaskHead)).ToList() };
        if (delta.TryGetProperty("recent_patch", out var patch))
            next = next with { Recent = ClientStateDB.OrderedPatch(next.Recent, patch, t => t.Id, CoreJson.Default.MobileTaskHead) };
        if (delta.TryGetProperty("ended_mark", out var mark)) next = next with { EndedMark = mark.GetString() };
        if (delta.TryGetProperty("mobile_counts", out var counts)) next = next with { Counts = Decode(counts, CoreJson.Default.MobileCounts) };
        if (delta.TryGetProperty("answered_needs", out var answered))
        {
            var rows = answered.EnumerateArray().Select(v => Decode(v, CoreJson.Default.OwnerNeed)).ToList();
            if (rows.Any(n => !HubDecode.SecretIsObject(n))) throw new JsonException();
            next = next with { AnsweredNeeds = rows };
        }
        if (delta.TryGetProperty("answered_patch", out var answeredPatch))
        {
            var rows = ClientStateDB.OrderedPatch(next.AnsweredNeeds ?? [], answeredPatch, n => n.Id, CoreJson.Default.OwnerNeed);
            if (rows.Any(n => !HubDecode.SecretIsObject(n))) throw new JsonException();
            next = next with { AnsweredNeeds = rows };
        }
        if (delta.TryGetProperty("mobile_agents", out var agents))
        {
            var replacements = agents.EnumerateArray().Select(v => Decode(v, CoreJson.Default.MobileAgent)).ToDictionary(a => a.Name);
            if (replacements.Count != 0)
                next = next with { Agents = next.Agents.Select(a => replacements.Remove(a.Name, out var updated) ? updated : a)
                                                   .Concat(replacements.Values).ToList() };
        }
        if (!ReferenceEquals(next.Recent, previous.Recent))
        {
            var changed = new HashSet<long>();
            StoreChange.Differ(previous.Recent, next.Recent, t => t.Id, changed);
            taskChanges.UnionWith(changed);
        }
        return rebuild ? null : next with { TaskChanges = (new WeakReference<MobileSnapshot>(previous), taskChanges) };
    }

    private int WindowLimit(string agent)
    {
        int visible = agent == windowAgent ? windowSize : Screens.EarlierStep;
        return visible < int.MaxValue ? visible + 1 : visible; // one older row keeps the existing Earlier action visible
    }

    /// <summary>The existing Earlier messages action expands one conversation's disk-backed window.</summary>
    public void ShowChatItems(string agent, int shown)
    {
        ValueList<MobileChatItem> items;
        StateCursor cursor;
        lock (stateGate)
        {
            windowAgent = agent;
            windowSize = Math.Max(1, shown);
            if (stateDB is null || stateDB.Cursor is not { } current) return;
            cursor = current;
            items = ValueList.Of(stateDB.ReadChatWindow(agent, WindowLimit(agent)));
        }
        Update(x => x.Fleet?.Db == cursor.Database && x.OpenChat == agent && x.Chats.TryGetValue(agent, out var page)
            ? x with { Chats = x.Chats.SetItem(agent, page with { Items = items }) } : x);
    }

    private IReadOnlyDictionary<string, ValueList<MobileChatItem>>? ChangedChatWindows(
        StoreState state, ClientStateDB cache, JsonElement delta)
    {
        var agents = new HashSet<string>();
        var removed = new HashSet<string>();
        foreach (var section in new[] { "changes", "tombstones" })
        {
            foreach (var item in delta.GetProperty(section).EnumerateArray())
            {
                string? kind = item.GetProperty("kind").GetString();
                if (kind is not ("messages" or "reports")) continue;
                bool message = kind == "messages";
                removed.Add((message ? "message-" : "report-") + item.GetProperty("key").GetString());
                if (section == "changes")
                    agents.Add(item.GetProperty("value").GetProperty(message ? "recipient" : "agent").GetString() ?? "manager");
            }
        }
        if (removed.Count == 0) return null;
        return state.Chats.Where(p => agents.Contains(p.Key) || p.Value.Items.Any(i => removed.Contains(i.Id)))
            .ToDictionary(p => p.Key, p =>
            {
                // A chat that the store held when the file opened, whose page the file has not taken yet: the file holds
                // only the deltas' rows of it, and a window of them alone would put its earlier items off the screen
                // (B5 of R24's round 8). The window's items go in first, less the rows that this delta names (a row that
                // it removed stays out), and the file holds the chat from then on.
                if (!cache.TookChat(p.Key))
                    cache.RememberChat(p.Key, p.Value.Items.Where(i => !removed.Contains(i.Id)).ToList(), []);
                return ValueList.Of(cache.ReadChatWindow(p.Key, WindowLimit(p.Key)));
            });
    }

    private static ImmutableDictionary<string, ChatPageState> ApplyChatWindows(StoreState state,
        IReadOnlyDictionary<string, ValueList<MobileChatItem>>? updates)
    {
        var chats = state.Chats;
        if (updates is null) return chats;
        foreach (var (agent, items) in updates)
            if (chats.TryGetValue(agent, out var page)) chats = chats.SetItem(agent, page with { Items = items });
        return chats;
    }

    private List<MobileChatItem>? RememberChatWindow(Uri requested, string database, string agent, double? since,
        MobileChatPage page, int epoch)
    {
        var state = State;
        lock (stateGate)
        {
            if (epoch != Volatile.Read(ref pageEpoch) || state.Hub != requested || state.Fleet?.Db != database ||
                stateDB?.Cursor?.Database != database) return null;
            // What the window showed goes in with the first page that the file takes of the chat (chats.json at a start,
            // or the pages that the store read while no file was open: the file that opens then takes them, with each
            // chat's last page, SaveStateSnapshot); thereafter the file holds the prefix itself (RememberChat).
            stateDB.RememberChat(agent, state.Items(agent), page.Items, first: since is null);
            indexedChats.Add(agent);
            chatsAgain.Remove(agent);
            return stateDB.ReadChatWindow(agent, WindowLimit(agent));
        }
    }

    /// <summary>The stream of a hub that offers ui_state_stream. Each frame waits in <see cref="streamFrames"/>, and a wake
    /// (<see cref="Woke"/>: at most one read in two seconds) applies all that wait. When it ends by itself (the hub dropped
    /// the feature, or the cursor of another generation), the next read starts the wait that fits (Follow).</summary>
    private async Task WatchStateAsync((Uri Hub, string Database, int Id) watching, StateCursor from, CancellationToken cancel)
    {
        // A stream that ends with no frame (a 401 of a key that went, a 503 of a full hub, a close) is asked for again
        // after 2 seconds, then 4, up to 30, as the Mac's watchStream does; a frame starts the pauses again.
        int pause = 2;
        try
        {
            while (!cancel.IsCancellationRequested && watched == watching)
            {
                try
                {
                    await foreach (var packet in client.StateStreamAsync(watching.Hub, key, from, cancel))
                    {
                        lock (stateGate)
                        {
                            if (cancel.IsCancellationRequested || watched != watching || stateDB is null) return;
                            if (streamFrames.Count >= FramesHeld) streamFrames.Clear();
                            streamFrames.Add((watching.Hub, packet));
                        }
                        pause = 2;
                        Woke();
                    }
                }
                catch (OperationCanceledException) when (cancel.IsCancellationRequested) { return; }
                catch (Exception e) when (e is OperationCanceledException or HttpRequestException or IOException or
                                               InvalidDataException or HubException) { }
                if (cancel.IsCancellationRequested || watched != watching) return;
                try { await clock.Delay(TimeSpan.FromSeconds(pause), cancel); }
                catch (OperationCanceledException) { return; }
                pause = Math.Min(30, pause * 2);
                // Apply what waits, recover through the indexed endpoint, and resume from the cursor that SQLite committed.
                await RefreshAsync();
                lock (stateGate)
                {
                    if (stateDB?.Cursor is not { } next || next.Database != from.Database) return;
                    from = next;
                }
            }
        }
        finally
        {
            if (watched == watching && !cancel.IsCancellationRequested) watched = null;
        }
    }
}
