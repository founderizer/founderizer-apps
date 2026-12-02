using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;
using Founderizer.Remote;
using Founderizer.Setup.Install;
using Founderizer.Setup.RootJobs;

namespace Founderizer.Windows.Fleet;

/// <summary>The three rounds that the owner's computer runs by itself as root on the fleet's servers.</summary>
internal enum RootRoundKind
{
    /// <summary>The central vault (the seam <see cref="IVaultRound"/>; the Mac's <c>CentralVaultModel</c>).</summary>
    Vault,
    /// <summary>The owner's access line on each Linux server (<see cref="AccessLine"/>; the Mac's <c>OwnerAccessModel</c>).</summary>
    Access,
    /// <summary>The hardening and the browser parts of each Linux server (<see cref="RootRound"/>; the Mac's
    /// <c>ServerHardeningModel</c>).</summary>
    Root,
}

/// <summary>The hub and the generation (<c>db</c>) of one round.</summary>
internal sealed record RoundPlace(Uri Hub, string Generation);

/// <summary>What one round does: the real work (<see cref="RootRoundWork"/>), or a test's stand-in.</summary>
internal interface IRootRoundWork
{
    /// <summary>One round of <paramref name="kind"/> for <paramref name="place"/>, from the store's state at its start. It
    /// gives the vault's <see cref="VaultRoundResult.Served"/> for a vault round, and null for the others.</summary>
    Task<bool?> RunAsync(RootRoundKind kind, RoundPlace place, StoreState state, CancellationToken cancel);
}

/// <summary>**When the root rounds run** (windows-app-plan-v2.md, piece U4; the Mac's <c>FleetStore.start</c>, which ticks
/// <c>CentralVaultModel</c>, <c>OwnerAccessModel</c> and <c>ServerHardeningModel</c> at each poll): only while this PC is the
/// owner's computer of a hub whose reading is current, the vault's round once a minute (every five minutes on a hub with no
/// vault), the access line's every 900 s and the root round's every 300 s, each counted from its last start. **One round of
/// each kind at a time, and the kinds side by side**, as the Mac's three models: a round that is due while a round of its
/// own kind runs waits for that round's end, and a long root round does not hold the vault's round. **A round stops when the
/// store shows another hub or another generation**: its token is cancelled, and it ends at its next step (a root program
/// that runs on a server is not ended in the middle). A change of the hub starts a new schedule, so each round is due at
/// once for the new hub.
///
/// The rounds start from the store's reads: <see cref="Note"/> at each change that the store raises, and, because a read
/// that brings nothing new raises no change, at a tick of its own every <see cref="Tick"/> (<see cref="Start"/>), which until
/// a round is due compares two times. **The vault's wake** (the Mac's <c>tick(woken: true)</c> at each wake of the hub's
/// change signal): a reading whose change token of the hub (<see cref="MobileSnapshot.LiveToken"/>) has another boot or
/// another state count (<see cref="LiveToken.Wakes"/>; the activity count wakes nothing), or a reading of another
/// generation, starts the vault's round at once on a hub that serves the vault, not after its minute; a wake while the
/// vault's round runs, or while one ran past its hour, is dropped, as on the Mac. **A read of their own**: the store reads nothing on
/// its clock while the window is behind (its pages read only in front), so the rounds ask the store for one read of the
/// fleet (<c>read</c>) on the owner's computer while its reading is older than <see cref="StoreState.CurrentFor"/>, at most
/// at the vault's pace, one at a time; its wait stops at a change of the hub or of the generation and at the app's end.
/// **One copy of the app at a time on the servers**: the copy that runs rounds holds <c>root-rounds.lock</c> in the first
/// run's folder (<see cref="LockPath"/>), opened with no sharing. A copy takes it only at a look where it is the owner's
/// computer of a hub with its key in hand (<see cref="MayHold"/>), and lets it go when no round of it runs and it is that no
/// longer, or has had no current reading for <see cref="LockIdle"/>, or after <see cref="Stop"/>; Windows frees it when the
/// process ends, and a process that hangs holds it until Windows ends that process. A copy without it starts no round and no
/// read, and its kinds run side by side only inside the copy that holds it, so no two copies write the records' file (whose
/// lock is in this process only). **A round
/// that runs longer than <see cref="RoundLimit"/> is stopped** (its token is cancelled, with a line of the log) and leaves
/// its slot; while its task has not ended, each round of its kind that comes due is skipped, with a line of the log. **Nothing of it is on a page**: what a round says is a line of the rounds' log (<see cref="RootRoundsLog"/>).</summary>
internal sealed class RootRounds
{
    /// <summary>The tick of the rounds' own clock (the Mac's poll is every 3 s).</summary>
    public static readonly TimeSpan Tick = TimeSpan.FromSeconds(5);
    /// <summary>The vault's pace (the Mac's <c>CentralVaultModel.tick</c>): once a minute, every five minutes on a hub that
    /// does not serve the vault. The rounds' own read keeps it too.</summary>
    public const double VaultEvery = 60, VaultEveryWithNone = 300;
    /// <summary>The longest time of one round: a round that never ends (a server that holds its call open) stops then.</summary>
    public static readonly TimeSpan RoundLimit = TimeSpan.FromHours(1);
    /// <summary>A copy that holds the schedule's lock lets it go after this time with no current reading and no round.</summary>
    public const double LockIdle = 600;

    private static readonly RootRoundKind[] Order = [RootRoundKind.Vault, RootRoundKind.Access, RootRoundKind.Root];

    /// <summary>One round that runs, or the rounds' own read: its place, its token and its task.</summary>
    private sealed record Run(RoundPlace Place, CancellationTokenSource Stop, Task Task);

    private readonly Func<StoreState> state;
    private readonly IRootRoundWork work;
    private readonly Func<CancellationToken, Task> read;
    private readonly IStoreClock clock;
    private readonly Action<string> log;
    private readonly string lockFolder;
    private readonly object gate = new();
    private readonly CancellationTokenSource ending = new();
    private readonly Dictionary<RootRoundKind, double> started = [];
    private readonly Dictionary<RootRoundKind, Run> running = [];
    private readonly Dictionary<RootRoundKind, Run> overdue = [];
    private Uri? hub;
    private bool? served;
    private double? lastRead;
    private Run? reading;
    private string? wokeDb;
    private LiveToken? wokeToken;
    private FileStream? held;
    private string? refused;
    private double heldFresh;
    private double retakeAfter = double.MinValue;
    private double nextOpen = double.MinValue;
    private readonly HashSet<RootRoundKind> toldSkipped = [];

    /// <param name="read">One read of the fleet by the store (<see cref="OwnerStore.RefreshAsync"/>), for the rounds alone:
    /// behind, the store reads the fleet and none of its pages.</param>
    /// <param name="lockFolder">The folder of the schedule's lock file (the first run's folder).</param>
    public RootRounds(Func<StoreState> state, IRootRoundWork work, Func<CancellationToken, Task> read, IStoreClock clock, Action<string> log,
                      string lockFolder)
    {
        this.state = state;
        this.work = work;
        this.read = read;
        this.clock = clock;
        this.log = log;
        this.lockFolder = lockFolder;
    }

    /// <summary>The lock file of the schedule: <c>root-rounds.lock</c> in the first run's folder.</summary>
    internal string LockPath => Path.Combine(lockFolder, "root-rounds.lock");

    /// <summary>**This copy holds the schedule's lock** (under the gate): the file open with no sharing from the first look that
    /// takes it until <see cref="Stop"/>, and Windows frees it when the process ends, also after a crash. False while another
    /// copy of the app holds it, or while the folder takes no file; the log says each new reason once, with its kind and its
    /// code.</summary>
    private bool HoldsSchedule(StoreState now)
    {
        if (held is not null)
        {
            if (now.IsFresh(clock.Now)) heldFresh = clock.Uptime;
            if (running.Count > 0 || overdue.Count > 0) return true;
            var why = !MayHold(now) ? "this PC is not the owner's computer of a hub with its key in hand now"
                    : clock.Uptime - heldFresh > LockIdle ? "no current reading for ten minutes"
                    : null;
            if (why is null) return true;
            LetGo("rounds: the schedule's lock goes: " + why);
            // After ten minutes with no current reading, another copy with a current reading gets the lock first: this copy
            // takes it again after a minute at the earliest. A key that is locked for a moment (a hub change, a new key)
            // costs the hub's first rounds no minute.
            if (MayHold(now)) retakeAfter = clock.Uptime + VaultEvery;
            return false;
        }
        // A copy without the lock opens its file at most once a tick: a look of the store comes at each change it raises.
        if (!MayHold(now) || clock.Uptime < retakeAfter || clock.Uptime < nextOpen) return false;
        try
        {
            Directory.CreateDirectory(lockFolder);
            held = new FileStream(LockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
            heldFresh = clock.Uptime;
            refused = null;
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            nextOpen = clock.Uptime + Tick.TotalSeconds;
            var why = e.GetType().Name + " 0x" + e.HResult.ToString("X8", System.Globalization.CultureInfo.InvariantCulture);
            if (why != refused) log("rounds: no round and no read: the schedule's lock does not open (another copy of the app holds it, or the folder takes no file): " + why);
            refused = why;
            return false;
        }
    }

    /// <summary>**A copy may hold the schedule's lock** only while it is the owner's computer of a hub with its key in hand
    /// (<see cref="KeyState.InHand"/>): a copy on the welcome page, a device, a copy whose key does not open or that has no key
    /// never keeps another copy's rounds from running.</summary>
    internal static bool MayHold(StoreState now) => now.Role == HubRole.Owner && now.Hub is not null && now.Key == KeyState.InHand;

    /// <summary>The schedule's lock goes (under the gate), with a line of the log.</summary>
    private void LetGo(string line)
    {
        held?.Dispose();
        held = null;
        log(line);
    }

    /// <summary>The rounds that run now (also one that ran past its hour), and the rounds' own read (for the tests).</summary>
    internal IReadOnlyList<Task> Running
    {
        get
        {
            lock (gate)
            {
                var all = running.Values.Concat(overdue.Values).Select(r => r.Task).ToList();
                if (reading is { } own) all.Add(own.Task);
                return all;
            }
        }
    }

    /// <summary>The least time between two starts of a round of <paramref name="kind"/>, in seconds.</summary>
    internal double Every(RootRoundKind kind) => kind switch
    {
        RootRoundKind.Vault => served == false ? VaultEveryWithNone : VaultEvery,
        RootRoundKind.Access => AccessLine.Every,
        _ => RootRound.Every,
    };

    /// <summary>**The place of a round in this state**, or null while no round may start: this PC is the owner's computer of
    /// a hub, with a reading of a generation that is current (the Mac's <c>store.isFresh</c> and <c>state?.db</c>).</summary>
    internal static RoundPlace? PlaceOf(StoreState state, DateTimeOffset now) =>
        state.Role == HubRole.Owner && state.Hub is { } at && state.Fleet?.Db is { } generation && state.IsFresh(now)
            ? new RoundPlace(at, generation)
            : null;

    /// <summary>Starts the rounds' own tick. The store's changes call <see cref="Note"/> as well.</summary>
    public void Start() => _ = Task.Run(TickAsync);

    private async Task TickAsync()
    {
        while (!ending.IsCancellationRequested)
        {
            try
            {
                Note(state());
                await clock.Delay(Tick, ending.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (ending.IsCancellationRequested)
            {
                return;
            }
            catch (Exception e) when (e is not OutOfMemoryException)
            {
                // A state that cannot be read now is no reason to end the tick.
                log("rounds: " + e.GetType().Name + ": " + e.Message);
                try { await clock.Delay(Tick, ending.Token).ConfigureAwait(false); }
                catch (OperationCanceledException) { return; }
            }
        }
    }

    /// <summary>**One look at the store's state**: it stops each round that runs, and the rounds' own read, when the state
    /// shows another hub or another generation; it wakes the vault's round at a new change token of the hub; and, in the copy
    /// that holds the schedule's lock, it starts each round that is due and whose kind runs none, and asks for the rounds' own
    /// read when the reading is old.</summary>
    public void Note(StoreState now)
    {
        var stale = new List<CancellationTokenSource>();
        lock (gate)
        {
            if (ending.IsCancellationRequested) return;
            foreach (var run in running.Values)
                if (Moved(now, run.Place.Hub, run.Place.Generation)) stale.Add(run.Stop);
            if (reading is { } own && Moved(now, own.Place.Hub, own.Place.Generation)) stale.Add(own.Stop);
            if (now.Role == HubRole.Owner && now.Hub is { } at && at != hub)
            {
                // Another hub: a new schedule, and its own reads from now.
                hub = at;
                started.Clear();
                served = null;
                lastRead = null;
                wokeDb = null;
                wokeToken = null;
            }
            Wake(now);
            if (HoldsSchedule(now))
            {
                StartDue(now);
                StartRead(now);
            }
        }
        // Outside the lock: the round's own code can go on in the cancel's call.
        foreach (var stop in stale)
        {
            try { stop.Cancel(); }
            catch (ObjectDisposedException) { }    // it ended in the meantime
        }
    }

    /// <summary>**The vault's wake** (under the gate; the Mac's <c>tick(woken: true)</c>, at each wake of the hub's change
    /// signal): a reading of this hub whose change token has another boot or state count than the last look's
    /// (<see cref="LiveToken.Wakes"/>; the activity count never wakes), or of another generation, makes the vault's round due
    /// at once on a hub that serves the vault, unless one runs or one ran past its hour; the first look only notes it.</summary>
    private void Wake(StoreState now)
    {
        if (now.Role != HubRole.Owner || now.Hub is not { } at || at != hub || now.Fleet is not { } fleet) return;
        var token = fleet.LiveToken;
        var wakes = wokeDb is not null && (fleet.Db != wokeDb || token is not null && wokeToken is not null && token.Wakes(wokeToken));
        if (wakes && served == true && !running.ContainsKey(RootRoundKind.Vault) && !overdue.ContainsKey(RootRoundKind.Vault))
            started.Remove(RootRoundKind.Vault);
        wokeDb = fleet.Db;
        if (token is not null) wokeToken = token;
    }

    /// <summary>The state shows another place than the one of a round, or this PC is no longer its owner's computer.</summary>
    private static bool Moved(StoreState now, Uri at, string generation) =>
        now.Role != HubRole.Owner || now.Hub != at || (now.Fleet?.Db ?? "") != generation;

    /// <summary>Each round that is due, of a kind that runs none (under the lock).</summary>
    private void StartDue(StoreState now)
    {
        if (!MayHold(now) || PlaceOf(now, clock.Now) is not { } place || place.Hub != hub) return;
        var at = clock.Uptime;
        foreach (var kind in Order)
        {
            if (running.ContainsKey(kind)) continue;
            if (started.TryGetValue(kind, out var last) && at - last < Every(kind)) continue;
            started[kind] = at;
            if (overdue.TryGetValue(kind, out var old))
            {
                if (!old.Task.IsCompleted)
                {
                    if (toldSkipped.Add(kind)) log(Word(kind) + ": skipped: its round that ran longer than an hour has not ended yet");
                    continue;
                }
                overdue.Remove(kind);
                toldSkipped.Remove(kind);
            }
            var stop = CancellationTokenSource.CreateLinkedTokenSource(ending.Token);
            running[kind] = new Run(place, stop, Task.Run(() => RunAsync(kind, place, now, stop)));
        }
    }

    /// <summary>**The rounds' own read** (under the lock): on the owner's computer, while the store's reading is older than
    /// <see cref="StoreState.CurrentFor"/> and no read of the store runs, at most one at the vault's pace.</summary>
    private void StartRead(StoreState now)
    {
        if (reading is not null || now.Role != HubRole.Owner || now.Hub is not { } at || at != hub || now.Refreshing) return;
        if (now.LastRead is { } last && clock.Now - last < StoreState.CurrentFor) return;
        var up = clock.Uptime;
        if (lastRead is { } before && up - before < Every(RootRoundKind.Vault)) return;
        lastRead = up;
        var place = new RoundPlace(at, now.Fleet?.Db ?? "");
        var stop = CancellationTokenSource.CreateLinkedTokenSource(ending.Token);
        reading = new Run(place, stop, Task.Run(() => ReadAsync(stop)));
    }

    private async Task ReadAsync(CancellationTokenSource stop)
    {
        try
        {
            await read(stop.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            log("read: " + e.GetType().Name + ": " + e.Message);
        }
        finally
        {
            lock (gate)
                if (reading?.Stop == stop) reading = null;
            stop.Dispose();
        }
        // The rounds that the read made due go at once, not at the next tick.
        try { Note(state()); }
        catch (Exception e) when (e is not OutOfMemoryException) { }
    }

    private async Task RunAsync(RootRoundKind kind, RoundPlace place, StoreState now, CancellationTokenSource stop)
    {
        using var timer = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
        try
        {
            _ = TimeLimitAsync(kind, stop, timer.Token);
            var result = await work.RunAsync(kind, place, now, stop.Token).ConfigureAwait(false);
            if (kind == RootRoundKind.Vault)
                lock (gate)
                    if (hub == place.Hub) served = result;
        }
        catch (OperationCanceledException) when (stop.IsCancellationRequested)
        {
            log(Word(kind) + ": stopped: the hub or its generation changed, its time ran out, or the app ends");
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            log(Word(kind) + ": " + e.GetType().Name + ": " + e.Message);
        }
        finally
        {
            timer.Cancel();
            lock (gate)
            {
                if (running.TryGetValue(kind, out var run) && run.Stop == stop) running.Remove(kind);
                if (overdue.TryGetValue(kind, out var late) && late.Stop == stop)
                {
                    overdue.Remove(kind);
                    toldSkipped.Remove(kind);
                }
                // After the end, the schedule's lock goes with this copy's last round, not before it.
                if (ending.IsCancellationRequested && running.Count == 0 && overdue.Count == 0 && held is not null)
                    LetGo("rounds: the schedule's lock goes: the app ends, and its last round ended");
            }
            stop.Dispose();
        }
        // The next round of this kind, when it is due, goes at once, not at the next tick.
        try { Note(state()); }
        catch (Exception e) when (e is not OutOfMemoryException) { }
    }

    /// <summary>**The time limit of one round**: after <see cref="RoundLimit"/> on this PC's clock, a round that still runs
    /// is stopped, with a line of the log. <paramref name="ended"/> is cancelled when the round ends.</summary>
    private async Task TimeLimitAsync(RootRoundKind kind, CancellationTokenSource stop, CancellationToken ended)
    {
        try
        {
            await clock.Delay(RoundLimit, ended).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        log(Word(kind) + ": stopped: it ran longer than an hour");
        lock (gate)
        {
            // Its slot is free: its kind's next round comes at its pace, and is skipped while this task has not ended.
            if (running.TryGetValue(kind, out var run) && run.Stop == stop)
            {
                running.Remove(kind);
                overdue[kind] = run;
            }
        }
        try { stop.Cancel(); }
        catch (ObjectDisposedException) { }    // it ended in the meantime
        catch (AggregateException e) { log(Word(kind) + ": the cancel's callbacks: " + e.GetBaseException().GetType().Name); }
    }

    /// <summary>The word of a kind in the log.</summary>
    internal static string Word(RootRoundKind kind) => kind switch
    {
        RootRoundKind.Vault => "vault",
        RootRoundKind.Access => "access line",
        _ => "root round",
    };

    /// <summary>**The end, as the app ends**: no round and no read starts again, and the token of each round that runs is
    /// cancelled. The schedule's lock goes now when no round of this copy runs, else with its last round (or with the
    /// process), so a quick restart's new copy starts no round of a kind beside this copy's last one. It does not wait: a
    /// root program that runs on a server then ends when the app's exit cuts its connection. It throws nothing, so the
    /// store's own end (its held answers) goes on after it: a callback of a round's token that throws is a line of the
    /// log.</summary>
    public void Stop()
    {
        try
        {
            ending.Cancel();
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            log("rounds: the end's cancel: " + e.GetType().Name + ": " + e.GetBaseException().GetType().Name);
        }
        lock (gate)
            if (running.Count == 0 && overdue.Count == 0 && held is not null) LetGo("rounds: the schedule's lock goes: the app ends");
    }

    /// <summary>**The rounds of the store of a normal start**: the first run's folder (<see cref="AppFolders.Setup"/>) for the
    /// records, the host keys and the log, the store's vault calls and its read, this PC's Tailscale, and
    /// <paramref name="vault"/>.</summary>
    public static RootRounds ForStore(OwnerStore store, ISecretBox box, ITailscaleStatus? tailscale, IVaultRound vault,
                                      Func<ServerEntry, Uri, InstallTarget?>? keptOf = null,
                                      Action<Uri, IReadOnlyList<ServerEntry>>? followRenames = null)
    {
        var log = new RootRoundsLog(AppFolders.Setup, SystemClock.Shared);
        Func<CancellationToken, Task<string?>> status = cancel => tailscale?.ReadAsync(cancel) ?? Task.FromResult<string?>(null);
        var settings = RootRoundWork.AppSettings(() => VaultCalls.Of(store).Held(), box, status, log.Write)
            with { Vault = vault, KeptOf = keptOf ?? ((_, _) => null), FollowRenames = followRenames ?? ((_, _) => { }) };
        // A read whose token was cancelled already (the end came first) starts none.
        return new RootRounds(() => store.State, new RootRoundWork(settings),
                              cancel => cancel.IsCancellationRequested ? Task.FromCanceled(cancel) : store.RefreshAsync().WaitAsync(cancel),
                              SystemClock.Shared, log.Write, AppFolders.Setup);
    }
}

/// <summary>What the real work of the rounds needs.</summary>
internal sealed record RootWorkSettings
{
    /// <summary>The store's vault calls held to the place that it shows now (<see cref="IVaultCalls.Held"/>), taken at the
    /// start of each round.</summary>
    public required Func<IVaultCalls> Calls { get; init; }
    /// <summary>The secret box: the app's SSH key and the fleet's access key.</summary>
    public required ISecretBox Box { get; init; }
    /// <summary>The first run's folder: <c>known-hosts.json</c> (the host keys that an install kept) and
    /// <c>records/root-jobs.json</c>.</summary>
    public required string Folder { get; init; }
    /// <summary>This PC's <c>tailscale status --json</c>, or null when Tailscale does not answer.</summary>
    public required Func<CancellationToken, Task<string?>> Tailscale { get; init; }
    /// <summary>SSH on these host keys; null for <see cref="SshRemote"/> with the app's key from the box.</summary>
    public Func<HostKeys, IRemote>? Remote { get; init; }
    /// <summary>The connection that this PC keeps for a server of a hub from its install or its join, or null.</summary>
    public Func<ServerEntry, Uri, InstallTarget?> KeptOf { get; init; } = (_, _) => null;
    /// <summary>A server renamed in Tailscale keeps its kept connection (<c>KeptConnections.FollowRenames</c>): each round
    /// that reads the hub's list of servers gives it the list before it reaches a server.</summary>
    public Action<Uri, IReadOnlyList<ServerEntry>> FollowRenames { get; init; } = (_, _) => { };
    public IVaultRound Vault { get; init; } = NoVaultRound.Shared;
    /// <summary>This PC's clock, in seconds since 1970.</summary>
    public required Func<double> Now { get; init; }
    public required Action<string> Log { get; init; }
}

/// <summary>**One round's work**: for each round a new <see cref="ServerRecords"/> (the Mac's: the list of machines is read
/// once a round, never kept from an earlier one) with the kept connections, a new SSH on the first run's host keys, this
/// round's Tailscale status, and then the round itself. The engine's objects that keep what the last round read
/// (<see cref="RootRound"/>, <see cref="AccessLine"/>) are kept for each hub for the app's life, as the Mac keeps a model for
/// each hub address: a PC that goes to another hub and back keeps the first hub's tries and the faults that it read.</summary>
internal sealed class RootRoundWork : IRootRoundWork
{
    private readonly RootWorkSettings settings;
    private readonly RootRecords records;
    private readonly object gate = new();
    private readonly Dictionary<Uri, (RootRound Root, AccessLine Access)> hubs = [];

    public RootRoundWork(RootWorkSettings settings)
    {
        this.settings = settings;
        records = new RootRecords(settings.Folder);
    }

    internal RootWorkSettings Settings => settings;

    /// <summary>How long one read of this PC's Tailscale serves the rounds, in seconds: the vault's round wakes at each new
    /// state count of the hub, up to one each 2 s on a busy hub, and most rounds read only <c>GET /ui/vault</c>, so no round
    /// starts <c>tailscale.exe</c> again within this time.</summary>
    public const double StatusFor = 30;

    private readonly object statusGate = new();
    private (Uri Hub, double At, string? Status)? status;

    /// <summary>This PC's <c>tailscale status --json</c> for a round of <paramref name="hub"/>, read at most once in
    /// <see cref="StatusFor"/> on this PC's clock for one hub (another hub reads again), or null when Tailscale does not
    /// answer; <paramref name="again"/>: a read now, whatever the last one. It gives whether this call read it.</summary>
    private async Task<(string? Status, bool Read)> TailnetAsync(Uri hub, CancellationToken cancel, bool again = false)
    {
        var now = settings.Now();
        lock (statusGate)
            if (!again && status is { } kept && kept.Hub == hub && now >= kept.At && now - kept.At < StatusFor) return (kept.Status, false);
        string? read;
        try
        {
            read = await settings.Tailscale(cancel).ConfigureAwait(false);
        }
        catch (Exception e) when (e is not OutOfMemoryException && e is not OperationCanceledException)
        {
            read = null;
        }
        lock (statusGate) status = (hub, now, read);
        return (read, true);
    }

    /// <summary>The status names each server of the list that a root job reaches (the hub's own and each Linux server) at its
    /// own address. A status that does not was read before a server joined or a peer changed: the round reads it once more,
    /// so that it costs no try that ran nothing and its ten minutes.</summary>
    private static bool Names(IReadOnlyList<ServerEntry> servers, string? tailnet) =>
        servers.Where(s => (s.Hub || s.Kind == "linux") && s.Address is { Length: > 0 })
               .All(s => TailnetNodes.DeviceOf(s.Address!, tailnet) == s.Name);

    /// <summary>The settings of a normal start: the first run's folder (<see cref="AppFolders.Setup"/>), where the install
    /// keeps the servers' host keys, and SSH with the app's own key.</summary>
    public static RootWorkSettings AppSettings(Func<IVaultCalls> calls, ISecretBox box, Func<CancellationToken, Task<string?>> tailscale,
                                               Action<string> log) => new()
    {
        Calls = calls,
        Box = box,
        Folder = AppFolders.Setup,
        Tailscale = tailscale,
        Now = () => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0,
        Log = log,
    };

    public async Task<bool?> RunAsync(RootRoundKind kind, RoundPlace place, StoreState state, CancellationToken cancel)
    {
        RootRound round;
        AccessLine line;
        lock (gate)
        {
            if (!hubs.TryGetValue(place.Hub, out var kept)) hubs[place.Hub] = kept = (new RootRound(records), new AccessLine(records));
            round = kept.Root;
            line = kept.Access;
        }
        var calls = settings.Calls();
        // Calls of this round's place only (IVaultRound's promise): a store that shows another hub or generation by now
        // gives none, and the round reads nothing.
        if (calls.Hub != place.Hub || calls.Database != place.Generation) return null;
        // Until the vault's own round is on main, its slot reads nothing: no Tailscale, no SSH.
        if (kind == RootRoundKind.Vault && settings.Vault is NoVaultRound) return null;
        var reads = new RoundReads(calls, place.Generation);
        InstallTarget? KeptOf(ServerEntry server) => settings.KeptOf(server, place.Hub);
        var servers = new ServerRecords(() => reads.MachinesAsync(cancel), () => reads.OwnAsync(cancel), KeptOf);
        var (tailnet, statusRead) = await TailnetAsync(place.Hub, cancel).ConfigureAwait(false);
        var hostKeys = new HostKeys(settings.Folder);
        await using var remote = settings.Remote?.Invoke(hostKeys) ?? new SshRemote(hostKeys, () => settings.Box.Read(AppSshKey.BoxName));
        // A cancel that came while the round read a server's connection starts no program there (the engine counts it as a
        // try that ran nothing); a program that runs is not ended in the middle: the round ends at its next step.
        Task<string> Run(InstallTarget target, string program, TimeSpan limit)
        {
            cancel.ThrowIfCancellationRequested();
            return RootCall.RunAsync(remote, target, program, limit);
        }
        var word = RootRounds.Word(kind) + ": ";
        switch (kind)
        {
            case RootRoundKind.Vault:
                var context = new VaultRoundContext(place.Hub, place.Generation, calls, servers, KeptOf, new RoundRemote(remote, cancel),
                                                    tailnet, settings.Now, said => settings.Log(word + said), settings.FollowRenames);
                return (await settings.Vault.RunAsync(context, cancel).ConfigureAwait(false)).Served;
            case RootRoundKind.Access:
                // The fleet's id from the vault's reading, the key that this PC keeps for that fleet (made now when it keeps
                // none), and the hub's servers: with any of them missing there is no round (the Mac's guard).
                if ((await reads.VaultAsync(cancel).ConfigureAwait(false))?.FleetId is not { } fleet) return null;
                var (list, _) = await reads.ServersAsync(cancel).ConfigureAwait(false);
                settings.FollowRenames(place.Hub, list.Servers);
                if (!statusRead && !Names(list.Servers, tailnet)) (tailnet, _) = await TailnetAsync(place.Hub, cancel, again: true).ConfigureAwait(false);
                var key = OwnerAccessKeeping.Kept(settings.Box, fleet);
                await line.RoundAsync(place.Hub, list.Servers, key.PublicLine, servers, tailnet, Run, settings.Now(), cancel).ConfigureAwait(false);
                return null;
            default:
                var (all, rows) = await reads.ServersAsync(cancel).ConfigureAwait(false);
                settings.FollowRenames(place.Hub, all.Servers);
                if (!statusRead && !Names(all.Servers, tailnet)) (tailnet, _) = await TailnetAsync(place.Hub, cancel, again: true).ConfigureAwait(false);
                // The browser parts only from a whole state of the hub of this generation: its agents and their tasks.
                var whole = state.Fleet is { } snapshot && snapshot.Db == place.Generation ? snapshot : null;
                var fleetOf = new RootFleet(place.Hub, all.Time, all.Join, rows, whole?.Agents.Select(BrowserAgent.Of).ToList(),
                                            whole is null ? null : Activity.AllTasks(whole).Select(BrowserTask.Of).ToList());
                foreach (var said in await round.RunAsync(fleetOf, servers, tailnet, Run, settings.Now, cancel).ConfigureAwait(false))
                    settings.Log(word + said);
                return null;
        }
    }
}

/// <summary>**SSH for the vault's round, refused after the round's cancel** (the root rounds' <c>Run</c> has the same rule): a
/// call after the cancel goes to no server and gives the result of a cancel, and the secrets of its login are cleared, as
/// every <see cref="IRemote"/> clears them on each way out. A call that runs is not ended by it. The round's own SSH is
/// disposed by the round, not here.</summary>
internal sealed class RoundRemote(IRemote inner, CancellationToken round) : IRemote
{
    public Task<RemoteResult> RunAsync(RemoteCall call, Action<string>? line, CancellationToken cancel)
    {
        if (!round.IsCancellationRequested) return inner.RunAsync(call, line, cancel);
        switch (call.Login)
        {
            case RemoteLogin.PasswordOnce once:
                if (once.Password is { } password) Array.Clear(password);
                break;
            case RemoteLogin.KeyOnce key:
                if (key.KeyFile is { } file) Array.Clear(file);
                if (key.Passphrase is { } words) Array.Clear(words);
                break;
        }
        return Task.FromResult(new RemoteResult(null, "", "", RemoteFailure.Canceled));
    }

    public ValueTask DisposeAsync() => ValueTask.CompletedTask;
}

/// <summary>**The reads of one round**, held to its generation: the list of servers with each row as the hub sent it (its
/// <c>reading.browser</c> and <c>reading.agents</c>, which the setup's list leaves out), the list of machines with their
/// <c>access</c> (which <see cref="MachineList"/> leaves out), and the vault's page, read once a round.</summary>
internal sealed class RoundReads(IVaultCalls calls, string generation)
{
    private Task<VaultReading?>? vault;

    /// <summary>GET /ui/servers, with the Mac's checks (<see cref="OwnerReads.ServersAsync"/>), and each server with the two
    /// facts of its row (<see cref="RootServer.Of"/>). It throws when the list does not read.</summary>
    public async Task<(ServerList List, IReadOnlyList<RootServer> Rows)> ServersAsync(CancellationToken cancel)
    {
        var raw = new RawCalls(calls, generation);
        var list = (await OwnerReads.ServersAsync(raw, cancel).ConfigureAwait(false)).Value
                   ?? throw new OperationCanceledException("the hub's generation changed");
        if (raw.Last is not { } root || !root.TryGetProperty("servers", out var rows) || rows.ValueKind != JsonValueKind.Array ||
            rows.GetArrayLength() != list.Servers.Count)
            throw HubException.InvalidResponse("GET /ui/servers", "the rows are not the list's");
        return (list, list.Servers.Select((server, i) => RootServer.Of(server, rows[i])).ToList());
    }

    /// <summary>GET /ui/machines as the fleet's records (<see cref="MachineAccess"/>), or null when it does not read (the
    /// Mac's <c>try?</c>): then the round reads it again for the next server that needs it.</summary>
    public async Task<IReadOnlyList<MachineAccess>?> MachinesAsync(CancellationToken cancel)
    {
        try
        {
            var raw = new RawCalls(calls, generation);
            if ((await OwnerReads.MachinesAsync(raw, cancel).ConfigureAwait(false)).Value is not { } list || raw.Last is not { } root) return null;
            return Access(list, root);
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            return null;
        }
    }

    /// <summary>**Each machine's record of how the fleet reaches it**: its address and the SSH user and port of its
    /// <c>access</c>. A row whose <c>access.ssh</c> is not a user's text and a whole port makes the whole list unread, as the
    /// Mac's decoder of the list refuses it.</summary>
    internal static IReadOnlyList<MachineAccess>? Access(MachineList list, JsonElement root)
    {
        if (!root.TryGetProperty("machines", out var rows) || rows.ValueKind != JsonValueKind.Array || rows.GetArrayLength() != list.Machines.Count)
            return null;
        var all = new List<MachineAccess>();
        for (var i = 0; i < list.Machines.Count; i++)
        {
            var machine = list.Machines[i];
            string? user = null;
            int? port = null;
            if (rows[i].TryGetProperty("access", out var access) && access.ValueKind != JsonValueKind.Null)
            {
                if (access.ValueKind != JsonValueKind.Object) return null;
                if (access.TryGetProperty("ssh", out var ssh) && ssh.ValueKind != JsonValueKind.Null)
                {
                    if (ssh.ValueKind != JsonValueKind.Object || !ssh.TryGetProperty("user", out var name) || name.ValueKind != JsonValueKind.String ||
                        !ssh.TryGetProperty("port", out var number) || number.ValueKind != JsonValueKind.Number || !number.TryGetInt64(out var whole))
                        return null;
                    user = name.GetString();
                    // Swift's Int has 64 bits; a port outside 1…65535 is no connection (MachineReach.OnRecord).
                    port = whole is >= int.MinValue and <= int.MaxValue ? (int)whole : null;
                }
            }
            all.Add(new MachineAccess(machine.Machine, machine.Address, user, port));
        }
        return all;
    }

    /// <summary>GET /ui/vault, read once a round, or null from a hub that does not serve it.</summary>
    public Task<VaultReading?> VaultAsync(CancellationToken cancel) => vault ??= ReadVaultAsync(cancel);

    private async Task<VaultReading?> ReadVaultAsync(CancellationToken cancel)
    {
        var reading = await VaultRoutes.ReadingAsync(calls, cancel).ConfigureAwait(false);
        if (reading is not null && reading.Db != generation)
            throw HubException.InvalidResponse("GET /ui/vault", "the reading is of another generation");
        return reading;
    }

    /// <summary>**The hub's record of its own server** (the Mac's <c>HubClient.ownServer</c>): the vault page's <c>hub</c>. A
    /// hub that does not serve the page throws, as the Mac's read of it, so the record is not known.</summary>
    public async Task<OwnServer?> OwnAsync(CancellationToken cancel)
    {
        var reading = await VaultAsync(cancel).ConfigureAwait(false) ?? throw new InvalidOperationException("the hub serves no GET /ui/vault");
        return reading.Hub is { } own
            ? new OwnServer(own.Machine, own.Address, own.User, own.Port is { } port && port is >= int.MinValue and <= int.MaxValue ? (int)port : null)
            : null;
    }

    /// <summary>The reads of the setup's lists over the vault's calls, with the answer as the hub sent it kept beside the
    /// typed list: the rows' members that the lists leave out are read from it.</summary>
    private sealed class RawCalls(IVaultCalls source, string db) : OwnerReads.ICalls
    {
        public JsonElement? Last { get; private set; }

        public string? Database => db;

        public async Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type, int limit, CancellationToken cancel) where T : class
        {
            var answer = await source.GetAsync(route, null, limit, cancel).ConfigureAwait(false);
            if (answer.Value is not { } document) return OwnerAnswer<T>.GenerationChanged;
            using (document)
            {
                Last = document.RootElement.Clone();
                return new OwnerAnswer<T>(JsonSerializer.Deserialize(document.RootElement, type)
                                          ?? throw HubException.InvalidResponse("GET /" + route, "the answer is null"));
            }
        }

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body, JsonTypeInfo<TBody> bodyType,
                                                                    JsonTypeInfo<TAnswer> answerType, Guid? requestId, CancellationToken cancel)
            where TAnswer : class =>
            throw new InvalidOperationException("a root round only reads");
    }
}

/// <summary>**The rounds' log**: <c>root-rounds.log</c> in the first run's folder, one line for each thing that a round said,
/// with its time (UTC). It is this PC's own file and can hold a server's name and address; no such line goes to
/// <c>update.log</c>. Past 1 MiB it keeps its newer half. A line is one line: its line ends and other control characters
/// become spaces, and it holds at most <see cref="LineMost"/> characters. A line that the disk does not take is lost, and
/// no round fails for it.</summary>
internal sealed class RootRoundsLog(string folder, IStoreClock clock)
{
    public const string FileName = "root-rounds.log";
    public const long Largest = 1_048_576;
    public const int LineMost = 2000;

    private readonly object gate = new();

    public string Path { get; } = System.IO.Path.Combine(folder, FileName);

    public void Write(string line)
    {
        var text = new StringBuilder(clock.Now.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", System.Globalization.CultureInfo.InvariantCulture)).Append(' ');
        foreach (var c in line.Length > LineMost ? line[..LineMost] : line) text.Append(char.IsControl(c) ? ' ' : c);
        text.Append('\n');
        lock (gate)
        {
            try
            {
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
                File.AppendAllText(Path, text.ToString(), new UTF8Encoding(false));
                if (new FileInfo(Path).Length > Largest) KeepNewerHalf();
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    /// <summary>The newer half of the file, from the first whole line in it.</summary>
    private void KeepNewerHalf()
    {
        var bytes = File.ReadAllBytes(Path);
        var start = Array.IndexOf(bytes, (byte)'\n', bytes.Length / 2) + 1;
        var next = Path + ".new";
        using (var file = new FileStream(next, FileMode.Create, FileAccess.Write, FileShare.None))
            if (start > 0) file.Write(bytes, start, bytes.Length - start);
        File.Move(next, Path, overwrite: true);
    }
}
