using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Founderizer.Core;

/// <summary>The store of Founderizer for Windows: what the iPhone's MobileStore does that draws nothing (ios/Sources/
/// MobileStore.swift). It reads GET /ui/mobile while the window is in front (every 10 seconds with a chat, a task or a
/// write open, else every 30, and at once on each wake of GET /ui/wait), the open chat and task first, and the other
/// chats that changed in the background; it sends each write through the outbox and keeps its receipt; and it keeps the
/// last reading, the newest items of each chat, the seen marks and the drafts between launches. It gives the screens an
/// immutable <see cref="StoreState"/> and, after each change, a <see cref="StoreChange"/> that says which rows changed.
///
/// <see cref="Changed"/> is raised in order, never twice for one state, on the thread that changed the store (a pool
/// thread for a read), and only when a model of a screen changed: a screen moves to its own
/// thread. Every method may be called from any thread.</summary>
public sealed partial class OwnerStore : IAsyncDisposable
{
    private readonly StoreSettings settings;
    private readonly HubClient client;
    private readonly IStoreClock clock;
    private readonly Outbox outbox;
    /// <summary>The writes that wait for their turn in each scope, by the order of their presses, under
    /// <see cref="gate"/>: a write leaves its scope's line once its request is in the outbox, so a write of another scope
    /// never waits for it, and the next write of its scope follows it while it goes.</summary>
    private readonly Dictionary<OutboxScope, SortedSet<long>> waitingWrites = new();
    /// <summary>The scope of each write's place in <see cref="waitingWrites"/>, by its number.</summary>
    private readonly Dictionary<long, OutboxScope> turns = new();
    private long writeTickets;
    /// <summary>The send that holds each scope, by its claim's number, under <see cref="gate"/>: only that send takes the
    /// scope's requests and lets the scope go (<see cref="StoreState.SendingScopes"/> shows them).</summary>
    private readonly Dictionary<OutboxScope, long> claims = new();
    /// <summary>**The scopes whose head, never sent, goes by itself at the next free slot**, in the order in which they
    /// began to wait, under <see cref="gate"/>: the successor of a head that a read confirmed, and a scope that gave its
    /// slot up for one that waited (<see cref="YieldLocked"/>). <see cref="StoreState.SendingScopes"/> shows them as on
    /// their way, and <see cref="SendNextReady"/> claims them in line.</summary>
    private readonly List<(OutboxScope Scope, Guid Id)> readyLine = [];
    private long claimNumbers;
    /// <summary>Each write that waits for what came of its request, by request, under <see cref="gate"/>.</summary>
    private readonly Dictionary<Guid, (OutboxScope Scope, TaskCompletionSource<string?> Done)> requestWaiters = new();
    private readonly object gate = new();
    private readonly object raising = new();
    private StoreState state = new();
    private StoreState raised = new();
    private StoreView raisedView = null!;
    private readonly RunOnceMore passes = new();
    /// <summary>**The lock of the store's background loops** (<see cref="FrontPhase"/>, <see cref="WatchPhase"/>, the
    /// held wake, the age watch and the chats' read): each loop starts, ends and hands over its cancel only under it, so
    /// two threads never start two loops of one kind, and no cancel is lost or ended twice. Never taken under
    /// <see cref="gate"/>, and a cancel is ended (<see cref="End"/>) after it is let go, since a cancel can run the
    /// continuation of what waited on it.</summary>
    private readonly object lifeGate = new();
    /// <summary>Where the window stands, under <see cref="lifeGate"/> (read without it: one reference).</summary>
    private volatile FrontPhase front = FrontPhase.Never.Instance;
    /// <summary>The wait on GET /ui/wait or the stream, under <see cref="lifeGate"/> (read without it: one reference).</summary>
    private volatile WatchPhase watch = WatchPhase.Idle.Instance;
    private int watches;
    /// <summary>At most one wake in two seconds, under <see cref="lifeGate"/>.</summary>
    private readonly WakeCap cap = new();
    /// <summary>The wake that waits for the end of the cap's two seconds, under <see cref="lifeGate"/>.</summary>
    private CancellationTokenSource? heldWake;
    /// <summary>The raise at the moment the reading turns old (<see cref="WatchTheAge"/>), under <see cref="lifeGate"/>.</summary>
    private CancellationTokenSource? ageWatch;
    /// <summary>The background read of the other chats that changed, with its cancel, under <see cref="lifeGate"/>.</summary>
    private (Task Reading, CancellationTokenSource Cancel)? chatsRead;
    /// <summary>The store's own end: every wait of the store that no other cancel ends ends with it
    /// (<see cref="DisposeAsync"/>).</summary>
    private readonly CancellationTokenSource lifetime = new();
    private readonly CancellationToken ending;
    /// <summary>The newest line of each other chat that the background read read, under <see cref="stateGate"/>.</summary>
    private readonly Dictionary<string, double> chatsReadAt = new();
    private readonly Dictionary<string, double> chatCursor = new();
    /// <summary>The newest note read of each task page, under <see cref="stateGate"/>.</summary>
    private readonly Dictionary<long, long> taskCursor = new();
    /// <summary>The record of each task as far as this device read it, with the newest event read (the events loop).</summary>
    private readonly Dictionary<long, (ActivityTimeline Timeline, long Cursor)> timelines = new();
    private readonly object eventsGate = new();
    private CancellationTokenSource? eventsCancel;
    private (Uri Hub, string Database, long Task, bool Over)? eventsKey;
    /// <summary>**The read of the checked outputs**, under <see cref="gate"/>, in the same step as the state's
    /// <see cref="StoreState.Outputs"/>: its number, and its cancel while it runs. An answer counts only while its number
    /// is the newest (<see cref="Outputs"/>).</summary>
    private OutputsRead outputsRead = new(0, null);
    /// <summary>The reading was fresh at the last <see cref="AgeChanged"/>, under <see cref="gate"/>.</summary>
    private bool outputsWereFresh;
    /// <summary>The wait of each press that waits for the store (<see cref="Press"/>): its cancel, and its end. **Under
    /// <see cref="gate"/>**, with <see cref="replyWaits"/> and <see cref="answerWaits"/>: a held answer takes the place of
    /// a card's press and quick reply in one step with its own hold (<see cref="Hold"/>).</summary>
    private readonly Dictionary<long, (CancellationTokenSource Cancel, Task Done)> pressWaits = new();
    /// <summary>How many of his lines with a message's words its card showed when he sent it, by request (the iPhone's
    /// talkLinesAtSend): only a reading with more of them has it (<see cref="ReplayTakenTalk"/>). A start of the app
    /// forgets it, and then only his Try again sends it. Under <see cref="gate"/>.</summary>
    private readonly Dictionary<Guid, int> talkSends = new();
    /// <summary>The message under a card that a read sent again because its card's talk had it: once. Under
    /// <see cref="gate"/>.</summary>
    private Guid? talkReplayed;
    /// <summary>The words of each quick reply that waits for the store (<see cref="Reply"/>), under <see cref="gate"/>.</summary>
    private readonly Dictionary<long, string> replyWaits = new();
    /// <summary>The stop of each upload that runs now, by the file's own number (the Mac's and the iPhone's
    /// <c>uploadSends</c>): the X of a file that goes up stops it (<see cref="RemoveFile"/>), and a change of hub or
    /// database stops them all (<see cref="ForgetGeneration"/>). **Under <see cref="gate"/>, in the step that puts the
    /// file in <see cref="StoreState.Uploading"/>**: an X takes the file out of the box and its stop in one step, so no
    /// upload starts after it.</summary>
    private readonly Dictionary<Guid, CancellationTokenSource> uploadSends = new();
    /// <summary>How many reads of each message file run now, under <see cref="gate"/>: the file stays in
    /// <see cref="StoreState.FilesReading"/> until the last of them ends.</summary>
    private readonly Dictionary<long, int> filesReading = new();
    /// <summary>**The key in hand and what the store knows of it** (<see cref="OwnerKeyHold"/>): written only under
    /// <see cref="gate"/>, as one value, so no read sees a key with the flags of another, and a change that waited for the
    /// secret box lands only on the hold that it read (compare and set).</summary>
    private volatile OwnerKeyHold keyHold = OwnerKeyHold.Empty;
    /// <summary>The key that every call carries now, or null.</summary>
    private string? key => keyHold.Hand.Key;
    private string? etag;
    private string? keptDatabase;
    /// <summary>The blocks of ended heads that the store holds for its hub (owner API 1.270), which each window read of
    /// the ended tasks is joined with. A new hub or generation replaces it.</summary>
    private EndedBlocks endedBlocks = new();
    private double? lastReadUptime;
    private double lastRequestTook;
    private double slowestRequest;
    private volatile bool disposed;

    public OwnerStore(StoreSettings settings) : this(settings, new HubClient(settings.Client)) { }

    internal OwnerStore(StoreSettings settings, HubClient client)
    {
        this.settings = settings;
        this.client = client;
        clock = settings.Clock;
        ending = lifetime.Token;
        Directory.CreateDirectory(settings.Folder);
        outbox = new Outbox(Path.Combine(settings.Folder, "outbox.json"));
        Load();
    }

    /// <summary>The newest state.</summary>
    public StoreState State { get { lock (gate) return state; } }

    /// <summary>Raised after each change, with the rows that changed since the last one raised.</summary>
    public event EventHandler<StoreChange>? Changed;

    /// <summary>Raised when a reading brings notifications that are due (the Mac's rule, <see cref="Notifications.Due"/>):
    /// a new request of the manager, or a new episode of its warning, once each, also while the window is behind. On the
    /// thread of the read: move it to the UI thread.</summary>
    public event EventHandler<IReadOnlyList<Notice>>? Notified;

    public string ClientLabel => settings.ClientLabel;

    // ---------------------------------------------------------------- the window

    /// <summary>The window came to the front, or left it. In front, the store opens the key, reads at once, and then on
    /// its clock and on each wake; behind, it reads nothing, stops the wait and closes the key.</summary>
    public void SetFront(bool front)
    {
        // **One step decides the move** (FrontPhase): two calls at once start one front loop, and the loop of a window
        // that went behind is always the one that ends.
        FrontPhase.InFront? session = null;
        CancellationTokenSource? ended = null;
        CancellationToken loop = default;
        lock (lifeGate)
        {
            if (disposed || front == this.front is FrontPhase.InFront) return;
            if (front)
            {
                var cancel = new CancellationTokenSource();
                loop = cancel.Token;
                this.front = session = new FrontPhase.InFront(cancel);
            }
            else
            {
                ended = (this.front as FrontPhase.InFront)?.Loop;
                this.front = FrontPhase.Behind.Instance;
            }
        }
        if (session is not null)
        {
            var s = State;
            var holds = s.Fleet is not null && s.ReadError is null;
            // (a move behind that came meanwhile wins: the state says what the phase is)
            Update(x => ReferenceEquals(this.front, session) ? x with { Front = true, FirstReadWaits = holds || x.FirstReadWaits } : x);
            if (holds) _ = EndFirstWaitAsync(session);
            MarkRepliesSeen();
            _ = FrontLoopAsync(loop);
        }
        else
        {
            // Behind, the window is still open: the store keeps its key and its wait on the hub, and a wake reads the
            // fleet alone, so that a new request notifies (decision D4). It reads no chat, no task and nothing on its
            // clock until the window comes back.
            End(ended);
            CancelChats();
            StopEvents();
            Update(x => this.front is FrontPhase.Behind ? x with { Front = false } : x);
        }
    }

    /// <summary>The first second of a return to the front ends. **A later return holds its own first second**: the wait
    /// of an earlier one that ends inside it leaves its mark alone. The store's end ends the wait.</summary>
    private async Task EndFirstWaitAsync(FrontPhase.InFront session)
    {
        try { await clock.Delay(TimeSpan.FromSeconds(1), ending); }
        catch (OperationCanceledException) { return; }
        Update(x => front is FrontPhase.InFront now && !ReferenceEquals(now, session) ? x : x with { FirstReadWaits = false });
    }

    /// <summary>The window went behind and did not come back: a wake reads the fleet alone, and no reply is seen.</summary>
    private bool behind => front is FrontPhase.Behind;

    /// <summary>Ends a cancel: first cancelled, so a token that a task still holds reads as cancelled, then disposed. Never
    /// under a lock of the store: a cancel can run the continuation of what waited on it.</summary>
    private static void End(CancellationTokenSource? source)
    {
        if (source is null) return;
        try
        {
            source.Cancel();
        }
        catch (ObjectDisposedException) { }
        source.Dispose();
    }

    private async Task FrontLoopAsync(CancellationToken cancel)
    {
        try
        {
            if (!State.HasNoHub) Unlock();
            await RefreshAsync();
            while (!cancel.IsCancellationRequested)
            {
                // A PC with no hub address looks for its hub in front, at once and then every five seconds (the Mac's
                // first page, looksEvery), until it has one: found, or typed in Settings.
                if (State.HasNoHub && settings.Tailscale is not null)
                {
                    if (await FindHubAsync(cancel) is null) await clock.Delay(SearchEvery, cancel);
                    continue;
                }
                var wait = UntilRead();
                await clock.Delay(TimeSpan.FromSeconds(Math.Max(wait, 0.1)), cancel);
                if (UntilRead() == 0) await RefreshAsync();
            }
        }
        catch (OperationCanceledException) { }
    }

    /// <summary>How often a PC with no hub looks for one on its Tailscale while it is in front.</summary>
    public static readonly TimeSpan SearchEvery = TimeSpan.FromSeconds(5);

    /// <summary>Looks for the hub on this PC's Tailscale (the Mac's FleetOnTailscale.findHub), while the PC has no hub
    /// address: each device of the network is asked for GET /health, two seconds each, and the first that answers
    /// becomes the hub, as if the owner had typed its address. <see cref="StoreState.Search"/> says how it stands. Gives
    /// the hub it found, or null. An address that the owner types meanwhile wins.</summary>
    public async Task<Uri?> FindHubAsync(CancellationToken cancel = default)
    {
        if (settings.Tailscale is not { } tailscale || !State.HasNoHub || disposed) return null;
        // Looking only at the first search: a search again keeps the last answer, so five seconds raise no change.
        Update(x => x.Search == HubSearch.None ? x with { Search = HubSearch.Looking } : x);
        string? status;
        try
        {
            status = await tailscale.ReadAsync(cancel);
        }
        catch (Exception e) when (e is not OutOfMemoryException and not OperationCanceledException)
        {
            status = null;
        }
        if (status is null || !Runs(status))
        {
            Update(x => x.HasNoHub ? x with { Search = HubSearch.NoNetwork } : x);
            return null;
        }
        var asks = settings.AnswersHealth ?? ((hub, token) => client.AnswersHealthAsync(hub, token));
        // **A hub that "Start again" left alive is passed over** (the Mac's StartAgain.LeftHubs): it serves this PC still,
        // so the search would take the app back to the fleet that the owner just left. A connect that the owner asks for
        // takes it out of that list (TakeHub).
        var left = LeftHubs();
        Func<Uri, CancellationToken, Task<bool>> answers = (hub, token) => left.Contains(LeftName(hub)) ? Task.FromResult(false) : asks(hub, token);
        var found = await Tailnet.FindAsync(status, answers, cancel);
        if (!State.HasNoHub) return null;
        if (found is null)
        {
            Update(x => x.HasNoHub ? x with { Search = HubSearch.NoHub } : x);
            return null;
        }
        Unlock();
        await ConnectAsync(found.ToString(), HubSearch.Found);
        return found;
    }

    /// <summary>The status of a Tailscale that runs: its <c>BackendState</c> is the text "Running", which every status of
    /// <c>tailscale status --json</c> has. A status with no state, or a state of another kind, is no running Tailscale's (a
    /// stopped Tailscale lists its devices too, and reaches none of them).</summary>
    private static bool Runs(string status)
    {
        try
        {
            using var document = JsonDocument.Parse(status);
            return document.RootElement.ValueKind == JsonValueKind.Object &&
                   document.RootElement.TryGetProperty("BackendState", out var backend) &&
                   backend.ValueKind == JsonValueKind.String && backend.GetString() == "Running";
        }
        catch (JsonException)
        {
            return false;
        }
    }

    /// <summary>The seconds until the clock's next read: its interval counts from the last read, whoever ran it.</summary>
    private double UntilRead()
    {
        var s = State;
        var every = s.OpenChat is not null || s.OpenTask is not null || s.Pending is not null ? 10 : 30;
        return LiveChanges.UntilRead(lastReadUptime, clock.Uptime, every);
    }

    /// <summary>Opens the key of this PC's role at its hub: in hand, none, or it did not open (the key store's words). A
    /// device has its device key; the owner's computer has the key of the owner's computer for that hub, from the
    /// secret box, or while it has none the key that waits for the hub's answer to its claim.</summary>
    public void Unlock()
    {
        StoreState s;
        lock (gate)
        {
            if (key is not null) return;
            s = state;
        }
        bool Same(StoreState x) => x.Hub == s.Hub && x.Fleet?.Db == s.Fleet?.Db && x.Role == s.Role && key is null;
        string? loaded;
        string? waiting = null;
        try
        {
            if (s.Role == HubRole.Owner)
            {
                var box = settings.Box;
                loaded = box is null || s.Hub is null ? null : OwnerPcKey.Read(box, s.Hub);
                if (loaded is null && box is not null && s.Hub is not null) waiting = OwnerPcKey.Waiting(box, s.Hub);
            }
            else loaded = settings.Keys.Read();
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            Update(x => Same(x) ? x with { Key = KeyState.Failed, KeyDetail = e.Message } : x);
            return;
        }
        Update(x =>
        {
            if (!Same(x)) return x;
            var hand = KeyHand.Of(loaded, waiting);
            keyHold = keyHold with { Hand = hand };
            return x with { Key = hand is KeyHand.None ? KeyState.None : KeyState.InHand, KeyDetail = null };
        });
        // the scopes that waited in line while the key was locked go now
        SendNextReady();
    }

    /// <summary>The chat that a screen shows now, or null: the store reads it first on each pass, and its replies are
    /// seen.</summary>
    public void OpenChat(string? agent)
    {
        lock (stateGate)
        {
            if (agent != windowAgent) windowSize = Screens.EarlierStep;
            windowAgent = agent;
        }
        Update(x => x with { OpenChat = agent });
        MarkRepliesSeen();
    }

    /// <summary>The task whose page a screen shows now, or null. The checked outputs of another task go (the Mac's section
    /// clears as it disappears), and the record of this one is read every 3 seconds while it is open.</summary>
    public void OpenTask(long? task)
    {
        if (State.OpenTask != task) EndOutputs(null);
        Update(x => x with { OpenTask = task });
        AgeChanged();
    }

    // ---------------------------------------------------------------- the read

    /// <summary>A read now, after any read that runs (a call during a read runs once more after it, never dropped).</summary>
    public Task RefreshAsync() => passes.Run(ReadOnceAsync);

    private async Task ReadOnceAsync()
    {
        try
        {
            var s = State;
            if (s.HasNoHub || disposed) return;
            Update(x => x with { Refreshing = true });
            if (s.KeyIsHeldBack)
            {
                Update(x => x with { Refreshing = false, Clock = clock.Now });
                return;
            }
            var requested = s.Hub!;
            slowestRequest = 0;
            try
            {
                var early = s.Fleet?.Db;
                if (early is not null)
                {
                    if (!behind && s.OpenChat is { } chat && !HoldsIndexedChat(chat)) await Holding(requested, () => ReadChatAsync(chat, requested, early));
                    if (!behind && s.OpenTask is { } task) await Holding(requested, () => ReadTaskAsync(task, requested, early));
                }
                await Holding(requested, () => ReadSnapshotAsync(requested));
                if (State.Hub != requested || State.Fleet?.Db is not { } database) return;
                DropOtherConnections(requested, database);
                KeyTaken(requested);
                await SayComputerIfDueAsync(requested, database);
                Follow();
                if (!behind) await ReadEndedAsync(requested, database);
                if (!behind)
                {
                    var current = State;
                    if (current.OpenChat is { } chat && (early != database || !current.Chats.ContainsKey(chat) || ReadsChatAgain(chat)))
                        await Holding(requested, () => ReadChatAsync(chat, requested, database));
                    if (current.OpenTask is { } task && (early != database || !current.TaskPages.ContainsKey(task)))
                        await Holding(requested, () => ReadTaskAsync(task, requested, database));
                }
                if (!behind) ReadChangedChats(requested, database);
                await Holding(requested, () => ConfirmPendingAsync(requested, database));
                lastRequestTook = slowestRequest;
                Update(x => x with
                {
                    LastRead = clock.Now, ReadHeld = false, ReadError = null, ReadWasRefused = false, AuthProblem = null,
                });
                ReplayTakenTalk();
            }
            catch (HubException e)
            {
                if (State.Hub != requested) return;
                if (e is { Kind: HubErrorKind.Refusal, Status: 409 })
                {
                    ForgetGeneration(keepSnapshot: false);
                    _ = RefreshAsync();
                    return;
                }
                if (OtherOwnerKey(e, requested))
                {
                    _ = RefreshAsync();
                    return;
                }
                Update(x => x with { ReadError = e, ReadWasRefused = e.IsDefinitive, AuthProblem = e.Auth });
            }
            catch (Exception e) when (e is IOException or JsonException or InvalidOperationException)
            {
                if (State.Hub != requested) return;
                Update(x => x with { ReadError = HubException.InvalidResponse("the store", e.Message, e), ReadWasRefused = false });
            }
            finally
            {
                Update(x => x with { Refreshing = false, Clock = clock.Now });
            }
        }
        finally
        {
            lastReadUptime = clock.Uptime;
            Update(x => x with { FirstReadWaits = false });
            WatchTheAge();
            AgeChanged();
        }
    }

    /// <summary>The reading turns old by time alone, with no read: then a write cannot go and the connection line may
    /// show, so the store raises that change at that moment (the Mac's views follow its clock). Without it, a window
    /// that draws on changes kept a Pause that the store no longer took.</summary>
    private void WatchTheAge()
    {
        var read = State.LastRead;
        var due = read is { } at ? at + StoreState.CurrentFor - clock.Now : TimeSpan.Zero;
        CancellationTokenSource? old;
        CancellationToken token = default;
        var starts = false;
        // one watch at a time: the one before ends in the step that puts this one in its place
        lock (lifeGate)
        {
            old = ageWatch;
            ageWatch = null;
            if (!disposed && due > TimeSpan.Zero)
            {
                var cancel = ageWatch = new CancellationTokenSource();
                token = cancel.Token;
                starts = true;
            }
        }
        End(old);
        if (!starts) return;
        _ = Task.Run(async () =>
        {
            try
            {
                await clock.Delay(due + TimeSpan.FromMilliseconds(5), token);
                Raise(byClock: true);
                AgeChanged();
            }
            catch (OperationCanceledException) { }
        });
    }

    /// <summary>One request of a read, with its hold: when it takes longer than twice the slowest request of the last good
    /// read (at least 1 second), the reading counts as old until a read answers.</summary>
    private async Task Holding(Uri requested, Func<Task> request)
    {
        var began = clock.Uptime;
        using var hold = new CancellationTokenSource();
        var token = hold.Token;
        var limit = Math.Max(1, lastRequestTook * 2);
        _ = Task.Run(async () =>
        {
            try
            {
                await clock.Delay(TimeSpan.FromSeconds(limit), token);
                if (State.Hub == requested) Update(x => x with { ReadHeld = true });
            }
            catch (OperationCanceledException) { }
        });
        try
        {
            await request();
            slowestRequest = Math.Max(slowestRequest, clock.Uptime - began);
        }
        finally
        {
            hold.Cancel();
        }
    }

    private async Task ReadSnapshotAsync(Uri requested)
    {
        var s = State;
        var database = s.LastRead is null ? null : s.Fleet?.Db;
        var reading = await StateReadingAsync(requested, s.Fleet, database, etag);
        if (reading is null)
        {
            Update(x => x with { LastRead = clock.Now, ReadError = null, ReadWasRefused = false, AuthProblem = null });
            return;
        }
        if (disposed || State.Hub != requested) return;
        bool generation = (State.Fleet?.Db ?? keptDatabase) != reading.Snapshot.Db;
        if (generation) ForgetGeneration(keepSnapshot: true);
        var (kept, opened) = reading.Body.Length > 0 ? SaveStateSnapshot(requested, reading) : (KeptRows.Kept, false);
        // New registered logins, or logins that no `mask` compares (Unknown): the ended heads and their kept blocks can be
        // masked with the logins of before, so they go with the file's rows and are read again (ReadEndedAsync), as are
        // the chats (feature ui_state_stream).
        if (kept != KeptRows.Kept)
        {
            Update(x => x.Ended is null ? x : x with { Ended = null });
            ForgetEndedBlocks();
        }
        // A reset under the same logins keeps what the window shows, and reads the chats' pages again: also the file that
        // opened at this reading, which holds none of the chats that the store read with no file.
        if (!generation && kept != KeptRows.Kept) ResetCursorPages();
        else if (!generation && (reading.ResetsCursor || opened)) ReadPagesAgain();
        keptDatabase = reading.Snapshot.Db;
        etag = reading.ETag;
        var now = clock.Now;
        Update(x => x with
        {
            Fleet = reading.Snapshot,
            ScreenDB = stateDB,
            Chats = ApplyChatWindows(x, reading.ChatWindows),
            SnapshotAt = now,
            // owner feature need_clarify: the field of a card that is no longer open goes with its words; the receipt's
            // talk of a card goes once the reading has as many lines, or the card is no longer open (an item that
            // another took the place of keeps no talk, which went to the new one). A card that the reading left out and
            // shows in neither list keeps its field (the iPhone's `stays`, 8a3ad1a0c): it can be that card, still open.
            ClarifyDrafts = x.ClarifyDrafts.RemoveRange(x.ClarifyDrafts.Keys.Where(id => !Stays(reading.Snapshot, id))),
            // owner feature need_steps: the presses on a card that is no longer open go (a card never changes in place:
            // a new version of it is a new id). A card that the reading left out keeps them, as it keeps his words at a
            // later question (AnswerDrafts), which the reading does not touch: the card opens again at the question where
            // he stood, and his words never stand at its first question (the Mac never splits the two: QuestionMarks.set
            // removes both together for a card that is not open)
            Presses = x.Presses.RemoveRange(x.Presses.Keys.Where(id => !Stays(reading.Snapshot, id))),
            TalkTaken = x.TalkTaken.RemoveRange(x.TalkTaken.Where(t => reading.Snapshot.Needs.FirstOrDefault(n => n.Id == t.Key && n.IsOpen)
                is not { } open || (open.Talk ?? []).Count >= t.Value.Count).Select(t => t.Key)),
            // owner feature need_later: the receipt's time of a card set aside goes once the reading has the card's own
            // later_until, the card is no longer open, or the time passed (StoreState.LaterTaken)
            LaterTaken = x.LaterTaken.RemoveRange(x.LaterTaken.Where(t => reading.Snapshot.Needs.FirstOrDefault(n => n.Id == t.Key && n.IsOpen)
                is not { } open || open.LaterUntil is not null || t.Value <= reading.Snapshot.Time).Select(t => t.Key)),
        });
        DropPastLaters();
        if (reading.ChatWindows?.Count > 0) KeepChats();
        if (reading.Body.Length > 0) lock (stateGate) stateDB?.Settle();     // the log of a snapshot's old rows, once free
        Notify(requested, reading.Snapshot);
        LogLeftOut(reading.Snapshot);
        if (reading.Body.Length > 0)
            Keep("snapshot.json", JsonSerializer.SerializeToUtf8Bytes(
                new KeptSnapshot(requested.ToString(), reading.ETag, now.ToUnixTimeMilliseconds() / 1000.0,
                                 Convert.ToBase64String(reading.Body)), CoreJson.Default.KeptSnapshot));
        MarkRepliesSeen();
    }

    /// <summary>**What the store keeps of a card at a reading** (the iPhone's <c>stays</c> of 8a3ad1a0c): a card that the
    /// reading shows open, and one that it can have left out (<see cref="MobileSnapshot.MayBeLeftOut"/>: it left a row out,
    /// and it shows this card in neither list). A card that it shows answered, or that a whole reading does not show, is
    /// gone.</summary>
    private static bool Stays(MobileSnapshot reading, long card) =>
        reading.Needs.Any(n => n.Id == card && n.IsOpen) || reading.MayBeLeftOut(card);

    /// <summary>The lines of the Needs-you items that a reading left out, each once in this run of the app
    /// (<see cref="StoreSettings.LeftOut"/>): a bad row stands in each reading while it lasts, and its line would come at
    /// each read.</summary>
    private void LogLeftOut(MobileSnapshot snapshot)
    {
        if (settings.LeftOut is not { } log || snapshot.LeftOutLines.Count == 0) return;
        foreach (var line in snapshot.LeftOutLines)
        {
            bool first;
            lock (leftOutLogged) first = leftOutLogged.Add(line);
            if (first) log(line);
        }
    }

    private readonly HashSet<string> leftOutLogged = [];

    /// <summary>A new generation (or a new hub): the chats, the task pages, the wait and the delivered write go; the
    /// waiting write stays, because it names its own hub and generation.</summary>
    private void ForgetGeneration(bool keepSnapshot)
    {
        StopWatching();
        CloseStateDB();
        etag = null;
        CancelChats();
        lock (stateGate)
        {
            chatsReadAt.Clear();
            chatCursor.Clear();
            taskCursor.Clear();
        }
        Update(x => x.Ended is null ? x : x with { Ended = null });
        ForgetEndedBlocks();
        StopEvents();
        lock (timelines) timelines.Clear();
        EndOutputs(null);
        // An upload to the hub or database of before stops (the Mac's forgetFilesOfAnotherFleet): its number would name a
        // file of no fleet that this PC reads now.
        StopUploads();
        keptDatabase = null;
        Remove("chats.json");
        var hadAnswerDrafts = false;
        Update(x =>
        {
            hadAnswerDrafts = !x.AnswerDrafts.IsEmpty;
            return x with
            {
                Fleet = keepSnapshot ? x.Fleet : null,
                ScreenDB = null,
                SnapshotAt = keepSnapshot ? x.SnapshotAt : null,
                Chats = ImmutableDictionary<string, ChatPageState>.Empty,
                TaskPages = ImmutableDictionary<long, TaskPageState>.Empty,
                Delivered = null,
                AnswersTaken = ImmutableDictionary<long, PendingRequest>.Empty,
                // the words under a card belong to the card of that generation, and its talk too, which a new generation
                // numbers anew
                ClarifyDrafts = ImmutableDictionary<long, string>.Empty,
                ClarifyGiven = ImmutableDictionary<long, int>.Empty,
                // and the words and quotes of a task's guidance box, whose task number another database gives to another
                // task (the Mac keys them task:<db>:<id>)
                GuidanceDrafts = ImmutableDictionary<long, string>.Empty,
                Quotes = x.Quotes.RemoveRange(x.Quotes.Keys.Where(box => box.StartsWith("task:", StringComparison.Ordinal))),
                TalkTaken = ImmutableDictionary<long, ValueList<NeedMessage>>.Empty,
                LaterTaken = ImmutableDictionary<long, double>.Empty,
                // what an Undo gave back belongs to that generation's card too
                Undone = ImmutableDictionary<long, UndoneAnswer>.Empty,
                // and the presses and answer drafts on cards, which another database numbers anew (CLI-10).
                // On a cold start where snapshot.json/chats.json are missing while drafts.json survived, clearing
                // unverified drafts avoids cross-generation leakage because drafts.json carries no database ID.
                Presses = ImmutableDictionary<long, QuestionPresses>.Empty,
                AnswerDrafts = ImmutableDictionary<long, string>.Empty,
            };
        });
        if (hadAnswerDrafts) KeepDrafts();
    }

    // ---------------------------------------------------------------- the pages

    private async Task ReadChatAsync(string agent, Uri requested, string database)
    {
        int epoch;
        double? since;
        lock (stateGate)
        {
            epoch = pageEpoch;
            since = chatCursor.TryGetValue(agent, out var cursor) ? cursor : null;
        }
        var page = await client.ChatAsync(requested, key, database, agent, since);
        if (epoch != Volatile.Read(ref pageEpoch) || State.Hub != requested || State.Fleet?.Db != database) return;
        var window = RememberChatWindow(requested, database, agent, since, page, epoch);
        lock (stateGate)
        {
            if (epoch != pageEpoch) return;     // a reset took the chat rows out, or let them give way, meanwhile
            chatCursor[agent] = Math.Max(page.Cursor, chatCursor.GetValueOrDefault(agent));
        }
        var changed = false;
        Update(x =>
        {
            var held = x.Items(agent).ToList();
            var gap = since is null && page.Items.Count > 0 && held.Count > 0 && page.Items[0].Ts > held[^1].Ts;
            if (gap) held = [];
            var wasWhole = x.Chats.TryGetValue(agent, out var before) && before.Whole;
            var whole = since is null ? page.Items.Count < StoreState.ChatFirstPage || (wasWhole && !gap) : wasWhole;
            var latest = new Dictionary<string, MobileChatItem>();
            foreach (var item in page.Items) latest[item.Id] = item;
            var items = held.Select(i => latest.TryGetValue(i.Id, out var newer) ? newer : i).ToList();
            var known = items.Select(i => i.Id).ToHashSet();
            items.AddRange(page.Items.Where(i => !known.Contains(i.Id)));
            var read = window ?? items.OrderBy(i => i.Ts).ThenBy(i => i.Id, StringComparer.Ordinal).ToList();
            var delivered = x.Delivered;
            if (delivered is not null && (delivered.Recipient ?? "manager") == agent && Holds(delivered, read)) delivered = null;
            var list = ValueList.Of(read);
            changed = !x.Chats.TryGetValue(agent, out var old) || old.Whole != whole ||
                      !old.Items.Equals(list) && !SameItems(old.Items, list);
            return changed ? x with { Chats = x.Chats.SetItem(agent, new ChatPageState { Agent = agent, Items = list, Whole = whole }), Delivered = delivered }
                           : x with { Delivered = delivered };
        });
        if (changed) KeepChats();
    }

    private static bool SameItems(IReadOnlyList<MobileChatItem> a, IReadOnlyList<MobileChatItem> b) =>
        a.Count == b.Count && a.Zip(b).All(p => RecordValues.Equal(p.First, p.Second));

    private async Task ReadTaskAsync(long id, Uri requested, string database)
    {
        var epoch = Volatile.Read(ref pageEpoch);
        long since;
        lock (stateGate) since = taskCursor.GetValueOrDefault(id);
        var page = await client.TaskAsync(requested, key, database, id, since);
        if (epoch != Volatile.Read(ref pageEpoch) || State.Hub != requested || State.Fleet?.Db != database) return;
        lock (stateGate) taskCursor[id] = Math.Max(page.Cursor, taskCursor.GetValueOrDefault(id));
        Update(x =>
        {
            var notes = x.TaskPages.TryGetValue(id, out var old) ? old.Notes.ToList() : [];
            var known = notes.Select(n => n.Id).ToHashSet();
            notes.AddRange(page.Notes.Where(n => !known.Contains(n.Id)));
            return x with
            {
                TaskPages = x.TaskPages.SetItem(id, new TaskPageState
                {
                    Task = page.Task,
                    Notes = ValueList.Of(notes.OrderBy(n => n.Id)),
                    Holds = ValueList.Of(page.Holds),
                    Outcomes = ValueList.Of(page.Outcomes),
                    Permissions = ValueList.Of(page.Permissions ?? []),
                    Steers = ValueList.Of(page.Steers ?? []),
                    Subtasks = page.Subtasks is { } subtasks ? ValueList.Of(subtasks) : null,
                    ParentTask = page.ParentTask,
                    Activity = old?.Activity ?? KeptActivity(id),
                    ActivityError = old?.ActivityError,
                }),
            };
        });
    }

    /// <summary>The other chats whose newest line is newer than what this device holds, and those that a reset under the
    /// same logins left to read again (<see cref="ReadPagesAgain"/>), one after another in the background, so that a
    /// chat opens already drawn. A failure is quiet: the next pass tries again.</summary>
    private void ReadChangedChats(Uri requested, string database)
    {
        var s = State;
        Dictionary<string, double> readAt;
        lock (stateGate) readAt = new Dictionary<string, double>(chatsReadAt);
        bool Newer(MobileAgent a) => a.Last is not null && readAt.GetValueOrDefault(a.Name, double.NaN) != a.Last.Ts &&
                                     a.Last.Ts > (s.Items(a.Name).LastOrDefault()?.Ts ?? 0);
        var changed = (s.Fleet?.Agents ?? []).Where(a => a.Name != s.OpenChat && (Newer(a) || ChatAgain(a.Name)))
            .Select(a => (a.Name, a.Last?.Ts ?? double.NaN)).ToList();
        if (changed.Count == 0) return;
        CancellationTokenSource? old;
        // **One background read at a time**: its start and the end of the one before are one step under the loops'
        // lock, so two passes at once never read the chats twice, and the cancel of the read before is not lost.
        lock (lifeGate)
        {
            if (disposed || chatsRead is { Reading.IsCompleted: false }) return;
            old = chatsRead?.Cancel;
            var cancel = new CancellationTokenSource();
            var token = cancel.Token;
            chatsRead = (Task.Run(async () =>
            {
                foreach (var (name, ts) in changed)
                {
                    if (token.IsCancellationRequested || State.Hub != requested || State.Fleet?.Db != database) return;
                    try { await ReadChatAsync(name, requested, database); }
                    catch (Exception e) when (e is HubException or IOException) { return; }
                    lock (stateGate) if (!token.IsCancellationRequested) chatsReadAt[name] = ts;
                }
            }), cancel);
        }
        End(old);
    }

    /// <summary>The background read of the other chats stops (the window went behind, a new generation, a reset): its
    /// cancel ends when the next read takes its place, or at the store's end.</summary>
    private void CancelChats()
    {
        CancellationTokenSource? cancel;
        lock (lifeGate) cancel = chatsRead?.Cancel;
        Stop(cancel);
    }

    /// <summary>GET /ui/mobile/ended when the reading's `ended_mark` is not the mark of the ended read that the store
    /// holds (owner API 1.166), so the Ended lane counts and opens every ended task as the Mac's does. A hub with
    /// `ended_blocks` (owner API 1.270) gives the heads of the newest ids, and the store reads the older ones in blocks
    /// when the window's `older` mark is not the one that its blocks are current at (<see cref="EndedBlocks"/>), so no
    /// read grows with the fleet's history. A hub without `mobile_ended` keeps the lane on the reading's 20 newest. A
    /// failure is quiet: the lane keeps what it had, and the next pass tries again.</summary>
    private async Task ReadEndedAsync(Uri requested, string database)
    {
        var s = State;
        var blocks = endedBlocks;
        if (s.Fleet is not { EndedMark: { } mark } fleet || !fleet.Offers("mobile_ended") ||
            s.Ended is { } held && held.Db == database && held.Mark == mark && !blocks.IsBehind) return;
        try
        {
            if (!fleet.Offers("ended_blocks"))
            {
                var reading = await client.EndedAsync(requested, key, database);
                if (!Reads(blocks, requested, database)) return;
                // Every head, with no `older`: the blocks of an earlier read go, with their files, and with them a read of
                // the blocks that waits, which would read every head at each pass.
                foreach (var from in blocks.See(reading)) Remove(EndedFile(from));
                Update(x => x with { Ended = reading });
                return;
            }
            var window = await client.EndedWindowAsync(requested, key, database);
            if (!Reads(blocks, requested, database)) return;
            foreach (var from in blocks.See(window)) Remove(EndedFile(from));
            if (blocks.IsBehind)
            {
                try { await ReadEndedBlocksAsync(blocks, requested, database); }
                catch (Exception e) when (e is HubException or IOException) { }    // the next pass reads them again
                if (!Reads(blocks, requested, database)) return;
            }
            Update(x => x with { Ended = blocks.Join(window, x.Ended) });
        }
        catch (Exception e) when (e is HubException or IOException) { }
    }

    /// <summary>The list of the blocks of ended heads, then each block whose mark differs from the one held, the newest
    /// first: each one that comes is kept in the folder, and the file of a block that the list no longer names goes. A
    /// block whose own answer fails does not stop the others (<see cref="EndedBlocks.BlockFailed"/>); every other failure
    /// ends this read.</summary>
    private async Task ReadEndedBlocksAsync(EndedBlocks blocks, Uri requested, string database)
    {
        var list = await client.EndedBlocksAsync(requested, key, database);
        if (!Reads(blocks, requested, database)) return;
        foreach (var entry in blocks.Wanted(list))
        {
            EndedBlock block;
            try
            {
                block = await client.EndedBlockAsync(requested, key, database, entry.From, list.Block);
            }
            catch (HubException e) when (EndedBlocks.BlockFailed(e))
            {
                blocks.Fail(entry);
                continue;
            }
            if (!Reads(blocks, requested, database)) return;
            if (blocks.Take(block)) KeepEndedBlock(requested, block);
        }
        foreach (var from in blocks.Finish(list)) Remove(EndedFile(from));
    }

    /// <summary>Whether a read of the ended heads still reads for the store: its hub, its generation and its blocks.</summary>
    private bool Reads(EndedBlocks blocks, Uri requested, string database) =>
        State.Hub == requested && State.Fleet?.Db == database && ReferenceEquals(blocks, endedBlocks);

    // ---------------------------------------------------------------- the kept blocks of ended heads

    /// <summary>The folder of the blocks of ended heads (owner API 1.270): one file for each block, with the hub that
    /// gave it, so that a start reads only the blocks that changed.</summary>
    private const string EndedFolder = "ended";

    private static string EndedFile(long from) =>
        Path.Combine(EndedFolder, from.ToString(CultureInfo.InvariantCulture) + ".json");

    private void KeepEndedBlock(Uri hub, EndedBlock block)
    {
        try
        {
            Directory.CreateDirectory(Path.Combine(settings.Folder, EndedFolder));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return;
        }
        Keep(EndedFile(block.From), JsonSerializer.SerializeToUtf8Bytes(new KeptEndedBlock(hub.ToString(), block),
                                                                         CoreJson.Default.KeptEndedBlock));
    }

    /// <summary>The kept blocks of this hub and generation, each held to the rules of its read; the file of any other
    /// block goes.</summary>
    private List<EndedBlock> KeptEndedBlocks(Uri hub, string database)
    {
        var kept = new List<EndedBlock>();
        string[] files;
        try
        {
            var folder = Path.Combine(settings.Folder, EndedFolder);
            files = Directory.Exists(folder) ? Directory.GetFiles(folder, "*.json") : [];
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return kept;
        }
        foreach (var file in files)
        {
            var name = Path.Combine(EndedFolder, Path.GetFileName(file));
            if (Read(name, CoreJson.Default.KeptEndedBlock) is { Block: { } block } held && held.Hub == hub.ToString() &&
                block.Db == database && name == EndedFile(block.From) && block.From >= 0 && block.Mark.Length > 0 &&
                HubClient.AreEndedHeads(block.Tasks) && block.Tasks.All(t => t.Id >= block.From))
                kept.Add(block);
            else
                Remove(name);
        }
        return kept;
    }

    /// <summary>The blocks of a hub or a generation that the store no longer reads go, with their folder.</summary>
    private void ForgetEndedBlocks()
    {
        endedBlocks = new EndedBlocks();
        try
        {
            Directory.Delete(Path.Combine(settings.Folder, EndedFolder), recursive: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    // ---------------------------------------------------------------- the steps and the checked outputs

    /// <summary>The reading may have turned old or current, the open task changed, or the window came to the front: the
    /// events loop starts, keeps or stops, and checked outputs that the store holds go when the reading turns old.</summary>
    private void AgeChanged()
    {
        FollowEvents();
        var s = State;
        var fresh = s.IsFresh(clock.Now);
        bool turnedOld;
        lock (gate)
        {
            turnedOld = outputsWereFresh && !fresh;
            outputsWereFresh = fresh;
        }
        if (turnedOld && s.OpenTask is { } task && s.TaskPages.TryGetValue(task, out var page) && page.Task.Accepted == 1)
            EndOutputs(new OutputsState { Task = task, Error = OutputWords.Discarded });
    }

    /// <summary>The record of the open task is read while the window is not behind, the reading is current and the hub
    /// keeps a thread's events (`thread_events`), as the Mac's TaskView.readActivity: every 3 seconds, until a read after
    /// the task ended brings no more.</summary>
    private void FollowEvents()
    {
        var s = State;
        (Uri, string, long, bool)? want = !disposed && !behind && s.OpenTask is { } task && s.Hub is { } hub &&
                                          s.Fleet?.Db is { } database && s.Offers("thread_events") && s.IsFresh(clock.Now)
            ? (hub, database, task, TaskIsOver(s, task)) : null;
        CancellationTokenSource? old;
        lock (eventsGate)
        {
            if (want == eventsKey) return;
            old = eventsCancel;
            eventsCancel = null;
            eventsKey = want;
            if (want is { } at)
            {
                var cancel = eventsCancel = new CancellationTokenSource();
                var token = cancel.Token;
                _ = Task.Run(() => ReadEventsAsync(at, token));
            }
        }
        End(old);
    }

    private void StopEvents()
    {
        CancellationTokenSource? old;
        lock (eventsGate)
        {
            old = eventsCancel;
            eventsCancel = null;
            eventsKey = null;
        }
        End(old);
    }

    private static bool TaskIsOver(StoreState s, long task) =>
        s.TaskPages.TryGetValue(task, out var page) ? page.Task.IsTerminal
        : s.AllTasks().FirstOrDefault(t => t.Id == task)?.IsTerminal == true;

    private TaskActivity? KeptActivity(long task)
    {
        lock (timelines) return timelines.TryGetValue(task, out var kept) ? TaskActivity.Of(kept.Timeline, kept.Cursor) : null;
    }

    /// <summary>The first read keeps nothing until it has every page (in pages of the hub's most); each later read asks
    /// for 200 after the newest event, and one that brings nothing keeps nothing. A failure tries again in 3 seconds; one
    /// in the first read keeps what came, so the thread shows.</summary>
    private async Task ReadEventsAsync((Uri Hub, string Database, long Task, bool Over) at, CancellationToken cancel)
    {
        ActivityTimeline? building;
        long built = 0;
        lock (timelines) building = timelines.ContainsKey(at.Task) ? null : new ActivityTimeline();
        while (!cancel.IsCancellationRequested)
        {
            try
            {
                long cursor;
                if (building is not null) cursor = built;
                else lock (timelines) cursor = timelines.TryGetValue(at.Task, out var kept) ? kept.Cursor : 0;
                var page = await client.TaskEventsAsync(at.Hub, key, at.Database, at.Task, cursor,
                                                        building is not null ? TaskEventPage.Most : 200, cancel);
                if (cancel.IsCancellationRequested || State.Hub != at.Hub || State.Fleet?.Db != at.Database) return;
                ActivityFailed(at.Task, null);
                if (building is not null)
                {
                    building.Append(page.Events);
                    built = page.Next;
                    if (page.More) continue;
                    KeepActivity(at.Task, building, built);
                    building = null;
                }
                else
                {
                    var changed = false;
                    lock (timelines)
                    {
                        if (timelines.TryGetValue(at.Task, out var kept))
                        {
                            var fresh = page.Events.Where(e => e.Id > kept.Cursor).ToList();
                            kept.Timeline.Append(fresh);
                            timelines[at.Task] = (kept.Timeline, Math.Max(kept.Cursor, page.Next));
                            changed = fresh.Count > 0;
                        }
                    }
                    if (changed) PublishActivity(at.Task);
                }
                if (page.More) continue;
                if (TaskIsOver(State, at.Task)) return;
            }
            catch (OperationCanceledException) { return; }
            catch (Exception e) when (e is HubException or IOException)
            {
                if (cancel.IsCancellationRequested) return;
                ActivityFailed(at.Task, StepWords.Said(e) ?? StepWords.Unavailable);
                if (building is not null)
                {
                    KeepActivity(at.Task, building, built);
                    building = null;
                }
            }
            try { await clock.Delay(TimeSpan.FromSeconds(3), cancel); }
            catch (OperationCanceledException) { return; }
        }
    }

    /// <summary>The words of the last failed read of a task's record, or null once one answers.</summary>
    private void ActivityFailed(long task, string? words) =>
        Update(x => x.TaskPages.TryGetValue(task, out var page) && page.ActivityError != words
            ? x with { TaskPages = x.TaskPages.SetItem(task, page with { ActivityError = words }) } : x);

    private void KeepActivity(long task, ActivityTimeline timeline, long cursor)
    {
        lock (timelines) timelines[task] = (timeline, cursor);
        PublishActivity(task);
    }

    private void PublishActivity(long task)
    {
        var activity = KeptActivity(task);
        Update(x => activity is not null && x.TaskPages.TryGetValue(task, out var page)
            ? x with { TaskPages = x.TaskPages.SetItem(task, page with { Activity = activity }) } : x);
    }

    /// <summary>"View outputs" or "Reload outputs" (ArtifactPreview.list): everything held goes, then the list of the open
    /// task's checked files is read.</summary>
    public Task ListOutputsAsync()
    {
        var s = State;
        if (s.OpenTask is not { } task || s.Hub is not { } hub || s.Fleet?.Db is not { } database) return Task.CompletedTask;
        return ReadOutputsAsync(new OutputsState { Task = task, Loading = OutputWords.LoadingList },
                                cancel => client.TaskArtifactsAsync(hub, key, database, task, cancel),
                                (o, list) => o with { Files = ValueList.Of(list.Artifacts), Listed = true, Loading = null },
                                (o, e) => o with { Error = e.Message, Loading = null });
    }

    /// <summary>"View" on a file (ArtifactPreview.view): the list stays; the file is read and verified. A list that changed
    /// or a response of another hub, generation, task or revision takes the list with it.</summary>
    public Task ViewOutputAsync(ArtifactFile file)
    {
        var s = State;
        if (s.OpenTask is not { } task || s.Hub is not { } hub || s.Fleet?.Db is not { } database) return Task.CompletedTask;
        var held = s.Outputs is { } o && o.Task == task ? o : new OutputsState { Task = task };
        return ReadOutputsAsync(held with { Opened = null, Error = null, Loading = OutputWords.LoadingFile },
                                cancel => client.TaskArtifactAsync(hub, key, database, task, file, cancel),
                                (o, content) => o with { Opened = content, Loading = null },
                                (o, e) => e is OutputException { Kind: OutputException.Problem.Stale or OutputException.Problem.Identity }
                                    ? o with { Error = e.Message, Loading = null, Files = ValueList<ArtifactFile>.Empty, Listed = false }
                                    : o with { Error = e.Message, Loading = null });
    }

    /// <summary>Close, or Cancel while a read runs (ArtifactPreview.clear): everything held goes.</summary>
    public void CloseOutputs() => EndOutputs(null);

    /// <summary>**One read of the checked outputs** (<see cref="OutputsRead"/>): it takes the place of the read before in
    /// the step that shows <paramref name="begin"/>, and its answer or its failure counts only while it is the newest
    /// read. A cancel by a newer read, Close or the store's end keeps nothing.</summary>
    private async Task ReadOutputsAsync<T>(OutputsState begin, Func<CancellationToken, Task<T>> read,
                                           Func<OutputsState, T, OutputsState> took, Func<OutputsState, Exception, OutputsState> failed)
    {
        var (operation, cancel) = BeginOutputs(begin);
        try
        {
            var answer = await read(cancel);
            Outputs(operation, o => took(o, answer));
        }
        catch (OperationCanceledException) { }
        catch (Exception e) when (e is OutputException or HubException or IOException)
        {
            Outputs(operation, o => failed(o, e));
        }
        finally
        {
            OutputsEnded(operation);
        }
    }

    private (long Operation, CancellationToken Cancel) BeginOutputs(OutputsState begin)
    {
        var cancel = new CancellationTokenSource();
        var token = cancel.Token;
        CancellationTokenSource? old = null;
        long operation = 0;
        Update(x =>
        {
            old = outputsRead.Cancel;
            operation = outputsRead.Operation + 1;
            outputsRead = new OutputsRead(operation, cancel);
            return x with { Outputs = begin };
        });
        End(old);
        return (operation, token);
    }

    private void EndOutputs(OutputsState? outputs)
    {
        CancellationTokenSource? old = null;
        Update(x =>
        {
            old = outputsRead.Cancel;
            outputsRead = new OutputsRead(outputsRead.Operation + 1, null);
            return x.Outputs == outputs ? x : x with { Outputs = outputs };
        });
        End(old);
    }

    /// <summary>Read <paramref name="operation"/> ended: its cancel goes, unless a newer read took its place (that one
    /// ended it then).</summary>
    private void OutputsEnded(long operation)
    {
        CancellationTokenSource? done = null;
        lock (gate)
        {
            if (outputsRead.Operation == operation)
            {
                done = outputsRead.Cancel;
                outputsRead = outputsRead with { Cancel = null };
            }
        }
        done?.Dispose();
    }

    /// <summary>An answer of output read <paramref name="operation"/>, kept only while it is the newest: the look and the
    /// change are one step under <see cref="gate"/>, as the start of a newer read is.</summary>
    private void Outputs(long operation, Func<OutputsState, OutputsState> change) =>
        Update(x => outputsRead.Operation == operation && x.Outputs is { } o ? x with { Outputs = change(o) } : x);

    // ---------------------------------------------------------------- the wait

    /// <summary>Starts, keeps or stops the wait on GET /ui/wait, from the token of the newest body.</summary>
    private void Follow()
    {
        var s = State;
        var token = s.Offers(LiveChanges.Feature) ? LiveToken.Parse(s.Fleet?.Token) : null;
        StateCursor? cursor;
        lock (stateGate) cursor = stateDB?.Cursor;
        bool stream = s.Offers(StateStreamFeature) && cursor is not null;
        WatchPhase.Watching? started = null;
        CancellationToken cancel = default;
        List<CancellationTokenSource> ended;
        // **The look and the move are one step** (WatchPhase): two reads at once start one wait, and the wait that a
        // new one takes the place of always ends.
        lock (lifeGate)
        {
            if (disposed) return;
            if (watch is WatchPhase.Watching w && w.Hub == s.Hub && w.Database == s.Fleet?.Db && token is not null && w.Stream == stream)
                return;
            if (watch is WatchPhase.Idle && token is null) return;
            ended = StopWatchingLocked();
            if (token is not null && s.Fleet?.Db is { } database && s.Hub is { } hub)
            {
                var source = new CancellationTokenSource();
                cancel = source.Token;
                watch = started = new WatchPhase.Watching(++watches, hub, database, stream, source);
            }
        }
        foreach (var source in ended) End(source);
        if (started is null) return;
        _ = stream ? WatchStateAsync(started, cursor!, cancel) : WatchAsync(started, token!, cancel);
    }

    private void StopWatching()
    {
        List<CancellationTokenSource> ended;
        lock (lifeGate) ended = StopWatchingLocked();
        foreach (var source in ended) End(source);
    }

    /// <summary>The wait goes, with the wake that it held, under <see cref="lifeGate"/>: their cancels, for the caller to
    /// end once it lets the lock go.</summary>
    private List<CancellationTokenSource> StopWatchingLocked()
    {
        var ended = new List<CancellationTokenSource>(2);
        if (watch is WatchPhase.Watching w) ended.Add(w.Cancel);
        if (heldWake is { } held) ended.Add(held);
        watch = WatchPhase.Idle.Instance;
        heldWake = null;
        cap.Reset();
        return ended;
    }

    /// <summary>The wait <paramref name="watching"/> is still the store's own.</summary>
    private bool IsWatching(WatchPhase.Watching watching) => ReferenceEquals(watch, watching);

    /// <summary>The wait <paramref name="watching"/> ends by itself (another generation, a stream that ended): the store
    /// waits on nothing until the next read starts the wait that fits (<see cref="Follow"/>). A wait that another took the
    /// place of changes nothing.</summary>
    private void EndWatch(WatchPhase.Watching watching)
    {
        lock (lifeGate)
        {
            if (!ReferenceEquals(watch, watching)) return;
            watch = WatchPhase.Idle.Instance;
        }
        End(watching.Cancel);
    }

    private async Task WatchAsync(WatchPhase.Watching watching, LiveToken from, CancellationToken cancel)
    {
        var live = new LiveWatch(from);
        while (!cancel.IsCancellationRequested && IsWatching(watching))
        {
            try
            {
                var started = clock.Uptime;
                var answer = await client.WaitAsync(watching.Hub, key, watching.Database, live.Since, LiveChanges.Wait, cancel);
                if (cancel.IsCancellationRequested || !IsWatching(watching)) return;
                if (answer.IsGenerationChanged)
                {
                    EndWatch(watching);
                    Woke();
                    return;
                }
                var step = live.Answered(answer.Token!, clock.Uptime - started, Random.Shared.NextDouble());
                if (step.Kind == WatchStep.Kinds.Wake) Woke();
                else if (step.Kind == WatchStep.Kinds.Pause) await clock.Delay(TimeSpan.FromSeconds(step.Pause), cancel);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception e) when (e is HubException or IOException)
            {
                if (cancel.IsCancellationRequested || !IsWatching(watching)) return;
                try { await clock.Delay(TimeSpan.FromSeconds(live.Failed(Random.Shared.NextDouble())), cancel); }
                catch (OperationCanceledException) { return; }
            }
        }
    }

    /// <summary>A wake reads at once, at most once in two seconds; the wakes inside them fold into one at their end. The
    /// cap and the wake that it holds change only under <see cref="lifeGate"/>: a wait, a stream and the store's own
    /// stop wake it from several threads.</summary>
    private void Woke()
    {
        WakeAnswer answer;
        CancellationTokenSource? held = null;
        CancellationToken token = default;
        lock (lifeGate)
        {
            if (disposed) return;
            answer = cap.Wake(clock.Uptime);
            if (answer.Kind == WakeAnswer.Kinds.At)
            {
                held = heldWake = new CancellationTokenSource();
                token = held.Token;
            }
        }
        if (answer.Kind == WakeAnswer.Kinds.Now) { _ = RefreshAsync(); return; }
        if (held is null) return;
        _ = Task.Run(async () =>
        {
            try
            {
                await clock.Delay(TimeSpan.FromSeconds(Math.Max(0, answer.At - clock.Uptime)), token);
            }
            catch (OperationCanceledException) { return; }
            lock (lifeGate)
            {
                // a stop of the wait took this wake with it: it reads nothing
                if (!ReferenceEquals(heldWake, held)) return;
                heldWake = null;
                cap.Fired(clock.Uptime);
            }
            held.Dispose();
            await RefreshAsync();
        });
    }

    // ---------------------------------------------------------------- the notifications

    private NotificationLedger ledger = new();

    /// <summary>The notifications that a new body brings, by the ledger that stays between starts.</summary>
    private void Notify(Uri hub, MobileSnapshot fleet)
    {
        IReadOnlyList<Notice> due;
        byte[] kept;
        lock (ledger)
        {
            due = Notifications.Due(ledger, hub, fleet, AgentBook.Of(fleet));
            kept = JsonSerializer.SerializeToUtf8Bytes(new KeptLedger(ledger.Seen, ledger.Warnings), CoreJson.Default.KeptLedger);
        }
        Keep("notifications.json", kept);
        if (due.Count == 0) return;
        try { Notified?.Invoke(this, due); }
        catch (Exception) when (!disposed) { }
    }

    // ---------------------------------------------------------------- the seen marks

    /// <summary>The open chat's replies are seen; a new hub or generation takes the replies that it has as seen.</summary>
    private void MarkRepliesSeen()
    {
        StoreState? after = null;
        Update(x =>
        {
            if (x.Fleet is not { } fleet || x.Hub is null) return x;
            var context = $"{x.Hub}\n{fleet.Db}";
            var seen = x.SeenContext == context ? x.Seen : ImmutableDictionary<string, double>.Empty;
            if (x.SeenContext != context)
                foreach (var a in fleet.Agents) if (a.Last is { Side: "agent" } last) seen = seen.SetItem(a.Name, last.Ts);
            if (!behind && x.OpenChat is { } open && x.Agent(open)?.Last is { Side: "agent" } l) seen = seen.SetItem(open, l.Ts);
            if (x.SeenContext == context && seen.Count == x.Seen.Count && seen.All(p => x.Seen.GetValueOrDefault(p.Key, -1) == p.Value))
                return x;
            return after = x with { Seen = seen, SeenContext = context };
        });
        if (after is not null)
            Keep("seen.json", JsonSerializer.SerializeToUtf8Bytes(
                new KeptSeen(after.SeenContext, new Dictionary<string, double>(after.Seen)), CoreJson.Default.KeptSeen));
    }

    // ---------------------------------------------------------------- drafts and files

    /// <summary>His words in a chat's box, as he types them; the version of the state that took them (<see cref="Update"/>).</summary>
    public long SetDraft(string agent, string text)
    {
        var key = KeyInText.Contains(ChatQuote.OwnerTypedText(State.QuotesFor("agent:" + agent), text));
        var version = Update(x => x with
        {
            Drafts = text.Length == 0 ? x.Drafts.Remove(agent) : x.Drafts.SetItem(agent, text),
            KeyDrafts = key ? x.KeyDrafts.Add(KeyHold.Chat(agent)) : x.KeyDrafts,
        });
        KeepDrafts();
        return version;
    }

    public void AddQuote(string composer, ChatQuote quote)
    {
        Update(x =>
        {
            var next = ValueList.Of(x.QuotesFor(composer).Append(quote));
            var quotes = x.Quotes.SetItem(composer, next);
            var keyDrafts = x.KeyDrafts;
            if (composer.StartsWith("agent:", StringComparison.Ordinal))
            {
                var agent = composer["agent:".Length..];
                if (KeyInText.Contains(ChatQuote.OwnerTypedText(next, x.Drafts.GetValueOrDefault(agent, ""))))
                    keyDrafts = keyDrafts.Add(KeyHold.Chat(agent));
            }
            return x with { Quotes = quotes, KeyDrafts = keyDrafts };
        });
    }

    public void UpdateQuote(string composer, Guid id, string reply)
    {
        Update(x =>
        {
            var list = x.QuotesFor(composer);
            if (list.Count == 0) return x;
            var trimmed = BoxDraft.Lines(reply).Trim();
            var next = ValueList.Of(list.Select(q => q.Id == id ? q with { Reply = trimmed } : q));
            var quotes = x.Quotes.SetItem(composer, next);
            var keyDrafts = x.KeyDrafts;
            if (composer.StartsWith("agent:", StringComparison.Ordinal))
            {
                var agent = composer["agent:".Length..];
                if (KeyInText.Contains(ChatQuote.OwnerTypedText(next, x.Drafts.GetValueOrDefault(agent, ""))))
                    keyDrafts = keyDrafts.Add(KeyHold.Chat(agent));
            }
            return x with { Quotes = quotes, KeyDrafts = keyDrafts };
        });
    }

    public void RemoveQuote(string composer, Guid id)
    {
        Update(x =>
        {
            var list = x.QuotesFor(composer);
            if (list.Count == 0) return x;
            var kept = list.Where(q => q.Id != id).ToList();
            return x with { Quotes = kept.Count == 0 ? x.Quotes.Remove(composer) : x.Quotes.SetItem(composer, ValueList.Of(kept)) };
        });
    }

    /// <summary>The words of a task's guidance box, as he types them (<see cref="StoreState.GuidanceDrafts"/>); the version
    /// of the state that took them (<see cref="Update"/>).</summary>
    public long SetGuidanceDraft(long task, string text) =>
        Update(x => text.Length == 0
            ? x.GuidanceDrafts.ContainsKey(task) ? x with { GuidanceDrafts = x.GuidanceDrafts.Remove(task) } : x
            : x with { GuidanceDrafts = x.GuidanceDrafts.SetItem(task, text) });

    public void ClearQuotes(string composer)
    {
        Update(x => x.Quotes.ContainsKey(composer) ? x with { Quotes = x.Quotes.Remove(composer) } : x);
    }

    public void SetAnswerDraft(long need, string text)
    {
        // **While his answer waits on its card (Hold), the draft is the store's**: its box is folded, and the one change
        // that comes is the view's own (the box that empties at his Send), so his typed words stay in the draft and in
        // its file until the outbox has them.
        if (State.AnswerHeldOn(need) is not null) return;
        WriteDraft(need, BoxDraft.Lines(text));
    }

    private void WriteDraft(long need, string text)
    {
        var key = KeyInText.Contains(text);
        Update(x => x with
        {
            AnswerDrafts = text.Length == 0 ? x.AnswerDrafts.Remove(need) : x.AnswerDrafts.SetItem(need, text),
            KeyDrafts = key ? x.KeyDrafts.Add(KeyHold.Answer(need)) : x.KeyDrafts,
        });
        KeepDrafts();
    }

    /// <summary>A press on a card's link Needs clarification: its field stands in the link's place, with the words that
    /// he left there, while the card takes a message (owner feature `need_clarify`). True when the field stands now.</summary>
    public bool OpenClarify(long need)
    {
        Update(x => x.ClarifyDrafts.ContainsKey(need) || x.Fleet?.Needs.FirstOrDefault(n => n.Id == need)?.Clarifies(x.Fleet) != true
            ? x : x with { ClarifyDrafts = x.ClarifyDrafts.SetItem(need, "") });
        return State.ClarifyDrafts.ContainsKey(need);
    }

    /// <summary>His words in a card's field of Needs clarification, kept as he types: in memory only, never in the
    /// drafts' file (<see cref="StoreState.ClarifyDrafts"/>). The field stays when he empties it.</summary>
    public void SetClarifyDraft(long need, string text)
    {
        text = BoxDraft.Lines(text);
        Update(x => !x.ClarifyDrafts.ContainsKey(need) || x.ClarifyDrafts[need] == text
            ? x : x with { ClarifyDrafts = x.ClarifyDrafts.SetItem(need, text) });
    }

    /// <summary>**"Keep it" of the hold over a box** (<see cref="KeyHold"/>, the Mac's keepHeldKey): the words of
    /// <paramref name="box"/> that look like a key go at his next Send, and no second question comes while the key stays
    /// in the box. Nothing while its words hold no key. The drafts' file still keeps none of them.</summary>
    public void KeepKey(string box) =>
        Update(x => x.KeysKept.Contains(box) || KeyHold.TextOf(x, box) is not { } text || !KeyInText.Contains(text)
            ? x : x with { KeysKept = x.KeysKept.Add(box) });

    /// <summary>Sends one file up for a composer ("agent:&lt;name&gt;" or "need:&lt;id&gt;"), before the message that
    /// carries it. Null when it went; else the owner's words. On a hub with the feature `text_files` (owner API 1.361)
    /// a file of any name goes up as <see cref="MessageAttachment.ToSend"/> says (a text file under its own name; a file
    /// that the hub would refuse, as a ZIP of the app's own when the hub also names `zip_files`, owner API 1.399, and
    /// else not at all), and the picker's <paramref name="mime"/> does not count; on a hub before it, the rule of before:
    /// the picker's type, else the type of the name, and only a type of the table goes.</summary>
    public async Task<string?> AddFileAsync(string composer, string name, byte[] bytes, string? mime = null)
    {
        var s = State;
        if (s.StorageError is not null) return s.StorageError;
        string? refused = null;
        string sendName = "", sendMime = "";
        var sendBytes = bytes;
        var appZip = false;
        if (s.Offers(MessageAttachment.TextFilesFeature))
        {
            // The limit is on the file itself (the rule of Chat and files, 28 November 2026): the app makes no ZIP of a
            // file over it, and the hub reads each entry of a ZIP whole.
            if (bytes.Length == 0 || bytes.Length > MessageAttachment.SizeLimit)
                refused = new AttachmentException(AttachmentException.Problem.TooLarge).Message;
            else
            {
                // Off the window's thread: the check of text and the ZIP of a large file take time. The ZIP of the
                // app's own goes only to a hub that searches each file of a ZIP (zip_files, owner API 1.399).
                var office = s.Offers(MessageAttachment.OfficeFeature);
                var zipFiles = s.Offers(MessageAttachment.ZipFilesFeature);
                try
                {
                    (sendName, sendMime, sendBytes, appZip) = await Task.Run(() => MessageAttachment.ToSend(name, bytes, office, zipFiles));
                }
                catch (AttachmentException e)
                {
                    refused = e.Message;
                }
                catch (Exception)
                {
                    refused = "Cannot keep this file on this PC. Nothing was sent.";
                }
                // The state of now, not of before the wait: he may have added files, or the store's folder may have
                // gone, while this file packed.
                s = State;
                if (s.StorageError is not null) return s.StorageError;
            }
        }
        else
        {
            mime ??= MessageAttachment.MimeFor(name);
            if (mime is null || !MessageAttachment.Types.ContainsKey(mime)) refused = new AttachmentException(AttachmentException.Problem.Type).Message;
            else (sendName, sendMime) = (MessageAttachment.SafeName(name, mime), mime);
        }
        // The limit is on what goes up too: a ZIP of the app's own that is over it does not go.
        if (refused is null && (sendBytes.Length == 0 || sendBytes.Length > MessageAttachment.SizeLimit))
            refused = new AttachmentException(AttachmentException.Problem.TooLarge).Message;
        else if (refused is null && (s.Staged.GetValueOrDefault(composer)?.Count ?? 0) >= MessageAttachment.PerMessage)
            refused = $"A message carries at most {MessageAttachment.PerMessage} files.";
        if (refused is not null)
        {
            Update(x => x with { FileError = refused, FileErrorDetail = null });
            return refused;
        }
        // The bytes wait in the store's folder before anything goes, so a file that he picked stays between starts.
        var file = new StagedFile
        {
            RequestId = Guid.NewGuid(), Name = sendName, Mime = sendMime, Size = sendBytes.Length, AppZip = appZip,
        };
        try
        {
            WriteStaged(file, sendBytes);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            const string words = "Cannot keep this file on this PC. Nothing was sent.";
            Update(x => x with { FileError = words, FileErrorDetail = e.Message });
            return words;
        }
        Update(x => x with
        {
            FileError = null, FileErrorDetail = null,
            Staged = x.Staged.SetItem(composer, ValueList.Of((x.Staged.GetValueOrDefault(composer) ?? ValueList<StagedFile>.Empty).Append(file))),
        });
        KeepStaged();
        return await UploadAsync(composer, file.RequestId);
    }

    /// <summary>Sends one picked file up with its own number (the iPhone's upload): a file that is on the hub never goes
    /// again, and one that goes now does not go twice. Null when it went, or when the PC has no reading to send it
    /// with (it waits); else the words of what failed, which the file also carries. **A ZIP of the app's own goes only
    /// to a hub of now that names `zip_files`** (owner API 1.399): a staged file waits across a change of hub (Use, Start
    /// again) and a release of its hub, and a hub without the feature does not search the ZIP's file, so there it fails
    /// with the words of a type that the hub does not take, and nothing goes; the owner picks the file again.</summary>
    public async Task<string?> UploadAsync(string composer, Guid file)
    {
        var s = State;
        if (s.Staged.GetValueOrDefault(composer)?.FirstOrDefault(f => f.RequestId == file) is not { IsOnHub: false } staged)
            return null;
        if (s.Hub is not { } hub || s.Fleet?.Db is not { } database) return null;
        using var stop = new CancellationTokenSource();
        // **The upload's claim, in one step** (the file in Uploading, and its stop): only a file that is still in its box
        // and not on a hub goes, so an X that took it out before this step leaves nothing to send, and one after it
        // finds the stop (RemoveFile).
        lock (gate)
        {
            if (state.Uploading.Contains(file) ||
                state.Staged.GetValueOrDefault(composer)?.Any(f => f.RequestId == file && !f.IsOnHub) != true)
                return null;
            state = state with { Uploading = state.Uploading.Add(file), Version = state.Version + 1 };
            uploadSends[file] = stop;
        }
        Raise();
        string? failure = null;
        string? auth = null;
        MessageAttachment? sent = null;
        var stopped = false;
        try
        {
            byte[]? bytes = null;
            if (staged.AppZip && !s.Offers(MessageAttachment.ZipFilesFeature))
                failure = new AttachmentException(AttachmentException.Problem.Type).Message;
            else
            {
                try
                {
                    bytes = File.ReadAllBytes(StagedPath(file));
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    // an X that took the file out deleted its bytes: a stop, not a failure
                    if (stop.IsCancellationRequested) stopped = true;
                    else failure = "The bytes of this file are gone from this PC. Pick it again.";
                }
            }
            if (bytes is not null)
            {
                try
                {
                    sent = await client.UploadAsync(hub, key, database, bytes, staged.Name, staged.Mime, file, settings.ClientLabel,
                                                    textFiles: s.Offers(MessageAttachment.TextFilesFeature), cancel: stop.Token);
                }
                catch (AttachmentException e) { failure = e.Message; }
                catch (HubException e) { failure = e.NotSentWords; auth = e.Auth; }
                catch (OperationCanceledException) when (stop.IsCancellationRequested) { stopped = true; }
            }
        }
        finally
        {
            lock (gate)
                if (uploadSends.TryGetValue(file, out var mine) && mine == stop) uploadSends.Remove(file);
            // **A stopped upload** (the Mac's removeStaged and forgetFilesOfAnotherFleet): a file that he took out is gone,
            // with no words; a file that stays (the hub or its database changed) did not go, and the next Send takes it up
            // to the hub of now (FreshFilesAsync), as its Send again does. Also an upload whose stop came before it went:
            // the X deletes the bytes after its stop, so a read of them that fails after the X is a stopped upload too.
            if (sent is null && stop.IsCancellationRequested) stopped = true;
            if (stopped)
                failure = State.Staged.GetValueOrDefault(composer)?.Any(f => f.RequestId == file) == true ? StoreState.ConnectionChanged : null;
            // One change: the upload ends and the file says how it went. The hub's answer names the file: its name and
            // its type are the file's from now on (owner API 1.361: the hub's safe form of the name, cut to 80
            // characters, and the type that it keeps).
            Update(x => Change(x with { Uploading = x.Uploading.Remove(file), AuthProblem = auth ?? x.AuthProblem }, composer, file,
                               f => f with
                               {
                                   File = sent ?? f.File, Name = sent?.Name ?? f.Name, Mime = sent?.Mime ?? f.Mime,
                                   Place = sent is null ? f.Place : StoreState.FilePlace(hub, database),
                                   Failure = sent is null ? failure ?? f.Failure : null,
                               }));
            KeepStaged();
        }
        return failure;
    }

    /// <summary>Takes a picked file out of a composer, with its bytes. **A file that goes up leaves at once, and its upload
    /// stops** (the Mac's and the iPhone's removeStaged): the X did nothing while it went, which was 90 s at most and is
    /// minutes now on a slow link (<see cref="MessageAttachment.FileWhole"/>). A file that is on the hub stays there until
    /// the hub drops it, but no message of this PC names it.
    ///
    /// **The file leaves the box before its upload stops, and its bytes go after that**: a cancel can end the upload at
    /// once, on the thread of the cancel itself, and the upload's end gives "Not sent. The hub connection changed." to a
    /// file that it still finds in the box (<see cref="UploadAsync"/>), so he saw those words for a file that he took out.
    /// The Mac's removeStaged cancels first, but on its main actor, where the upload's end runs only after it.</summary>
    public void RemoveFile(string composer, Guid file)
    {
        // **The file leaves its box and its upload's stop is taken in one step** (UploadAsync's claim): an upload that
        // starts after it finds no file to send, and one that started before it is stopped. The box is kept before the
        // stop, and its bytes go after it.
        CancellationTokenSource? send = null;
        Update(x =>
        {
            uploadSends.TryGetValue(file, out send);
            return x.Staged.TryGetValue(composer, out var files)
                ? x with { Staged = Without(x.Staged, composer, files.Where(f => f.RequestId != file)) }
                : x;
        });
        KeepStaged();
        Stop(send);
        try { File.Delete(StagedPath(file)); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>Stops every upload that runs now (<see cref="uploadSends"/>).</summary>
    private void StopUploads()
    {
        CancellationTokenSource[] all;
        lock (gate) all = [.. uploadSends.Values];
        foreach (var send in all) Stop(send);
    }

    /// <summary>Stops one upload; one that ended meanwhile has nothing to stop.</summary>
    private static void Stop(CancellationTokenSource? send)
    {
        try
        {
            send?.Cancel();
        }
        catch (ObjectDisposedException) { }
    }

    /// <summary>The bytes of a file that a message carries, checked against its size and SHA-256; a file that this
    /// device sent up and still holds comes from its own copy.</summary>
    public async Task<byte[]> FileAsync(MessageAttachment file)
    {
        // **Each read counts** (filesReading): two reads of one file at once (a tile and Save) keep it "Reading" until
        // the last of them ends, never at the end of the first.
        Update(x =>
        {
            filesReading[file.Id] = filesReading.GetValueOrDefault(file.Id) + 1;
            return x with { FilesReading = x.FilesReading.Add(file.Id) };
        });
        try
        {
            var bytes = await ReadFileAsync(file);
            Update(x => FileRead(x, file.Id) with { FilesUnloaded = x.FilesUnloaded.Remove(file.Id) });
            return bytes;
        }
        catch
        {
            // "Not loaded" until a read of it works (MessageFilesView: unloadedFiles).
            Update(x => FileRead(x, file.Id) with { FilesUnloaded = x.FilesUnloaded.Add(file.Id) });
            throw;
        }
    }

    /// <summary>One read of file <paramref name="id"/> ended, under <see cref="gate"/>: the file leaves
    /// <see cref="StoreState.FilesReading"/> with the last of its reads.</summary>
    private StoreState FileRead(StoreState x, long id)
    {
        var left = filesReading.GetValueOrDefault(id) - 1;
        if (left > 0)
        {
            filesReading[id] = left;
            return x;
        }
        filesReading.Remove(id);
        return x with { FilesReading = x.FilesReading.Remove(id) };
    }

    private async Task<byte[]> ReadFileAsync(MessageAttachment file)
    {
        var s = State;
        foreach (var staged in s.Staged.Values.SelectMany(v => v))
        {
            if (staged.Id != file.Id) continue;
            try
            {
                var own = File.ReadAllBytes(StagedPath(staged.RequestId));
                if (file.Matches(own)) return own;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        if (s.Hub is not { } hub || s.Fleet?.Db is not { } database) throw HubException.NoAnswer();
        return await client.AttachmentAsync(hub, key, database, file, s.Offers(MessageAttachment.TextFilesFeature));
    }

    private static StoreState Change(StoreState s, string composer, Guid file, Func<StagedFile, StagedFile> edit) =>
        s.Staged.TryGetValue(composer, out var files) && files.Any(f => f.RequestId == file)
            ? s with { Staged = s.Staged.SetItem(composer, ValueList.Of(files.Select(f => f.RequestId == file ? edit(f) : f))) }
            : s;

    private static ImmutableDictionary<string, ValueList<StagedFile>> Without(
        ImmutableDictionary<string, ValueList<StagedFile>> staged, string composer, IEnumerable<StagedFile> left)
    {
        var list = ValueList.Of(left);
        return list.Count == 0 ? staged.Remove(composer) : staged.SetItem(composer, list);
    }

    private string StagedPath(Guid file) =>
        Path.Combine(settings.Folder, "staged", file.ToString("D", CultureInfo.InvariantCulture));

    private void WriteStaged(StagedFile file, byte[] bytes)
    {
        Directory.CreateDirectory(Path.Combine(settings.Folder, "staged"));
        var path = StagedPath(file.RequestId);
        var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write };
        if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
        using var stream = new FileStream(path, options);
        stream.Write(bytes);
    }

    /// <summary>The staged files' file. **Its look at the state and its write go in one step under <see cref="gate"/>**, as
    /// the drafts' do (R23's readers of round 4): two receipts that wrote it one after the other in the other order left
    /// the older list on disk, and the next start brought back a file that a later receipt took.</summary>
    private void KeepStaged()
    {
        lock (gate)
        {
            var s = state;
            Keep("staged.json", JsonSerializer.SerializeToUtf8Bytes(
                new KeptStaged(s.Staged.ToDictionary(p => p.Key, p => p.Value.Select(f => new KeptFile(f.RequestId, f.Name, f.Mime, f.Size, f.File, f.Failure, f.AppZip, f.Place)).ToList())),
                CoreJson.Default.KeptStaged));
        }
    }

    // ---------------------------------------------------------------- the writes

    // Every write below gives null when it went (or when it is no write that a screen offers now), else the owner's
    // words of why nothing went. A write that comes while another write is on its way, or while the reading waits for
    // a read that comes, waits and goes then, in the order the presses came (StoreState.HoldsWrites).

    /// <summary>Sends the agent's draft (or <paramref name="text"/>) and the files of its composer. **Words that look
    /// like a key wait for his choice** (<see cref="KeyHold"/>): the hold is decided here, at his press, and the write
    /// carries that decision through each turn that it waits behind another write. A file of the composer that went up
    /// to another hub or database goes up again to the hub of now first (<see cref="FreshFilesAsync"/>). **His words
    /// stay in the draft until the outbox has his message** (the Mac's takeWords; <see cref="Queue"/> takes them): a Send
    /// that stops before (a file that left, a file that did not go up again) leaves them there, and the window's box
    /// keeps them. So the draft, its quotes and the key's hold are read in the turn that puts the message in the outbox
    /// (WriteAsync's <c>words</c>, read again under the lock of <see cref="Enqueue"/>), as the Mac reads and takes them in
    /// one turn: words that he typed while a file went up again or while the write waited for its turn go with it, and
    /// words of a key that he typed meanwhile wait for his choice.</summary>
    public async Task<string?> SendMessageAsync(string agent, string? text = null)
    {
        var composer = "agent:" + agent;
        // the words of the message in a state: the draft with its quotes (or text), null while they hold a key that he
        // did not keep
        string? Words(StoreState s)
        {
            var quotes = s.QuotesFor(composer);
            var raw = text ?? s.Drafts.GetValueOrDefault(agent, "");
            if (s.HoldsKey(KeyHold.Chat(agent), text is null ? ChatQuote.OwnerTypedText(quotes, raw) : raw)) return null;
            return text is null ? ChatQuote.Compose(quotes, raw) : raw;
        }
        if (Words(State) is null) return null;
        if (await FreshFilesAsync(composer) is { } waits) return waits;
        var (files, places) = FilesWithPlaces(State, composer);
        return await WriteAsync("", recipient: agent, files: files, places: places, words: Words);
    }

    /// <summary>**A message of the owner's that the app writes for him** (the Mac's <c>FleetStore.say</c>): the line that names
    /// a secret he saved from this chat, its reference and who holds it, never its value (the secure form's <c>say</c>). It
    /// goes the way of every message (the outbox, its receipt and its retry), with no file of the chat's composer, and the
    /// chat's draft stays as it is. True once the hub confirmed it, **and also while it waits in the outbox with no refusal**
    /// (the readers of PC piece U5d): the outbox sends it again by itself, with the same request number, so the form must not
    /// send its line a second time. The Mac's <c>say</c> is false while it waits, and its Try again then sends the line
    /// twice.</summary>
    public async Task<bool> SayAsync(string agent, string text)
    {
        if (State.Fleet?.CanChat(agent) != true || text.Trim().Length == 0) return false;
        var refused = await WriteAsync(text, recipient: agent);
        var s = State;
        if (s.StorageError is not null) return false;
        if (refused is null) return s.Pending is null && s.SendError is null;
        return s.Pending is { Refusal: null, NeedId: null, Command: null } waiting && waiting.Recipient == agent && waiting.Text == text.Trim();
    }

    /// <summary>Sends the typed answer of an open request (its draft, or <paramref name="text"/>) with its files.</summary>
    public Task<string?> AnswerAsync(long need, string? text = null)
    {
        // the hold is decided at his press, as a message's (SendMessageAsync); a held answer's is decided in Hold
        var words = text ?? State.AnswerDrafts.GetValueOrDefault(need, "");
        // on a card with steps his words go at the question at hand, after his presses before it
        return State.HoldsKey(KeyHold.Answer(need), words) ? NoWrite : Answer(need, words, still: null, pressed: State.PressedOn(need));
    }

    /// <summary>His words as the answer, with the box's files; on a card with steps after <paramref name="pressed"/>, his
    /// presses of the questions before the one at hand (owner feature `need_steps`: `steps` with `answer`).</summary>
    private async Task<string?> Answer(long need, string? text, Func<StoreState, bool>? still, IReadOnlyList<int>? pressed = null,
                                       long? scrub = null)
    {
        var item = State.Fleet?.Needs.FirstOrDefault(n => n.Id == need);
        if (item is null) return null;
        var composer = "need:" + need;
        if (await FreshFilesAsync(composer) is { } waits) return waits;
        var (files, places) = FilesWithPlaces(State, composer);
        return await WriteAsync(text ?? State.AnswerDrafts.GetValueOrDefault(need, ""), needId: need, recipient: item.By,
                                files: files, places: places, still: still,
                                steps: pressed is { Count: > 0 } ? pressed.Select(i => (long)i).ToList() : null, scrub: scrub);
    }

    /// <summary>**A file whose number may name another file goes up again before its message** (the Mac's freshFiles
    /// and forgetFilesOfAnotherFleet). A file's number names that file on the hub and database that gave it only
    /// (<see cref="StagedFile.Place"/>), and a staged file stays across Use, Start again, a new database and a start of
    /// the app; on its own hub, an upload that no message carries is deleted after an hour, and a later upload can get
    /// its number. So each staged file of the composer that is on a hub of another place, of a place that this PC did not
    /// keep, or that went up more than <see cref="StoreState.UploadStaysFor"/> before by the hub's clock (the reading's
    /// time less the file's created), goes up again first to the hub of now, under its own request number (the same hub
    /// gives its own row back while it has it), and the message names only numbers of the hub of now. The place of now
    /// is read again before each file: a Use or a sign-out while the file before it went up ends the send there with
    /// "Not sent. The hub connection changed.", and the files after it stay as they were, on their hub with their
    /// numbers, so the next Send takes them up again. Null when each file is fresh on the hub of now, or when there is no
    /// reading (the write's own rules wait for one, and its files' places hold it there: WriteAsync); else the words of
    /// why the message does not go, and nothing goes.</summary>
    private async Task<string?> FreshFilesAsync(string composer)
    {
        var s = State;
        if (s.FilesPlace is not { } here || s.Fleet is not { } fleet) return null;
        // **A file of the composer that went meanwhile stops the send** (the Mac's freshFiles gives nil): he took it out
        // while a file went up again, so the message that he pressed Send for is no longer the one in the box. Nothing
        // goes, with no words: his draft stays.
        var picked = (s.Staged.GetValueOrDefault(composer) ?? ValueList<StagedFile>.Empty).Select(f => f.RequestId).ToList();
        bool Left() => picked.Except((State.Staged.GetValueOrDefault(composer) ?? ValueList<StagedFile>.Empty).Select(f => f.RequestId)).Any();
        // (a file that a request of the outbox carries goes with it, under its number, and never up again for another)
        var away = FilesOnTheirWay(s, composer);
        foreach (var listed in s.Staged.GetValueOrDefault(composer) ?? ValueList<StagedFile>.Empty)
        {
            // Each file as it is now, not as the Send found it: its own Send again can have ended while an earlier file
            // went up, with a number of the hub of now that the rule below must not take away.
            // A file that left meanwhile (from another thread) stops the send at once, as Left() does after an upload, so no
            // later file goes up again for a message that does not go.
            var now = State;
            if (now.Staged.GetValueOrDefault(composer)?.FirstOrDefault(f => f.RequestId == listed.RequestId) is not { } file) return "";
            if (now.Uploading.Contains(file.RequestId) || file.Id is { } carried && away.Contains(carried)) continue;
            // **A file whose upload a change of hub or database stopped** (UploadAsync: no number, and "Not sent. The hub
            // connection changed.") goes up to the hub of now at this Send. The Mac sends it there by itself (its upload's
            // again()); the PC at the next Send.
            if (!(file.File is null && file.Failure == StoreState.ConnectionChanged))
            {
                if (file.File is not { } on) continue;
                if (file.Place == here && fleet.Time - on.Created <= StoreState.UploadStaysFor) continue;
            }
            if (State.FilesPlace != here) return StoreState.ConnectionChanged;
            // The number goes only from the file as this loop read it, and not while it goes up: a Send again that ended
            // since that read (on another thread) keeps the number that it got, and the checks after the loop see the
            // file as it is.
            var cleared = false;
            Update(x =>
            {
                if (x.Uploading.Contains(file.RequestId) ||
                    x.Staged.GetValueOrDefault(composer)?.FirstOrDefault(f => f.RequestId == file.RequestId) != file) return x;
                cleared = true;
                return Change(x, composer, file.RequestId, f => f with { File = null, Place = null, Failure = null });
            });
            if (!cleared) continue;
            KeepStaged();
            if (await UploadAsync(composer, file.RequestId) is { } failed) return failed;
            if (Left()) return "";
        }
        if (Left()) return "";
        var after = State;
        if (after.FilesWait(composer)) return after.FileWaitWords(composer)?.Words;
        var still = FilesOnTheirWay(after, composer);
        return after.Staged.GetValueOrDefault(composer)?.Any(f => f.Place != after.FilesPlace &&
                                                                   !(f.Id is { } id && still.Contains(id))) == true
            ? StoreState.ConnectionChanged : null;
    }

    /// <summary>The numbers of a composer's files that are on a hub, in the order he picked them, and the place of each
    /// (<see cref="StagedFile.Place"/>), which the write holds against the place that it goes to. **Not the files that
    /// a request of the outbox carries** (<see cref="FilesOnTheirWay"/>): they are on their way with it.</summary>
    private static (IReadOnlyList<long> Files, IReadOnlyList<string?> Places) FilesWithPlaces(StoreState s, string composer)
    {
        var away = FilesOnTheirWay(s, composer);
        var on = (s.Staged.GetValueOrDefault(composer) ?? ValueList<StagedFile>.Empty)
            .Where(f => f.IsOnHub && !away.Contains(f.Id!.Value)).ToList();
        return (on.Select(f => f.Id!.Value).ToList(), on.Select(f => f.Place).ToList());
    }

    /// <summary>**The files of a composer that a request of the outbox carries** (R23, the Mac's filesOnTheirWay): they
    /// are on their way with it, so a later message of the same box never carries them a second time, and they leave
    /// the box with that request's receipt (<see cref="Finish"/>). The composer shows them in the request line, not in
    /// the box.</summary>
    private static HashSet<long> FilesOnTheirWay(StoreState s, string composer) =>
        s.OutboxRequests
            .Where(p => p.Command is null && (p.NeedId is { } need ? "need:" + need : "agent:" + (p.Recipient ?? "manager")) == composer)
            .SelectMany(p => p.Attachments).ToHashSet();

    /// <summary>A press on one of a request's options. It is never refused: while the store cannot write, the newest
    /// press of the request waits, and goes when it can, unless the request, the hub or the generation changes.
    /// **One exception: a press on a card whose own request waits unsent is dropped** (<see cref="StoreState.WaitsUnsent"/>,
    /// the iPhone's rule of 20 November 2026), at the press or when that request's send stops: his message under the
    /// card, or its answer, which only Try again or Discard moves. The press waited behind it with no end, with
    /// "Sending…" at its option.</summary>
    public void Press(long need, int choice) => _ = PressAsync(need, choice);

    /// <summary><see cref="Press"/>, which ends when the press went or was dropped (a held answer's press,
    /// <see cref="Hold"/>).</summary>
    private Task PressAsync(long need, int choice)
    {
        // an option that has no action on this PC is no answer of this app (OwnerNeed.NoAction): dropped
        if (State.Fleet?.Needs.FirstOrDefault(n => n.Id == need)?.NoAction(choice) == true) return Task.CompletedTask;
        if (State.CanWrite(OutboxScope.Need(need), clock.Now))
        {
            Update(x => x with { WaitingPresses = x.WaitingPresses.Remove(need) });
            return SendChoiceAsync(need, choice);
        }
        if (State.WaitsUnsent(need))
        {
            Update(x => x with { WaitingPresses = x.WaitingPresses.Remove(need) });
            return Task.CompletedTask;
        }
        Update(x => x with { WaitingPresses = x.WaitingPresses.SetItem(need, choice) });
        var cancel = new CancellationTokenSource();
        var token = cancel.Token;
        var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (gate)
        {
            // the wait that runs takes the newest press of the request
            if (pressWaits.TryGetValue(need, out var running))
            {
                cancel.Dispose();
                return running.Done;
            }
            pressWaits[need] = (cancel, done.Task);
        }
        var (hub, database) = (State.Hub, State.Fleet?.Db);
        // Only the wait whose entry it is cleans up: a held answer (Hold) takes the entry and the press away at once.
        bool Mine()
        {
            lock (gate)
            {
                if (!pressWaits.TryGetValue(need, out var entry) || entry.Cancel != cancel) return false;
                pressWaits.Remove(need);
                return true;
            }
        }
        _ = Task.Run(async () =>
        {
            try
            {
                try
                {
                    while (!token.IsCancellationRequested)
                    {
                        var s = State;
                        if (s.Hub != hub || s.Fleet?.Db != database || s.StorageError is not null ||
                            s.Fleet?.Needs.Any(n => n.Id == need && n.IsOpen) != true || s.WaitsUnsent(need) ||
                            !s.WaitingPresses.TryGetValue(need, out var waiting))
                            break;
                        if (s.CanWrite(OutboxScope.Need(need), clock.Now))
                        {
                            if (!Mine()) return;
                            Update(x => x with { WaitingPresses = x.WaitingPresses.Remove(need) });
                            await SendChoiceAsync(need, waiting);
                            return;
                        }
                        await clock.Delay(TimeSpan.FromMilliseconds(250), token);
                    }
                }
                catch (OperationCanceledException) { }
                if (Mine()) Update(x => x with { WaitingPresses = x.WaitingPresses.Remove(need) });
            }
            finally
            {
                // its entry is gone by now (Mine, or the hold or the store's end that took it), so no one cancels it after
                cancel.Dispose();
                done.TrySetResult();
            }
        });
        return done.Task;
    }

    /// <summary>A press on one of the app's three replies of a request with no options of its own ("Done", "Skip",
    /// "Tell me more"): its words are the answer, with the files of the request's box, and they go at once by the path of
    /// a typed answer (<see cref="AnswerAsync"/>: the outbox, its receipt and its retry). The owner, 18 November 2026: "If
    /// I click done, I want to send it directly! not paste it into the text input!". The words take the place of the
    /// box's draft. A press that comes while the store cannot write waits, as an option's press does, and goes when it
    /// can; the words stand in the box meanwhile, and stay there with nothing sent while a file of the box waits, when
    /// the hub or its generation changes, or when he changed them while it waited. The wait ends when the request
    /// leaves: no clock ends it. A newer press of the same request takes the place of the one that waits.</summary>
    public void Reply(long need, string words) => _ = ReplyGoes(need, words);

    /// <summary><see cref="Reply"/>, which ends when its words went or stayed in the box (a held answer's reply,
    /// <see cref="Hold"/>); at once where a wait of the same request runs already and takes the words.</summary>
    private Task ReplyGoes(long need, string words)
    {
        words = words.Trim();
        // (also at the end of a hold, which keeps the view's changes out of the draft)
        WriteDraft(need, words);
        bool waits;
        // The newest words and the question whether a wait runs, in one step with the wait's own check (ReplyAsync):
        // a press never finds a wait that ends without it.
        lock (gate)
        {
            waits = replyWaits.ContainsKey(need);
            replyWaits[need] = words;
        }
        return waits ? Task.CompletedTask : ReplyAsync(need, State.Hub, State.Fleet?.Db);
    }

    /// <summary>The wait of a quick reply: its first turn runs in the press, so a reply that can go goes at once, in the
    /// order of the presses.</summary>
    private async Task ReplyAsync(long need, Uri? hub, string? database)
    {
        while (true)
        {
            string? words;
            bool goes;
            lock (gate)
            {
                var s = state;
                // behind this card's own request that waits unsent the words only stand in the box (Press)
                if (disposed || !replyWaits.TryGetValue(need, out words) || s.Hub != hub || s.Fleet?.Db != database ||
                    s.StorageError is not null || s.Fleet?.Needs.Any(n => n.Id == need && n.IsOpen) != true ||
                    s.WaitsUnsent(need) ||
                    s.AnswerDrafts.GetValueOrDefault(need, "").Trim() != words || s.FilesWait("need:" + need))
                {
                    replyWaits.Remove(need);
                    return;
                }
                goes = s.CanWrite(OutboxScope.Need(need), clock.Now);
                if (goes) replyWaits.Remove(need);
            }
            if (goes)
            {
                // The write can still wait behind a write that came before it (WriteAsync's turn): the words are checked
                // again before it goes, so words that he changed meanwhile, or a file that he added, still keep it back.
                var composer = "need:" + need;
                await Answer(need, words, still: s => s.AnswerDrafts.GetValueOrDefault(need, "").Trim() == words && !s.FilesWait(composer));
                return;
            }
            try
            {
                await clock.Delay(TimeSpan.FromMilliseconds(250), ending);
            }
            catch (OperationCanceledException)
            {
                // the store's end: the words stay in the box, as at any other end of the wait
                lock (gate) replyWaits.Remove(need);
                return;
            }
        }
    }

    private Task<string?> SendChoiceAsync(long need, int choice)
    {
        var item = State.Fleet?.Needs.FirstOrDefault(n => n.Id == need);
        if (item is null || choice < 0 || choice >= item.Choices.Count || item.NoAction(choice)) return NoWrite;
        // **On a card with steps the item's `choice` is only an option of the first question that ends the card** (No),
        // while the first question is at hand, with the hub's line as its words: a press that goes on sends nothing
        // (PressQuestion), and an index of a later question's option is no No (the readers' round 1)
        if (CardQuestions.Drawn(State, item) is { Count: > 0 } questions)
            return CardQuestions.Ends(questions, choice) && State.PressedOn(need).Count == 0
                ? WriteAsync(CardQuestions.Lines(questions, [choice]), needId: need, recipient: item.By, choice: choice)
                : NoWrite;
        return WriteAsync(item.Choices[choice], needId: need, recipient: item.By, choice: choice);
    }

    /// <summary>Sends the ticked options of a request whose options combine.</summary>
    public Task<string?> TickAsync(long need, IReadOnlyCollection<int> choices)
    {
        var item = State.Fleet?.Needs.FirstOrDefault(n => n.Id == need);
        if (item is null || !item.Combines || choices.Count == 0 || choices.Any(c => c < 0 || c >= item.Choices.Count) ||
            choices.Any(c => item.NoAction(c)))
            return NoWrite;
        // The Mac's words of ticked options (FleetStore.answer(choices:)): their own words in order, joined by "; ".
        var words = string.Join("; ", choices.Order().Select(c => item.Choices[c]));
        return WriteAsync(words, needId: need, recipient: item.By, choices: choices.Select(c => (long)c).ToList());
    }

    /// <summary>Pause, stop or resume a task (`task_controls`).</summary>
    public Task<string?> ControlAsync(long task, TaskControl action) =>
        WriteAsync("", command: OwnerCommand.Control(task, action), feature: "task_controls");

    /// <summary>Guidance for a task's current attempt (`task_steering`).</summary>
    public Task<string?> GuideAsync(long task, string? text = null)
    {
        var s = State;
        var composer = "task:" + task;
        // the guidance's words in a state: the box's draft (or text) with its quotes, read in the turn that puts the
        // guidance in the outbox, as a message's (SendMessageAsync)
        string Words(StoreState x) => ChatQuote.Compose(x.QuotesFor(composer), text ?? x.GuidanceDrafts.GetValueOrDefault(task, ""));
        var attempt = s.TaskPages.TryGetValue(task, out var page) ? page.Task.Attempt
            : s.Fleet?.Tasks.FirstOrDefault(t => t.Id == task)?.Attempt ?? 0;
        if (attempt <= 0 || Words(s).Length == 0) return NoWrite;
        return WriteAsync("", command: OwnerCommand.Steer(task, attempt), feature: "task_steering", words: Words);
    }

    /// <summary>**His message under a card** (Needs clarification, owner feature `need_clarify`; the owner, 20 November
    /// 2026: "a button link, that then shows the extra text input", and "Keep Your answer too"): the words of the card's
    /// field go to the agent of the card, and the item stays open for his answer. It is saved and sent as every write is,
    /// through the outbox and once, on its own route (<see cref="OwnerCommand.Talk"/>), so a failure sends the same
    /// request again and never a second one. Once the outbox has it, the field goes back to its link; the message stands
    /// in the card from the hub's receipt (<see cref="StoreState.TalkTaken"/>).</summary>
    public Task<string?> TalkAsync(long need)
    {
        var words = State.ClarifyDrafts.GetValueOrDefault(need, "");
        // the hold is decided at his press, as a message's (SendMessageAsync)
        if (State.HoldsKey(KeyHold.Talk(need), words)) return NoWrite;
        return WriteAsync(words, command: OwnerCommand.Talk(need), feature: NeedClarify.Feature,
                          still: s => s.ClarifyDrafts.GetValueOrDefault(need, "").Trim() == words.Trim());
    }

    private static readonly Task<string?> NoWrite = Task.FromResult<string?>(null);

    /// <summary>Sends the waiting write again, with the same number: the hub answers the first event again. Only the
    /// write that the request line shows (<see cref="StoreState.Pending"/>), while no send of its scope runs.</summary>
    public Task RetryAsync() => Retry(s => s.Pending);

    /// <summary>**The Try again of the request that the line showed** (R23), by its number: that request while it is
    /// still the head of its scope and no send of the scope runs, and its scope after it. A request of another scope
    /// that took the line's place meanwhile changes nothing of it.</summary>
    public Task RetryAsync(Guid requestId) => Retry(s => FindRequest(s, requestId));

    private Task Retry(Func<StoreState, PendingRequest?> pick)
    {
        long claim = 0;
        OutboxScope scope = default;
        lock (gate)
        {
            if (pick(state) is { } pending && state.PendingIn(pending.Scope)?.RequestId == pending.RequestId &&
                state.CanRetry(pending, clock.Now) && (claim = ClaimLocked(pending.Scope)) != 0)
            {
                scope = pending.Scope;
                state = WithClaims(state) with { Version = state.Version + 1 };
            }
        }
        if (claim == 0) return Task.CompletedTask;
        Raise();
        return DrainScopeAsync(scope, claim);
    }

    /// <summary>Lets a refused write go, and gives its words back to the draft when the draft is empty.</summary>
    public void DiscardRefused() => Discard(s => s.Pending);

    /// <summary>**The Discard of the request that the line showed** (R23), by its number: that refused request only,
    /// also when another scope's request took the line's place meanwhile.</summary>
    public void DiscardRefused(Guid requestId) => Discard(s => FindRequest(s, requestId));

    private void Discard(Func<StoreState, PendingRequest?> pick)
    {
        PendingRequest? pending = null;
        try
        {
            // the file and the state in one step: no other change of the outbox comes between them
            Update(x =>
            {
                if (pick(x) is not { Refusal: not null } refused || x.IsSendingIn(refused.Scope)) return x;
                outbox.Clear(refused.RequestId);
                pending = refused;
                var after = RemoveFromOutbox(x, refused.RequestId);
                return after with { SendError = HasStalledRequests(after) ? after.Pending?.Refusal ?? after.SendError : null };
            });
        }
        catch (Exception e) when (e is IOException or OutboxException or UnauthorizedAccessException)
        {
            Update(x => x with { StorageError = "Cannot clear the refused request. Sending is blocked.", StorageErrorDetail = e.Message });
            return;
        }
        if (pending is null) return;
        if (pending.TalkNeed is { } card)
        {
            // His message under a card goes back to that card's field, never to a chat's: while the card takes a
            // message on this hub and generation, and its field holds no words of his since (after a start of the app it
            // holds none); the field stands again with them (the iPhone's giveBack), and the window loads them also into
            // a field that stood empty (ClarifyGiven). A card that the reading can have left out takes them too, as its
            // field stays (Stays): the reading cannot say that it takes no message.
            Update(x => pending.Text.Length == 0 || pending.Hub != x.Hub || pending.Database != x.Fleet?.Db ||
                        (x.Fleet?.Needs.FirstOrDefault(n => n.Id == card)?.Clarifies(x.Fleet) != true &&
                         x.Fleet?.MayBeLeftOut(card) != true) ||
                        x.ClarifyDrafts.GetValueOrDefault(card, "").Length > 0
                ? x : x with
                {
                    ClarifyDrafts = x.ClarifyDrafts.SetItem(card, pending.Text),
                    ClarifyGiven = x.ClarifyGiven.SetItem(card, x.ClarifyGiven.GetValueOrDefault(card) + 1),
                });
            return;
        }
        if (pending.NeedId is null && pending.Command is null && pending.Text.Length > 0)
        {
            var name = pending.Recipient ?? "manager";
            if (State.Drafts.GetValueOrDefault(name, "").Length == 0) SetDraft(name, pending.Text);
        }
    }

    private static OutboxScope TargetScope(StoreState s, long? needId, string? recipient, OwnerCommand? command) =>
        command is not null ? command.OutboxScope
        : needId is { } id ? OutboxScope.Need(id)
        : s.ChatScope(recipient ?? "manager");

    private async Task<string?> WriteAsync(string value, long? needId = null, string? recipient = null, int? choice = null,
                                           IReadOnlyList<long>? choices = null, IReadOnlyList<long>? files = null,
                                           OwnerCommand? command = null, string? feature = null,
                                           Func<StoreState, bool>? still = null, IReadOnlyList<string?>? places = null,
                                           IReadOnlyList<long>? steps = null, long? scrub = null, Func<StoreState, string?>? words = null)
    {
        var ticket = Interlocked.Increment(ref writeTickets);
        // **His words of before a refusal of login text never reach the outbox after it** (R23's readers of round 4): the
        // refusal's count when he pressed (a held answer's, at its hold), which the locked enqueue reads again (Enqueue)
        long epoch;
        lock (gate) epoch = scrub ?? draftScrubs;
        try
        {
            (Uri Hub, string Database)? first = null;
            var askedRead = false;
            while (!disposed)
            {
                var s = State;
                var now = clock.Now;
                if (s.Hub is { } h && s.Fleet is { } f)
                {
                    first ??= (h, f.Db);
                    if (first != (h, f.Db)) return StoreState.ConnectionChanged;
                    // A file's number names its file on the hub and database that gave it only: a write whose files went
                    // up to another place (it waited for a reading, and the reading came from another hub) goes nowhere.
                    if (places is not null && places.Any(p => p != StoreState.FilePlace(h, f.Db))) return StoreState.ConnectionChanged;
                }
                // A write whose reason to go ended while it waited for its turn goes nowhere (a quick reply: Reply).
                if (still is not null && !still(s)) return null;
                var scope = TargetScope(s, needId, recipient, command);
                // its place in its scope's line, by the order of the presses; a write of another scope never waits for it
                TakeTurn(ticket, scope);
                var hold = s.HoldsWrites(scope, now);
                if (hold is { Waits: false } refused) return refused.Words;
                if (hold is null)
                {
                    // the words of a box's draft are read in this turn (null: words of a key that he did not keep)
                    var said = words is null ? value : words(s);
                    if (said is null) return null;
                    if (Request(s, said, needId, recipient, choice, choices, files ?? [], command, feature, steps) is not { } request)
                        return null;
                    var draft = needId is null && command is null ? recipient ?? "manager" : null;
                    if (Enqueue(ticket, now, request, draft, epoch, words) is { } queued)
                        return queued.Failure ?? await GoAsync(scope, draft, queued.Claim, queued.Done!);
                }
                else if (s.ActiveScopeCount == 0 && !s.Refreshing && !askedRead)
                {
                    // The reading waits for a read: it comes now, not on the clock.
                    askedRead = true;
                    _ = RefreshAsync();
                }
                // (the store's end ends the wait: nothing went)
                try { await clock.Delay(TimeSpan.FromMilliseconds(100), ending); }
                catch (OperationCanceledException) { return null; }
            }
            return null;
        }
        finally
        {
            LeaveTurn(ticket);
        }
    }

    /// <summary>The request of one write, from the state that may take it; null when it is no write that the screens
    /// offer now (the same rules as their models: the feature, the chat, the text, an open request).</summary>
    private PendingRequest? Request(StoreState s, string value, long? needId, string? recipient, int? choice,
                                    IReadOnlyList<long>? choices, IReadOnlyList<long> files, OwnerCommand? command, string? feature,
                                    IReadOnlyList<long>? steps = null)
    {
        if (s.Fleet is not { } fleet || s.Hub is not { } hub) return null;
        if (feature is not null && !s.Offers(feature)) return null;
        if (command is null)
        {
            if (needId is null && !fleet.CanChat(recipient ?? "manager")) return null;
            if (files.Count > 0 && !s.Offers("attachments")) return null;
        }
        var text = value.Trim();
        if (command is { Kind: "control" }) text = "";
        else if ((text.Length == 0 && files.Count == 0) || new StringInfo(text).LengthInTextElements > StoreState.TextLimit) return null;
        if (needId is { } n && (!fleet.Needs.Any(x => x.Id == n && x.IsOpen) || s.HasPendingAnswer(n))) return null;
        // **A key request takes no answer by its route** (owner feature `secret_requests`; the hub's SECRET_NO_WORDS, 409):
        // no words, no press and no ticks, on every route. A key typed there would be in the asking agent's conversation
        // before anything could mask it; its secure form answers it (PC piece U5d, the key card).
        if (needId is { } secret && fleet.Needs.FirstOrDefault(x => x.Id == secret)?.AsksForSecret == true) return null;
        // on a card with steps files go only with words (steps-build-design.md, section 5)
        if (needId is { } worded && text.Length == 0 && command is null &&
            fleet.Needs.FirstOrDefault(x => x.Id == worded) is { } asked && CardQuestions.Drawn(s, asked).Count > 0)
            return null;
        // (Words that look like a key: their hold was decided at his press, SendMessageAsync, AnswerAsync, TalkAsync and
        // Hold, and is not asked again here with a later state.)
        // the last wall of an option that has no action on this PC (OwnerNeed.NoAction), on every route
        if (needId is { } item && fleet.Needs.FirstOrDefault(x => x.Id == item) is { } need &&
            (choice is { } one && need.NoAction(one) || choices?.Any(c => need.NoAction(c)) == true))
            return null;
        // his message under a card: a card that takes one now, whose answer is not on its way, within the hub's most
        if (command is { Kind: OwnerCommand.TalkKind } talk &&
            (fleet.Needs.FirstOrDefault(x => x.Id == talk.Target)?.Clarifies(fleet) != true ||
             s.AnswersTaken.ContainsKey(talk.Target) || NeedClarify.Length(text) > NeedClarify.Most))
            return null;
        // **a card set aside** (owner feature `need_later`): an open card of this reading, whose answer of his is neither in
        // the outbox nor taken by the hub (the hub refuses a closed card, 409)
        if (command is { Kind: OwnerCommand.LaterKind } later &&
            (!fleet.Needs.Any(x => x.Id == later.Target && x.IsOpen) || s.HasPendingAnswer(later.Target) ||
             s.AnswersTaken.ContainsKey(later.Target)))
            return null;
        // **a card with steps** (owner feature `need_steps`): the presses go only to a card that draws its questions, each
        // within its question's options and the first one going on; a whole press carries no words and no file, and the
        // presses before his words carry his words (the hub refuses each other body, 400, and nothing is written)
        var withWords = false;
        if (steps is { Count: > 0 })
        {
            if (needId is not { } stepped || fleet.Needs.FirstOrDefault(x => x.Id == stepped) is not { } card ||
                CardQuestions.Drawn(s, card) is not { Count: > 0 } questions || choice is not null || choices is not null ||
                steps.Count > questions.Count || CardQuestions.Ends(questions, (int)steps[0]) ||
                steps.Select((index, k) => index < 0 || index >= questions[k].Options.Count).Any(bad => bad))
                return null;
            withWords = steps.Count < questions.Count;
            if (withWords ? text.Length == 0 : files.Count > 0) return null;
        }
        return PendingRequest.New(hub, fleet.Db, settings.ClientLabel, text, needId: needId, choice: choice,
                                  choices: choices, recipient: needId is null && command is null && s.Offers("direct_chat") ? recipient : null,
                                  command: command, attachments: files, steps: steps, stepsWithWords: withWords);
    }

    private static StoreState WithOutbox(
        StoreState s,
        ValueList<OutboxScope> order,
        ImmutableDictionary<OutboxScope, ValueList<PendingRequest>> lanes,
        ImmutableHashSet<OutboxScope> sendingScopes)
    {
        PendingRequest? pending = null;
        foreach (var scope in order)
        {
            if (!sendingScopes.Contains(scope) && lanes.TryGetValue(scope, out var stalled) && stalled.Count > 0)
            {
                pending = stalled[0];
                break;
            }
        }
        if (pending is null)
        {
            foreach (var scope in order)
            {
                if (lanes.TryGetValue(scope, out var active) && active.Count > 0)
                {
                    pending = active[0];
                    break;
                }
            }
        }
        return s with
        {
            OutboxOrder = order,
            OutboxLanes = lanes,
            SendingScopes = sendingScopes,
            Pending = pending,
            Sending = !sendingScopes.IsEmpty,
        };
    }

    /// <summary>The state with the scopes that a send holds now (<see cref="claims"/>), and the scopes whose head waits in
    /// line for a slot (<see cref="readyLine"/>), which go by themselves, under <see cref="gate"/>.</summary>
    private StoreState WithClaims(StoreState s) =>
        WithOutbox(s, s.OutboxOrder, s.OutboxLanes,
                   claims.Keys.Concat(readyLine.Where(r => Ready(s, r)).Select(r => r.Scope)).ToImmutableHashSet());

    /// <summary>The outbox's requests as the state's lanes; the scopes that a send holds stay its own until it lets them
    /// go (<see cref="ReleaseLocked"/>), also when their last request left.</summary>
    private static StoreState ApplyLoadedOutbox(StoreState s, IReadOnlyList<PendingRequest> loaded)
    {
        var order = new List<OutboxScope>();
        var grouped = new Dictionary<OutboxScope, List<PendingRequest>>();
        foreach (var item in loaded)
        {
            if (!grouped.TryGetValue(item.Scope, out var list))
            {
                list = [];
                grouped[item.Scope] = list;
                order.Add(item.Scope);
            }
            list.Add(item);
        }
        var lanes = ImmutableDictionary.CreateBuilder<OutboxScope, ValueList<PendingRequest>>();
        foreach (var scope in order) lanes[scope] = ValueList.Of(grouped[scope]);
        return WithOutbox(s, ValueList.Of(order), lanes.ToImmutable(), s.SendingScopes);
    }

    private static StoreState AppendToOutbox(StoreState s, PendingRequest request)
    {
        var scope = request.Scope;
        var existing = s.OutboxLanes.GetValueOrDefault(scope) ?? ValueList<PendingRequest>.Empty;
        var updatedList = existing.Any(x => x.RequestId == request.RequestId)
            ? ValueList.Of(existing.Select(x => x.RequestId == request.RequestId ? request : x))
            : ValueList.Of(existing.Append(request));
        var order = s.OutboxOrder.Contains(scope) ? s.OutboxOrder : ValueList.Of(s.OutboxOrder.Append(scope));
        return WithOutbox(s, order, s.OutboxLanes.SetItem(scope, updatedList), s.SendingScopes);
    }

    private static StoreState UpdateInOutbox(StoreState s, PendingRequest request)
    {
        var scope = request.Scope;
        if (!s.OutboxLanes.TryGetValue(scope, out var existing) || !existing.Any(x => x.RequestId == request.RequestId))
            return s;
        var lanes = s.OutboxLanes.SetItem(scope, ValueList.Of(existing.Select(x => x.RequestId == request.RequestId ? request : x)));
        return WithOutbox(s, s.OutboxOrder, lanes, s.SendingScopes);
    }

    /// <summary>The state without the request: its scope's lane goes with its last request, and a send that holds the
    /// scope still holds it (it lets it go itself, <see cref="ReleaseLocked"/>).</summary>
    private static StoreState RemoveFromOutbox(StoreState s, Guid requestId) =>
        ApplyLoadedOutbox(s, s.OutboxRequests.Where(r => r.RequestId != requestId).ToList());

    /// <summary>**The Laters whose time passed on the hub leave the outbox** (owner feature `need_later`; the verdict's
    /// should 1), at each reading: one that did not go (no receipt, a send that an error stopped, or one that a start found)
    /// would keep its line, and a Try again would get the hub's 400 for a past time, while its card is back on every
    /// device (<see cref="StoreState.LaterOnTheirWay"/>). One that a send carries now leaves at that send
    /// (<see cref="DrainScopeAsync"/>). A refused one keeps its refusal's line until his Discard, as every refusal.</summary>
    private void DropPastLaters()
    {
        var s = State;
        if (s.Fleet is not { } fleet) return;
        foreach (var request in s.OutboxRequests.ToList())
            if (request is { Refusal: null, Command: { Kind: OwnerCommand.LaterKind } later } && later.Until <= fleet.Time)
                DropLater(request, sending: false);
    }

    /// <summary>A Later whose time passed leaves the outbox with no line, in one step with its file, and its write hears
    /// that it went (its card is back, which is its sign). <paramref name="sending"/>: the send that holds its scope drops
    /// it; else one that a send carries now stays for that send. False when the outbox cannot clear it: it stays, and the
    /// next reading tries again.</summary>
    private bool DropLater(PendingRequest request, bool sending)
    {
        var dropped = false;
        try
        {
            Update(x =>
            {
                if (FindRequest(x, request.RequestId) is null || (!sending && x.IsSendingIn(request.Scope))) return x;
                outbox.Clear(request.RequestId);
                dropped = true;
                var after = RemoveFromOutbox(x, request.RequestId);
                return after with { SendError = HasStalledRequests(after) ? after.Pending?.Refusal ?? after.SendError : null };
            });
        }
        catch (Exception e) when (e is IOException or OutboxException or UnauthorizedAccessException)
        {
            return false;
        }
        if (dropped) Settle(request.RequestId, null);
        return true;
    }

    private static PendingRequest? FindRequest(StoreState s, Guid requestId)
    {
        foreach (var lane in s.OutboxLanes.Values)
            foreach (var item in lane)
                if (item.RequestId == requestId) return item;
        return null;
    }

    private static bool HasStalledRequests(StoreState s)
    {
        foreach (var scope in s.OutboxOrder)
            if (!s.SendingScopes.Contains(scope) && s.OutboxLanes.TryGetValue(scope, out var lane) && lane.Count > 0)
                return true;
        return false;
    }

    /// <summary>A write in its scope's line (<see cref="waitingWrites"/>): its place moves with its scope (a hub that
    /// takes direct chat from one reading to the next), and keeps the number of its press.</summary>
    private void TakeTurn(long ticket, OutboxScope scope)
    {
        lock (gate)
        {
            if (turns.TryGetValue(ticket, out var held))
            {
                if (held == scope) return;
                Leave(ticket, held);
            }
            if (!waitingWrites.TryGetValue(scope, out var line)) waitingWrites[scope] = line = new SortedSet<long>();
            line.Add(ticket);
            turns[ticket] = scope;
        }
    }

    /// <summary>The write leaves its scope's line: its request is in the outbox, or it goes nowhere.</summary>
    private void LeaveTurn(long ticket)
    {
        lock (gate)
        {
            if (turns.TryGetValue(ticket, out var scope)) Leave(ticket, scope);
        }
    }

    private void Leave(long ticket, OutboxScope scope)
    {
        turns.Remove(ticket);
        if (waitingWrites.TryGetValue(scope, out var line) && line.Remove(ticket) && line.Count == 0) waitingWrites.Remove(scope);
    }

    /// <summary>What came of a write's enqueue: the claim of the send that it starts (0 when a send of its scope runs and
    /// takes it after the requests before it, or when its scope waits in line for a slot), and the end of its own request;
    /// or the words of a failure to save it.</summary>
    private readonly record struct Queued(long Claim, Task<string?>? Done, string? Failure);

    /// <summary>**Words that a refusal of login text took from their box while their write waited go nowhere**
    /// (<see cref="RejectSecret"/>): a request with words whose write began before that refusal (<paramref name="scrub"/>,
    /// the count of refusals at its start, against <paramref name="scrubs"/>, the count now). A Later's words are the
    /// app's own ("Back at 18:00"), which no box held, so a refusal in another scope while it waited for its turn takes no
    /// Later (owner feature `need_later`).</summary>
    internal static bool RefusedForScrub(PendingRequest request, long scrub, long scrubs) =>
        request.LaterNeed is null && request.Text.Length > 0 && scrub != scrubs;

    /// <summary>Saves <paramref name="request"/> in the outbox and puts it at the end of its scope's lane, in one step with
    /// the state under the store's lock, and only at its write's turn in its scope (<see cref="TakeTurn"/>). Its place in
    /// the line ends here, so the next write of the scope follows it while it goes, and a write of another scope never
    /// waited for it. The words leave their field as the request takes their place; words typed while it waited stay.
    /// **A scope that no send holds takes it also while every slot is taken** (R23's first reader of round 5): its head
    /// waits in line for a slot (<see cref="ClaimOrWaitLocked"/>), and a write to a scope in line goes behind its head.
    /// Null when it is not its turn, or when the state no longer takes it: the write looks again.</summary>
    private Queued? Enqueue(long ticket, DateTimeOffset now, PendingRequest request, string? draft, long scrub,
                            Func<StoreState, string?>? reads = null)
    {
        var scope = request.Scope;
        Queued queued;
        var waits = false;
        lock (gate)
        {
            if (!state.CanWrite(scope, now) || !waitingWrites.TryGetValue(scope, out var line) || line.Min != ticket)
                return null;
            // the words of a box's draft that changed since this turn read them (he typed): the write reads them again
            if (reads is not null && reads(state)?.Trim() != request.Text) return null;
            // words that a refusal of login text took from their box while this write waited go nowhere (RejectSecret)
            if (RefusedForScrub(request, scrub, draftScrubs)) return new Queued(0, null, SecretRefused);
            if (request.Hub != state.Hub || request.Database != state.Fleet?.Db)
                return new Queued(0, null, StoreState.ConnectionChanged);
            if (request.Attachments.Count > 0)
            {
                var composer = request.NeedId is { } need ? "need:" + need : "agent:" + draft;
                var (available, _) = FilesWithPlaces(state, composer);
                var files = request.Attachments.Where(id => available.Contains(id)).ToArray();
                if (files.Length == 0 && request.Text.Length == 0) return new Queued(0, NoWrite, null);
                request = request with { Attachments = files };
            }
            // the send that holds the scope carries it, or the one that takes the scope from the line
            var joins = claims.ContainsKey(scope) || readyLine.Any(r => r.Scope == scope && Ready(state, r));
            // (a head of the scope that waits with no send: the state takes the write no more, and it looks again)
            if (!joins && state.PendingIn(scope) is not null) return null;
            Leave(ticket, scope);
            try
            {
                outbox.Enqueue(request);
                var claim = joins ? 0 : ClaimOrWaitLocked(scope, request.RequestId);
                waits = !joins && claim == 0;
                queued = new(claim, Queue(request, draft), null);
            }
            catch (OutboxException full) when (full.Kind == OutboxException.Problem.QueueFull)
            {
                // the requests that wait fill the outbox: only this one is not saved, and they go on as they were (R23)
                queued = new(0, null, full.Message);
            }
            catch (Exception e) when (e is IOException or OutboxException or UnauthorizedAccessException)
            {
                const string words = "Cannot save this request. Nothing was sent.";
                state = state with { StorageError = words, StorageErrorDetail = e.Message, Version = state.Version + 1 };
                queued = new(0, null, words);
            }
        }
        Raise();
        // a slot that a send let go just now goes to the line, in its order (SendNextReady comes after that send's lock)
        if (waits) SendNextReady();
        return queued;
    }

    /// <summary>The saved request in the state, under <see cref="gate"/>: at the end of its scope's lane, with its write's
    /// wait for what comes of it, and its words out of their field.</summary>
    private Task<string?> Queue(PendingRequest request, string? draft)
    {
        var done = new TaskCompletionSource<string?>(TaskCreationOptions.RunContinuationsAsynchronously);
        requestWaiters[request.RequestId] = (request.Scope, done);
        if (request.TalkNeed is { } card)
        {
            // how many of his lines with these words the card shows now: only a reading with more of them has this
            // message (ReplayTakenTalk)
            var shown = state.Fleet?.Needs.FirstOrDefault(n => n.Id == card) is { } item ? state.TalkOf(item) : [];
            talkSends[request.RequestId] = shown.Count(m => m.FromOwner && m.Text == request.Text);
        }
        var x = WithClaims(AppendToOutbox(state, request));
        var draftBox = draft is not null ? "agent:" + draft : null;
        var clearsDraft = draft is not null && draftBox is not null
            && ChatQuote.Compose(x.QuotesFor(draftBox), x.Drafts.GetValueOrDefault(draft, "")) == request.Text;
        // **A task's guidance box gives up its words and its quotes once the outbox has his guidance** (the Mac's
        // takeWords of a steer), and only those that went: a guidance that did not go keeps them. A guidance of quotes
        // only, with an empty box, takes them too (the readers' round 2 of win-keep-words)
        var steered = request.Command is { Kind: "steer" } steer ? steer.Target : (long?)null;
        var takesGuidance = steered is { } task
            && ChatQuote.Compose(x.QuotesFor("task:" + task), x.GuidanceDrafts.GetValueOrDefault(task, "")) == request.Text;
        if (takesGuidance)
            x = x with { GuidanceDrafts = x.GuidanceDrafts.Remove(steered!.Value), Quotes = x.Quotes.Remove("task:" + steered.Value) };
        x = x with
        {
            AnswersTaken = request.NeedId is { } id ? x.AnswersTaken.Remove(id) : x.AnswersTaken,
            Drafts = clearsDraft ? x.Drafts.Remove(draft!) : x.Drafts,
            Quotes = clearsDraft ? x.Quotes.Remove(draftBox!) : x.Quotes,
            // **Gone from the card's field once the outbox has his message, and the link comes back** (the Mac's
            // sendClarify): a request that the hub did not confirm goes again from the outbox, and words left in the
            // field would go a second time with a second Send. A refused one gives them back at its Discard.
            ClarifyDrafts = request.TalkNeed is { } talk && x.ClarifyDrafts.GetValueOrDefault(talk, "").Trim() == request.Text
                ? x.ClarifyDrafts.Remove(talk) : x.ClarifyDrafts,
        };
        state = KeyHold.Tidy(x) with { Version = state.Version + 1 };
        return done.Task;
    }

    private async Task<string?> GoAsync(OutboxScope scope, string? draft, long claim, Task<string?> done)
    {
        if (draft is not null) KeepDrafts();
        if (claim != 0) await DrainScopeAsync(scope, claim);
        return await done;
    }

    /// <summary>The scope for one send, under <see cref="gate"/>: its claim's number, or 0 while another send holds the
    /// scope or <see cref="Outbox.MaxConcurrentScopes"/> scopes go. The caller puts it in the state
    /// (<see cref="WithClaims"/>).</summary>
    private long ClaimLocked(OutboxScope scope)
    {
        if (claims.ContainsKey(scope) || claims.Count >= Outbox.MaxConcurrentScopes) return 0;
        var claim = ++claimNumbers;
        readyLine.RemoveAll(r => r.Scope == scope);
        claims[scope] = claim;
        return claim;
    }

    /// <summary>**A scope that no send holds goes now, or waits in line for a slot** (R23's first reader of round 5), under
    /// <see cref="gate"/>: it takes a free slot only while no other scope waits in line for one; else, as while every slot
    /// is taken, its head <paramref name="head"/> waits in line behind them, and the next send that gives its slot up gives
    /// it there (<see cref="YieldLocked"/>), before a later request of that send's own scope. The claim's number, or 0
    /// when it waits in line. The caller puts it in the state (<see cref="WithClaims"/>).</summary>
    private long ClaimOrWaitLocked(OutboxScope scope, Guid head)
    {
        var claim = readyLine.Any(r => r.Scope != scope && !claims.ContainsKey(r.Scope) && Ready(state, r))
            ? 0 : ClaimLocked(scope);
        // (an entry of the scope whose head no longer waits, as one of a generation that went, keeps no new head out)
        readyLine.RemoveAll(r => r.Scope == scope && !Ready(state, r));
        if (claim == 0 && !claims.ContainsKey(scope) && readyLine.All(r => r.Scope != scope)) readyLine.Add((scope, head));
        return claim;
    }

    /// <summary>The send <paramref name="claim"/> lets its scope go, under <see cref="gate"/>: once, and only its own (a
    /// send that ended late lets no later send's scope go). Each write of the scope that still waits is told what came of
    /// it, with <paramref name="words"/>: this send's own words of why it stopped; the caller completes them after the
    /// lock.</summary>
    private List<(TaskCompletionSource<string?> Done, string? Words)> ReleaseLocked(OutboxScope scope, long claim, string? words = null)
    {
        var woken = new List<(TaskCompletionSource<string?>, string?)>();
        if (!claims.TryGetValue(scope, out var holder) || holder != claim) return woken;
        claims.Remove(scope);
        state = WithClaims(state) with { Version = state.Version + 1 };
        foreach (var (id, waiter) in requestWaiters.ToArray())
        {
            if (waiter.Scope != scope) continue;
            requestWaiters.Remove(id);
            woken.Add((waiter.Done, Remaining(state, id, words)));
        }
        return woken;
    }

    /// <summary>What a write's caller hears of a request that is still in the outbox: its refusal, or the words of its own
    /// scope's send (<paramref name="words"/>), **never another scope's line** (<see cref="StoreState.SendError"/>, which
    /// the last refusal of any scope wrote: R23's readers of round 4); null for one that left it with its receipt.</summary>
    private static string? Remaining(StoreState s, Guid id, string? words) =>
        FindRequest(s, id) is { } remaining ? remaining.Refusal ?? words ?? StoreState.SavedRequestWaits : null;

    /// <summary>**The send <paramref name="claim"/> gives its slot up after a request that went, while another scope's head
    /// waits for a slot** (R23's readers of round 4: four scopes that never empty kept a fifth waiting for ever), under
    /// <see cref="gate"/>: its scope's next head goes in line behind the heads that wait, and its writes keep waiting,
    /// for the send that takes it next (<see cref="SendNextReady"/>). True when it gave the slot up.</summary>
    private bool YieldLocked(OutboxScope scope, long claim)
    {
        if (!claims.TryGetValue(scope, out var holder) || holder != claim ||
            state.PendingIn(scope) is not { Refusal: null } next || !Current(state, next) ||
            !readyLine.Any(r => r.Scope != scope && !claims.ContainsKey(r.Scope) && Ready(state, r)))
            return false;
        claims.Remove(scope);
        readyLine.Add((scope, next.RequestId));
        state = WithClaims(state) with { Version = state.Version + 1 };
        return true;
    }

    /// <summary>A head in line that still waits there: the head of its scope, unrefused, of the hub and generation that
    /// the PC reads.</summary>
    private static bool Ready(StoreState s, (OutboxScope Scope, Guid Id) r) =>
        s.PendingIn(r.Scope) is { Refusal: null } head && head.RequestId == r.Id && Current(s, head);

    private static bool Current(StoreState s, PendingRequest request) =>
        request.Hub == s.Hub && request.Database == s.Fleet?.Db;

    /// <summary>The write's caller hears what came of its request: null for its receipt, else the owner's words.</summary>
    private void Settle(Guid id, string? words)
    {
        TaskCompletionSource<string?>? done = null;
        lock (gate) if (requestWaiters.Remove(id, out var waiter)) done = waiter.Done;
        done?.TrySetResult(words);
    }

    /// <summary>**The same, under <see cref="gate"/>, in the step that takes the request out of the outbox** (R23): a
    /// send that lets its scope go in between (<see cref="ReleaseLocked"/>) would find the request gone and tell its
    /// caller that it went (<see cref="Remaining"/>'s null). Its continuation runs after the lock
    /// (<see cref="TaskCreationOptions.RunContinuationsAsynchronously"/>).</summary>
    private void SettleLocked(Guid id, string? words)
    {
        if (requestWaiters.Remove(id, out var waiter)) waiter.Done.TrySetResult(words);
    }

    private static void Wake(List<(TaskCompletionSource<string?> Done, string? Words)>? woken)
    {
        if (woken is null) return;
        foreach (var (done, words) in woken) done.TrySetResult(words);
    }

    /// <summary>**One send of a scope** (its claim): the scope's requests one after the other, each only to the hub and
    /// generation that the PC reads now and with the key of that connection, so no request of another hub ever goes, and
    /// none with another hub's key. It ends at a request that it cannot send (refused, of another connection, or with no
    /// receipt) or with the lane, and lets the scope go in the same step as its last look, before its read: a write that
    /// comes after that step starts a send of its own.</summary>
    private async Task DrainScopeAsync(OutboxScope scope, long claim)
    {
        List<(TaskCompletionSource<string?> Done, string? Words)>? woken = null;
        try
        {
            while (true)
            {
                PendingRequest head;
                string? withKey;
                lock (gate)
                {
                    if (!claims.TryGetValue(scope, out var holder) || holder != claim)
                    {
                        woken = [];
                        break;
                    }
                    if (disposed || state.StorageError is not null ||
                        !state.OutboxLanes.TryGetValue(scope, out var lane) || lane.Count == 0 ||
                        lane[0].Refusal is not null || lane[0].Hub != state.Hub || lane[0].Database != state.Fleet?.Db)
                    {
                        woken = ReleaseLocked(scope, claim, state.StorageError);
                        break;
                    }
                    head = lane[0];
                    withKey = key;
                }
                // a card set aside whose time passed on the hub is back on every device: its Later never goes (the hub
                // refuses a past time, 400), and leaves with no line (the verdict's should 1)
                if (head.Command is { Kind: OwnerCommand.LaterKind } later && later.Until <= State.HubNow(clock.Now))
                {
                    if (DropLater(head, sending: true)) continue;
                    lock (gate) woken = ReleaseLocked(scope, claim);
                    break;
                }
                var (went, words) = await TransmitHeadAsync(head, withKey);
                if (!went)
                {
                    lock (gate) woken = ReleaseLocked(scope, claim, words);
                    break;
                }
                // a scope that waits for a slot goes first, and this one's next request after it (YieldLocked)
                lock (gate)
                {
                    if (YieldLocked(scope, claim))
                    {
                        woken = [];
                        break;
                    }
                }
            }
        }
        finally
        {
            lock (gate) woken ??= ReleaseLocked(scope, claim);
            Raise();
            Wake(woken);
            SendNextReady();
        }
        await RefreshAsync();
    }

    /// <summary>Sends the head of its scope with the key of the connection that it belongs to. Went: the hub took it and the
    /// send may go on to the next request; else the words of why it stopped, for the writes of its scope
    /// (<see cref="ReleaseLocked"/>).</summary>
    private async Task<(bool Went, string? Words)> TransmitHeadAsync(PendingRequest request, string? withKey)
    {
        Update(x => HasStalledRequests(x) ? x : x with { SendError = null });
        var confirmed = false;
        string? stopped = null;
        try
        {
            if (request.Command is null)
            {
                var receipt = await client.SendAsync(request, withKey);
                confirmed = Finish(request, receipt.Edited == true ? receipt.MessageRequestId ?? request.ReplacesRequestId : null);
            }
            else
            {
                // a command's receipt; his message under a card's carries the card's talk
                var receipt = await client.CommandAsync(request, withKey);
                confirmed = Finish(request, null, receipt.Talk);
            }
        }
        catch (Exception e) when (e is HubException or IOException or OutboxException or UnauthorizedAccessException)
        {
            // the hub or its generation changed while it went: it leaves, and nothing of this reading changes
            if (Retire(request)) return (false, null);
            if (State.PendingIn(request.Scope)?.RequestId != request.RequestId)
                return (FindRequest(State, request.RequestId) is null, null);
            if (e is HubException { Kind: HubErrorKind.Refusal, Status: 422 })
                RejectSecret(request);
            else if (e is HubException { IsDefinitive: true } refusal)
            {
                var refused = request with { Refusal = StoreState.PcWords(refusal.NotSentWords) };
                try
                {
                    Update(x =>
                    {
                        if (FindRequest(x, request.RequestId) is null) return x;
                        outbox.Save(refused);
                        return UpdateInOutbox(x, refused) with { SendError = refused.Refusal, AuthProblem = refusal.Auth ?? x.AuthProblem };
                    });
                }
                catch (Exception storage) when (storage is IOException or OutboxException or UnauthorizedAccessException)
                {
                    stopped = "Cannot save the refusal. The request is kept as it was.";
                    Update(x => x with { StorageError = stopped, StorageErrorDetail = storage.Message });
                }
            }
            else
            {
                stopped = "Your hub did not confirm it. Sending it again does not send it twice.";
                Update(x => x with { SendError = stopped });
            }
        }
        if (confirmed && request.NeedId is { } need)
        {
            await RefreshAsync();
            if (State.AnswersTaken.ContainsKey(need) && State.Fleet?.Needs.Any(n => n.Id == need && n.IsOpen) == true)
                Update(x => x with { AnswersTaken = x.AnswersTaken.Remove(need) });
        }
        return (confirmed, stopped);
    }

    /// <summary>**The hub refused registered login text (422)**: the request stays, with no words, as a refusal for the
    /// owner to see, and every draft goes, because the hub does not say which part was the secret. Its scope's requests
    /// behind it never went: they leave with their words, and each one's write hears that it was not sent. Every other
    /// scope's requests stay as they are, with the receipts that they wait for. The file and the state change in one
    /// step; a file that cannot be written again blocks sending, and the state never takes the file's old words
    /// back. **The drafts' file goes first** (<see cref="DropDrafts"/>), so no start after a stop, and no failed write of
    /// it later, brings a draft of before the refusal back.</summary>
    private void RejectSecret(PendingRequest request)
    {
        List<PendingRequest> dropped = [];
        List<HeldAnswer> heldWords = [];
        Update(x =>
        {
            var all = x.OutboxRequests.ToList();
            if (all.All(r => r.RequestId != request.RequestId)) return x;
            draftScrubs++;
            IReadOnlyList<PendingRequest> kept = Outbox.WithoutSecret(all, request.RequestId, out _);
            dropped = all.Where(r => kept.All(k => k.RequestId != r.RequestId)).ToList();
            string? failure = null;
            try
            {
                outbox.RejectSecret(request.RequestId, () => failure = DropDrafts(), out var written);
                // (a full disk can leave the refused request out of the file: then memory holds it no more either)
                if (written.All(w => w.RequestId != request.RequestId))
                    kept = kept.Where(k => k.RequestId != request.RequestId).ToList();
            }
            catch (Exception storage) when (storage is IOException or OutboxException or UnauthorizedAccessException)
            {
                failure ??= storage.Message;
            }
            foreach (var gone in dropped) SettleLocked(gone.RequestId, SecretRefused);
            // **No copy of words that could come back** (R23, the iPhone's forgetHeldWords): his typed answer that
            // waits with Undo goes, so an Undo cannot put its words back into the box that this refusal emptied; so does
            // one whose wait ended and that waits for a slot (Leaving), which the locked enqueue refuses now (Enqueue)
            heldWords = x.HeldAnswers.Values.Where(h => h.Answer.Kind == CardAnswerKind.Words).ToList();
            var y = ApplyLoadedOutbox(x, kept) with
            {
                Drafts = ImmutableDictionary<string, string>.Empty,
                GuidanceDrafts = ImmutableDictionary<long, string>.Empty,
                Quotes = ImmutableDictionary<string, ValueList<ChatQuote>>.Empty,
                AnswerDrafts = ImmutableDictionary<long, string>.Empty,
                ClarifyDrafts = ImmutableDictionary<long, string>.Empty,
                HeldAnswers = x.HeldAnswers.RemoveRange(heldWords.Select(h => h.Need)),
                SendError = SecretRefused,
            };
            return failure is null ? y : y with
            {
                StorageError = "Cannot remove the refused text from this PC. Sending is blocked.",
                StorageErrorDetail = failure,
            };
        });
        KeepDrafts();
        List<CancellationTokenSource> waits = [];
        lock (gate)
        {
            foreach (var gone in dropped) talkSends.Remove(gone.RequestId);
            foreach (var held in heldWords)
                if (answerWaits.TryGetValue(held.Need, out var wait) && wait.Number == held.Number)
                {
                    answerWaits.Remove(held.Need);
                    waits.Add(wait.Cancel);
                }
        }
        foreach (var wait in waits) Stop(wait);
    }

    /// <summary>The words of a refusal of login text (422), for the line and for each write that it ended.</summary>
    private const string SecretRefused = "The hub refused registered login text. The text and the drafts are gone from this PC.";

    /// <summary>**The drafts' file goes before the outbox's scrub** (R23's readers of round 4), under <see cref="gate"/>, so
    /// no write of it comes between: a stop between the two, or a write of it that fails after the scrub, never brings a
    /// draft of before the refusal back at the next start. Null when it went (or was not there), else the system's
    /// words, and sending stays blocked.</summary>
    private string? DropDrafts()
    {
        try
        {
            foreach (var name in new[] { "drafts.json", "drafts.json.new" })
            {
                var path = Path.Combine(settings.Folder, name);
                if (File.Exists(path)) File.Delete(path);
            }
            return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return e.Message;
        }
    }

    /// <summary>**A send that ended after its hub or generation stopped being the PC's** (another hub, a new generation):
    /// its request leaves the outbox, with no change to this reading's drafts, files and cards, and its write hears that
    /// the connection changed. False for a request of the connection that the PC reads now.</summary>
    private bool Retire(PendingRequest request)
    {
        var retired = false;
        try
        {
            Update(x =>
            {
                if (request.Hub == x.Hub && request.Database == x.Fleet?.Db || FindRequest(x, request.RequestId) is null) return x;
                outbox.Clear(request.RequestId);
                retired = true;
                SettleLocked(request.RequestId, StoreState.ConnectionChanged);
                return RemoveFromOutbox(x, request.RequestId);
            });
        }
        catch (Exception e) when (e is IOException or OutboxException or UnauthorizedAccessException)
        {
            // (an outbox that cannot clear it keeps it, and the next read of the PC's own hub tries again)
            return true;
        }
        if (retired)
            lock (gate) talkSends.Remove(request.RequestId);
        return retired || request.Hub != State.Hub || request.Database != State.Fleet?.Db;
    }

    /// <summary>**A read of <paramref name="hub"/> at <paramref name="database"/>**: the requests of another hub or
    /// generation leave the outbox, in every scope, as the iPhone's leave: none of them ever goes again (a send takes only
    /// the hub and generation that the PC reads), and one would hold its scope's later writes with no end. One that a send
    /// carries now leaves when its send ends (<see cref="Retire"/>). Each one's write hears that the connection
    /// changed, in the same step as its request leaves (<see cref="SettleLocked"/>).</summary>
    private void DropOtherConnections(Uri hub, string database)
    {
        List<PendingRequest> gone = [];
        try
        {
            Update(x =>
            {
                var going = claims.Keys.Select(x.PendingIn).Where(r => r is not null).Select(r => r!.RequestId).ToHashSet();
                gone = x.OutboxRequests.Where(r => (r.Hub != hub || r.Database != database) && !going.Contains(r.RequestId)).ToList();
                if (gone.Count == 0) return x;
                var ids = gone.Select(r => r.RequestId).ToHashSet();
                outbox.Clear(ids);
                foreach (var id in ids) SettleLocked(id, StoreState.ConnectionChanged);
                var after = ApplyLoadedOutbox(x, x.OutboxRequests.Where(r => !ids.Contains(r.RequestId)).ToList());
                return after with { SendError = HasStalledRequests(after) ? after.SendError : null };
            });
        }
        catch (Exception e) when (e is IOException or OutboxException or UnauthorizedAccessException)
        {
            // (an outbox that cannot clear them keeps them, and the next read tries again)
            return;
        }
        foreach (var request in gone)
            lock (gate) talkSends.Remove(request.RequestId);
    }

    /// <summary>The hub took the request: it leaves the outbox, and its drafts, files and card change as it says, only on
    /// the hub and generation that it belongs to. A receipt that comes after the PC moved to another hub or generation
    /// changes nothing of the new one (false: its send stops). Its write hears that it went.</summary>
    private bool Finish(PendingRequest request, string? editedInPlace, IReadOnlyList<NeedMessage>? talk = null, bool fromRead = false)
    {
        lock (gate) talkSends.Remove(request.RequestId);
        var before = State;
        var here = true;
        // the file and the state in one step: no other change of the outbox comes between them
        Update(x =>
        {
            if (fromRead && (x.IsSendingIn(request.Scope) || x.PendingIn(request.Scope)?.RequestId != request.RequestId ||
                             x.Hub != request.Hub || x.Fleet?.Db != request.Database))
            {
                here = false;
                return x;
            }
            if (FindRequest(x, request.RequestId) is null) return x;
            outbox.Clear(request.RequestId);
            here = request.Hub == x.Hub && request.Database == x.Fleet?.Db;
            if (!here) return RemoveFromOutbox(x, request.RequestId);
            var name = request.Recipient ?? "manager";
            var y = x;
            if (request.TalkNeed is { } card)
            {
                // **His message under a card**: it stands in the card's talk from the receipt, until a reading has it. It
                // is no answer and no message of a chat: the card stays open, and no bubble waits for it anywhere. A
                // late Try again gets the hub's first result, whose talk can be shorter than the reading's.
                var read = (y.Fleet?.Needs ?? []).Concat(y.Fleet?.AnsweredNeeds ?? []).FirstOrDefault(n => n.Id == card)?.Talk ?? [];
                if (talk is not null && talk.Count > read.Count)
                    y = y with { TalkTaken = y.TalkTaken.SetItem(card, ValueList.Of(talk)) };
            }
            else if (request.NeedId is { } need)
            {
                if (y.AnswerDrafts.GetValueOrDefault(need, "").Trim() == request.Text)
                    y = y with { AnswerDrafts = y.AnswerDrafts.Remove(need) };
                y = y with
                {
                    Staged = Unstage(y.Staged, "need:" + need, request),
                    AnswersTaken = y.AnswersTaken.SetItem(need, request),
                };
            }
            else if (request.Command is null)
            {
                y = y with { Staged = Unstage(y.Staged, "agent:" + name, request) };
                if (editedInPlace is not null && y.Chats.TryGetValue(name, out var chat))
                    y = y with { Chats = y.Chats.SetItem(name, chat with { Items = ValueList.Of(Edit(chat.Items, editedInPlace, request.Text)) }) };
                else if (!Holds(request, y.Items(name)))
                    y = y with { Delivered = request };
            }
            // a card set aside stays aside from the receipt until a reading has it (StoreState.LaterTaken)
            if (request.Command is { Kind: OwnerCommand.LaterKind } setAside)
                y = y with { LaterTaken = y.LaterTaken.SetItem(setAside.Target, setAside.Until) };
            var after = RemoveFromOutbox(y, request.RequestId);
            if (fromRead && after.PendingIn(request.Scope) is { Refusal: null } next)
            {
                readyLine.RemoveAll(r => r.Scope == request.Scope);
                readyLine.Add((request.Scope, next.RequestId));
                after = WithClaims(after);
            }
            return after with { SendError = HasStalledRequests(after) ? after.Pending?.Refusal ?? after.SendError : null };
        });
        if (!here && fromRead) return false;
        Settle(request.RequestId, null);
        if (!here) return false;
        KeepDrafts();
        DropUnstaged(before);
        KeepStaged();
        return true;
    }

    /// <summary>The files that the hub took with a message leave their composer; one that he picked while the message
    /// was on its way stays for the next message.</summary>
    private static ImmutableDictionary<string, ValueList<StagedFile>> Unstage(
        ImmutableDictionary<string, ValueList<StagedFile>> staged, string composer, PendingRequest request)
    {
        // A number names a file on the hub and database that gave it only: a file of another place with the same
        // number is not the request's. A file with no kept place (kept before the field, with a request that waited
        // in the outbox across the update) is taken by its number, as before.
        var place = StoreState.FilePlace(request.Hub, request.Database);
        return staged.TryGetValue(composer, out var files)
            ? Without(staged, composer, files.Where(f => f.Id is not { } id || !request.Attachments.Contains(id)
                                                         || f.Place is { } kept && kept != place))
            : staged;
    }

    /// <summary>The bytes of the picked files that no composer holds any more.</summary>
    private void DropUnstaged(StoreState before)
    {
        var held = State.Staged.Values.SelectMany(v => v).Select(f => f.RequestId).ToHashSet();
        foreach (var file in before.Staged.Values.SelectMany(v => v))
        {
            if (held.Contains(file.RequestId)) continue;
            try { File.Delete(StagedPath(file.RequestId)); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    private static IEnumerable<MobileChatItem> Edit(IEnumerable<MobileChatItem> items, string message, string text) =>
        items.Select(i => i.Kind == "message" && string.Equals(i.Key, message, StringComparison.OrdinalIgnoreCase)
                         ? i with { Text = text } : i);

    /// <summary>The chat holds the message of this request.</summary>
    internal static bool Holds(PendingRequest request, IEnumerable<MobileChatItem> items) =>
        items.Any(i => i.Kind == "message" && string.Equals(i.Key, request.RequestIdText, StringComparison.OrdinalIgnoreCase));

    /// <summary>The receipt that never came: the chat's last page shows the message, so the write is done. **One
    /// connection for the whole check** (R23): its hub, its generation and the PC's key for them, taken together in one
    /// step and checked again before and after each read, so no read goes to one hub with another's key; a change of
    /// any of them ends the check. **The scope goes on after a head that it confirmed** (<see cref="SendNextReady"/>): a
    /// write that waited behind it never went.</summary>
    private async Task ConfirmPendingAsync(Uri requested, string database)
    {
        StoreState s;
        string? withKey;
        lock (gate)
        {
            s = state;
            withKey = key;
        }
        if (s.Hub != requested || s.Fleet?.Db != database) return;
        bool Same()
        {
            lock (gate) return state.Hub == requested && state.Fleet?.Db == database && key == withKey;
        }
        var candidates = s.OutboxOrder
            .Where(sc => !s.SendingScopes.Contains(sc))
            .Select(sc => s.PendingIn(sc))
            .Where(r => r is { Refusal: null, NeedId: null, Command: null } && r.Hub == requested && r.Database == database)
            .Select(r => r!)
            .ToList();
        foreach (var request in candidates)
        {
            if (!Same()) return;
            var agent = request.Recipient ?? "manager";
            var page = await client.ChatAsync(requested, withKey, database, agent);
            if (!Same()) return;
            if (State.PendingIn(request.Scope)?.RequestId != request.RequestId || State.IsSendingIn(request.Scope))
                continue;
            var found = Holds(request, page.Items) ? (true, (string?)null)
                : request.ReplacesRequestId is { } original && page.Items.Any(i => i.Kind == "message" &&
                    string.Equals(i.Key, original, StringComparison.OrdinalIgnoreCase) && i.Text == request.Text)
                    ? (true, original) : (false, null);
            if (!found.Item1) continue;
            try
            {
                if (Finish(request, found.Item2, fromRead: true)) SendNextReady();
            }
            catch (Exception e) when (e is IOException or OutboxException or UnauthorizedAccessException)
            {
                Update(x => x with { StorageError = "Cannot clear the confirmed request. Sending is blocked.", StorageErrorDetail = e.Message });
                return;
            }
        }
    }

    /// <summary>**The writes that waited behind a head that a read confirmed never went: their scope goes on** (R23, as
    /// the Mac's read), in a send of its own, which the read does not wait for (the send's own read comes after this
    /// one).</summary>
    private void SendNextReady()
    {
        List<(OutboxScope Scope, long Claim)> started = [];
        List<(TaskCompletionSource<string?> Done, string? Words)> stranded = [];
        lock (gate)
        {
            if (disposed || state.StorageError is not null || state.KeyIsHeldBack)
            {
                // no scope goes by itself now: each write that waits in one that no send holds hears it, as at a send's
                // end, and its head keeps its place in line for the unlock (Unlock)
                foreach (var (id, waiter) in requestWaiters.ToArray())
                {
                    if (claims.ContainsKey(waiter.Scope)) continue;
                    requestWaiters.Remove(id);
                    stranded.Add((waiter.Done, Remaining(state, id, state.StorageError)));
                }
            }
            else
            {
                // in line: the head that waited longest takes the first free slot
                foreach (var entry in readyLine.ToArray())
                {
                    if (!Ready(state, entry))
                    {
                        readyLine.Remove(entry);
                        continue;
                    }
                    var claim = ClaimLocked(entry.Scope);
                    if (claim != 0) started.Add((entry.Scope, claim));
                }
            }
            var shown = WithClaims(state);
            if (!shown.SendingScopes.SetEquals(state.SendingScopes)) state = shown with { Version = state.Version + 1 };
        }
        Raise();
        Wake(stranded);
        foreach (var (scope, claim) in started) _ = Task.Run(() => DrainScopeAsync(scope, claim));
    }

    /// <summary>**His message under a card whose receipt never came, while the card's talk has it already** (the iPhone's
    /// replayTakenTalk, review A of 20 November 2026).</summary>
    private void ReplayTakenTalk()
    {
        var s = State;
        if (s.Fleet is not { } fleet || s.Hub is not { } hub) return;
        PendingRequest? target = null;
        foreach (var scope in s.OutboxOrder)
        {
            if (s.SendingScopes.Contains(scope) || s.PendingIn(scope) is not { Refusal: null, TalkNeed: { } card } candidate ||
                candidate.Hub != hub || candidate.Database != fleet.Db ||
                fleet.Needs.Concat(fleet.AnsweredNeeds ?? []).FirstOrDefault(n => n.Id == card) is not { } item)
                continue;
            lock (gate)
            {
                if (talkReplayed == candidate.RequestId || !talkSends.TryGetValue(candidate.RequestId, out var before)) continue;
                if (item.ShownTalk(fleet).Count(m => m.FromOwner && m.Text == candidate.Text) <= before) continue;
                talkReplayed = candidate.RequestId;
                target = candidate;
                break;
            }
        }
        if (target is not { } request) return;
        _ = Task.Run(async () =>
        {
            // (its scope's own send first; a wait for a free slot outside the line never ends while four scopes stay busy:
            // it waits in line for one, ClaimOrWaitLocked)
            try
            {
                while (State.IsSendingIn(request.Scope) && !disposed)
                    await clock.Delay(TimeSpan.FromMilliseconds(50), ending);
            }
            catch (OperationCanceledException) { return; }
            if (disposed || State.PendingIn(request.Scope)?.RequestId != request.RequestId) return;
            if (State.KeyIsHeldBack)
            {
                lock (gate) talkReplayed = null;
                return;
            }
            long claim = 0;
            var queued = false;
            lock (gate)
            {
                if (state.PendingIn(request.Scope)?.RequestId == request.RequestId && !claims.ContainsKey(request.Scope))
                {
                    claim = ClaimOrWaitLocked(request.Scope, request.RequestId);
                    queued = true;
                    state = WithClaims(state) with { Version = state.Version + 1 };
                }
            }
            if (!queued) return;
            Raise();
            if (claim == 0)
            {
                SendNextReady();
                return;
            }
            await DrainScopeAsync(request.Scope, claim);
        });
    }

    // ---------------------------------------------------------------- enrollment, Connect, the key, the device

    /// <summary>Enrolls this PC with a code from the Mac app (<see cref="PairingCode"/>): 13 characters carry the hub,
    /// which this PC takes when it has none, or which must be its own Tailscale hub; 8 go to the hub that it knows. The
    /// hub gets the code's last 8 characters only. Null when it took its key; else the owner's words (a code that the
    /// hub refused may not go again).</summary>
    public async Task<string?> EnrollAsync(string code)
    {
        if (PairingCode.Read(code) is not { } reading) return PairingCode.CodeWords;
        var known = State.Hub;
        var (target, join, refusal) = PairingCode.Target(reading, known);
        if (refusal is not null || target is null) return refusal ?? PairingCode.NoHubWords;
        // **A code of 13 goes to a Tailscale address only where that address is a machine of this PC's own Tailscale
        // network**: the address that it carries (no hub on this PC), and also a hub that this PC knows at such an address
        // (hub.json kept after a lost key, an address typed in Settings). Its 3 check bits let about one typing fault in ten
        // through, almost always to another address of 100.64.0.0/10, which is also the carriers' shared address space:
        // with Tailscale off, a hostile network or such an ISP, the open code would go over plain HTTP to whoever answers
        // there, and this PC would keep that answer's key. So the address must be a peer in this PC's own `tailscale
        // status`, read now, of a Tailscale that runs, as the other checks of a Tailscale name do. No reading of it (no
        // Tailscale, stopped, a read that failed or gave no status) sends nothing and says that this PC is not on the
        // network; a reading with no peer at that address sends nothing and says that the code did not work. A code of 8,
        // and a hub known by a name, keep their ways.
        if (reading.Hub is not null && PairingCode.Place(target.AbsoluteUri) is not null)
        {
            switch (await PeerOfAsync(target))
            {
                case PeerReading.NoNetwork: return PairingCode.NotOnNetworkWords;
                case PeerReading.Other: return HubException.CodeDidNotWork;
            }
        }
        try
        {
            // **A code of 13 on a PC with no hub** goes to the hub that it carries, and this PC takes that hub only with
            // the key that the hub gave: a code that the hub refused, a hub that did not answer, or a typing fault that
            // the check bits did not see leaves this PC with no hub, as before the code.
            var hub = join ? HubClient.Address(target.ToString()) : target;
            var enrollment = await client.EnrollAsync(hub, reading.Code);
            // **He went to another hub while the code waited** (the iPhone's enrollAlone, F7 round of the enroll key fix):
            // nothing of the hub that answered moves in. Its key is tied to this PC's address at that hub, so kept
            // here it went to the other hub at the next read, which refused it and gave no access; the code is spent.
            // The search of a PC with no hub that found the code's own hub meanwhile is no other hub.
            if (!Equals(State.Hub, known) && !(join && Equals(State.Hub, hub))) return "This PC could not keep its key. Make a new code.";
            try
            {
                settings.Keys.Write(enrollment.Key);
            }
            catch (Exception e) when (e is not OutOfMemoryException)
            {
                Update(x => x with { KeyDetail = e.Message });
                return "This PC could not keep its key. Make a new code.";
            }
            if (join) TakeHub(hub, HubSearch.None);
            // The hub took this PC as one of its devices: that is its role there now (one role for each hub).
            if (State.Role != HubRole.Device)
                Keep("hub.json", JsonSerializer.SerializeToUtf8Bytes(KeptHub.Of(hub, HubRole.Device), CoreJson.Default.KeptHub));
            // **The key, its role and its state in one step**: no read between them carries the new key with the role
            // of before, or shows a key in hand that the store does not hold.
            Update(x =>
            {
                keyHold = keyHold with { Hand = new KeyHand.Kept(enrollment.Key) };
                return x with { Role = HubRole.Device, Key = KeyState.InHand, AuthProblem = null, ReadError = null };
            });
            await RefreshAsync();
            await ReadDeviceAsync();
            return null;
        }
        catch (HubException e)
        {
            // A code of 13 that reached no answer at its address: a typing fault can name another machine of the network.
            if (join && e.Kind == HubErrorKind.NoAnswer) return PairingCode.NotReachedWords;
            return StoreState.PcWords(HubException.EnrollWords(e));
        }
    }

    /// <summary>What this PC's own Tailscale says of one address now.</summary>
    private enum PeerReading { Peer, Other, NoNetwork }

    /// <summary>**Whether an address that a code of 13 names is a machine of this PC's own network now**: a peer, at that
    /// very address, of this PC's <c>tailscale status</c>, read now, of a Tailscale that runs (<see cref="PeerReading.Peer"/>).
    /// <see cref="PeerReading.NoNetwork"/> for no reading (no Tailscale on this PC, a store with none, a read that failed or
    /// gave nothing, a status that is no running Tailscale's); <see cref="PeerReading.Other"/> for a reading in which no
    /// peer has that address (this PC's own address is no peer).</summary>
    private async Task<PeerReading> PeerOfAsync(Uri address)
    {
        if (settings.Tailscale is not { } tailscale) return PeerReading.NoNetwork;
        string? status;
        try
        {
            status = await tailscale.ReadAsync(CancellationToken.None);
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            return PeerReading.NoNetwork;
        }
        if (status is null || !Runs(status)) return PeerReading.NoNetwork;
        return Tailnet.Devices(status).Any(d => d.Address == address.Host) ? PeerReading.Peer : PeerReading.Other;
    }

    /// <summary>The hub's address, as the owner typed it (the iPhone's connect): HTTP or HTTPS, a host, and no login,
    /// path, query or fragment. A new address drops what the PC held of the old hub at once, so nothing of one hub
    /// shows under another, and the hub is read. Null when it took it; else the owner's words, which
    /// <see cref="StoreState.AddressError"/> keeps.</summary>
    public Task<string?> ConnectAsync(string address) => ConnectAsync(address, HubSearch.None);

    private async Task<string?> ConnectAsync(string address, HubSearch search)
    {
        Uri next;
        try
        {
            next = HubClient.Address(address);
        }
        catch (HubException e)
        {
            Update(x => x with { AddressError = e.Message });
            return e.Message;
        }
        TakeHub(next, search);
        await RefreshAsync();
        return null;
    }

    /// <summary>Connect's steps before its read: <paramref name="next"/> is this PC's hub, kept in hub.json, with its role
    /// there. Also the join of a code that carries its hub (<see cref="EnrollAsync"/>).</summary>
    private void TakeHub(Uri next, HubSearch search)
    {
        Update(x => x with { AddressError = null, Search = search });
        // The owner's own connect: a hub that "Start again" left is passed over no more.
        ForgetLeftHub(next);
        // One role for each hub: the address that the PC has keeps its role, and another address is the owner's
        // computer's when the box holds a key of the owner's computer for it, else a device's.
        var role = next == State.Hub ? State.Role : OwnsKeyFor(next) ? HubRole.Owner : HubRole.Device;
        if (next != State.Hub || State.Role != role)
        {
            Keep("hub.json", JsonSerializer.SerializeToUtf8Bytes(KeptHub.Of(next, role), CoreJson.Default.KeptHub));
            Use(next, role);
            if (role == HubRole.Owner) Unlock();
        }
    }

    /// <summary>The box holds a key of the owner's computer for <paramref name="hub"/>, or a value there that does not
    /// open (then the key's state says so, and no device key goes to a hub that this PC owns).</summary>
    private bool OwnsKeyFor(Uri hub)
    {
        if (settings.Box is not { } box || OwnerPcKey.Name(hub) is null) return false;
        try { return OwnerPcKey.Read(box, hub) is not null; }
        catch (Exception e) when (e is not OutOfMemoryException) { return true; }
    }

    /// <summary>**This PC is the owner's computer of the hub at <paramref name="hub"/>** (windows-app-plan-v2.md, 5.1 and
    /// 5.2), after its claim: the hub's address is kept with the role "owner", and every call to it carries the key of
    /// the owner's computer from the secret box, the device reads too. The address is a number, as the claim gives it
    /// (<see cref="OwnerPcKey.Name"/>), so the key never follows a lookup. Then the hub is read.</summary>
    public async Task ConnectOwnerAsync(Uri hub)
    {
        if (settings.Box is null) throw new InvalidOperationException("the store has no secret box, so this PC is no owner's computer");
        var next = HubClient.Address(hub.ToString());
        if (OwnerPcKey.Name(next) is null) throw new ArgumentException("the hub of the owner's computer is written as its number", nameof(hub));
        Update(x => x with { AddressError = null, Search = HubSearch.None });
        ForgetLeftHub(next);
        Keep("hub.json", JsonSerializer.SerializeToUtf8Bytes(KeptHub.Of(next, HubRole.Owner), CoreJson.Default.KeptHub));
        if (next != State.Hub || State.Role != HubRole.Owner) Use(next, HubRole.Owner);
        else ForgetOwnerKeyInHand();
        Unlock();
        await RefreshAsync();
    }

    /// <summary>**The claim of a new hub from this PC** (<see cref="OwnerPcKey.ClaimAsync"/>): the code to the address
    /// that the installer printed, with the SHA-256 of this PC's new key; when the hub took it, this PC is the owner's
    /// computer of that hub (<see cref="ConnectOwnerAsync"/>). Null when it did; else the owner's words, and the PC keeps
    /// what it had.</summary>
    public async Task<string?> ClaimAsync(Uri claim, string code, CancellationToken cancel = default)
    {
        var box = settings.Box ?? throw new InvalidOperationException("the store has no secret box, so this PC is no owner's computer");
        if (await OwnerPcKey.ClaimAsync(client, box, claim, code, cancel) is { } words) return words;
        await ConnectOwnerAsync(new Uri(claim.GetLeftPart(UriPartial.Authority) + "/"));
        return null;
    }

    /// <summary>**This PC forgets a hub that it owns** (the last step of the first run's Start again, step 2's piece L4; the
    /// Mac's <c>FleetStore.forgetFleet</c>): what the store keeps of that hub goes, in memory and in its folder (the kept
    /// hub, its reading, its chats, the seen marks, the drafts, the notifications' ledger, and a write that waits for it
    /// and is not on its way), and the store is as on a PC that was never given a hub, so the first page is the welcome
    /// page again. It asks the hub nothing. <paramref name="hubServerDeleted"/>: the run deleted the hub's own server, so
    /// the key of the owner's computer for that hub goes from the box too (the one that waits as well); a hub that stays
    /// alive keeps it, as the Mac keeps its key, and the search for a hub passes over it until the owner connects to it
    /// (<see cref="FindHubAsync"/>). A store that is at another hub, or that is no owner's computer of it, forgets nothing.</summary>
    public void ForgetOwnedHub(Uri hub, bool hubServerDeleted)
    {
        var s = State;
        if (s.Hub is not { } now || now != HubClient.Address(hub.ToString()) || s.Role != HubRole.Owner) return;
        ForgetGeneration(keepSnapshot: false);
        RemoveStateFolder(now);
        // its writes that wait leave, in every scope, the file, the state and each one's caller in one step; one on its
        // way leaves when its send ends (Retire)
        try
        {
            Update(x =>
            {
                var gone = x.OutboxRequests.Where(w => w.Hub == now && !claims.ContainsKey(w.Scope)).ToList();
                if (gone.Count == 0) return x;
                var ids = gone.Select(w => w.RequestId).ToHashSet();
                outbox.Clear(ids);
                foreach (var id in ids) SettleLocked(id, StoreState.ConnectionChanged);
                return ApplyLoadedOutbox(x, x.OutboxRequests.Where(w => !ids.Contains(w.RequestId)).ToList());
            });
        }
        catch (Exception e) when (e is IOException or OutboxException or UnauthorizedAccessException)
        {
            // (an outbox that cannot clear them keeps them, as before)
        }
        foreach (var name in new[] { "hub.json", "snapshot.json", "chats.json", "seen.json", "drafts.json", "notifications.json" }) Remove(name);
        // The notifications' ledger of that fleet goes too, in memory as in its file. (staged.json stays: a staged file
        // keeps the place that gave it, and goes up again to a hub of another place: FreshFilesAsync.)
        lock (ledger)
        {
            ledger.Seen.Clear();
            ledger.Warnings = null;
        }
        if (hubServerDeleted && settings.Box is { } box && OwnerPcKey.Name(now) is { } keyName)
        {
            try { box.Remove(keyName); box.Remove(keyName + ".pending"); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        // A hub that stays alive keeps serving this PC: the search for a hub passes over it until the owner connects to it
        // (the Mac's StartAgain.LeftHubs.note).
        if (!hubServerDeleted) NoteLeftHub(now);
        ForgetOwnerKeyInHand();
        lastRequestTook = 0;
        // (the writes of other hubs, and the ones on their way, stay in the outbox and in the state, as the file holds them)
        Update(x => WithOutbox(new StoreState
        {
            HasWelcome = settings.Welcome, Key = settings.Keys.Has ? KeyState.Locked : KeyState.None, Front = x.Front,
            Staged = x.Staged, Version = x.Version + 1,
        }, x.OutboxOrder, x.OutboxLanes, x.SendingScopes));
    }

    /// <summary>The file of the hubs that "Start again" left alive (the Mac's <c>hubsLeftByStartAgain</c>): addresses
    /// only, each as its host and port.</summary>
    private const string LeftHubsFile = "left-hubs.json";

    /// <summary>A hub's address as the list of left hubs keeps and compares it: its host in lower case, and its port.</summary>
    private static string LeftName(Uri hub) => hub.Host.ToLowerInvariant() + ":" + hub.Port.ToString(CultureInfo.InvariantCulture);

    /// <summary>The hubs that "Start again" left alive, which the search for a hub passes over.</summary>
    private HashSet<string> LeftHubs() =>
        Read(LeftHubsFile, CoreJson.Default.KeptLeftHubs)?.Hubs.ToHashSet(StringComparer.Ordinal) ?? new HashSet<string>(StringComparer.Ordinal);

    /// <summary>Whether the search for a hub passes over <paramref name="hub"/> (for a test).</summary>
    internal bool PassesOver(Uri hub) => LeftHubs().Contains(LeftName(hub));

    private void NoteLeftHub(Uri hub)
    {
        lock (leftGate)
        {
            var all = LeftHubs();
            if (!all.Add(LeftName(hub))) return;
            Keep(LeftHubsFile, JsonSerializer.SerializeToUtf8Bytes(new KeptLeftHubs(all.Order(StringComparer.Ordinal).ToList()), CoreJson.Default.KeptLeftHubs));
        }
    }

    private void ForgetLeftHub(Uri hub)
    {
        lock (leftGate)
        {
            var all = LeftHubs();
            if (!all.Remove(LeftName(hub))) return;
            if (all.Count == 0) Remove(LeftHubsFile);
            else Keep(LeftHubsFile, JsonSerializer.SerializeToUtf8Bytes(new KeptLeftHubs(all.Order(StringComparer.Ordinal).ToList()), CoreJson.Default.KeptLeftHubs));
        }
    }

    /// <summary>One change of the list of left hubs at a time.</summary>
    private readonly object leftGate = new();

    /// <summary>The owner's computer key in hand goes, so that the next <see cref="Unlock"/> reads the box again: after a
    /// claim, a new key, or another hub.</summary>
    private void ForgetOwnerKeyInHand() => Update(WithoutOwnerKey);

    /// <summary>The key in hand goes, with what the store knew of it, in the step of the state (called in
    /// <see cref="Update"/>, under <see cref="gate"/>).</summary>
    private StoreState WithoutOwnerKey(StoreState x)
    {
        keyHold = OwnerKeyHold.Empty;
        return x with { Key = KeyState.Locked, KeyDetail = null };
    }

    /// <summary>The key that waited for the hub's answer to its claim went with a read, and the hub took that read: the
    /// hub holds its SHA-256, so it is this PC's key now (the Mac's <c>took</c>). A key that another claim put there
    /// since stays where it is. A box value that does not open changes nothing here: the key stays as it is in hand.</summary>
    private void KeyTaken(Uri hub)
    {
        var hold = keyHold;
        if (hold.Hand is not KeyHand.Waiting { Value: var carried } || State.Role != HubRole.Owner || settings.Box is not { } box) return;
        try
        {
            if (OwnerPcKey.Waiting(box, hub) != carried) return;
            OwnerPcKey.Promote(box, hub, carried);
            if (OwnerPcKey.Read(box, hub) != carried) return;
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            return;
        }
        // **Only the hold that it read** (compare and set): a Use of another hub, a new claim or a sign-out while the box
        // was read put another hold in its place, which this promotion does not touch.
        lock (gate)
            if (ReferenceEquals(keyHold, hold)) keyHold = new OwnerKeyHold(new KeyHand.Kept(carried), null, null);
    }

    /// <summary>How long a key that waits and that the hub refused goes no more (the Mac's <c>waitsRetry</c>): a hub can
    /// take a registration after it answered the first call with that key.</summary>
    public static readonly TimeSpan WaitsRetry = TimeSpan.FromSeconds(30);

    /// <summary>**The Mac's rule of two keys** (OwnerMacKey.signing and took): the hub refused the key of the owner's
    /// computer, and a key waits beside it, so the hub can hold the key that waits (a second claim whose answer was
    /// lost). Then the key that waits goes with the next read, and a read that the hub takes with it makes it the key
    /// (<see cref="KeyTaken"/>). When the hub refuses that one too, the kept key goes again, and the one that waits only
    /// after <see cref="WaitsRetry"/>. True when the next read carries the key that waits.
    ///
    /// **Each key only to the connection that the box was read for** (R23's readers of round 4, as <see cref="Unlock"/>):
    /// the hub, the generation, the role and the key in hand are taken before the read of the box and checked again under
    /// <see cref="gate"/> with each change of the key, so a Use of another hub while the box was read never pairs that
    /// hub with this one's key.</summary>
    private bool OtherOwnerKey(HubException e, Uri hub)
    {
        StoreState s;
        KeyHand before;
        lock (gate)
        {
            s = state;
            before = keyHold.Hand;
        }
        if (s.Hub != hub || s.Role != HubRole.Owner || settings.Box is not { } box ||
            e.Auth is not (OwnerPcKey.Required or OwnerPcKey.Mismatch))
            return false;
        string? kept, waits;
        try
        {
            kept = OwnerPcKey.Read(box, hub);
            waits = OwnerPcKey.Waiting(box, hub);
        }
        catch (Exception x) when (x is not OutOfMemoryException)
        {
            return false;
        }
        lock (gate)
        {
            var hold = keyHold;
            if (state.Hub != hub || state.Fleet?.Db != s.Fleet?.Db || state.Role != HubRole.Owner || hold.Hand != before)
                return false;
            if (hold.Hand is KeyHand.Waiting { Value: var carried })
            {
                // the key that waits is refused too: the kept key goes again, and this one only after WaitsRetry
                keyHold = hold with
                {
                    Hand = kept is not null && kept != carried ? new KeyHand.Kept(kept) : hold.Hand,
                    WaitsRefused = (carried, clock.Uptime),
                };
                return false;
            }
            if (waits is null || waits == hold.Hand.Key) return false;
            if (hold.WaitsRefused is { } refused && refused.Key == waits && clock.Uptime - refused.At < WaitsRetry.TotalSeconds) return false;
            keyHold = hold with { Hand = new KeyHand.Waiting(waits) };
            return true;
        }
    }

    // ---------------------------------------------------------------- the owner's computer

    /// <summary>The kind of this computer as POST /ui/owner/computer names it (owner API, feature owner_computer).</summary>
    public const string ComputerFeature = "owner_computer";

    /// <summary>Who calls the owner's API now: the hub, the key of the owner's computer, the generation of the reading and
    /// this app's label. Null while this PC is not the owner's computer of a hub, or has no reading of it yet.</summary>
    public OwnerCall? Call()
    {
        var s = State;
        return s.Role == HubRole.Owner && s.Hub is { } hub && s.Fleet?.Db is { } database
            ? new OwnerCall(hub, key, database, settings.ClientLabel)
            : null;
    }

    /// <summary>An owner read of a page family (<see cref="HubClient.OwnerGetAsync"/>) as the owner's computer. A changed
    /// generation reads the fleet again, and the answer says so.</summary>
    public async Task<OwnerAnswer<T>> OwnerGetAsync<T>(string route, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type,
                                                       IReadOnlyList<(string Name, string Value)>? query = null,
                                                       int limit = HubClient.OwnerReadLimit, CancellationToken cancel = default)
        where T : class
    {
        var call = Call() ?? throw new InvalidOperationException("this PC is not the owner's computer of a hub that it read");
        return Regenerated(await client.OwnerGetAsync(call, route, type, query, limit, cancel));
    }

    /// <summary>An owner write of a page family (<see cref="HubClient.OwnerPostAsync"/>) as the owner's computer, with
    /// this app's label. A changed generation reads the fleet again, and the answer says so.</summary>
    public async Task<OwnerAnswer<TAnswer>> OwnerPostAsync<TBody, TAnswer>(string route, TBody body,
        System.Text.Json.Serialization.Metadata.JsonTypeInfo<TBody> bodyType,
        System.Text.Json.Serialization.Metadata.JsonTypeInfo<TAnswer> answerType, Guid? requestId = null,
        CancellationToken cancel = default)
        where TAnswer : class
    {
        var call = Call() ?? throw new InvalidOperationException("this PC is not the owner's computer of a hub that it read");
        return Regenerated(await client.OwnerPostAsync(call, route, body, bodyType, answerType, requestId, cancel));
    }

    /// <summary>An owner read with <paramref name="call"/>, which the caller took from <see cref="Call"/> and checked: it goes
    /// to that call's hub, with its key and its generation, whatever the store reads meanwhile (the Mac passes a hub and a
    /// generation to each call of a form). A changed generation reads the fleet again, and the answer says so.</summary>
    public async Task<OwnerAnswer<T>> OwnerGetAsync<T>(OwnerCall call, string route, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type,
                                                       IReadOnlyList<(string Name, string Value)>? query = null,
                                                       int limit = HubClient.OwnerReadLimit, CancellationToken cancel = default)
        where T : class =>
        Regenerated(await client.OwnerGetAsync(call, route, type, query, limit, cancel));

    /// <summary>An owner write with <paramref name="call"/>, which the caller took from <see cref="Call"/> and checked, as the
    /// read with a call of its own.</summary>
    public async Task<OwnerAnswer<TAnswer>> OwnerPostAsync<TBody, TAnswer>(OwnerCall call, string route, TBody body,
        System.Text.Json.Serialization.Metadata.JsonTypeInfo<TBody> bodyType,
        System.Text.Json.Serialization.Metadata.JsonTypeInfo<TAnswer> answerType, Guid? requestId = null,
        CancellationToken cancel = default)
        where TAnswer : class =>
        Regenerated(await client.OwnerPostAsync(call, route, body, bodyType, answerType, requestId, cancel));

    private OwnerAnswer<T> Regenerated<T>(OwnerAnswer<T> answer) where T : class
    {
        if (answer.IsGenerationChanged) _ = RefreshAsync();
        return answer;
    }

    /// <summary>**This PC tells its hub what it is and what it can do** (POST /ui/owner/computer, owner API 1.273, the
    /// plan's H1 and rule 17): exactly <c>{"can": [...], "kind": "windows"}</c>, with the names of
    /// <see cref="StoreSettings.Can"/>. The hub then asks the owner of a PC only for what this build has. The store sends
    /// it by itself after a claim, after a new key, at each start and when the hub's generation changes, to a hub that
    /// offers the feature. True when the hub keeps this computer as a PC now.
    ///
    /// **One try for each hub, generation and key, but for no answer.** An answer of the hub, a refusal among them,
    /// ends the tries until the next start, a new key or a new generation: a hub that refuses the body refuses it again,
    /// and a try at each read would be one refused call every 10 seconds, for ever. No answer, or a fault of the hub
    /// (5xx), is tried again at the next read.</summary>
    public async Task<bool> SayComputerAsync(CancellationToken cancel = default)
    {
        if (Call() is not { } call || !State.Offers(ComputerFeature)) return false;
        var place = (call.Hub, call.Database, call.Key);
        try
        {
            var can = settings.Can.Distinct().Order(StringComparer.Ordinal).ToList();
            var held = await client.ComputerAsync(call, HubClient.DeviceKind, can, cancel);
            Said(place);
            return held.Kind == HubClient.DeviceKind;
        }
        catch (HubException e) when (e.Kind == HubErrorKind.InvalidResponse || e is { Kind: HubErrorKind.Refusal, Status: < 500 })
        {
            Said(place);
            return false;
        }
        catch (HubException)
        {
            return false;
        }
    }

    /// <summary>The hub, generation and key that the hub heard this PC say what it is: kept with the key that it was said
    /// with, under <see cref="gate"/>. A new key is told again (its own place).</summary>
    private void Said((Uri Hub, string Database, string? Key) place)
    {
        lock (gate) keyHold = keyHold with { Said = place };
    }

    private async Task SayComputerIfDueAsync(Uri hub, string database)
    {
        var hold = keyHold;
        if (State.Role != HubRole.Owner || hold.Said == (hub, database, hold.Hand.Key)) return;
        await SayComputerAsync();
    }

    private void Use(Uri next, HubRole role)
    {
        var before = State.Hub;
        var unlock = false;
        Update(x =>
        {
            // Publish the new hub and release the old role's key in the same step.
            if (x.Role != role || role == HubRole.Owner)
            {
                x = WithoutOwnerKey(x);
                unlock = x.Front || role == HubRole.Device;
            }
            return x with { Hub = next, Role = role, LastRead = null, ReadError = null };
        });
        ForgetGeneration(keepSnapshot: false);
        if (before is { } oldHub) RemoveStateFolder(oldHub);
        if (unlock) Unlock();
        lastRequestTook = 0;
        Remove("snapshot.json");
        Update(x => x with
        {
            Device = null, LastRead = null, ReadError = null, ReadWasRefused = false, ReadHeld = false, AuthProblem = null,
            OpenChat = null, OpenTask = null,
        });
    }

    /// <summary>Takes the device key off this PC. The hub keeps its record until the owner removes the device on the Mac,
    /// so a new enrollment needs a new code. Null when it went; else the owner's words. As the owner's computer of its hub,
    /// the PC takes nothing off and gives null: without its key the owner's computer cannot reach its own hub.</summary>
    public string? ForgetKey()
    {
        if (State.Role == HubRole.Owner) return null;
        try
        {
            settings.Keys.Remove();
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            Update(x => x with { KeyDetail = e.Message });
            return "Cannot take the key off this PC.";
        }
        Update(x =>
        {
            keyHold = keyHold with { Hand = KeyHand.None.Instance };
            return x with { Key = KeyState.None, Device = null };
        });
        return null;
    }

    /// <summary>Reads this device as the hub names it (Settings' address line).</summary>
    public async Task ReadDeviceAsync()
    {
        var s = State;
        if (s.Hub is not { } hub || s.Fleet?.Db is not { } database) return;
        try
        {
            var devices = await client.DevicesAsync(hub, key, database);
            Update(x => x with { Device = devices.ThisDevice });
        }
        catch (HubException)
        {
            Update(x => x with { Device = null });
        }
    }

    // ---------------------------------------------------------------- the files of the store

    private void Load()
    {
        var keptHub = Read("hub.json", CoreJson.Default.KeptHub);
        var hub = keptHub?.Hub;
        Uri? address = null;
        if (hub is not null)
        {
            try { address = HubClient.Address(hub); } catch (HubException) { }
        }
        var role = address is not null && keptHub is not null ? keptHub.RoleThere() : HubRole.Device;
        var initial = new StoreState
        {
            Hub = address, Role = role, HasWelcome = settings.Welcome,
            Key = role == HubRole.Owner ? (settings.Box is null ? KeyState.None : KeyState.Locked)
                : settings.Keys.Has ? KeyState.Locked : KeyState.None,
        };
        if (Read("staged.json", CoreJson.Default.KeptStaged) is { } staged)
            initial = initial with
            {
                Staged = staged.Composers.Where(p => p.Value.Count > 0).ToImmutableDictionary(p => p.Key, p => ValueList.Of(p.Value.Select(f =>
                    new StagedFile { RequestId = f.RequestId, Name = f.Name, Mime = f.Mime, Size = f.Size, File = f.File, Failure = f.Failure, AppZip = f.AppZip, Place = f.Place }))),
            };
        if (Read("notifications.json", CoreJson.Default.KeptLedger) is { } notified)
            ledger = new NotificationLedger { Seen = new Dictionary<string, long>(notified.Seen), Warnings = notified.Warnings is null ? null : new Dictionary<string, string>(notified.Warnings) };
        if (Read("seen.json", CoreJson.Default.KeptSeen) is { } seen)
            initial = initial with { SeenContext = seen.Context, Seen = seen.Seen.ToImmutableDictionary() };
        if (Read("drafts.json", CoreJson.Default.KeptDrafts) is { } drafts)
            initial = initial with
            {
                Drafts = drafts.Agents.ToImmutableDictionary(),
                AnswerDrafts = drafts.Answers.Where(p => long.TryParse(p.Key, out _))
                    .ToImmutableDictionary(p => long.Parse(p.Key, CultureInfo.InvariantCulture), p => p.Value),
            };
        if (address is not null && Read("snapshot.json", CoreJson.Default.KeptSnapshot) is { } kept && kept.Hub == address.ToString())
        {
            try
            {
                var body = Convert.FromBase64String(kept.Body);
                var snapshot = HubDecode.Snapshot(body);
                etag = kept.ETag;
                // The logins that the kept chats were read under: the first reading compares its own with them (Logins).
                if (snapshot.Seq is not null && ClientStateDB.SnapshotHead(body) is (string database, var mask))
                    readingMask = (database, mask);
                snapshot = RestoreState(address, snapshot);
                initial = initial with { Fleet = snapshot, ScreenDB = stateDB, SnapshotAt = DateTimeOffset.FromUnixTimeMilliseconds((long)(kept.At * 1000)) };
            }
            catch (Exception e) when (e is HubException or FormatException or JsonException) { }
        }
        // Owner API 1.270: the blocks of ended heads of the kept reading's hub and generation, so that the first read of
        // this start reads only the blocks that changed.
        if (address is not null && initial.Fleet?.Db is { } keptGeneration)
            endedBlocks = new EndedBlocks(KeptEndedBlocks(address, keptGeneration), keptGeneration);
        else
            ForgetEndedBlocks();
        if (address is not null && Read("chats.json", CoreJson.Default.KeptChats) is { } chats && chats.Hub == address.ToString() &&
            (initial.Fleet is null || initial.Fleet.Db == chats.Db))
        {
            keptDatabase = chats.Db;
            var held = ImmutableDictionary<string, ChatPageState>.Empty;
            foreach (var (agent, items) in chats.Chats)
            {
                try
                {
                    held = held.SetItem(agent, new ChatPageState { Agent = agent, Items = ValueList.Of(items.Select(HubDecode.Keyed)) });
                }
                catch (HubException) { }
            }
            initial = initial with { Chats = held };
        }
        try
        {
            initial = ApplyLoadedOutbox(initial, outbox.LoadAll());
        }
        catch (Exception e) when (e is IOException or OutboxException or UnauthorizedAccessException)
        {
            initial = initial with { StorageError = "Cannot read the saved request. Sending is blocked.", StorageErrorDetail = e.Message };
        }
        lock (gate) state = raised = initial;
        raisedView = StoreView.Of(initial, clock.Now, settings.Context ?? ScreenContext.Local);
    }

    private void KeepChats()
    {
        var s = State;
        if (s.Hub is null) return;
        var chats = s.Chats.ToDictionary(p => p.Key, p => p.Value.Items.TakeLast(40).ToList());
        Keep("chats.json", JsonSerializer.SerializeToUtf8Bytes(
            new KeptChats(s.Hub.ToString(), s.Fleet?.Db ?? keptDatabase, chats), CoreJson.Default.KeptChats));
    }

    /// <summary>The drafts' file, **with no words that look like a key** (<see cref="KeyInText"/>), also after his "Keep
    /// it": they stay in memory while the app runs, as the Mac's draft of a card's message does, and a key on this PC's
    /// disk would outlive them. A draft that takes a key leaves the file until the box is empty or its words
    /// went.</summary>
    private void KeepDrafts()
    {
        // A 422 and Undo can both save drafts. Serialize the snapshot and the write together.
        lock (gate)
        {
            var s = state;
            Keep("drafts.json", JsonSerializer.SerializeToUtf8Bytes(
                new KeptDrafts(s.Drafts.Where(p => !s.KeyDrafts.Contains(KeyHold.Chat(p.Key)) && !KeyInText.Contains(p.Value))
                                   .ToDictionary(p => p.Key, p => p.Value),
                               // (and no words of a card with steps at a later question: its presses are in memory only, so
                               // after a start the words would stand at the first question and go as its answer)
                               s.AnswerDrafts.Where(p => !s.KeyDrafts.Contains(KeyHold.Answer(p.Key)) && !KeyInText.Contains(p.Value) &&
                                                         !(s.Presses.TryGetValue(p.Key, out var presses) && presses.Pressed.Count > 0))
                                   .ToDictionary(p => p.Key.ToString(CultureInfo.InvariantCulture), p => p.Value)),
                CoreJson.Default.KeptDrafts));
        }
    }

    private T? Read<T>(string name, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type) where T : class
    {
        try
        {
            var path = Path.Combine(settings.Folder, name);
            return File.Exists(path) ? JsonSerializer.Deserialize(File.ReadAllBytes(path), type) : null;
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    private void Keep(string name, byte[] data)
    {
        try
        {
            var path = Path.Combine(settings.Folder, name);
            var temporary = path + ".new";
            var options = new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write };
            if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            using (var stream = new FileStream(temporary, options)) stream.Write(data);
            File.Move(temporary, path, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private void Remove(string name)
    {
        try { File.Delete(Path.Combine(settings.Folder, name)); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    // ---------------------------------------------------------------- the state and its change

    /// <returns>The version of the state that the change made (of the state as it was, when it changed nothing): a box of
    /// the window counts its give from it (<see cref="BoxDraft.Give"/>), not from a later state that another change made
    /// meanwhile.</returns>
    private long Update(Func<StoreState, StoreState> change)
    {
        long version;
        lock (gate)
        {
            var next = change(state);
            if (ReferenceEquals(next, state)) return state.Version;
            // "Keep it" lasts while the box's words hold a key, and a draft that held one stays out of the file until its
            // box is empty (KeyHold.Tidy)
            state = KeyHold.Tidy(next) with { Version = state.Version + 1 };
            version = state.Version;
        }
        Raise();
        return version;
    }

    /// <summary>Raises the change from the last raised state to the newest, in order: two updates at once give one or two
    /// changes, never one that goes back. A state that changes no model of a screen raises nothing (a read that brought
    /// nothing new, a field that no screen reads): the next change then counts from the last one raised.</summary>
    private void Raise(bool byClock = false)
    {
        lock (raising)
        {
            StoreState current;
            lock (gate) current = state;
            if (current.Version < raised.Version || current.Version == raised.Version && !byClock) return;
            StoreView view;
            StoreChange change;
            try
            {
                view = StoreView.Of(current, clock.Now, settings.Context ?? ScreenContext.Local);
                change = StoreChange.Between(raised, current, raisedView, view);
            }
            catch (Exception e) when (e is not OutOfMemoryException)
            {
                // A model that cannot be built is no reason to keep a change back: every part may have changed.
                view = raisedView;
                change = StoreChange.Between(raised, current, raisedView, raisedView) with { Parts = (StoreParts)127 };
            }
            if (change.Parts == StoreParts.None) return;
            raised = current;
            raisedView = view;
            try { Changed?.Invoke(this, change); }
            catch (Exception) when (!disposed) { }
        }
    }

    /// <summary>**The store's end.** His answers that wait on their cards go first (ReleaseHeld), then each other step;
    /// each step runs also when one before it throws. The throws come at the end of this synchronous part as a task that
    /// is faulted at once, never as a throw of the call, so the caller (the window's first Closed handler) writes their
    /// line before the close goes on. By our reading of the code, not measured, a throw that waited for the chats' read
    /// could come after the process ended, and its line would then be lost. The wait for the chats' read and the client's
    /// end run on the thread pool, detached; with no throw, the returned task is theirs.</summary>
    public ValueTask DisposeAsync()
    {
        var faults = new List<Exception>();
        void Step(Action step)
        {
            try
            {
                step();
            }
            catch (Exception e)
            {
                faults.Add(e);
            }
        }
        Step(ReleaseHeld);
        // **One step ends every loop** (under lifeGate): no loop starts after it, and each cancel that it takes ends once.
        List<CancellationTokenSource> ended = [];
        (Task Reading, CancellationTokenSource Cancel)? chats;
        lock (lifeGate)
        {
            disposed = true;
            if (front is FrontPhase.InFront { Loop: var loop }) ended.Add(loop);
            front = FrontPhase.Behind.Instance;
            if (ageWatch is { } age) ended.Add(age);
            ageWatch = null;
            ended.AddRange(StopWatchingLocked());
            chats = chatsRead;
        }
        foreach (var source in ended) Step(() => End(source));
        Step(() => Stop(chats?.Cancel));
        // (and every wait of the store that polls: a write, a quick reply, a held answer's press, a replayed talk)
        Step(lifetime.Cancel);
        Step(StopEvents);
        Step(() => EndOutputs(null));
        Step(CloseStateDB);
        Step(() =>
        {
            List<CancellationTokenSource> waits;
            lock (gate) waits = [.. pressWaits.Values.Select(w => w.Cancel), .. answerWaits.Values.Select(w => w.Cancel)];
            foreach (var wait in waits) Stop(wait);
        });
        var rest = Task.Factory.StartNew(async () =>
        {
            if (chats is { } read)
            {
                try { await read.Reading.ConfigureAwait(false); }
                catch (Exception) { }
                read.Cancel.Dispose();
            }
            // Best effort at the exit: the process can end first. A send that it cuts is not lost (the outbox saved it
            // before it went), and loads as a request that waits, with Try again.
            client.Dispose();
            lifetime.Dispose();
        }, CancellationToken.None, TaskCreationOptions.DenyChildAttach, TaskScheduler.Default).Unwrap();
        Ending = rest;
        // The throws come as a task that is faulted at once, never from the call itself: a caller that does not wait for
        // it (a discard) lets nothing out of its own step; the rest runs on, detached.
        if (faults.Count == 1) return ValueTask.FromException(faults[0]);
        if (faults.Count > 1) return ValueTask.FromException(new AggregateException(faults));
        return new ValueTask(rest);
    }

    /// <summary>The dispose's own rest (the wait for the chats' read, the client's end), for a test.</summary>
    internal Task? Ending { get; private set; }

    // ---------------------------------------------------------------- the store's own states

    /// <summary>**Where the window stands for the store**, a closed set: never in front since the start, in front with the
    /// cancel of its loop of reads, or behind (still open: a wake reads the fleet alone, and no reply is seen). A window
    /// in front always has its loop, and one behind never has one.</summary>
    internal abstract record FrontPhase
    {
        private FrontPhase() { }

        public sealed record Never : FrontPhase
        {
            public static readonly Never Instance = new();
        }

        public sealed record InFront(CancellationTokenSource Loop) : FrontPhase;

        public sealed record Behind : FrontPhase
        {
            public static readonly Behind Instance = new();
        }
    }

    /// <summary>**The wait on the hub's changes**, a closed set: none, or one wait (GET /ui/wait, or the stream of
    /// <c>ui_state_stream</c>) of one hub and generation, with its number and its cancel. A wait always has its cancel,
    /// and none is held while the store waits on nothing.</summary>
    internal abstract record WatchPhase
    {
        private WatchPhase() { }

        public sealed record Idle : WatchPhase
        {
            public static readonly Idle Instance = new();
        }

        public sealed record Watching(int Id, Uri Hub, string Database, bool Stream, CancellationTokenSource Cancel) : WatchPhase;
    }

    /// <summary>The newest read of the checked outputs: its number, and its cancel while it runs (null once it ended, or
    /// after Close).</summary>
    private sealed record OutputsRead(long Operation, CancellationTokenSource? Cancel);

    /// <summary>**The key in hand**, a closed set: none; the key that the box or the key store keeps; or the owner's
    /// computer key that waits for its hub's answer to a claim whose answer was lost, which the first read that the hub
    /// takes with it makes the kept key (<see cref="KeyTaken"/>). <see cref="StoreState.Key"/> shows both keys as
    /// <see cref="KeyState.InHand"/>.</summary>
    internal abstract record KeyHand
    {
        private KeyHand() { }

        public sealed record None : KeyHand
        {
            public static readonly None Instance = new();
        }

        public sealed record Kept(string Value) : KeyHand;

        public sealed record Waiting(string Value) : KeyHand;

        /// <summary>The key that a call carries, or null.</summary>
        public string? Key => this switch
        {
            Kept kept => kept.Value,
            Waiting waiting => waiting.Value,
            _ => null,
        };

        /// <summary>The kept key first, else the one that waits, else none.</summary>
        public static KeyHand Of(string? kept, string? waiting) =>
            kept is not null ? new Kept(kept) : waiting is not null ? new Waiting(waiting) : None.Instance;
    }

    /// <summary>The key in hand with what the store knows of it: the key that waits and that the hub refused, with the
    /// uptime of that refusal (it goes no more for <see cref="WaitsRetry"/>), and the hub, generation and key that this PC
    /// last told what it is (POST /ui/owner/computer). One value, written only under <see cref="gate"/>.</summary>
    internal sealed record OwnerKeyHold(KeyHand Hand, (string Key, double At)? WaitsRefused, (Uri Hub, string Database, string? Key)? Said)
    {
        public static readonly OwnerKeyHold Empty = new(KeyHand.None.Instance, null, null);
    }
}

/// <summary>A read that is asked for while it runs runs once more, and is never dropped (FleetCore's RunAgain): the calls
/// during one run share the one more, and each returns only after a run that began after it.</summary>
internal sealed class RunOnceMore
{
    private readonly object gate = new();
    private bool running;
    private bool again;
    private int started;
    private readonly List<(int Run, TaskCompletionSource Done)> waiting = new();

    public async Task Run(Func<Task> body)
    {
        TaskCompletionSource? mine = null;
        lock (gate)
        {
            if (running)
            {
                again = true;
                mine = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                waiting.Add((started + 1, mine));
            }
            else
            {
                running = true;
            }
        }
        if (mine is not null)
        {
            await mine.Task;
            return;
        }
        while (true)
        {
            int run;
            lock (gate)
            {
                again = false;
                started += 1;
                run = started;
            }
            try { await body(); }
            catch (Exception) { }
            List<TaskCompletionSource> done;
            lock (gate)
            {
                done = waiting.Where(w => w.Run <= run).Select(w => w.Done).ToList();
                waiting.RemoveAll(w => w.Run <= run);
                if (!again)
                {
                    running = false;
                    foreach (var d in done) d.TrySetResult();
                    return;
                }
            }
            foreach (var d in done) d.TrySetResult();
        }
    }
}

/// <summary>The last reading, as the store keeps it between launches: the body as the hub sent it.</summary>
internal sealed record KeptSnapshot(string Hub, string? ETag, double At, string Body);

/// <summary>The newest 40 items of each chat, for one hub and generation.</summary>
internal sealed record KeptChats(string Hub, string? Db, Dictionary<string, List<MobileChatItem>> Chats);

/// <summary>One block of ended heads (owner API 1.270), with the hub that gave it.</summary>
internal sealed record KeptEndedBlock(string Hub, EndedBlock Block);

/// <summary>The seen marks of one hub and generation.</summary>
internal sealed record KeptSeen(string? Context, Dictionary<string, double> Seen);

/// <summary>The drafts: one for each agent, and one for each open request.</summary>
internal sealed record KeptDrafts(Dictionary<string, string> Agents, Dictionary<string, string> Answers);

/// <summary>The answer of POST /ui/owner/computer (owner API 1.273): what the hub keeps now, and whether it changed.</summary>
internal sealed record ComputerAnswer(HeldComputer OwnerComputer, bool Changed);

internal sealed record HeldComputer(string Kind, string Label, List<string> Can);

/// <summary>The files that the owner picked, by composer; their bytes are in the folder `staged`, by request id.</summary>
internal sealed record KeptLedger(Dictionary<string, long> Seen, Dictionary<string, string>? Warnings);

/// <summary>left-hubs.json: the hubs that "Start again" left alive, each as its host and port.</summary>
internal sealed record KeptLeftHubs(List<string> Hubs);

internal sealed record KeptStaged(Dictionary<string, List<KeptFile>> Composers);

/// <summary>One staged file in staged.json. AppZip: the app made this ZIP itself (<see cref="StagedFile.AppZip"/>). A kept
/// file with no such field reads as no ZIP of the app's own: no app made one before this field came (the PC's first ZIP
/// of its own came with it, owner API 1.399), so no older kept file can be one. Place: the hub and the database that gave
/// File its number (<see cref="StagedFile.Place"/>); a kept file with no such field has no place, and goes up again
/// before its message.</summary>
internal sealed record KeptFile(Guid RequestId, string Name, string Mime, long Size, MessageAttachment? File, string? Failure,
                                bool AppZip = false, string? Place = null);
