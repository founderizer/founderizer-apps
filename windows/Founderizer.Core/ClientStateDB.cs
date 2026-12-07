using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization.Metadata;
using static Founderizer.Core.StateSqlite;

namespace Founderizer.Core;

/// <summary>A committed sequence and the hub database it belongs to.</summary>
public sealed record StateCursor(string Database, long Seq);

/// <summary>What a snapshot did with the rows of its database that it does not carry: the chat rows and the ended
/// heads. <see cref="Kept"/> also for a first snapshot or another database that is no reset (the store forgets that one
/// itself).</summary>
public enum KeptRows
{
    /// <summary>The same database and the same `mask`: the ended heads and the chat rows stay (at a reset, each delta's
    /// row gives way to the next page).</summary>
    Kept,
    /// <summary>The snapshot has no `mask`, or it is a reset that no cursor of its database compares it with, so the rows
    /// and every copy outside the file can hold text that the hub masks now: they went.</summary>
    Unknown,
    /// <summary>The registered logins changed (a new `mask`): the rows went, and so must every copy outside the file.</summary>
    Masked,
}

/// <summary>Disk-backed owner state. A snapshot, or all changes after one cursor, takes one SQLite transaction.</summary>
public sealed partial class ClientStateDB : IDisposable
{
    private const int Row = 100;
    private const int Done = 101;
    private readonly object gate = new();
    private readonly Dictionary<string, nint> statements = new(StringComparer.Ordinal);
    private nint db;
    // A snapshot replaced rows: the write-ahead log still holds their old pages until a checkpoint empties it (Settle).
    private bool unsettled;

    /// <param name="folder">A directory dedicated to the read model, inside the current user's store.</param>
    public ClientStateDB(string folder)
    {
        var path = Path.Combine(folder, "state.sqlite");
        if (OperatingSystem.IsWindows())
        {
            using var user = WindowsIdentity.GetCurrent();
            var acl = new DirectorySecurity();
            acl.SetAccessRuleProtection(true, false);
            acl.AddAccessRule(new FileSystemAccessRule(user.User!, FileSystemRights.FullControl,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
            new DirectoryInfo(folder).Create(acl);
        }
        else
        {
            Directory.CreateDirectory(folder, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            const UnixFileMode mode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            using (new FileStream(path, new FileStreamOptions { Mode = FileMode.OpenOrCreate, Access = FileAccess.ReadWrite,
                       Share = FileShare.ReadWrite, UnixCreateMode = mode })) { }
            File.SetUnixFileMode(path, mode);
        }
        try
        {
            Check(sqlite3_open_v2(path, out db, 2 | 4, 0));
            Exec("""
                PRAGMA busy_timeout=1000;
                PRAGMA secure_delete=ON;
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                CREATE TABLE IF NOT EXISTS meta(singleton INTEGER PRIMARY KEY CHECK(singleton=1), db_id TEXT NOT NULL, seq INTEGER NOT NULL);
                CREATE TABLE IF NOT EXISTS tasks(id INTEGER PRIMARY KEY, state TEXT NOT NULL, body TEXT NOT NULL,owner TEXT NOT NULL,activity REAL NOT NULL,waiting TEXT,parent INTEGER);
                CREATE TABLE IF NOT EXISTS history(id INTEGER PRIMARY KEY,state TEXT NOT NULL,body TEXT NOT NULL,owner TEXT NOT NULL,activity REAL NOT NULL,waiting TEXT,parent INTEGER);
                CREATE INDEX IF NOT EXISTS history_activity ON history(activity);
                CREATE INDEX IF NOT EXISTS history_owner ON history(owner,activity);
                CREATE INDEX IF NOT EXISTS tasks_activity ON tasks(activity);
                CREATE INDEX IF NOT EXISTS tasks_owner ON tasks(owner,activity);
                CREATE INDEX IF NOT EXISTS task_parent ON tasks(parent);
                CREATE INDEX IF NOT EXISTS task_waits ON tasks(waiting) WHERE waiting IS NOT NULL;
                CREATE INDEX IF NOT EXISTS history_waits ON history(waiting) WHERE waiting IS NOT NULL;
                CREATE INDEX IF NOT EXISTS task_board ON tasks(state,id);
                CREATE TABLE IF NOT EXISTS board_index(id INTEGER PRIMARY KEY,lane INTEGER NOT NULL,owner TEXT NOT NULL,at REAL NOT NULL,attention INTEGER NOT NULL,bad INTEGER NOT NULL,open INTEGER NOT NULL,in_work INTEGER NOT NULL,marked INTEGER NOT NULL,moved REAL NOT NULL,doing INTEGER NOT NULL);
                CREATE INDEX IF NOT EXISTS board_lane ON board_index(lane,attention DESC,at DESC,id DESC,bad);
                -- An agent's first working task and first marked one, each by its own partial index: one index of
                -- (owner,in_work,marked,id) read every open task of the owner and sorted them, at each sidebar line.
                DROP INDEX IF EXISTS board_status;
                CREATE INDEX IF NOT EXISTS board_working ON board_index(owner,id) WHERE open=1 AND in_work=1;
                CREATE INDEX IF NOT EXISTS board_marked ON board_index(owner,id) WHERE open=1 AND marked=1;
                CREATE INDEX IF NOT EXISTS board_last ON board_index(owner,moved DESC,id) WHERE open=1;
                CREATE INDEX IF NOT EXISTS board_doing ON board_index(owner,at DESC,id) WHERE doing=1;
                CREATE INDEX IF NOT EXISTS board_owner ON board_index(owner,lane,attention DESC,at DESC,id DESC,bad);
                CREATE INDEX IF NOT EXISTS board_failed ON board_index(lane,attention DESC,at DESC,id DESC) WHERE bad=1;
                CREATE INDEX IF NOT EXISTS board_owner_failed ON board_index(lane,owner,attention DESC,at DESC,id DESC) WHERE bad=1;
                CREATE TABLE IF NOT EXISTS rows(kind TEXT NOT NULL,key TEXT NOT NULL,agent TEXT NOT NULL,created REAL NOT NULL,body TEXT NOT NULL,mobile INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(kind,key)) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS row_chat ON rows(agent,created,kind,key);
                CREATE TABLE IF NOT EXISTS chats(agent TEXT PRIMARY KEY) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS needs(id INTEGER PRIMARY KEY,open INTEGER NOT NULL,body TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS need_list ON needs(open,id);
                CREATE TABLE IF NOT EXISTS agents(name TEXT PRIMARY KEY,body TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS extra(kind TEXT NOT NULL,key TEXT NOT NULL,body TEXT NOT NULL,task INTEGER,PRIMARY KEY(kind,key)) WITHOUT ROWID;
                """);
            // board_counts is a cache that the first draw of each run builds again: each open makes it and its triggers
            // anew, so no older shape of them (a file of an older build) stays to fail a write or a read.
            Exec(NoCountTriggers + "DROP TABLE IF EXISTS board_counts;" + CountsTable + CountTriggers);
        }
        catch { Dispose(); throw; }
    }

    private void Check(int result)
    {
        if (result != 0) throw new IOException(db == 0 ? "SQLite could not open the state file." :
            Marshal.PtrToStringUTF8(sqlite3_errmsg(db)));
    }

    private void Exec(string sql) => Check(sqlite3_exec(db, sql, 0, 0, 0));

    private nint Prepare(string sql)
    {
        ObjectDisposedException.ThrowIf(db == 0, this);
        if (!statements.TryGetValue(sql, out var s))
        {
            Check(sqlite3_prepare_v2(db, sql, -1, out s, 0));
            statements.Add(sql, s);
        }
        // sqlite3_reset also repeats the last step's error. It always resets the statement.
        sqlite3_reset(s);
        Check(sqlite3_clear_bindings(s));
        return s;
    }

    private void Bind(nint s, int index, string value) =>
        Check(sqlite3_bind_text(s, index, value, -1, -1)); // SQLITE_TRANSIENT copies before the pinned string is released

    private void Finish(nint s)
    {
        int result = sqlite3_step(s);
        if (result != Done) Check(result);
    }

    private static string Text(nint s, int col) => Marshal.PtrToStringUTF8(sqlite3_column_text(s, col))!;

    public StateCursor? Cursor
    {
        get
        {
            lock (gate)
            {
                var s = Prepare("SELECT db_id,seq FROM meta WHERE singleton=1");
                try
                {
                    var r = sqlite3_step(s);
                    if (r == Done) return null;
                    if (r != Row) Check(r);
                    return new(Text(s, 0), sqlite3_column_int64(s, 1));
                }
                finally { sqlite3_reset(s); }
            }
        }
    }

    private void Mark(string database, long seq)
    {
        if (database.Length == 0 || seq < 0) throw new InvalidDataException("Invalid state cursor.");
        var s = Prepare("INSERT OR REPLACE INTO meta VALUES(1,?,?)");
        Bind(s, 1, database);
        Check(sqlite3_bind_int64(s, 2, seq));
        Finish(s);
    }

    private string? Header(string field)
    {
        var s = Prepare("SELECT body FROM extra WHERE kind='header' AND key=?");
        Bind(s, 1, field);
        try { return sqlite3_step(s) == Row ? Text(s, 0) : null; }
        finally { sqlite3_reset(s); }
    }

    // Transaction-staged cache invalidations: mutated inside BEGIN..COMMIT and applied to in-memory caches ONLY after
    // SQLite COMMIT succeeds, so a ROLLBACK never poisons cached state (CLI-06).
    private bool inTx;
    private bool txSkipTracking;
    private bool txForgetSlices;
    private bool txClearOpenIds;
    private HashSet<long>? txChangedHeads;

    private void BeginTxCache(bool track)
    {
        inTx = true;
        txSkipTracking = !track;
        txForgetSlices = false;
        txClearOpenIds = false;
        txChangedHeads = track && boardReady ? [] : null;
    }

    private void EndTxCache()
    {
        inTx = false;
        txSkipTracking = false;
        txForgetSlices = false;
        txClearOpenIds = false;
        txChangedHeads = null;
    }

    private void MarkSlicesDirty()
    {
        if (inTx) { if (!txSkipTracking) txForgetSlices = true; }
        else ForgetSlices();
    }

    private void MarkOpenIdsDirty()
    {
        if (inTx) { if (!txSkipTracking) txClearOpenIds = true; }
        else openIds = null;
    }

    private void MarkHeadChanged(long id)
    {
        if (inTx) { if (!txSkipTracking) txChangedHeads?.Add(id); }
        else if (boardReady) changedHeads.Add(id);
    }

    /// <summary>A snapshot of the window. The rows that it does not carry (the chat rows and the ended heads) stay only
    /// while the database and the snapshot's `mask` are the ones that they were read under: a new `mask` means new
    /// registered logins, which the hub masks in every row. secure_delete zeroes what a delete frees, and the checkpoint
    /// after it (<see cref="Settle"/>) takes the old pages out of the write-ahead log, so no earlier text stays on disk.</summary>
    /// <param name="snapshot">The snapshot's JSON as the hub sent it.</param>
    /// <param name="reset">The snapshot comes in place of the changes since the cursor held (a stale cursor, a gap, the
    /// resync): it names none of them, so a chat row that one of them changed would stay as it was, and a page read never
    /// replaces a delta's row. Under the same logins the chat rows stay, the older ones too, which no page gives again,
    /// and each delta's row gives way to the page that the store reads again (mobile 2: a delta's body from before the
    /// reset, <see cref="RememberChat"/>).</param>
    /// <param name="opened">The file opens in a running store, which read chats while no file was open: under the same
    /// logins, each chat takes what the window shows again with its next page (table chats goes).</param>
    // The UTF-8 reader holds at most one row's DOM. A large bootstrap must not allocate a model for each row.
    public KeptRows ApplySnapshot(ReadOnlySpan<byte> snapshot, bool reset = false, bool opened = false)
    {
        var kept = KeptRows.Kept;
        lock (gate)
        {
            ObjectDisposedException.ThrowIf(db == 0, this);
            var resetHistory = false;
            var committed = false;
            Exec("BEGIN IMMEDIATE");
            BeginTxCache(track: false);
            try
            {
                var held = Cursor?.Database;
                var heldMask = Header("mask");
                // The rows that the snapshot does not carry go before its own rows go in: a snapshot can carry chat rows,
                // and a delete after them took them out too.
                var (named, mask) = SnapshotHead(snapshot);
                if (held == named)
                    kept = mask is null ? KeptRows.Unknown : mask != heldMask ? KeptRows.Masked : KeptRows.Kept;
                else if (reset) kept = KeptRows.Unknown;
                if (held != named || kept != KeptRows.Kept)
                {
                    Exec("DELETE FROM history; DELETE FROM rows; DELETE FROM chats;");
                    resetHistory = true;
                }
                else
                {
                    if (reset) Exec("UPDATE rows SET mobile=2 WHERE mobile=0");
                    if (opened) Exec("DELETE FROM chats");
                }
                Exec("DELETE FROM tasks; DELETE FROM needs; DELETE FROM agents; DELETE FROM extra;");
                var reader = new Utf8JsonReader(snapshot);
                if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject) throw new JsonException();
                string? database = null;
                long seq = -1;
                while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
                {
                    string kind = reader.GetString()!;
                    if (!reader.Read()) throw new JsonException();
                    if (kind == "db") database = reader.GetString();
                    else if (kind == "seq") seq = reader.GetInt64();
                    else if (kind is "recent" or "answered_needs")
                    {
                        using var section = JsonDocument.ParseValue(ref reader);
                        MobileSection(kind, section.RootElement);
                    }
                    else if (kind is "changes" or "tombstones") throw new InvalidDataException("A delta is not a snapshot.");
                    else if (kind is "tasks" or "messages" or "reports" or "needs" or "agents" or "holds" or "outcomes"
                             or "notes" or "steers" or "goals" or "permissions" or "responsibilities")
                    {
                        if (reader.TokenType != JsonTokenType.StartArray) throw new JsonException();
                        while (reader.Read() && reader.TokenType != JsonTokenType.EndArray)
                        {
                            using var entry = JsonDocument.ParseValue(ref reader);
                            var value = entry.RootElement;
                            Put(kind, Key(kind, value), value);
                        }
                    }
                    else
                    {
                        using var field = JsonDocument.ParseValue(ref reader);
                        Put("header", kind, field.RootElement);
                    }
                }
                if (reader.TokenType != JsonTokenType.EndObject || reader.Read() || database is null || database != named)
                    throw new JsonException();
                Mark(database, seq);
                Exec("COMMIT");
                committed = true;
            }
            catch
            {
                try { Exec("ROLLBACK"); } catch (IOException) { }
                throw;
            }
            finally { EndTxCache(); }
            if (committed)
            {
                if (resetHistory)
                {
                    indexedHistory = null;
                    historyLoaded = true;
                }
                boardReady = false;
                boardSnapshot = null;
                changedHeads.Clear();
                lastBoard = null;
                agentSlices.Clear();
                openIds = null;
                ForgetSlices();
                unsettled = true;
                Settle();
            }
        }
        return kept;
    }

    /// <summary>The snapshot's `db`, and its `mask` as the header keeps it (its JSON text, null when it has none), read
    /// before <see cref="ApplySnapshot"/> writes a row: each other field is skipped, with no DOM.</summary>
    internal static (string? Database, string? Mask) SnapshotHead(ReadOnlySpan<byte> snapshot)
    {
        var reader = new Utf8JsonReader(snapshot);
        if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject) throw new JsonException();
        string? database = null, mask = null;
        while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
        {
            string kind = reader.GetString()!;
            if (!reader.Read()) throw new JsonException();
            if (kind == "db") database = reader.GetString();
            else if (kind == "mask")
            {
                using var field = JsonDocument.ParseValue(ref reader);
                mask = field.RootElement.GetRawText();
            }
            else reader.Skip();
        }
        return (database, mask is null or "null" ? null : mask);
    }

    /// <summary>Empties the write-ahead log after a snapshot (PRAGMA wal_checkpoint(TRUNCATE)), so the pages of the rows
    /// that it replaced leave the disk. A reader of another process can hold the log, or the disk can fail: then the
    /// next write, or the next call, tries again. It never throws: the snapshot that called it has committed, and what
    /// its caller does with its <see cref="KeptRows"/> (the masked copies outside the file) must still run.</summary>
    public void Settle()
    {
        lock (gate)
        {
            if (!unsettled || db == 0) return;
            nint s = 0;
            try
            {
                s = Prepare("PRAGMA wal_checkpoint(TRUNCATE)");
                int r = sqlite3_step(s);
                if (r != Row) Check(r);
                unsettled = sqlite3_column_int64(s, 0) != 0;   // busy: a reader holds the log
            }
            catch (IOException) { }                             // still unsettled
            finally { if (s != 0) sqlite3_reset(s); }
        }
    }

    public void ApplyDelta(ReadOnlyMemory<byte> packet)
    {
        using var document = JsonDocument.Parse(packet);
        var root = document.RootElement;
        if (root.TryGetProperty("reset", out var reset) && reset.GetBoolean() && !root.TryGetProperty("changes", out _))
            ApplySnapshot(packet.Span, reset: true);
        else ApplyDelta(root);
    }

    internal void ApplyDelta(JsonElement delta)
    {
        lock (gate)
        {
            ObjectDisposedException.ThrowIf(db == 0, this);
            var maskChanged = false;
            var committed = false;
            var forgetSlices = false;
            var clearOpenIds = false;
            HashSet<long>? changed = null;
            Exec("BEGIN IMMEDIATE");
            BeginTxCache(track: true);
            try
            {
                string generation = delta.GetProperty("db").GetString()!;
                long since = delta.GetProperty("since").GetInt64(), seq = delta.GetProperty("seq").GetInt64();
                var current = Cursor;
                // A delta's rows are current values at its seq: one that starts at or before the cursor held applies
                // (a poll and the stream crossed), one that starts after it is a gap.
                if (current is null || delta.GetProperty("reset").GetBoolean() || current.Database != generation ||
                    since < 0 || seq < since || since > current.Seq)
                    throw new InvalidDataException("The state snapshot and delta have different cursors.");
                if (seq > current.Seq)
                {
                    var priorMask = Header("mask");
                    // Process tombstones before changes (matching Swift ClientStateDB.swift) so a key in both stays present.
                    foreach (var item in delta.GetProperty("tombstones").EnumerateArray())
                        Delete(item.GetProperty("kind").GetString()!, item.GetProperty("key").GetString()!);
                    foreach (var item in delta.GetProperty("changes").EnumerateArray())
                        Put(item.GetProperty("kind").GetString()!, item.GetProperty("key").GetString()!, item.GetProperty("value"));
                    foreach (var name in MobileSections)
                        if (delta.TryGetProperty(name, out var section)) MobileSection(name, section);
                    if (Header("mask") != priorMask)
                    {
                        Exec("DELETE FROM history; DELETE FROM rows; DELETE FROM chats;");
                        maskChanged = true;
                    }
                    Mark(generation, seq);
                }
                Exec("COMMIT");
                committed = true;
                forgetSlices = txForgetSlices;
                clearOpenIds = txClearOpenIds;
                changed = txChangedHeads;
            }
            catch
            {
                try { Exec("ROLLBACK"); } catch (IOException) { }
                throw;
            }
            finally { EndTxCache(); }
            if (committed)
            {
                if (maskChanged)
                {
                    indexedHistory = null;
                    historyLoaded = true;
                    boardReady = false;
                    boardSnapshot = null;
                    changedHeads.Clear();
                    lastBoard = null;
                    agentSlices.Clear();
                    openIds = null;
                    ForgetSlices();
                    unsettled = true;
                }
                else
                {
                    if (forgetSlices) ForgetSlices();
                    if (clearOpenIds) openIds = null;
                    if (changed is not null && changed.Count > 0) changedHeads.UnionWith(changed);
                }
                Settle();
            }
        }
    }

    private static readonly string[] MobileSections =
        ["time", "token", "mobile_agents", "mobile_counts", "ended_mark", "recent", "answered_needs", "recent_patch", "answered_patch",
         "asks", "asked"];

    private void MobileSection(string name, JsonElement value)
    {
        if (name is "recent_patch" or "answered_patch")
        {
            string array = name == "recent_patch" ? "recent" : "answered_needs";
            var s = Prepare("SELECT body FROM extra WHERE kind='header' AND key=?");
            Bind(s, 1, array);
            if (sqlite3_step(s) != Row) throw new InvalidDataException("Missing the previous mobile list.");
            var prior = Text(s, 0);
            sqlite3_reset(s);
            if (array == "recent")
            {
                var old = JsonSerializer.Deserialize(prior, CoreJson.Default.MobileTaskHeadArray) ?? [];
                var rows = OrderedPatch(old, value, t => t.Id, CoreJson.Default.MobileTaskHead);
                MobileSection(array, JsonSerializer.SerializeToElement(rows, CoreJson.Default.MobileTaskHeadArray));
            }
            else
            {
                var old = JsonSerializer.Deserialize(prior, CoreJson.Default.OwnerNeedArray) ?? [];
                var rows = OrderedPatch(old, value, n => n.Id, CoreJson.Default.OwnerNeed);
                MobileSection(array, JsonSerializer.SerializeToElement(rows, CoreJson.Default.OwnerNeedArray));
            }
            return;
        }
        if (name == "mobile_agents")
        {
            foreach (var agent in value.EnumerateArray()) Put("agents", Key("agents", agent), agent);
            return;
        }
        if (name is "recent" or "answered_needs")
        {
            var kind = name == "recent" ? "tasks" : "needs";
            var keys = value.EnumerateArray().Select(row => Key(kind, row)).ToHashSet();
            var old = Prepare("SELECT body FROM extra WHERE kind='header' AND key=?");
            Bind(old, 1, name);
            if (sqlite3_step(old) == Row)
            {
                using var previous = JsonDocument.Parse(Text(old, 0));
                var missing = previous.RootElement.EnumerateArray().Select(row => Key(kind, row)).Where(key => !keys.Contains(key)).ToArray();
                sqlite3_reset(old);
                foreach (var key in missing)
                {
                    var q = Prepare(kind == "tasks" ? "SELECT 1 FROM tasks WHERE id=? AND state IN ('completed','failed','rejected','canceled')"
                                                    : "SELECT 1 FROM needs WHERE id=? AND open=0");
                    Bind(q, 1, key);
                    bool archived = sqlite3_step(q) == Row;
                    sqlite3_reset(q);
                    if (archived) Delete(kind, key);
                }
            }
            foreach (var row in value.EnumerateArray()) Put(kind, Key(kind, row), row);
        }
        Put("header", name == "mobile_counts" ? "counts" : name, value);
    }

    internal static T[] OrderedPatch<T>(IReadOnlyList<T> previous, JsonElement patch, Func<T, long> id,
                                         JsonTypeInfo<T> type) where T : class
    {
        var kept = previous.ToDictionary(id);
        foreach (var row in patch.GetProperty("rows").EnumerateArray())
        {
            var entry = row.Deserialize(type) ?? throw new JsonException();
            kept[id(entry)] = entry;
        }
        return patch.GetProperty("order").EnumerateArray().Select(key =>
            kept.Remove(key.GetInt64(), out var entry) ? entry : throw new InvalidDataException("Missing mobile list entry.")).ToArray();
    }

    // Only on a cold start or to recover a mobile projection the typed patch could not decode. A normal delta
    // replaces the touched heads in the store's immutable lists. History stays in the database on both paths.
    internal SnapshotReading RestoreMobile()
    {
        lock (gate)
        {
            Exec("BEGIN");
            try
            {
                var cursor = Cursor ?? throw new InvalidDataException("Missing state cursor.");
                using var buffer = new MemoryStream();
                using (var json = new Utf8JsonWriter(buffer))
                {
                    json.WriteStartObject();
                    json.WriteString("db", cursor.Database);
                    json.WriteNumber("seq", cursor.Seq);
                    var fields = Prepare("SELECT key,body FROM extra WHERE kind='header'");
                    int result;
                    while ((result = sqlite3_step(fields)) == Row)
                    {
                        json.WritePropertyName(Text(fields, 0));
                        json.WriteRawValue(Text(fields, 1), skipInputValidation: true);
                    }
                    if (result != Done) Check(result);
                    WriteList(json, "tasks", "SELECT body FROM tasks WHERE state NOT IN ('completed','failed','rejected','canceled') ORDER BY id");
                    WriteList(json, "needs", "SELECT body FROM needs WHERE open=1 ORDER BY id");
                    WriteList(json, "holds", "SELECT body FROM extra WHERE kind='holds' ORDER BY CAST(key AS INTEGER)");
                    WriteList(json, "outcomes", "SELECT body FROM extra WHERE kind='outcomes' ORDER BY CAST(key AS INTEGER)");
                    WriteList(json, "agents", "SELECT body FROM agents ORDER BY rowid");
                    json.WriteEndObject();
                }
                var bytes = buffer.ToArray();
                var reading = new SnapshotReading(HubDecode.Snapshot(bytes), null, bytes);
                Exec("COMMIT");
                return reading;
            }
            catch { Exec("ROLLBACK"); throw; }
        }
    }

    private void WriteList(Utf8JsonWriter json, string label, string sql)
    {
        json.WriteStartArray(label);
        var s = Prepare(sql);
        int result;
        while ((result = sqlite3_step(s)) == Row) json.WriteRawValue(Text(s, 0), skipInputValidation: true);
        if (result != Done) Check(result);
        json.WriteEndArray();
    }

    private static string Key(string kind, JsonElement v) =>
        v.GetProperty(kind switch { "agents" => "name", "messages" => "request_id", _ => "id" }).ToString();

    private void Put(string kind, string key, JsonElement value)
    {
        if (kind is "tasks" or "holds" or "outcomes") MarkSlicesDirty();
        if (kind == "needs") MarkOpenIdsDirty();
        TrackDependency(kind, key, value);
        nint s;
        switch (kind)
        {
            case "tasks":
                IndexTask("tasks", key, value);
                return;
            case "needs":
                s = Prepare("INSERT OR REPLACE INTO needs VALUES(?,?,?)");
                var open = !value.TryGetProperty("answer", out var answer) || answer.ValueKind == JsonValueKind.Null;
                if (value.TryGetProperty("answered", out var answered) && answered.ValueKind != JsonValueKind.Null) open = false;
                Check(sqlite3_bind_int64(s, 2, open ? 1 : 0));
                Bind(s, 3, value.GetRawText());
                break;
            case "reports":
            case "messages":
                s = Prepare("INSERT OR REPLACE INTO rows(kind,key,agent,created,body) VALUES(?,?,?,?,?)");
                Bind(s, 1, kind);
                Bind(s, 2, key);
                Bind(s, 3, value.GetProperty(kind == "messages" ? "recipient" : "agent").GetString() ?? "manager");
                Check(sqlite3_bind_double(s, 4, value.GetProperty("created").GetDouble()));
                Bind(s, 5, value.GetRawText());
                Finish(s);
                return;
            case "agents":
                s = Prepare("INSERT INTO agents VALUES(?,?) ON CONFLICT(name) DO UPDATE SET body=excluded.body");
                Bind(s, 2, value.GetRawText());
                break;
            default:
                s = Prepare("INSERT OR REPLACE INTO extra(kind,key,body,task) VALUES(?,?,?,?)");
                Bind(s, 1, kind);
                Bind(s, 2, key);
                Bind(s, 3, value.GetRawText());
                if (kind is "holds" or "outcomes" && value.TryGetProperty("task", out var task))
                    Check(sqlite3_bind_int64(s, 4, task.GetInt64()));
                Finish(s);
                return;
        }
        Bind(s, 1, key);
        Finish(s);
    }

    private void Delete(string kind, string key)
    {
        if (kind is "tasks" or "holds" or "outcomes") MarkSlicesDirty();
        if (kind == "needs") MarkOpenIdsDirty();
        TrackDependency(kind, key, null);
        if (kind == "tasks") TrackTask(key, null, "tasks");
        var sql = kind switch
        {
            "tasks" => "DELETE FROM tasks WHERE id=?", "needs" => "DELETE FROM needs WHERE id=?",
            "agents" => "DELETE FROM agents WHERE name=?",
            "messages" or "reports" => "DELETE FROM rows WHERE key=? AND kind=?",
            _ => "DELETE FROM extra WHERE key=? AND kind=?",
        };
        var s = Prepare(sql);
        Bind(s, 1, key);
        if (kind is not ("tasks" or "needs" or "agents")) Bind(s, 2, kind);
        Finish(s);
    }

    public IReadOnlyList<string> BoardPage(string state, long before = long.MaxValue, int limit = 50) =>
        Page("SELECT body FROM tasks WHERE state=? AND id<? ORDER BY id DESC LIMIT ?", state, before, limit);

    /// <summary>A chat's page in the file. <paramref name="kept"/>: what the store held, each item unless the file holds it,
    /// only with the first page that the file takes of the chat (table chats, which goes with the rows, and when the file
    /// opens in a running store): after it the file holds the chat itself, and a row that a delta took out must not come
    /// back from a window that still shows it.
    /// <paramref name="received"/>: the page, which replaces a page's row and a delta's row from before a reset (mobile 2),
    /// never a newer delta's row. A <paramref name="first"/> page (no cursor) that begins after every item held: the
    /// items between are on no device, so the older rows go and the page stands alone, as at the iPhone's chat, rather
    /// than a conversation with a hole in it.</summary>
    internal void RememberChat(string agent, IReadOnlyList<MobileChatItem> kept, IReadOnlyList<MobileChatItem> received,
                               bool first = false)
    {
        lock (gate)
        {
            Exec("BEGIN IMMEDIATE");
            try
            {
                if (TookChat(agent)) kept = [];
                var take = Prepare("INSERT OR IGNORE INTO chats(agent) VALUES(?)");
                Bind(take, 1, agent);
                Finish(take);
                if (first && received.Count > 0)
                {
                    double oldest = received.Min(i => i.Ts);
                    var s = Prepare("SELECT EXISTS(SELECT 1 FROM rows WHERE agent=? AND created>=?)");
                    Bind(s, 1, agent);
                    Check(sqlite3_bind_double(s, 2, oldest));
                    bool joins;
                    try
                    {
                        int result = sqlite3_step(s);
                        if (result != Row) Check(result);
                        joins = sqlite3_column_int64(s, 0) != 0;
                    }
                    finally { sqlite3_reset(s); }
                    if (!joins && !kept.Any(i => i.Ts >= oldest))
                    {
                        var older = Prepare("DELETE FROM rows WHERE agent=? AND created<?");
                        Bind(older, 1, agent);
                        Check(sqlite3_bind_double(older, 2, oldest));
                        Finish(older);
                        kept = [];
                    }
                }
                foreach (var group in new[] { (kept, false), (received, true) })
                {
                    var sql = "INSERT INTO rows(kind,key,agent,created,body,mobile) VALUES(?,?,?,?,?,1) ON CONFLICT(kind,key) " +
                        (group.Item2 ? "DO UPDATE SET body=excluded.body,mobile=1 WHERE rows.mobile<>0" : "DO NOTHING");
                    foreach (var item in group.Item1)
                    {
                        var s = Prepare(sql);
                        Bind(s, 1, item.Kind == "message" ? "messages" : "reports");
                        Bind(s, 2, item.Key);
                        Bind(s, 3, agent);
                        Check(sqlite3_bind_double(s, 4, item.Ts));
                        Bind(s, 5, JsonSerializer.Serialize(item, CoreJson.Default.MobileChatItem));
                        Finish(s);
                    }
                }
                Exec("COMMIT");
            }
            catch { Exec("ROLLBACK"); throw; }
        }
    }

    /// <summary>The file took a page of the chat (table chats): its rows hold the chat, not only the deltas' rows since the
    /// file opened.</summary>
    internal bool TookChat(string agent)
    {
        lock (gate)
        {
            var s = Prepare("SELECT EXISTS(SELECT 1 FROM chats WHERE agent=?)");
            Bind(s, 1, agent);
            try
            {
                int result = sqlite3_step(s);
                if (result != Row) Check(result);
                return sqlite3_column_int64(s, 0) != 0;
            }
            finally { sqlite3_reset(s); }
        }
    }

    internal List<MobileChatItem> ReadChatWindow(string agent, int limit)
    {
        lock (gate)
        {
            var s = Prepare("SELECT kind,key,body,mobile FROM rows WHERE agent=? ORDER BY created DESC,kind DESC,key DESC LIMIT ?");
            Bind(s, 1, agent);
            Check(sqlite3_bind_int64(s, 2, limit));
            var items = new List<MobileChatItem>();
            try
            {
                int result;
                while ((result = sqlite3_step(s)) == Row)
                {
                    string key = Text(s, 1), json = Text(s, 2);
                    var item = sqlite3_column_int64(s, 3) == 1
                        ? JsonSerializer.Deserialize(json, CoreJson.Default.MobileChatItem) ?? throw new JsonException()
                        : ChatItem(Text(s, 0), json);
                    items.Add(item with { Key = key });
                }
                if (result != Done) Check(result);
            }
            finally { sqlite3_reset(s); }
            items.Reverse();
            return items;
        }
    }

    private static MobileChatItem ChatItem(string kind, string json)
    {
        var row = JsonNode.Parse(json)!.AsObject();
        if (kind == "messages")
        {
            row["answer_to"] = row["kind"]?.GetValue<string>() == "answer" ? row["need_id"]?.DeepClone() : null;
            row["id"] = row["request_id"]?.DeepClone();
            row["replaces"] = row["replaces_request_id"]?.DeepClone();
            row.Remove("about");
        }
        row["kind"] = kind == "messages" ? "message" : "report";
        row["ts"] = row["created"]?.DeepClone();
        return row.Deserialize(CoreJson.Default.MobileChatItem) ?? throw new JsonException();
    }

    public IReadOnlyList<string> ChatWindow(string agent, int limit = 100) =>
        Page("SELECT body FROM rows WHERE agent=? ORDER BY created DESC,kind DESC,key DESC LIMIT ?", agent, null, limit);

    public IReadOnlyList<string> OpenNeeds(long before = long.MaxValue, int limit = 50) =>
        Page("SELECT body FROM needs WHERE open=1 AND id<? ORDER BY id DESC LIMIT ?", null, before, limit);

    private List<string> Page(string sql, string? scope, long? before, int limit)
    {
        lock (gate)
        {
            var s = Prepare(sql);
            int i = 1;
            if (scope is not null) Bind(s, i++, scope);
            if (before is { } id) Check(sqlite3_bind_int64(s, i++, id));
            Check(sqlite3_bind_int64(s, i, Math.Clamp(limit, 0, 1000)));
            var page = new List<string>();
            int result;
            while ((result = sqlite3_step(s)) == Row) page.Add(Text(s, 0));
            if (result != Done) Check(result);
            return page;
        }
    }

    public (long Tasks, long Rows, long OpenNeeds, long Agents) SidebarCounts()
    {
        lock (gate)
        {
            var s = Prepare("SELECT (SELECT count(*) FROM tasks),(SELECT count(*) FROM rows)," +
                            "(SELECT count(*) FROM needs WHERE open=1),(SELECT count(*) FROM agents)");
            try
            {
                var result = sqlite3_step(s);
                if (result != Row) Check(result);
                return (sqlite3_column_int64(s, 0), sqlite3_column_int64(s, 1),
                        sqlite3_column_int64(s, 2), sqlite3_column_int64(s, 3));
            }
            finally { sqlite3_reset(s); }
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            foreach (var s in statements.Values) sqlite3_finalize(s);
            statements.Clear();
            if (db != 0) sqlite3_close(db);
            db = 0;
        }
    }
}
