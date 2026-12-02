using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;
using Founderizer.Remote;
using Founderizer.Setup.Agents;
using Founderizer.Setup.Install;
using Founderizer.Setup.RootJobs;
using Founderizer.Windows.Fleet;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>**When the root rounds run, and what each round gets** (windows-app-plan-v2.md, piece U4; app/windows/README.md,
/// "The root jobs"): the schedule of the vault's round, the access line's and the root round's, one round at a time, the
/// stop at a change of the hub or of the generation, and the parts of each round (a new list of the fleet's records, SSH on
/// the first run's host keys, the kept connection with its port). With stand-ins for the hub, the server and the work, and
/// a clock of the test's own: no real server. Each test names the bug that makes it fail.</summary>
[TestClass]
public sealed class RootRoundsTests
{
    private static readonly Uri HubA = new("http://100.64.0.9:8765/"), HubB = new("http://100.64.0.10:8765/");
    private const double Time = 1_800_000_000;
    private const string Fleet = "0123456789abcdef";

    private string folder = "";
    private readonly MemorySecretBox box = new();
    private readonly List<string> lines = [];

    [TestInitialize]
    public void Make() => folder = Directory.CreateTempSubdirectory("root-rounds-").FullName;

    private readonly List<RootRounds> made = [];

    /// <summary>A schedule that ends with the test: <see cref="RootRounds.Stop"/> lets its lock file go before the test's
    /// folder goes.</summary>
    private RootRounds Made(RootRounds rounds)
    {
        lock (made) made.Add(rounds);
        return rounds;
    }

    [TestCleanup]
    public void Remove()
    {
        lock (made)
            foreach (var rounds in made)
            {
                rounds.Stop();
                try { Task.WhenAll(rounds.Running).Wait(TimeSpan.FromSeconds(10)); }
                catch (AggregateException) { }
            }
        Directory.Delete(folder, recursive: true);
    }

    private void Log(string line)
    {
        lock (lines) lines.Add(line);
    }

    // ------------------------------------------------------------ the stand-ins

    /// <summary>A clock of the test's own: its time moves only when the test moves it.</summary>
    private sealed class Clock : IStoreClock
    {
        private readonly object gate = new();
        private DateTimeOffset now = new(2026, 11, 29, 12, 0, 0, TimeSpan.Zero);
        private double up = 1000;
        private readonly List<(double At, TaskCompletionSource Done)> waits = [];

        public DateTimeOffset Now { get { lock (gate) return now; } }
        public double Uptime { get { lock (gate) return up; } }
        /// <summary>The seconds since the test's start.</summary>
        public double Since => Uptime - 1000;

        public Task Delay(TimeSpan delay, CancellationToken cancel)
        {
            var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (gate) waits.Add((up + delay.TotalSeconds, done));
            if (cancel.CanBeCanceled) cancel.Register(() => done.TrySetCanceled(cancel));
            return done.Task;
        }

        public void Advance(double seconds)
        {
            List<TaskCompletionSource> due;
            lock (gate)
            {
                now += TimeSpan.FromSeconds(seconds);
                up += seconds;
                due = waits.Where(w => w.At <= up).Select(w => w.Done).ToList();
                waits.RemoveAll(w => w.At <= up);
            }
            foreach (var d in due) d.TrySetResult();
        }
    }

    /// <summary>The work of the rounds, as a stand-in: what started, when (seconds since the test's start), for which place,
    /// how many ran at once at most (all, and of each kind), and how each one ended. <see cref="Body"/> is what a round
    /// does.</summary>
    private sealed class Work(Clock clock) : IRootRoundWork
    {
        private readonly object gate = new();
        private int now;
        private readonly Dictionary<RootRoundKind, int> nowOf = [];
        private readonly Dictionary<RootRoundKind, int> mostOf = [];
        public List<(RootRoundKind Kind, double At, RoundPlace Place)> Started { get; } = [];
        public List<(RootRoundKind Kind, RoundPlace Place, bool Cancelled)> Ends { get; } = [];
        public int Most { get; private set; }
        public Func<RootRoundKind, RoundPlace, CancellationToken, Task<bool?>> Body { get; set; } = (_, _, _) => Task.FromResult<bool?>(null);

        public int MostOf(RootRoundKind kind)
        {
            lock (gate) return mostOf.GetValueOrDefault(kind);
        }

        public async Task<bool?> RunAsync(RootRoundKind kind, RoundPlace place, StoreState state, CancellationToken cancel)
        {
            lock (gate)
            {
                Started.Add((kind, clock.Since, place));
                Most = Math.Max(Most, ++now);
                nowOf[kind] = nowOf.GetValueOrDefault(kind) + 1;
                mostOf[kind] = Math.Max(mostOf.GetValueOrDefault(kind), nowOf[kind]);
            }
            try
            {
                return await Body(kind, place, cancel);
            }
            finally
            {
                lock (gate)
                {
                    now--;
                    nowOf[kind]--;
                    Ends.Add((kind, place, cancel.IsCancellationRequested));
                }
            }
        }

        public IReadOnlyList<(RootRoundKind Kind, RoundPlace Place, bool Cancelled)> Ended()
        {
            lock (gate) return Ends.ToList();
        }

        public IReadOnlyList<(RootRoundKind Kind, double At, RoundPlace Place)> Seen()
        {
            lock (gate) return Started.ToList();
        }
    }

    /// <summary>The hub's answers to the vault's calls of the store, by route (no answer: 404), and how often each route was
    /// read.</summary>
    private sealed class Calls(string db) : IVaultCalls
    {
        public Dictionary<string, string> Answers { get; } = [];
        private readonly Dictionary<string, int> gets = [];

        public int Gets(string route)
        {
            lock (gets) return gets.GetValueOrDefault(route);
        }

        /// <summary>What the test does at each read, with its route, before the answer.</summary>
        public Action<string>? OnGet { get; set; }

        public Uri? Hub => HubA;
        public string? Database => db;
        public bool WritesNow => true;
        public IReadOnlyList<string> Features => [];
        public IReadOnlyList<OwnerNeed> Needs => [];
        public IReadOnlyList<string> Holders => [];
        public DateTimeOffset Now => DateTimeOffset.UtcNow;

        public Task<OwnerAnswer<JsonDocument>> GetAsync(string route, IReadOnlyList<(string Name, string Value)>? query, int limit,
                                                        CancellationToken cancel)
        {
            lock (gets) gets[route] = gets.GetValueOrDefault(route) + 1;
            OnGet?.Invoke(route);
            if (!Answers.TryGetValue(route, out var json)) throw HubException.Refusal(404, null, "not found");
            return Task.FromResult(new OwnerAnswer<JsonDocument>(JsonDocument.Parse(json)));
        }

        public Task<OwnerAnswer<JsonDocument>> PostAsync<TBody>(string route, TBody body, JsonTypeInfo<TBody> type, Guid requestId,
                                                                CancellationToken cancel) =>
            throw new InvalidOperationException("a root round's test makes no write");

        public Task RefreshAsync() => Task.CompletedTask;
    }

    /// <summary>A server that answers each program with these lines, and the calls that it got.</summary>
    private sealed class Server(string answer) : IRemote
    {
        public List<RemoteCall> Calls { get; } = [];

        public Task<RemoteResult> RunAsync(RemoteCall call, Action<string>? line, CancellationToken cancel)
        {
            lock (Calls) Calls.Add(call);
            foreach (var each in answer.Split('\n', StringSplitOptions.RemoveEmptyEntries)) line?.Invoke(each);
            return Task.FromResult(new RemoteResult(0, answer, "", null));
        }

        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }

    /// <summary>The vault's round as a stand-in: what each round got.</summary>
    private sealed class Vault(Func<VaultRoundContext, Task<VaultRoundResult>> body) : IVaultRound
    {
        public List<VaultRoundContext> Contexts { get; } = [];

        public Task<VaultRoundResult> RunAsync(VaultRoundContext context, CancellationToken cancel)
        {
            lock (Contexts) Contexts.Add(context);
            return body(context);
        }
    }

    /// <summary>The store's state of the owner's computer of <paramref name="hub"/>, with a reading of generation
    /// <paramref name="db"/> that came at <paramref name="read"/>.</summary>
    private static StoreState Owner(Uri hub, string db, DateTimeOffset read, HubRole role = HubRole.Owner, string? token = null) => new()
    {
        Hub = hub,
        Role = role,
        Key = KeyState.InHand,
        Fleet = new MobileSnapshot(1, db, read.ToUnixTimeSeconds(), [], [], [], [], [], [], Token: token),
        LastRead = read,
        Clock = read,
    };

    /// <summary>The rounds over the stand-in work, whose store shows (hub, generation) as the test says, with a reading of
    /// now.</summary>
    private (RootRounds Rounds, Work Work, Clock Time) Schedule(Func<(Uri Hub, string Db)> place)
    {
        var clock = new Clock();
        var work = new Work(clock);
        var rounds = Made(new RootRounds(() => { var (hub, db) = place(); return Owner(hub, db, clock.Now); }, work, _ => Task.CompletedTask,
                                         clock, Log, folder));
        return (rounds, work, clock);
    }

    /// <summary>The clock at <paramref name="seconds"/> since the start, one look at the store (hub A, generation db-1, a
    /// reading of now), and each round that it starts to its end.</summary>
    private static async Task At(RootRounds rounds, Clock clock, double seconds)
    {
        clock.Advance(seconds - clock.Since);
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Ended(rounds);
    }

    /// <summary>Each round that runs, and each that their ends start, to its end (at most 10 s for each wait).</summary>
    private static async Task Ended(RootRounds rounds)
    {
        for (var i = 0; i < 100 && rounds.Running is { Count: > 0 } tasks; i++) await Task.WhenAll(tasks).WaitAsync(TimeSpan.FromSeconds(10));
    }

    /// <summary>Waits, at most 10 s, until the condition holds: a round runs on a thread of its own.</summary>
    private static async Task Until(Func<bool> condition)
    {
        for (var i = 0; i < 1000 && !condition(); i++) await Task.Delay(10);
        Assert.IsTrue(condition(), "the condition did not come within 10 s");
    }

    /// <summary>The rounds that started, in the order of their time and then of their kind (the kinds start side by side).
    /// </summary>
    private static string Kinds(IEnumerable<(RootRoundKind Kind, double At, RoundPlace Place)> started) =>
        string.Join(" ", started.OrderBy(s => s.At).ThenBy(s => s.Kind)
                                .Select(s => s.Kind.ToString()[..1] + s.At.ToString(System.Globalization.CultureInfo.InvariantCulture)));

    // ------------------------------------------------------------ the schedule

    /// <summary>The bug: a round runs at each look at the store (every few seconds), or at another round's pace; or a round
    /// runs on a PC that is not the owner's computer, or on a reading that is old.</summary>
    [TestMethod]
    public async Task Each_round_runs_again_only_after_its_own_wait()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        // A store whose reading stays old (its read gives nothing new), and a device's.
        var stale = Owner(HubA, "db-1", clock.Now - TimeSpan.FromSeconds(60));
        var gateWork = new Work(clock);
        var gate = Made(new RootRounds(() => stale, gateWork, _ => Task.CompletedTask, clock, Log, Path.Combine(folder, "gate")));
        gate.Note(Owner(HubA, "db-1", clock.Now, HubRole.Device));
        gate.Note(stale);
        // A round that a look started runs on a thread of its own: its end comes before the count.
        await Ended(gate);
        Assert.AreEqual(0, gateWork.Seen().Count, "no round on a device, and none on a reading that is not current");

        foreach (var at in new double[] { 0, 59, 60, 299, 300, 899, 900 }) await At(rounds, clock, at);
        // The vault every 60 s, the access line every 900 s, the root round every 300 s, each from its own last start.
        Assert.AreEqual("V0 A0 R0 V60 V299 R300 V899 R899 A900", Kinds(work.Seen()));
    }

    /// <summary>The bug: a second round of a kind starts beside the one that runs (two hardening programs as root on one
    /// server at once), or a round that was due while its kind ran is lost; or one kind waits for another, so a long root
    /// round holds the vault's round that an agent's key request waits for.</summary>
    [TestMethod]
    public async Task A_round_waits_for_the_round_of_its_own_kind_and_the_kinds_run_side_by_side()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        var release = new TaskCompletionSource<bool?>(TaskCreationOptions.RunContinuationsAsynchronously);
        work.Body = (kind, _, _) =>
            kind == RootRoundKind.Vault && work.Seen().Count(s => s.Kind == RootRoundKind.Vault) == 1 ? release.Task : Task.FromResult<bool?>(null);

        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Ended().Count == 2 && rounds.Running.Count == 1);
        Assert.AreEqual("V0 A0 R0", Kinds(work.Seen()), "the access line and the root round go beside the vault's round");
        clock.Advance(400);
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Ended().Count == 3 && rounds.Running.Count == 1);
        await Task.Delay(100);
        Assert.AreEqual("V0 A0 R0 R400", Kinds(work.Seen()), "the root round is due again and goes; the vault's next waits for its own");
        Assert.AreEqual(1, rounds.Running.Count, "the vault's round goes on");

        release.SetResult(true);
        await Ended(rounds);
        Assert.AreEqual("V0 A0 R0 V400 R400", Kinds(work.Seen()), "the vault's round that waited goes at the end of its own kind");
        foreach (var kind in new[] { RootRoundKind.Vault, RootRoundKind.Access, RootRoundKind.Root })
            Assert.AreEqual(1, work.MostOf(kind), $"one round of {kind} at a time");
        Assert.IsTrue(work.Most >= 2, "the kinds run side by side");
    }

    /// <summary>The bug: the vault's round runs every five minutes on a hub that has a vault (an install waits minutes for
    /// nothing), or once a minute on a hub that has none (an SSH-free read, but one more call to the hub each minute).</summary>
    [TestMethod]
    public async Task The_vault_round_comes_once_a_minute_and_every_five_minutes_on_a_hub_with_no_vault()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        bool? served = true;
        work.Body = (kind, _, _) => Task.FromResult(kind == RootRoundKind.Vault ? served : null);
        foreach (var at in new double[] { 0, 59, 60 }) await At(rounds, clock, at);
        served = false;
        foreach (var at in new double[] { 120, 419, 420 }) await At(rounds, clock, at);
        served = null;
        foreach (var at in new double[] { 720, 779, 780 }) await At(rounds, clock, at);
        Assert.AreEqual("V0 V60 V120 V420 V720 V780", Kinds(work.Seen().Where(s => s.Kind == RootRoundKind.Vault)),
                        "60 s while the hub serves the vault, 300 s after a round that read none, 60 s when the round does not know");
    }

    /// <summary>The bug: the rounds start only at a change that the store raises, which a read that brings nothing new does
    /// not raise, so on a quiet fleet no round runs for hours.</summary>
    [TestMethod]
    public async Task The_rounds_run_by_their_own_clock_with_no_change_of_the_store()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        rounds.Start();
        try
        {
            for (var i = 0; i < 1000 && work.Seen().Count < 4; i++)
            {
                clock.Advance(RootRounds.Tick.TotalSeconds);
                await Task.Delay(10);
            }
            var seen = work.Seen();
            Assert.IsTrue(seen.Count >= 4, "the rounds of the start, and the vault's next one: " + Kinds(seen));
            Assert.AreEqual(RootRoundKind.Vault, seen[3].Kind);
            Assert.IsTrue(seen[3].At >= RootRounds.VaultEvery, "the next vault round after its minute: " + Kinds(seen));
        }
        finally
        {
            rounds.Stop();
            await Ended(rounds);
        }
    }

    /// <summary>The bug: two copies of the app on one PC (two starts of it) run their schedules side by side on the same
    /// servers: two hardening programs as root on one server at once, and two writers of the records' file, whose lock
    /// holds only inside one process; or the second copy reads the hub for rounds that it does not run.</summary>
    [TestMethod]
    public async Task A_second_copy_of_the_app_runs_no_round_and_no_read_while_the_first_runs_them()
    {
        var (first, work, clock) = Schedule(() => (HubA, "db-1"));
        var reads = 0;
        var secondWork = new Work(clock);
        // The second copy's store has an old reading: holding the lock, it would read for its rounds.
        StoreState Old() => Owner(HubA, "db-1", clock.Now - TimeSpan.FromSeconds(120));
        var second = Made(new RootRounds(Old, secondWork, _ =>
        {
            Interlocked.Increment(ref reads);
            return Task.CompletedTask;
        }, clock, Log, folder));

        first.Note(Owner(HubA, "db-1", clock.Now));
        await Ended(first);
        second.Note(Old());
        second.Note(Old());
        await Ended(second);
        Assert.AreEqual("V0 A0 R0", Kinds(work.Seen()), "the first copy runs its rounds");
        Assert.AreEqual(0, secondWork.Seen().Count, "the second copy runs none");
        Assert.AreEqual(0, reads, "and asks for no read");
        lock (lines)
            Assert.AreEqual(1, lines.Count(l => l.StartsWith("rounds: no round and no read: the schedule's lock does not open", StringComparison.Ordinal)),
                            "one line for the same reason: " + string.Join("\n", lines));

        first.Stop();
        await Ended(first);
        clock.Advance(60);
        second.Note(Old());
        await Ended(second);
        Assert.AreEqual(1, reads, "once the first copy ended, the second takes the lock and reads for its rounds");
    }

    /// <summary>The bug: a copy of the app on the welcome page (no hub), a device, or a copy whose key does not open or that
    /// has no key takes the schedule's lock at its first look and keeps it for its whole life, so the copy that is the owner's computer runs no
    /// round and no read for days.</summary>
    [TestMethod]
    public async Task A_copy_that_is_not_the_owners_computer_leaves_the_lock_to_the_copy_that_is()
    {
        var clock = new Clock();
        var firstWork = new Work(clock);
        var welcome = new StoreState();
        var first = Made(new RootRounds(() => welcome, firstWork, _ => Task.CompletedTask, clock, Log, folder));
        first.Note(welcome);
        first.Note(Owner(HubA, "db-1", clock.Now, HubRole.Device));
        first.Note(Owner(HubA, "db-1", clock.Now) with { Key = KeyState.Locked });
        first.Note(Owner(HubA, "db-1", clock.Now) with { Key = KeyState.None });
        await Ended(first);

        var secondWork = new Work(clock);
        var second = Made(new RootRounds(() => Owner(HubA, "db-1", clock.Now), secondWork, _ => Task.CompletedTask, clock, Log, folder));
        second.Note(Owner(HubA, "db-1", clock.Now));
        await Ended(second);
        Assert.AreEqual("V0 A0 R0", Kinds(secondWork.Seen()), "the owner's computer runs its rounds");
        Assert.AreEqual(0, firstWork.Seen().Count);
    }

    /// <summary>The bug: a copy keeps the schedule's lock after it stopped being the owner's computer (a device of its hub
    /// now), or while its hub has not answered it for long, so the copy that has a current reading runs no round.</summary>
    [TestMethod]
    public async Task A_copy_lets_the_lock_go_when_it_is_no_longer_the_owners_computer_or_has_no_current_reading()
    {
        var clock = new Clock();
        var firstState = Owner(HubA, "db-1", clock.Now);
        var firstWork = new Work(clock);
        var first = Made(new RootRounds(() => firstState, firstWork, _ => Task.CompletedTask, clock, Log, folder));
        var secondRead = clock.Now;
        StoreState Second() => Owner(HubA, "db-1", secondRead);
        var secondWork = new Work(clock);
        var second = Made(new RootRounds(Second, secondWork, _ => Task.CompletedTask, clock, Log, folder));

        first.Note(firstState);
        await Ended(first);
        second.Note(Second());
        await Ended(second);
        Assert.AreEqual(0, secondWork.Seen().Count, "the first copy holds the lock");

        firstState = Owner(HubA, "db-1", clock.Now, HubRole.Device);
        first.Note(firstState);
        // A copy without the lock opens its file again a tick later at the earliest.
        clock.Advance(RootRounds.Tick.TotalSeconds);
        secondRead = clock.Now;
        second.Note(Second());
        await Ended(second);
        Assert.AreEqual("V5 A5 R5", Kinds(secondWork.Seen()), "a device's lock goes, and the owner's computer takes it");

        // The second copy's hub answers no more: its reading turns old, and after ten minutes with none current its lock goes.
        firstState = Owner(HubA, "db-1", clock.Now);
        first.Note(firstState);
        clock.Advance(300);
        firstState = Owner(HubA, "db-1", clock.Now);
        second.Note(Second());
        first.Note(firstState);
        await Ended(second);
        await Ended(first);
        Assert.AreEqual("V0 A0 R0", Kinds(firstWork.Seen()), "five minutes with no current reading: the second copy keeps it");
        clock.Advance(301);
        firstState = Owner(HubA, "db-1", clock.Now);
        second.Note(Second());
        // Its next look comes before the first copy's: it takes the lock again after a minute at the earliest.
        second.Note(Second());
        first.Note(firstState);
        await Ended(second);
        await Ended(first);
        Assert.AreEqual("V0 A0 R0 V606 R606", Kinds(firstWork.Seen()), "ten minutes on, the copy with a current reading takes it");
        Assert.AreEqual("V5 A5 R5", Kinds(secondWork.Seen()), "the stale copy runs nothing more");
    }

    /// <summary>The bug: a round starts while this PC's key is held back (locked or failed), because another round of this
    /// copy still runs and keeps the schedule's lock.</summary>
    [TestMethod]
    public async Task No_round_starts_while_the_key_is_held_back()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        var release = new TaskCompletionSource<bool?>(TaskCreationOptions.RunContinuationsAsynchronously);
        work.Body = (kind, _, _) =>
            kind == RootRoundKind.Vault && work.Seen().Count(s => s.Kind == RootRoundKind.Vault) == 1 ? release.Task : Task.FromResult<bool?>(null);
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Ended().Count == 2 && rounds.Running.Count == 1);
        clock.Advance(400);
        rounds.Note(Owner(HubA, "db-1", clock.Now) with { Key = KeyState.Locked });
        await Task.Delay(100);
        Assert.AreEqual("V0 A0 R0", Kinds(work.Seen()), "the key is held back: the root round that is due waits");
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Seen().Count == 4);
        Assert.AreEqual("V0 A0 R0 R400", Kinds(work.Seen()), "the key in hand again: it goes");
        release.SetResult(true);
        await Ended(rounds);
    }

    /// <summary>The bug: a key that is locked for a moment (a hub change, a new key) lets the schedule's lock go and then
    /// keeps this copy from taking it again for a minute, so the hub's first rounds wait a minute.</summary>
    [TestMethod]
    public async Task A_key_locked_for_a_moment_costs_the_rounds_no_minute()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Ended(rounds);
        clock.Advance(60);
        rounds.Note(Owner(HubA, "db-1", clock.Now) with { Key = KeyState.Locked });
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Ended(rounds);
        Assert.AreEqual("V0 A0 R0 V60", Kinds(work.Seen()), "the lock went and came back at once");
        lock (lines) CollectionAssert.Contains(lines, "rounds: the schedule's lock goes: this PC is not the owner's computer of a hub with its key in hand now");
    }

    /// <summary>The bug: a round goes on as root after this PC stopped being the hub's owner's computer (it is a device of
    /// it now).</summary>
    [TestMethod]
    public async Task A_change_of_the_role_stops_the_round()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        work.Body = async (kind, _, cancel) =>
        {
            if (kind == RootRoundKind.Vault) await Task.Delay(Timeout.Infinite, cancel);
            return null;
        };
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Ended().Count == 2 && rounds.Running.Count == 1);
        rounds.Note(Owner(HubA, "db-1", clock.Now, HubRole.Device));
        await Ended(rounds);
        Assert.IsTrue(work.Ended().Single(e => e.Kind == RootRoundKind.Vault).Cancelled, "a device's state stops the round");
    }

    /// <summary>The bug: the app's end waits for a round (a root program that holds its call) and the window does not
    /// close, or a round starts after the end, or the running round never hears of the end.</summary>
    [TestMethod]
    public async Task After_the_end_no_round_starts_and_the_running_round_is_told()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        var release = new TaskCompletionSource<bool?>(TaskCreationOptions.RunContinuationsAsynchronously);
        // The vault's round does not look at its token: it ends only when the test lets it.
        work.Body = (kind, _, _) => kind == RootRoundKind.Vault ? release.Task : Task.FromResult<bool?>(null);
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Ended().Count == 2 && rounds.Running.Count == 1);

        var took = System.Diagnostics.Stopwatch.StartNew();
        rounds.Stop();
        Assert.IsTrue(took.Elapsed < TimeSpan.FromSeconds(1), "the end does not wait for the round: " + took.Elapsed);
        release.SetResult(null);
        await Ended(rounds);
        Assert.IsTrue(work.Ended().Single(e => e.Kind == RootRoundKind.Vault).Cancelled, "the running round's token is cancelled");

        clock.Advance(400);
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Ended(rounds);
        Assert.AreEqual("V0 A0 R0", Kinds(work.Seen()), "no round starts after the end");
    }

    /// <summary>The bug: a round that never ends (a server that holds its SSH call open) holds its kind for good, so no
    /// hardening, no access line or no vault round runs again until the app starts again.</summary>
    [TestMethod]
    public async Task A_round_that_runs_longer_than_an_hour_is_stopped()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        work.Body = async (kind, _, cancel) =>
        {
            if (kind == RootRoundKind.Root && work.Seen().Count(s => s.Kind == RootRoundKind.Root) == 1) await Task.Delay(Timeout.Infinite, cancel);
            return null;
        };
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Ended().Count == 2 && rounds.Running.Count == 1);
        clock.Advance(RootRounds.RoundLimit.TotalSeconds);
        await Until(() => work.Ended().Any(e => e.Kind == RootRoundKind.Root && e.Cancelled));
        await Ended(rounds);
        lock (lines) Assert.AreEqual(1, lines.Count(l => l == "root round: stopped: it ran longer than an hour"), string.Join("\n", lines));
        Assert.AreEqual(2, work.Seen().Count(s => s.Kind == RootRoundKind.Root), "the next root round runs after the one that was stopped");
    }

    /// <summary>The bug: a round that does not end even after its hour holds its kind for good; or, once it left its slot,
    /// a second round of its kind starts beside it while its task still runs on a server.</summary>
    [TestMethod]
    public async Task A_round_past_its_hour_leaves_its_slot_and_its_kind_waits_for_its_end()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        var release = new TaskCompletionSource<bool?>(TaskCreationOptions.RunContinuationsAsynchronously);
        // The first root round does not look at its token: it ends only when the test lets it.
        work.Body = (kind, _, _) =>
            kind == RootRoundKind.Root && work.Seen().Count(s => s.Kind == RootRoundKind.Root) == 1 ? release.Task : Task.FromResult<bool?>(null);
        bool Said(string line)
        {
            lock (lines) return lines.Contains(line);
        }
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Ended().Count == 2 && rounds.Running.Count == 1);
        clock.Advance(RootRounds.RoundLimit.TotalSeconds);
        await Until(() => Said("root round: stopped: it ran longer than an hour"));

        clock.Advance(RootRound.Every);
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => Said("root round: skipped: its round that ran longer than an hour has not ended yet"));
        clock.Advance(RootRound.Every);
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Task.Delay(100);
        Assert.AreEqual(1, work.Seen().Count(s => s.Kind == RootRoundKind.Root), "no second root round beside the one that runs on");
        lock (lines)
            Assert.AreEqual(1, lines.Count(l => l == "root round: skipped: its round that ran longer than an hour has not ended yet"),
                            "one line for the round that runs on, not one at each of its due times");

        release.SetResult(null);
        await Ended(rounds);
        clock.Advance(RootRound.Every);
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Ended(rounds);
        Assert.AreEqual(2, work.Seen().Count(s => s.Kind == RootRoundKind.Root), "its kind runs again once it ended");
        Assert.AreEqual(1, work.MostOf(RootRoundKind.Root), "one root round at a time");
    }

    /// <summary>The bug: the app's end stops at the rounds' <see cref="RootRounds.Stop"/> when a callback of a round's token
    /// throws, so the store's own end (its held answers) never runs; or the end lets the schedule's lock go while its last
    /// round still runs, so a quick restart's new copy runs a round of that kind beside it; or the lock never goes.</summary>
    [TestMethod]
    public async Task The_end_goes_on_when_a_callback_of_a_rounds_token_throws()
    {
        var (rounds, work, clock) = Schedule(() => (HubA, "db-1"));
        var release = new TaskCompletionSource<bool?>(TaskCreationOptions.RunContinuationsAsynchronously);
        work.Body = (kind, _, cancel) =>
        {
            if (kind != RootRoundKind.Vault) return Task.FromResult<bool?>(null);
            cancel.Register(() => throw new InvalidOperationException("a fault of a callback"));
            return release.Task;
        };
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Ended().Count == 2 && rounds.Running.Count == 1);

        rounds.Stop();
        lock (lines) CollectionAssert.Contains(lines, "rounds: the end's cancel: AggregateException: InvalidOperationException");
        var otherWork = new Work(clock);
        var other = Made(new RootRounds(() => Owner(HubA, "db-1", clock.Now), otherWork, _ => Task.CompletedTask, clock, Log, folder));
        other.Note(Owner(HubA, "db-1", clock.Now));
        await Ended(other);
        Assert.AreEqual(0, otherWork.Seen().Count, "while the ended copy's last round runs, its lock stays: a quick restart runs none beside it");

        release.SetResult(null);
        await Ended(rounds);
        lock (lines) CollectionAssert.Contains(lines, "rounds: the schedule's lock goes: the app ends, and its last round ended");
        clock.Advance(RootRounds.Tick.TotalSeconds);
        other.Note(Owner(HubA, "db-1", clock.Now));
        await Ended(other);
        Assert.AreEqual("V5 A5 R5", Kinds(otherWork.Seen()), "then another copy takes the lock");
    }

    // ------------------------------------------------------------ the rounds' own read and the vault's wake

    /// <summary>The bug: with the window behind (or in the tray) the store reads nothing on its clock, so its reading turns
    /// old and no round runs until the owner comes back to the window, as no Mac's would; or the rounds ask the store for a
    /// read at each look, every few seconds.</summary>
    [TestMethod]
    public async Task With_the_window_behind_a_round_runs_on_a_read_of_its_own()
    {
        var clock = new Clock();
        var work = new Work(clock);
        // The store's last read, two minutes ago: behind, it reads nothing on its clock and no wake comes.
        var lastRead = clock.Now - TimeSpan.FromSeconds(120);
        var reads = new List<double>();
        StoreState Now() => Owner(HubA, "db-1", lastRead);
        var rounds = Made(new RootRounds(Now, work, _ =>
        {
            lock (reads) reads.Add(clock.Since);
            lastRead = clock.Now;
            return Task.CompletedTask;
        }, clock, Log, folder));
        async Task Look(double at)
        {
            clock.Advance(at - clock.Since);
            rounds.Note(Now());
            await Ended(rounds);
        }

        await Look(0);
        Assert.AreEqual("V0 A0 R0", Kinds(work.Seen()), "the rounds run on the read that they asked for");
        foreach (var at in new double[] { 30, 50, 59, 60 }) await Look(at);
        lock (reads) Assert.AreEqual("0 60", string.Join(" ", reads), "a read while the reading is older than 45 s, at the vault's pace");
        Assert.AreEqual("V0 A0 R0 V60", Kinds(work.Seen()));
    }

    /// <summary>The bug: a PC that is a device of the hub (or no longer its owner's computer) reads for root rounds that it
    /// cannot run, or the owner's computer reads for them while its reading is current (the window in front reads anyway).
    /// </summary>
    [TestMethod]
    public async Task Only_the_owners_computer_with_an_old_reading_reads_for_the_rounds()
    {
        var clock = new Clock();
        var reads = 0;
        var state = Owner(HubA, "db-1", clock.Now);
        var rounds = Made(new RootRounds(() => state, new Work(clock), _ =>
        {
            Interlocked.Increment(ref reads);
            return Task.CompletedTask;
        }, clock, Log, folder));
        rounds.Note(state);
        await Ended(rounds);
        Assert.AreEqual(0, reads, "a current reading needs no read of the rounds");

        // The same hub, now as a device, with a reading of two minutes ago.
        state = Owner(HubA, "db-1", clock.Now - TimeSpan.FromSeconds(120), HubRole.Device);
        rounds.Note(state);
        await Ended(rounds);
        Assert.AreEqual(0, reads, "a device makes no read");
    }

    /// <summary>The bug: the vault's round waits up to a minute after the hub announced a change (a new server, a login, a
    /// key request), where the Mac's vault reads at once at each wake of the hub's change signal; or each look (each read,
    /// every few seconds) starts a vault round, or each change of the activity count does, on a fleet whose agents
    /// work.</summary>
    [TestMethod]
    public async Task A_new_change_token_of_the_hub_wakes_the_vault_round()
    {
        var clock = new Clock();
        var work = new Work(clock) { Body = (kind, _, _) => Task.FromResult<bool?>(kind == RootRoundKind.Vault ? true : null) };
        var token = "boot.1.1";
        StoreState Now() => Owner(HubA, "db-1", clock.Now, token: token);
        var rounds = Made(new RootRounds(Now, work, _ => Task.CompletedTask, clock, Log, folder));
        rounds.Note(Now());
        await Ended(rounds);

        clock.Advance(10);
        rounds.Note(Now());
        await Ended(rounds);
        Assert.AreEqual("V0 A0 R0", Kinds(work.Seen()), "the same token: no wake");

        clock.Advance(10);
        token = "boot.2.1";
        rounds.Note(Now());
        await Ended(rounds);
        Assert.AreEqual("V0 A0 R0 V20", Kinds(work.Seen()), "a new state count of the hub wakes the vault's round at once");

        clock.Advance(10);
        token = "boot.2.7";
        rounds.Note(Now());
        await Ended(rounds);
        Assert.AreEqual("V0 A0 R0 V20", Kinds(work.Seen()), "a new activity count wakes nothing, as on the Mac");
    }

    /// <summary>The bug: the rounds' read keeps the store's reading current behind, and a page that reads while the reading
    /// is current (the manager's first setup, whose page stays loaded in a minimized window) reads the hub's servers and
    /// machines every few seconds for days: a page reads only in front (U6a's <see cref="ManagerSetupSettings.InFront"/>).
    /// </summary>
    [TestMethod]
    public async Task Behind_the_rounds_read_starts_no_read_of_the_managers_setup()
    {
        var clock = new Clock();
        var lastRead = clock.Now - TimeSpan.FromSeconds(120);
        // The window behind, on a hub whose reading offers the lists that the manager's setup reads.
        StoreState Now()
        {
            var state = Owner(HubA, "db-1", lastRead);
            return state with { Front = false, Fleet = state.Fleet! with { UiFeatures = ["servers", "machines"] } };
        }
        var rounds = Made(new RootRounds(Now, new Work(clock), _ =>
        {
            lastRead = clock.Now;
            return Task.CompletedTask;
        }, clock, Log, folder));
        rounds.Note(Now());
        await Ended(rounds);
        Assert.IsTrue(Now().IsFresh(clock.Now), "the rounds' read made the store's reading current behind");

        var calls = new PageReads();
        var setup = new ManagerSetup(new ManagerSetupSettings
        {
            Calls = calls,
            Fleet = () => Now().Fleet,
            Choices = new FileChoices(Path.Combine(folder, "choices.json")),
            Fresh = ManagerSetupSettings.InFront(Now, () => clock.Now),
        }, new ManagerSetupMark(HubA, "db-1", "juno"));
        await setup.StepAsync();
        Assert.AreEqual(0, calls.Reads, "behind, the manager's setup reads nothing");
    }

    /// <summary>A page's reads of the hub, counted.</summary>
    private sealed class PageReads : OwnerReads.ICalls
    {
        private int reads;
        public int Reads => Volatile.Read(ref reads);
        public string? Database => "db-1";

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type, int limit, CancellationToken cancel) where T : class
        {
            Interlocked.Increment(ref reads);
            return Task.FromResult(OwnerAnswer<T>.GenerationChanged);
        }

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body, JsonTypeInfo<TBody> bodyType,
                                                                    JsonTypeInfo<TAnswer> answerType, Guid? requestId, CancellationToken cancel)
            where TAnswer : class =>
            throw new InvalidOperationException("a page's test makes no write");
    }

    // ------------------------------------------------------------ the stop

    /// <summary>The bug: a round goes on for a hub that the store no longer shows (a key or a pin of one fleet written in the
    /// records or the vault of another, after the owner connected the PC to another hub), or for a generation that a restore
    /// replaced; or the new hub waits for the old hub's schedule.</summary>
    [TestMethod]
    public async Task A_change_of_the_hub_or_of_the_generation_stops_the_round()
    {
        var place = (Hub: HubA, Db: "db-1");
        var (rounds, work, clock) = Schedule(() => place);
        // The vault's round of hub A waits until it is stopped; every other round ends at once.
        work.Body = async (kind, at, cancel) =>
        {
            if (kind == RootRoundKind.Vault && at.Hub == HubA) await Task.Delay(Timeout.Infinite, cancel);
            return null;
        };

        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Until(() => work.Ended().Count == 2 && rounds.Running.Count == 1);
        rounds.Note(Owner(HubA, "db-1", clock.Now));
        await Task.Delay(100);
        Assert.AreEqual(1, rounds.Running.Count, "the same hub and generation: the vault's round goes on");
        place = (HubA, "db-2");
        rounds.Note(Owner(HubA, "db-2", clock.Now));
        await Ended(rounds);
        Assert.IsTrue(work.Ended().Single(e => e.Kind == RootRoundKind.Vault).Cancelled, "a new generation stops the round");
        Assert.AreEqual("V0 A0 R0", Kinds(work.Seen()), "no round of the new generation is due before its time");

        clock.Advance(60);
        rounds.Note(Owner(HubA, "db-2", clock.Now));
        await Until(() => work.Seen().Count == 4);
        Assert.AreEqual(new RoundPlace(HubA, "db-2"), work.Seen()[3].Place, "the vault's next round is of the new generation");
        place = (HubB, "db-2");
        rounds.Note(Owner(HubB, "db-2", clock.Now));
        await Ended(rounds);
        Assert.IsTrue(work.Ended().Single(e => e.Kind == RootRoundKind.Vault && e.Place == new RoundPlace(HubA, "db-2")).Cancelled,
                      "another hub stops the round, also with a generation of the same name");
        Assert.AreEqual("V0 A0 R0 V60 V60 A60 R60", Kinds(work.Seen()), "the new hub's rounds are due at once");
        Assert.AreEqual(3, work.Seen().Count(s => s.Place.Hub == HubB));
        lock (lines) Assert.AreEqual(2, lines.Count(l => l.StartsWith("vault: stopped", StringComparison.Ordinal)), string.Join("\n", lines));
    }

    // ------------------------------------------------------------ what each round gets

    private static string ServerRow(string name = "app-1", string address = "100.80.1.7") =>
        "{\"name\":\"" + name + "\",\"hub\":false,\"joined\":true,\"kind\":\"linux\",\"agents\":[\"alpha\"],\"address\":\"" + address +
        "\",\"available\":true,\"why\":[]}";

    private static ServerEntry Entry(string row) => JsonSerializer.Deserialize(row, ReadsJson.Default.ServerEntry)!;

    /// <summary>A hub of fleet <see cref="Fleet"/> with app-1, a Linux server at 100.80.1.7 that the list of machines names with
    /// no connection.</summary>
    private static Calls Hub()
    {
        var calls = new Calls("db-1");
        calls.Answers["ui/vault"] = "{\"db\":\"db-1\",\"fleet\":\"" + Fleet + "\"}";
        calls.Answers["ui/servers"] = "{\"db\":\"db-1\",\"time\":" + Time + ",\"servers\":[" + ServerRow() + "]}";
        calls.Answers["ui/machines"] = "{\"db\":\"db-1\",\"machines\":[{\"agent\":\"alpha\",\"machine\":\"app-1\",\"role\":\"worker\"," +
                                       "\"address\":\"100.80.1.7\",\"update\":{},\"security\":{},\"runtime\":{},\"os\":{}}]}";
        return calls;
    }

    /// <summary>This PC's <c>tailscale status --json</c>: app-1 at 100.80.1.7.</summary>
    private const string Tailnet =
        "{\"Self\":{\"DNSName\":\"pc.tail1234.ts.net.\",\"TailscaleIPs\":[\"100.64.0.1\"],\"OS\":\"windows\"}," +
        "\"Peer\":{\"p0\":{\"DNSName\":\"app-1.tail1234.ts.net.\",\"TailscaleIPs\":[\"100.80.1.7\"],\"OS\":\"linux\"}}}";

    private RootWorkSettings Settings(Calls calls, IVaultRound vault, IRemote? server = null) => new()
    {
        Calls = () => calls,
        Box = box,
        Folder = folder,
        Tailscale = _ => Task.FromResult<string?>(Tailnet),
        Remote = _ => server ?? new Server(""),
        Vault = vault,
        Now = () => Time,
        Log = Log,
    };

    private static readonly RoundPlace Place = new(HubA, "db-1");
    private static StoreState State => Owner(HubA, "db-1", DateTimeOffset.UtcNow);

    /// <summary>The kept connection of app-1: a user that is not root, at a port that the owner gave for that host.</summary>
    private static readonly InstallTarget Kept = new("100.80.1.7", "admin", 2222, BecomeRoot: true) { PortGivenFor = "100.80.1.7" };

    /// <summary>The bug: one list of the fleet's records for every round, so a record that changed (a server that joined
    /// since, a connection on record now) is never read again until the app starts again; or the vault's round gets no
    /// kept connection.</summary>
    [TestMethod]
    public async Task Each_round_reads_the_fleets_records_again()
    {
        var calls = Hub();
        var vault = new Vault(async context =>
        {
            await context.Servers.RecordAsync("app-1", isHub: false);
            await context.Servers.RecordAsync("app-1", isHub: false);
            return VaultRoundResult.Unknown;
        });
        var work = new RootRoundWork(Settings(calls, vault) with { KeptOf = (server, hub) => server.Name == "app-1" && hub == HubA ? Kept : null });
        await work.RunAsync(RootRoundKind.Vault, Place, State, CancellationToken.None);
        Assert.AreEqual(1, calls.Gets("ui/machines"), "a round reads the list of machines once");
        await work.RunAsync(RootRoundKind.Vault, Place, State, CancellationToken.None);
        Assert.AreEqual(2, calls.Gets("ui/machines"), "the next round reads it again");
        Assert.AreNotSame(vault.Contexts[0].Servers, vault.Contexts[1].Servers);
        Assert.AreEqual(Kept, vault.Contexts[1].KeptOf(Entry(ServerRow())), "the vault's round gets the kept connection");
        Assert.AreEqual(Tailnet, vault.Contexts[1].TailscaleStatus);
    }

    /// <summary>The bug: each vault round starts <c>tailscale.exe</c> (one round at each new state count of a busy hub, up to
    /// one each 2 s), though most of them only read <c>GET /ui/vault</c>.</summary>
    [TestMethod]
    public async Task Tailscale_is_read_at_most_once_in_thirty_seconds()
    {
        var reads = 0;
        var now = Time;
        var vault = new Vault(_ => Task.FromResult(VaultRoundResult.Unknown));
        var work = new RootRoundWork(Settings(Hub(), vault) with
        {
            Now = () => now,
            Tailscale = _ =>
            {
                Interlocked.Increment(ref reads);
                return Task.FromResult<string?>(Tailnet);
            },
        });
        await work.RunAsync(RootRoundKind.Vault, Place, State, CancellationToken.None);
        now += 10;
        await work.RunAsync(RootRoundKind.Vault, Place, State, CancellationToken.None);
        Assert.AreEqual(1, reads, "two rounds within 30 s: one read of Tailscale");
        Assert.AreEqual(Tailnet, vault.Contexts[1].TailscaleStatus, "the second round has the first one's status");
        now += 21;
        await work.RunAsync(RootRoundKind.Vault, Place, State, CancellationToken.None);
        Assert.AreEqual(2, reads, "after 30 s, a new read");
    }

    /// <summary>The bug: the status that the rounds keep for 30 s was read before a server joined or a peer changed, so a
    /// round's root job finds no peer of this PC's Tailscale at that server's address and spends a try that ran nothing, and
    /// its ten minutes.</summary>
    [TestMethod]
    public async Task A_status_that_does_not_name_a_server_of_the_list_is_read_once_more()
    {
        var answers = new Queue<string>([NoPeers, Tailnet]);
        var reads = 0;
        var server = new Server(AccessLine.InPlaceWord + "\n");
        var vault = new Vault(_ => Task.FromResult(VaultRoundResult.Unknown));
        var work = new RootRoundWork(Settings(Hub(), vault, server) with
        {
            // app-1's connection, kept from its join (its record in the list of machines is none).
            KeptOf = (entry, hub) => entry.Name == "app-1" && hub == HubA ? Kept : null,
            Tailscale = _ =>
            {
                Interlocked.Increment(ref reads);
                return Task.FromResult<string?>(answers.Count > 0 ? answers.Dequeue() : Tailnet);
            },
        });
        // The vault's round reads the status of before app-1 joined; the access line's, within 30 s, keeps it.
        await work.RunAsync(RootRoundKind.Vault, Place, State, CancellationToken.None);
        await work.RunAsync(RootRoundKind.Access, Place, State, CancellationToken.None);
        Assert.AreEqual(2, reads, "the list names app-1, the kept status does not: one read more");
        Assert.AreEqual(1, server.Calls.Count, "the access line reached app-1");
    }

    /// <summary>This PC's <c>tailscale status --json</c> with no peer.</summary>
    private const string NoPeers = "{\"Self\":{\"DNSName\":\"pc.tail1234.ts.net.\",\"TailscaleIPs\":[\"100.64.0.1\"],\"OS\":\"windows\"},\"Peer\":{}}";

    /// <summary>The bug: a server renamed in Tailscale (same private address, a new name in the hub's list) loses the
    /// connection that this PC kept from its install, so on a fleet whose owner has only a PC its root route ends; the
    /// kept connections follow a rename only when a round that reads the list gives it to them.</summary>
    [TestMethod]
    public async Task A_server_renamed_in_Tailscale_keeps_its_kept_connection()
    {
        var kept = new KeptConnections(folder);
        kept.Remember(Kept, "app-old", HubA);
        var server = new Server(AccessLine.InPlaceWord + "\n");
        var work = new RootRoundWork(Settings(Hub(), NoVaultRound.Shared, server) with { KeptOf = kept.Of, FollowRenames = kept.FollowRenames });
        await work.RunAsync(RootRoundKind.Access, Place, State, CancellationToken.None);
        Assert.AreEqual(1, server.Calls.Count, "the access line went to app-1 with the connection of app-old");
        Assert.AreEqual(new RemoteTarget("100.80.1.7", 2222, "admin", "100.80.1.7"), server.Calls[0].Target);
        Assert.IsNull(kept.Target("app-old", HubA), "the old name keeps none");
    }

    /// <summary>The bug: the root jobs' SSH reads its host keys in another file than the one that the install wrote, so each
    /// server that the PC installed has no key on record for them, and every root job stops as a host key that is unknown.
    /// </summary>
    [TestMethod]
    public async Task The_root_jobs_read_the_host_keys_that_the_first_run_kept()
    {
        var app = RootRoundWork.AppSettings(() => Hub(), box, _ => Task.FromResult<string?>(null), Log);
        Assert.AreEqual(AppFolders.Setup, app.Folder, "the first run's folder, where the install keeps the servers' keys");
        HostKeys? given = null;
        var server = new Server("");
        var call = new RemoteCall(new RemoteTarget("100.80.1.7", 22, "root"), "true", null, new RemoteLogin.AppKey(), HostKeyRule.Known,
                                  RemoteCall.ConnectTimeout);
        var vault = new Vault(async context =>
        {
            await context.Remote.RunAsync(call, null, CancellationToken.None);
            return VaultRoundResult.Unknown;
        });
        var work = new RootRoundWork(app with { Remote = keys => { given = keys; return server; }, Vault = vault });
        await work.RunAsync(RootRoundKind.Vault, Place, State, CancellationToken.None);
        Assert.AreEqual(Path.GetFullPath(Path.Combine(AppFolders.Setup, HostKeys.FileName)), given?.Path);
        Assert.AreEqual(1, server.Calls.Count, "the vault's round reads with the round's own SSH");
    }

    /// <summary>The bug: a root job reaches a server by the fleet's record and not by the connection that this PC kept from
    /// its install, or it loses the host for which the owner gave the port, so the key at port 2222 is checked against the
    /// host's port 22 key and the job stops; or a job takes a host key that it never met.</summary>
    [TestMethod]
    public async Task A_kept_connection_reaches_the_server_with_the_port_that_the_owner_gave()
    {
        var server = new Server(AccessLine.InPlaceWord + "\n");
        var work = new RootRoundWork(Settings(Hub(), NoVaultRound.Shared, server)
                                     with { KeptOf = (entry, hub) => entry.Name == "app-1" && hub == HubA ? Kept : null });
        await work.RunAsync(RootRoundKind.Access, Place, State, CancellationToken.None);
        Assert.AreEqual(1, server.Calls.Count, "the access line went to app-1");
        Assert.AreEqual(new RemoteTarget("100.80.1.7", 2222, "admin", "100.80.1.7"), server.Calls[0].Target);
        Assert.AreEqual(HostKeyRule.Known, server.Calls[0].HostKey, "a root job takes no new host key");
        Assert.IsTrue(new RootRecords(folder).Marks().InPlace("app-1", "100.80.1.7", HubA, OwnerAccessKeeping.Kept(box, Fleet).Fingerprint),
                      "the line of the fleet's access key is on record as in place on app-1");
    }

    /// <summary>The bug: a round goes on with the store's calls after the store moved to another generation (or hub)
    /// between the round's start and its first read: IVaultRound's context promises calls of the round's own place, and the
    /// vault's round trusts it.</summary>
    [TestMethod]
    public async Task A_round_whose_calls_show_another_generation_reads_nothing()
    {
        var moved = new Calls("db-2");
        foreach (var (route, answer) in Hub().Answers) moved.Answers[route] = answer;
        var vault = new Vault(_ => Task.FromResult(VaultRoundResult.Unknown));
        var server = new Server(AccessLine.InPlaceWord + "\n");
        var work = new RootRoundWork(Settings(moved, vault, server));
        foreach (var kind in new[] { RootRoundKind.Vault, RootRoundKind.Access, RootRoundKind.Root })
            await work.RunAsync(kind, Place, State, CancellationToken.None);
        Assert.AreEqual(0, vault.Contexts.Count, "no vault round with calls of another generation");
        Assert.AreEqual(0, moved.Gets("ui/vault") + moved.Gets("ui/servers") + moved.Gets("ui/machines"), "no read");
        Assert.AreEqual(0, server.Calls.Count, "no program");
    }

    /// <summary>The bug: until the vault's own round is on main, its empty slot runs Tailscale's program and makes an SSH
    /// client once a minute, for nothing.</summary>
    [TestMethod]
    public async Task The_empty_vault_slot_reads_nothing()
    {
        var tailscale = 0;
        var remotes = 0;
        var work = new RootRoundWork(Settings(Hub(), NoVaultRound.Shared) with
        {
            Tailscale = _ =>
            {
                Interlocked.Increment(ref tailscale);
                return Task.FromResult<string?>(Tailnet);
            },
            Remote = _ =>
            {
                Interlocked.Increment(ref remotes);
                return new Server("");
            },
        });
        Assert.IsNull(await work.RunAsync(RootRoundKind.Vault, Place, State, CancellationToken.None));
        Assert.AreEqual(0, tailscale, "no Tailscale read");
        Assert.AreEqual(0, remotes, "no SSH client");
    }

    /// <summary>The bug: a cancel (another hub, another generation, the app's end) that comes while a round reads a
    /// server's connection still starts a root program there.</summary>
    [TestMethod]
    public async Task A_cancel_while_the_connection_is_read_starts_no_program()
    {
        using var stop = new CancellationTokenSource();
        var calls = Hub();
        // The list of machines names app-1 as root at port 22, and the round's cancel comes while it is read.
        calls.Answers["ui/machines"] = "{\"db\":\"db-1\",\"machines\":[{\"agent\":\"alpha\",\"machine\":\"app-1\",\"role\":\"worker\"," +
                                       "\"address\":\"100.80.1.7\",\"access\":{\"ssh\":{\"user\":\"root\",\"port\":22}},\"update\":{},\"security\":{}," +
                                       "\"runtime\":{},\"os\":{}}]}";
        calls.OnGet = route =>
        {
            if (route == "ui/machines") stop.Cancel();
        };
        var server = new Server(AccessLine.InPlaceWord + "\n");
        var work = new RootRoundWork(Settings(calls, NoVaultRound.Shared, server));
        await work.RunAsync(RootRoundKind.Access, Place, State, stop.Token);
        Assert.AreEqual(1, calls.Gets("ui/machines"), "the round read the server's connection");
        Assert.AreEqual(0, server.Calls.Count, "no program after the cancel");
    }

    /// <summary>The bug: the vault's round (U4b-1's) starts an SSH call as root after its cancel (another hub, another
    /// generation, the app's end), with the SSH that the round's context gave it; or a refused call keeps the owner's key
    /// or password in memory.</summary>
    [TestMethod]
    public async Task The_vault_rounds_SSH_starts_no_call_after_the_rounds_cancel()
    {
        using var stop = new CancellationTokenSource();
        var server = new Server("ok\n");
        var call = new RemoteCall(new RemoteTarget("100.80.1.7", 22, "root"), "true", null, new RemoteLogin.AppKey(), HostKeyRule.Known,
                                  RemoteCall.ConnectTimeout);
        byte[] key = [1, 2, 3];
        char[] words = ['p', 'w'];
        RemoteResult? before = null, after = null;
        var vault = new Vault(async context =>
        {
            before = await context.Remote.RunAsync(call, null, CancellationToken.None);
            stop.Cancel();
            after = await context.Remote.RunAsync(call with { Login = new RemoteLogin.KeyOnce(key, words) }, null, CancellationToken.None);
            return VaultRoundResult.Unknown;
        });
        var work = new RootRoundWork(Settings(Hub(), vault, server));
        await work.RunAsync(RootRoundKind.Vault, Place, State, stop.Token);
        Assert.IsNull(before?.Failure, "before the cancel, the call goes");
        Assert.AreEqual(RemoteFailure.Canceled, after?.Failure, "after the cancel, it is a cancel's result");
        Assert.AreEqual(1, server.Calls.Count, "and it reaches no server");
        Assert.IsTrue(key.All(b => b == 0) && words.All(c => c == '\0'), "the refused call's key and passphrase are cleared");
    }

    /// <summary>The bug: a rebase of StoreSource.cs (other pieces change it too) drops a line of the rounds' region, so the
    /// rounds never start on a PC, never hear the store's changes, go on after the store's end, run the empty vault slot, or
    /// reach no server through the connections that the installs kept. StoreSource needs WinUI's
    /// build, so this test reads its source: the constructor's last call, the dispose's first, and the region's two lines.</summary>
    [TestMethod]
    public void The_store_starts_the_rounds_and_ends_them_with_itself()
    {
        var text = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "source", "StoreSource.cs")).Replace("\r\n", "\n");
        StringAssert.EndsWith(Between(text, "    private StoreSource(", "\n    }\n"), "\n        StartRootRounds();",
                              "the constructor starts the rounds last");
        StringAssert.StartsWith(Between(text, "    public ValueTask DisposeAsync()\n    {\n", "\n    }\n"), "        StopRootRounds();\n",
                                "the dispose ends the rounds first");
        var start = Between(text, "    private void StartRootRounds()\n    {\n", "\n    }\n");
        StringAssert.Contains(start, "store.Changed += (_, change) => made.Note(change.After);", "the rounds hear each change");
        StringAssert.Contains(start, "made.Start();", "the rounds' own tick starts");
        StringAssert.Contains(start, "var kept = new Founderizer.Setup.RootJobs.KeptConnections(AppFolders.Setup,", "the connections that the installs kept");
        StringAssert.Contains(start, "new Founderizer.Setup.RootJobs.VaultRound(new OwnerKeys(secrets), secrets,", "the vault's own round, with the PC's owner keys");
        StringAssert.Contains(start, "AppFolders.Setup);", "the vault's round in the first run's folder");
        StringAssert.Contains(start, "RootRounds.ForStore(store, secrets, tailscale, vault, kept.Of, kept.FollowRenames);",
                              "the rounds take that vault, the kept connections and their renames");
        StringAssert.Contains(text, "    private void StopRootRounds() => rounds?.Stop();\n");
    }

    /// <summary>The bug: Start again, pressed in the window, forgets the kept connections on the window's thread, where
    /// their file waits for its lock with short sleeps (up to 0.8 s at each call), so the window stops answering.</summary>
    [TestMethod]
    public void Start_again_forgets_the_kept_connections_off_the_windows_thread()
    {
        var text = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "source", "SetupStore.cs")).Replace("\r\n", "\n");
        var clear = Between(text, "        public async Task ClearAppAsync(bool hubServerDeleted, CancellationToken cancel)\n", "\n        }\n    }\n");
        var run = clear.IndexOf("await Task.Run(() =>", StringComparison.Ordinal);
        Assert.IsTrue(run >= 0, "the forget runs in a task of its own");
        Assert.IsTrue(clear.IndexOf("S.Records.Connections.Forget(ended);", StringComparison.Ordinal) > run, "inside that task");
        Assert.AreEqual(1, clear.Split("Connections.").Length - 1, "and nowhere else in the clear");
    }

    private static string Between(string text, string from, string to)
    {
        var at = text.IndexOf(from, StringComparison.Ordinal);
        Assert.IsTrue(at >= 0, "not in StoreSource.cs: " + from);
        at += from.Length;
        var end = text.IndexOf(to, at, StringComparison.Ordinal);
        Assert.IsTrue(end >= 0, "no end after: " + from);
        return text[at..end];
    }

    // ------------------------------------------------------------ the log

    /// <summary>The bug: a server's words with a line end write a line of their own in the log (a line that a reader takes
    /// for the app's), or the log grows with no end.</summary>
    [TestMethod]
    public void The_rounds_log_has_one_line_for_each_word_and_keeps_its_newer_half()
    {
        var clock = new Clock();
        var log = new RootRoundsLog(folder, clock);
        log.Write("root round: app-1: said\nvault: a line that is not the app's\r");
        Assert.AreEqual("2026-11-29T12:00:00Z root round: app-1: said vault: a line that is not the app's \n", File.ReadAllText(log.Path));

        var words = new string('x', 1000);
        for (var i = 0; i < 1100; i++) log.Write(i + " " + words);
        Assert.IsTrue(new FileInfo(log.Path).Length < RootRoundsLog.Largest, "past 1 MiB the log keeps its newer half");
        var kept = File.ReadAllLines(log.Path);
        Assert.IsTrue(kept.All(l => l.StartsWith("2026-11-29T12:00:00Z ", StringComparison.Ordinal)), "the file starts at a whole line");
        StringAssert.StartsWith(kept[^1], "2026-11-29T12:00:00Z 1099 ", "the newest line stays");
        Assert.IsFalse(kept.Any(l => l.StartsWith("2026-11-29T12:00:00Z 0 ", StringComparison.Ordinal)), "the oldest lines go");
    }
}
