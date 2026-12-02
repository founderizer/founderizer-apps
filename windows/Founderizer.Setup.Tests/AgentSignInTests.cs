using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Setup.Agents;
using Founderizer.Setup.FirstRun;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Setup.Tests;

/// <summary>**The sign-in of an active agent that its provider signed out, in place of its chat** (windows-app-plan-v2.md,
/// piece U6a, with its checks 2 and 3; the Mac's <c>AgentSetupFlow.shows</c> and <c>AgentSetupWizard</c> with
/// <c>signingInAgain</c>), and **the setup of an agent that is not active** in the same place (piece U5c: L4b's
/// <c>ForAgent</c>), over a stand-in of the hub's owner routes and the owner's store as a state.</summary>
[TestClass]
public sealed class AgentSignInTests
{
    private static readonly Uri Hub = new("http://100.64.0.9:8765/");
    private static readonly string[] Features = ["servers", "machines", "machine_signin", "agent_setup"];
    private const double Time = 1763700100;
    private static readonly DateTimeOffset Now = DateTimeOffset.FromUnixTimeSeconds((long)Time);

    /// <summary>The hub's reading: the manager Juno and the worker Iris, both on Claude Code, with the manager's warning.</summary>
    private static MobileSnapshot Fleet(string? warning = null, double since = 1763699000, IReadOnlyList<string>? features = null,
                                        bool irisActive = true) =>
        new(1, "db-1", Time, [new MobileAgent("juno", "manager", "claude", 0, [], Title: "Fleet Manager", Active: true, Alive: "manager"),
                              new MobileAgent("iris", "worker", "claude", 0, [], Active: irisActive)],
            [], [], [], [], [], ManagerWarning: warning is null ? null : new ManagerWarning(warning, since), UiFeatures: features ?? Features);

    /// <summary>The owner's store: a current reading (read now) or one that it kept from an earlier start (no read yet).</summary>
    private static StoreState State(MobileSnapshot fleet, bool fresh = true, HubRole role = HubRole.Owner, string? open = null, bool front = true) =>
        new() { Hub = Hub, Role = role, Fleet = fleet, LastRead = fresh ? Now : null, SnapshotAt = Now.AddHours(-20), Clock = Now,
                OpenChat = open, Front = front };

    private const string Servers =
        "{\"db\": \"db-1\", \"time\": 1763700100, \"servers\": [" +
        "{\"name\": \"worker-1\", \"hub\": true, \"joined\": true, \"agents\": [], \"available\": false, \"why\": []}, " +
        "{\"name\": \"worker-2\", \"hub\": false, \"joined\": true, \"agents\": [\"juno\"], \"available\": false, \"why\": []}, " +
        "{\"name\": \"worker-3\", \"hub\": false, \"joined\": true, \"agents\": [\"iris\"], \"available\": false, \"why\": []}]}";

    /// <summary>One machine of the list: its provider signed in or out, a stale report, a sign-in that goes on, and its newest
    /// check with its result.</summary>
    private static string Machine(string agent, string machine, bool signedIn, bool stale = false, string? login = null,
                                  string? check = null, string? verify = null) =>
        $"{{\"agent\": \"{agent}\", \"machine\": \"{machine}\", \"role\": \"{(agent == "juno" ? "manager" : "worker")}\", " +
        "\"update\": {\"state\": \"current\"}, \"security\": {}, \"os\": {}, \"reported_at\": 1763700090, " +
        $"\"stale\": {(stale ? "true" : "false")}, \"settings_pending\": false, \"revision\": \"{new string('a', 40)}\", " +
        $"\"runtime\": {{\"name\": \"claude\", \"signed_in\": {(signedIn ? "true" : "false")}}}" + (login is null ? "" : ", \"login\": " + login) +
        (check is null ? "" : ", \"check\": " + check) + (verify is null ? "" : ", \"verify\": " + verify) + "}";

    private static string Machines(params string[] machines) =>
        $"{{\"db\": \"db-1\", \"desired_revision\": \"{new string('a', 40)}\", \"machines\": [" + string.Join(", ", machines) + "]}";

    /// <summary>A completed check of the machine, and its result that passes.</summary>
    private static string Check(long id) =>
        $"{{\"id\": {id}, \"state\": \"completed\", \"requested_at\": 1763700095, \"completed_at\": 1763700098}}";

    private static string Passed(long check) =>
        $"{{\"check\": {check}, \"checked_at\": 1763700098, \"revision\": \"{new string('a', 40)}\", \"holds\": true, \"items\": [" +
        "{\"kind\": \"service\", \"ref\": \"fleet_service\", \"state\": \"ok\", \"detail\": \"\", \"required\": true}]}";

    /// <summary>The result of a check that did not pass: a login that the vault does not have.</summary>
    private static string Failed(long check) =>
        $"{{\"check\": {check}, \"checked_at\": 1763700098, \"revision\": \"{new string('a', 40)}\", \"holds\": true, \"items\": [" +
        "{\"kind\": \"login\", \"ref\": \"shop_login\", \"state\": \"missing\", \"detail\": \"The vault has no such login.\", \"required\": true}]}";

    /// <summary>The servers, with the install of Iris on worker-3 as that server's newest job.</summary>
    private static string ServersWithJob(string job) => Servers[..^3] + ", \"job\": " + job + "}]}";

    /// <summary>The sign-in's model over the stand-in hub, with the owner's store as a state that a test sets, and a pause of
    /// its reads that ends only when the test lets it (<see cref="Go"/>), or when the reads stop.</summary>
    private sealed class Rig
    {
        public SetupHub Calls { get; } = new() { Servers = AgentSignInTests.Servers };
        public StoreState State { get; set; }
        public AgentSignIn SignIn { get; }
        private readonly List<TimeSpan> pauses = [];
        private readonly List<TaskCompletionSource> waiting = [];
        private int changes;

        /// <param name="refresh">The owner's store reads the hub again (the setup asks it after an activation).</param>
        public Rig(StoreState state, Func<Rig, Task>? refresh = null)
        {
            State = state;
            SignIn = new AgentSignIn(new AgentSignInSettings
            {
                Calls = Calls,
                State = () => State,
                Choices = new MemoryChoices(),
                Refresh = refresh is null ? null : () => refresh(this),
                Now = () => Now,
                Pause = (span, cancel) =>
                {
                    var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                    lock (pauses)
                    {
                        pauses.Add(span);
                        waiting.Add(done);
                    }
                    cancel.Register(() =>
                    {
                        lock (pauses) waiting.Remove(done);
                        done.TrySetCanceled(cancel);
                    });
                    return done.Task;
                },
            });
            SignIn.Changed += (_, _) => Interlocked.Increment(ref changes);
        }

        public int Changes => Volatile.Read(ref changes);
        public List<TimeSpan> Pauses { get { lock (pauses) return pauses.ToList(); } }

        /// <summary>The store's state goes to the sign-in, as each change of the store does.</summary>
        public void Note(StoreState state)
        {
            State = state;
            SignIn.Note(state);
        }

        /// <summary>Waits until the reads paused <paramref name="count"/> times in all: each pause comes after one look.</summary>
        public async Task Paused(int count)
        {
            var until = DateTime.UtcNow.AddSeconds(10);
            while (Pauses.Count < count)
            {
                if (DateTime.UtcNow > until) Assert.Fail($"the reads paused {Pauses.Count} times, not {count}");
                await Task.Delay(5);
            }
        }

        /// <summary>The oldest pause that still waits ends, and its next look comes; a pause that its reads ended is none.</summary>
        public void Go()
        {
            TaskCompletionSource? first;
            lock (pauses)
            {
                first = waiting.FirstOrDefault();
                if (first is not null) waiting.Remove(first);
            }
            first?.TrySetResult();
        }
    }

    /// <summary>**An active agent whose machine reports it signed out shows its sign-in; one whose machine reports it signed
    /// in, or whose report is stale or missing, shows its chat** (the plan's first test). Its provider's page has the card of
    /// its own provider only: a switch of a running agent's provider is wave C's, and no page shows a control that does
    /// nothing. The bugs: a stale reading that takes the page from a friend who is signed in; a page that never comes for an
    /// agent that cannot answer; the other provider's card on that page.</summary>
    [TestMethod]
    public async Task An_active_agent_that_its_machine_reports_signed_out_shows_its_sign_in_and_any_other_its_chat()
    {
        foreach (var (machines, shows, why) in new[]
        {
            (Machines(Machine("iris", "worker-3", signedIn: false)), true, "signed out"),
            (Machines(Machine("iris", "worker-3", signedIn: true)), false, "signed in"),
            (Machines(Machine("iris", "worker-3", signedIn: false, stale: true)), false, "a stale report"),
            (Machines(), false, "no report of its machine"),
        })
        {
            var rig = new Rig(State(Fleet(), open: "iris"));
            rig.Calls.Machines = machines;
            rig.Note(rig.State);
            await rig.Paused(1);
            Assert.AreEqual(2, rig.Calls.Reads, why + ": one read of the servers and one of the machines when its chat opens");
            Assert.AreEqual(shows ? 1 : 0, rig.Changes, why + ": the window is called only when its chat's place changes");
            var setup = rig.SignIn.Of(rig.State, "iris", Now);
            Assert.AreEqual(shows, setup is not null, why);
            if (setup is null) continue;
            Assert.AreSame(setup, rig.SignIn.Of(rig.State, "iris", Now), "one sign-in while it shows");
            await setup.StepAsync();
            var screen = ManagerSetupScreens.Of(setup.View);
            Assert.AreEqual(("provider", SetupScreens.AiTitle(setup.View.Label)), (screen.Name, screen.Title));
            CollectionAssert.AreEqual(new[] { "agent-setup-provider-claude" }, screen.Controls.Select(c => c.Id).ToArray(), "its own provider's card alone");
            Assert.IsFalse(setup.View.Shows || screen.Progress is not null, "in place of its chat, with no steps of the manager's first setup");
        }
    }

    /// <summary>**The manager's warning of kind <c>signed_out</c> opens its sign-in, and each other kind keeps its chat** (checks
    /// 2 and 3): the daily reading gives it, and the manager's chat makes no read of its own. The bugs: the page opens for a
    /// manager that only hit its usage limit, whose session is silent, stopped, or switches to another provider; a read of
    /// the machines at each 30 seconds that the manager's chat is open.</summary>
    [TestMethod]
    public async Task The_managers_warning_signed_out_opens_its_sign_in_and_each_other_kind_keeps_its_chat()
    {
        foreach (var kind in new[] { "silent", "limited", "screen", "down", "switching", "switch_stalled" })
            Assert.IsNull(new Rig(State(Fleet(kind))).SignIn.Of(State(Fleet(kind)), "juno", Now), kind);
        var rig = new Rig(State(Fleet(), open: "juno"));
        Assert.IsNull(rig.SignIn.Of(rig.State, "juno", Now), "no warning");
        rig.Note(State(Fleet(AgentSignIn.SignedOut), open: "juno"));
        await rig.Paused(1);
        var setup = rig.SignIn.Of(rig.State, "juno", Now);
        Assert.IsNotNull(setup, "signed_out");
        Assert.IsNull(rig.SignIn.Of(rig.State, "iris", Now), "the manager's warning is the manager's alone");
        Assert.AreEqual(0, rig.Calls.Reads, "the manager's chat reads nothing of its own");
    }

    /// <summary>**A reading that the store kept from an earlier start keeps the chat; the first current reading opens the
    /// sign-in** (check 3): the store keeps its last reading between two starts (its <c>snapshot.json</c>, with no read of
    /// this start yet, <see cref="StoreState.IsFresh"/> false), so a <c>signed_out</c> of yesterday would open the page at a
    /// start with no hub. The bug: the page opens at a start with no hub, on a word that may be over.</summary>
    [TestMethod]
    public void A_reading_kept_from_an_earlier_start_keeps_the_chat_and_a_current_one_opens_the_sign_in()
    {
        var kept = State(Fleet(AgentSignIn.SignedOut), fresh: false);
        var signIn = new Rig(kept).SignIn;
        Assert.IsNull(signIn.Of(kept, "juno", Now), "the kept reading of an earlier start");
        Assert.IsNull(signIn.Of(kept with { LastRead = Now.AddMinutes(-5) }, "juno", Now), "a reading that is no longer current");
        Assert.IsNotNull(signIn.Of(kept with { LastRead = Now }, "juno", Now), "a current reading");
    }

    /// <summary>**The sign-in goes when its own reading says signed in, with the warning still there, and the same warning
    /// does not open it again; a new episode does** (the plan's test, and the area's default of a latch for each warning
    /// episode): the hub ends its warning a little after the machine's report. The bugs: the owner stays on a finished
    /// sign-in; the chat and the sign-in change places at each reading while the old warning stands; a later sign-out of
    /// the same manager that no page shows.</summary>
    [TestMethod]
    public async Task The_sign_in_goes_when_its_reading_says_signed_in_and_the_same_warning_does_not_open_it_again()
    {
        var state = State(Fleet(AgentSignIn.SignedOut, since: 1763699000));
        var rig = new Rig(state);
        rig.Calls.Machines = Machines(Machine("juno", "worker-2", signedIn: false));
        var setup = rig.SignIn.Of(state, "juno", Now)!;
        await setup.StepAsync();
        Assert.AreEqual("provider", ManagerSetupScreens.Of(setup.View).Name);
        Assert.IsFalse(setup.View.Ended);
        // A reading that is not current: the page stays as it is while it shows (its loop runs), and a page that does not
        // show now does not open again on it (the readers of U6a: it could be a page that the agent left since).
        using (var shows = new CancellationTokenSource())
        {
            var loop = setup.RunAsync(shows.Token);
            await rig.Paused(1);
            Assert.IsTrue(setup.Runs);
            Assert.AreSame(setup, rig.SignIn.Of(state with { LastRead = null }, "juno", Now), "its page shows");
            shows.Cancel();
            await loop;
        }
        Assert.IsNull(rig.SignIn.Of(state with { LastRead = null }, "juno", Now), "its page left: the chat, on an old reading");
        Assert.AreSame(setup, rig.SignIn.Of(state, "juno", Now), "a current reading: the same sign-in again");

        rig.Calls.Machines = Machines(Machine("juno", "worker-2", signedIn: true));
        await setup.StepAsync();
        Assert.IsTrue(setup.View.Ended, "signed in: its chat");
        Assert.IsNull(rig.SignIn.Of(state, "juno", Now), "the warning still says signed_out, of the same episode");
        Assert.IsNull(rig.SignIn.Of(state, "juno", Now), "and again");

        var again = rig.SignIn.Of(State(Fleet(AgentSignIn.SignedOut, since: 1763700050)), "juno", Now);
        Assert.IsNotNull(again, "a new episode of the warning");
        Assert.AreNotSame(setup, again);
        CollectionAssert.AreEqual(Array.Empty<string>(), rig.Calls.Routes, "no write");
    }

    /// <summary>**No sign-in code starts before the owner's own press** (the Mac's <c>provider</c> page: a code dies in 15
    /// minutes, and that is how the installs of his first agents stopped), and the press asks for the sign-in of the
    /// agent's own provider only. The bugs: a sign-in that starts when the page opens, and whose code is dead when the owner
    /// comes; a press on another provider that changes the provider of a running manager.</summary>
    [TestMethod]
    public async Task No_sign_in_code_starts_before_the_owners_own_press()
    {
        var state = State(Fleet(AgentSignIn.SignedOut));
        var rig = new Rig(state);
        rig.Calls.Machines = Machines(Machine("juno", "worker-2", signedIn: false));
        var setup = rig.SignIn.Of(state, "juno", Now)!;
        setup.Visit();
        await setup.StepAsync();
        await setup.StepAsync();
        Assert.IsNull(setup.TakeOpening());
        CollectionAssert.AreEqual(Array.Empty<string>(), rig.Calls.Routes, "nothing before his press");

        await setup.ChooseAsync("codex");
        CollectionAssert.AreEqual(Array.Empty<string>(), rig.Calls.Routes, "no card of the other provider, and no switch");
        await setup.ChooseAsync("claude");
        CollectionAssert.AreEqual(new[] { "{\"runtime\":\"claude\",\"replace\":false}" }, rig.Calls.PostsTo("ui/machines/juno/signin"));
        CollectionAssert.AreEqual(new[] { "ui/machines/juno/signin" }, rig.Calls.Routes);
    }

    /// <summary>**The sign-in checks, activates and places nothing** (the plan's "without Activate" and "must not change the
    /// provider of an agent that runs"): an agent that a reading shows not active, or on no server, ends the sign-in, and a
    /// press then sends nothing. The bugs: a sign-in page that checks and activates an agent that the owner deactivated
    /// meanwhile; a press that gives a running manager the hub's own server and another provider.</summary>
    [TestMethod]
    public async Task The_sign_in_checks_activates_and_places_nothing()
    {
        var rig = new Rig(State(Fleet(), open: "iris"));
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: false));
        rig.Note(rig.State);
        await rig.Paused(1);
        var setup = rig.SignIn.Of(rig.State, "iris", Now)!;
        await setup.StepAsync();
        rig.State = State(Fleet(irisActive: false), open: "iris");
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true));
        await setup.StepAsync();
        await setup.StepAsync();
        Assert.IsTrue(setup.View.Ended, "not active: its chat, as before the sign-in");
        CollectionAssert.AreEqual(Array.Empty<string>(), rig.Calls.Routes, "no check and no activation");

        // The manager on no server in a fleet of "1 server" whose hub's server takes it: a press would move it there.
        string[] shape = [.. Features, FleetShapeHub.Kept, FleetShapeHub.Later];
        var manager = new Rig(State(Fleet(AgentSignIn.SignedOut, features: shape)));
        manager.Calls.Machines = Machines(Machine("juno", "worker-2", signedIn: false));
        manager.Calls.Servers = SetupHub.SharedHub(available: true);
        var sign = manager.SignIn.Of(manager.State, "juno", Now)!;
        await sign.StepAsync();
        Assert.IsTrue(sign.View.Ended, "on no server: not its sign-in");
        await sign.ChooseAsync("codex");
        CollectionAssert.AreEqual(Array.Empty<string>(), manager.Calls.Routes, "no move and no provider");
    }

    /// <summary>**A hub without one of the setup's features keeps the chat** (<see cref="AgentSetupFlow.Features"/>), and reads
    /// nothing for it. The bug: a page whose sign-in the hub cannot start.</summary>
    [TestMethod]
    public async Task A_hub_without_machine_signin_keeps_the_chat()
    {
        string[] old = ["servers", "machines", "agent_setup"];
        var rig = new Rig(State(Fleet(AgentSignIn.SignedOut, features: old), open: "iris"));
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: false));
        rig.Note(rig.State);
        await rig.Paused(1);
        Assert.IsNull(rig.SignIn.Of(rig.State, "juno", Now));
        Assert.IsNull(rig.SignIn.Of(rig.State, "iris", Now));
        Assert.AreEqual(0, rig.Calls.Reads);
    }

    /// <summary>**A PC that is a device, and not the owner's computer, keeps the chat and makes no owner read** (check 2): it
    /// has no owner's key for the reads, and the page would show words that it cannot act on.</summary>
    [TestMethod]
    public async Task A_PC_that_is_a_device_keeps_the_chat_and_makes_no_owner_read()
    {
        var rig = new Rig(State(Fleet(AgentSignIn.SignedOut), role: HubRole.Device, open: "iris"));
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: false));
        rig.Note(rig.State);
        await rig.Paused(1);
        Assert.IsNull(rig.SignIn.Of(rig.State, "juno", Now));
        Assert.IsNull(rig.SignIn.Of(rig.State, "iris", Now));
        Assert.AreEqual(0, rig.Calls.Reads);
    }

    /// <summary>**Another agent's reads run only while its chat is open in front**: one when its chat opens or the window comes
    /// to the front, then one each 30 seconds; none behind, none for the manager's chat or another page, and none while the
    /// store's reading is not current (the next look then comes in 2 seconds). The bug: a hidden window that reads each 30
    /// seconds for ever, or the reads of a chat that closed.</summary>
    [TestMethod]
    public async Task Another_agents_reads_run_only_while_its_chat_is_open_in_front()
    {
        var rig = new Rig(State(Fleet(), open: "iris"));
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true));
        rig.Note(rig.State);
        await rig.Paused(1);
        Assert.AreEqual(2, rig.Calls.Reads, "its chat opened");
        rig.Note(rig.State);
        rig.Go();
        await rig.Paused(2);
        Assert.AreEqual(4, rig.Calls.Reads, "30 seconds later; the same chat again starts no read");
        CollectionAssert.AreEqual(new[] { AgentSignIn.Every, AgentSignIn.Every }, rig.Pauses);

        // Behind, as the app goes there: the store raises no change for its place in front alone, so no Note comes, and
        // the read of the next turn finds the window behind (the readers of U6a).
        rig.State = State(Fleet(), open: "iris", front: false);
        rig.Go();
        await rig.Paused(3);
        Assert.AreEqual(4, rig.Calls.Reads, "behind: no read");
        rig.Note(rig.State);
        rig.Go();
        await Task.Delay(100);
        Assert.AreEqual((4, 3), (rig.Calls.Reads, rig.Pauses.Count), "a change of the store behind ends the reads, with no pause that ends in one");
        // In front again (StoreSource.SetFront gives it to Note, WindowRulesTests): the read goes at once, with no pause
        // that ends first.
        rig.Note(State(Fleet(), open: "iris"));
        await rig.Paused(4);
        Assert.AreEqual(6, rig.Calls.Reads, "in front again: at once");

        rig.Note(State(Fleet(), open: "juno"));
        await rig.Paused(5);
        rig.Note(State(Fleet(), open: null));
        rig.Go();
        await Task.Delay(100);
        Assert.AreEqual((6, 5), (rig.Calls.Reads, rig.Pauses.Count), "the manager's chat and another page: no read");

        rig.Note(State(Fleet(), fresh: false, open: "iris"));
        await rig.Paused(6);
        Assert.AreEqual((6, AgentSignIn.NotCurrent), (rig.Calls.Reads, rig.Pauses[^1]), "no current reading: no read, and a look again soon");
    }

    /// <summary>**A minimized window makes no read of a sign-in's page** (the readers of U6a, 29 November 2026: a minimize
    /// does not unload the page, and the store's wait keeps its reading current behind; <see
    /// cref="ManagerSetupSettings.InFront"/>). The bug: a signed-out manager's page that reads the hub's servers and
    /// machines every 5 seconds, 2 during a sign-in, for days behind.</summary>
    [TestMethod]
    public async Task A_minimized_window_makes_no_read_of_a_sign_in_page()
    {
        var rig = new Rig(State(Fleet(AgentSignIn.SignedOut)));
        rig.Calls.Machines = Machines(Machine("juno", "worker-2", signedIn: false));
        var setup = rig.SignIn.Of(rig.State, "juno", Now)!;
        rig.State = rig.State with { Front = false };
        await setup.StepAsync();
        Assert.AreEqual(0, rig.Calls.Reads, "behind, with a current reading: no read");
        rig.State = rig.State with { Front = true };
        await setup.StepAsync();
        Assert.AreEqual(2, rig.Calls.Reads, "in front: its read");
    }

    /// <summary>**The manager's first setup reads nothing behind either** (piece U3's page, with the same rule <see
    /// cref="ManagerSetupSettings.InFront"/>, which <c>StoreSource.ManagerSetup</c> gives it; <c>WindowRulesTests</c> holds
    /// that the window's store gives it). The bug: the same reads every 2 or 5 seconds behind, during the first run's
    /// install and sign-in.</summary>
    [TestMethod]
    public async Task The_managers_first_setup_reads_nothing_behind()
    {
        var state = State(Fleet());
        var calls = new SetupHub();
        var setup = new ManagerSetup(new ManagerSetupSettings
        {
            Calls = calls, Fleet = () => state.Fleet, Choices = new MemoryChoices(), Fresh = ManagerSetupSettings.InFront(() => state, () => Now),
        }, new ManagerSetupMark(Hub, "db-1", "juno"));
        state = state with { Front = false };
        await setup.StepAsync();
        Assert.AreEqual(0, calls.Reads, "behind");
        state = state with { Front = true };
        await setup.StepAsync();
        Assert.IsGreaterThan(0, calls.Reads, "in front");
    }

    /// <summary>**What the reads of a chat said goes when that chat closes** (the readers of U6a): its next opening reads
    /// again. The bug: Iris's chat closes, she is signed in again from the Mac, and her chat opens on a reading of before,
    /// which shows her old sign-in.</summary>
    [TestMethod]
    public async Task What_the_reads_of_a_chat_said_goes_when_the_chat_closes()
    {
        var rig = new Rig(State(Fleet(), open: "iris"));
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: false));
        rig.Note(rig.State);
        await rig.Paused(1);
        Assert.AreEqual(1, rig.Changes, "signed out");
        rig.Note(State(Fleet(), open: null));
        Assert.IsNull(rig.SignIn.Of(State(Fleet(), open: "iris"), "iris", Now), "its chat closed: no reading of it is left");
    }

    /// <summary>**A sign-in takes no press before the read of its new visit** (the readers of U6a; the Mac's
    /// <c>readingsCurrent</c>): the page of an earlier visit can be one that the agent left since. The bug: the owner
    /// presses the card of the old provider's page of an agent that another computer signed in meanwhile, and the PC asks
    /// its machine for a sign-in that it does not need.</summary>
    [TestMethod]
    public async Task A_sign_in_takes_no_press_before_the_read_of_its_new_visit()
    {
        var rig = new Rig(State(Fleet(AgentSignIn.SignedOut)));
        rig.Calls.Machines = Machines(Machine("juno", "worker-2", signedIn: false));
        var setup = rig.SignIn.Of(rig.State, "juno", Now)!;
        setup.Visit();
        await setup.StepAsync();
        Assert.AreEqual("provider", ManagerSetupScreens.Of(setup.View).Name);
        setup.Visit();
        rig.Calls.Machines = Machines(Machine("juno", "worker-2", signedIn: true));
        Assert.IsFalse(setup.View.Answered, "a new visit waits for its own read");
        await setup.ChooseAsync("claude");
        CollectionAssert.AreEqual(Array.Empty<string>(), rig.Calls.Routes, "no sign-in on the page of an older visit");
    }

    /// <summary>**A read that answers after its chat closed keeps nothing** (the readers of U6a, 29 November 2026): the
    /// chat closes while its read is on its way, and the answer must not put back the reading that the close took away.
    /// The bug: a reading of a chat that closed comes back, and its next opening shows a page of before, with no read.</summary>
    [TestMethod]
    public async Task A_read_that_answers_after_its_chat_closed_keeps_nothing()
    {
        var rig = new Rig(State(Fleet(), open: "iris"));
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: false));
        var closed = 0;
        // The chat closes while the machines' read is on its way (the store's change of the window's page).
        rig.Calls.Throws = route =>
        {
            if (route == "ui/machines" && Interlocked.Exchange(ref closed, 1) == 0) rig.Note(State(Fleet(), open: null));
            return null;
        };
        rig.Note(rig.State);
        await rig.Paused(1);
        Assert.AreEqual((2, 0), (rig.Calls.Reads, rig.Changes), "its read answered, and the window is not called");
        Assert.IsNull(rig.SignIn.Of(State(Fleet(), open: "iris"), "iris", Now), "no reading of the closed chat");
    }

    // ---------------------------------------------------------------- piece U5c: an agent that is not active

    /// <summary>**An agent that is not active shows its whole setup in place of its chat, from the daily reading alone**
    /// (piece U5c; the Mac's <c>AgentSetupFlow.shows</c> with <c>active</c> false): a team card added it, and its install
    /// on its server is its first page; nothing reads the machines for it before the page shows. The bugs: a team card's
    /// agent whose chat stands empty while its server installs it, with no way to its sign-in (proof B's second agent);
    /// a read of the machines every 30 seconds for an agent whose reading says it already.</summary>
    [TestMethod]
    public async Task An_agent_that_is_not_active_shows_its_whole_setup_from_the_daily_reading_alone()
    {
        var rig = new Rig(State(Fleet(irisActive: false), open: "iris"));
        rig.Note(rig.State);
        await rig.Paused(1);
        Assert.AreEqual((0, 0), (rig.Calls.Reads, rig.Changes), "no read of its own");
        var setup = rig.SignIn.Of(rig.State, "iris", Now);
        Assert.IsNotNull(setup, "its setup in place of its chat");
        rig.Calls.Servers = ServersWithJob("{\"id\": 9, \"kind\": \"install\", \"state\": \"running\", \"created\": 1763700000, " +
                                           "\"updated\": 1763700090, \"agent\": \"iris\", \"runtime\": \"claude\", \"step\": \"checkout\"}");
        await setup.StepAsync();
        var screen = ManagerSetupScreens.Of(setup.View);
        Assert.AreEqual(("installing", "Installing Claude Code on worker-3"), (screen.Name, screen.Title));
        Assert.IsFalse(setup.View.Shows || setup.View.FirstSetup, "in place of its chat, with the pane: not the manager's first setup");
    }

    /// <summary>**An agent that a team card added is checked and activated by itself once its machine is signed in; then its
    /// chat comes, and its setup does not open again** (L4b's <c>ForAgent</c> in the window; the owner, 26 October 2026: "it
    /// should just activate it"). The bugs: the sign-in's form of U6a for an agent that is not active, which activates
    /// nothing, so a team card's agent never runs; a setup that opens again after its end.</summary>
    [TestMethod]
    public async Task An_agent_that_is_not_active_is_activated_by_itself_then_its_chat_comes_and_its_setup_does_not_open_again()
    {
        var rig = new Rig(State(Fleet(irisActive: false), open: "iris"), refresh: r =>
        {
            r.State = State(Fleet(irisActive: r.Calls.PostsTo("ui/team/agents/iris").Count > 0), open: "iris");
            return Task.CompletedTask;
        });
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true));
        var setup = rig.SignIn.Of(rig.State, "iris", Now)!;
        await setup.StepAsync();
        CollectionAssert.AreEqual(new[] { "{\"agent\":\"iris\",\"note\":\"\"}" }, rig.Calls.PostsTo("ui/machines/iris/check"), "its check, by itself");
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true, check: Check(4), verify: Passed(4)));
        await setup.StepAsync();
        Assert.AreEqual(1, rig.Calls.PostsTo("ui/team/agents/iris").Count, "its activation, by itself, once");
        await setup.StepAsync();
        Assert.IsTrue(setup.View.Ended, "active and signed in: its chat");
        Assert.IsNull(rig.SignIn.Of(rig.State, "iris", Now), "its setup does not open again");
        CollectionAssert.AreEqual(new[] { "ui/machines/iris/check", "ui/team/agents/iris" }, rig.Calls.Routes, "no other write");
    }

    /// <summary>**A deactivated agent whose machine is not signed in opens on its provider's page, and no sign-in code starts
    /// before the owner's own press** (the Windows coordinator's test of 29 November 2026; the Mac's <c>provider</c> page: a
    /// code dies in 15 minutes). The bug: a page that starts the sign-in of an agent that the owner deactivated as soon as
    /// it opens, whose code is dead when he comes to it.</summary>
    [TestMethod]
    public async Task A_deactivated_agent_that_is_signed_out_opens_on_its_provider_page_and_no_code_starts_before_his_press()
    {
        var rig = new Rig(State(Fleet(irisActive: false)));
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: false));
        var setup = rig.SignIn.Of(rig.State, "iris", Now)!;
        setup.Visit();
        await setup.StepAsync();
        await setup.StepAsync();
        var screen = ManagerSetupScreens.Of(setup.View);
        Assert.AreEqual("provider", screen.Name);
        CollectionAssert.AreEqual(new[] { "agent-setup-provider-claude" }, screen.Controls.Select(c => c.Id).ToArray(), "its own provider's card");
        Assert.IsNull(setup.TakeOpening());
        CollectionAssert.AreEqual(Array.Empty<string>(), rig.Calls.Routes, "nothing before his press");
        await setup.ChooseAsync("claude");
        CollectionAssert.AreEqual(new[] { "ui/machines/iris/signin" }, rig.Calls.Routes, "his press asks for the sign-in");
        // A new visit, after another computer signed it in: no press on the page of the visit before.
        setup.Visit();
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true));
        await setup.ChooseAsync("claude");
        CollectionAssert.AreEqual(new[] { "ui/machines/iris/signin" }, rig.Calls.Routes, "no second sign-in before this visit's read");
    }

    /// <summary>**An agent that is not active keeps its chat on a PC that is a device, on a reading that is not current, and on
    /// a hub without the setup's features** (as the sign-in of U6a). The bugs: a page that a device cannot act on; the
    /// setup of a reading of an earlier start, at a start with no hub.</summary>
    [TestMethod]
    public void An_agent_that_is_not_active_keeps_its_chat_on_a_device_an_old_reading_or_an_older_hub()
    {
        string[] old = ["servers", "machines", "agent_setup"];
        Assert.IsNull(new Rig(State(Fleet())).SignIn.Of(State(Fleet(irisActive: false), role: HubRole.Device), "iris", Now), "a device");
        Assert.IsNull(new Rig(State(Fleet())).SignIn.Of(State(Fleet(irisActive: false), fresh: false), "iris", Now), "a kept reading");
        Assert.IsNull(new Rig(State(Fleet())).SignIn.Of(State(Fleet(irisActive: false, features: old)), "iris", Now), "an older hub");
        Assert.IsNotNull(new Rig(State(Fleet())).SignIn.Of(State(Fleet(irisActive: false)), "iris", Now), "a current reading");
    }

    /// <summary>**An inactive agent of OpenCode or Grok Build has its setup in place of its chat, on a hub with accounts with
    /// a kind** (PC piece U5f; the Mac's <c>AgentSetupFlow.shows</c> with <c>modelProvider</c>): no sign-in, so the gate of
    /// the sign-in's providers is not its gate; an active one has no setup, and a hub without <c>model_accounts</c> has no
    /// such agent. The bug that this catches: the known hole of U5c, an agent on a key that stays in setup behind its chat,
    /// which no page of the PC can check or activate.</summary>
    [TestMethod]
    public void An_inactive_agent_of_an_accounts_program_has_its_setup_where_the_hub_has_model_accounts()
    {
        MobileSnapshot OnOpenCode(bool active, IReadOnlyList<string> features)
        {
            var fleet = Fleet(irisActive: active, features: features);
            return fleet with { Agents = fleet.Agents.Select(a => a.Name == "iris" ? a with { Runtime = "opencode" } : a).ToList() };
        }
        string[] accounts = [.. Features, "model_accounts"];
        Assert.IsNotNull(new Rig(State(Fleet())).SignIn.Of(State(OnOpenCode(false, accounts)), "iris", Now), "its setup");
        Assert.IsNull(new Rig(State(Fleet())).SignIn.Of(State(OnOpenCode(false, Features)), "iris", Now), "a hub without model accounts");
        Assert.IsNull(new Rig(State(Fleet())).SignIn.Of(State(OnOpenCode(true, accounts)), "iris", Now), "active: no sign-in to show");
    }

    /// <summary>**Try again over a stopped activation runs the check and the activation again** (the Mac's "Activate
    /// &lt;Agent&gt;" with one orange line over Try again; <see cref="ManagerSetup.PressAsync"/>, which the window's button
    /// calls by its id). The bug, which the window had before piece U5c: Try again went to the provider's card, which asks
    /// nothing of an agent that is signed in, so the button did nothing and the agent stayed inactive.</summary>
    [TestMethod]
    public async Task Try_again_over_a_stopped_activation_runs_the_check_again()
    {
        var rig = new Rig(State(Fleet(irisActive: false)));
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true, check: Check(4), verify: Failed(4)));
        var setup = rig.SignIn.Of(rig.State, "iris", Now)!;
        await setup.StepAsync();
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true, check: Check(5), verify: Failed(5)));
        await setup.StepAsync();
        var screen = ManagerSetupScreens.Of(setup.View);
        Assert.AreEqual(("activate", "Shop Login: The vault has no such login."), (screen.Name, screen.Warning));
        var again = screen.Controls.Single();
        Assert.AreEqual("agent-setup-again", again.Id);
        Assert.AreEqual(1, rig.Calls.PostsTo("ui/machines/iris/check").Count, "one check, and none again before his press");
        await setup.PressAsync(again.Id);
        Assert.AreEqual(2, rig.Calls.PostsTo("ui/machines/iris/check").Count, "his press: the check again");
        Assert.AreEqual(0, rig.Calls.PostsTo("ui/machines/iris/signin").Count, "no sign-in");
    }

    /// <summary>**The check and the activation go by themselves only while the owner's store can send a write** (the Mac's
    /// <c>guard store.canWrite</c> of <c>follow</c>; the readers of U5c, 30 November 2026): with a write on its way, a
    /// request in the outbox or a store that cannot keep its files, the page waits under "Setting up", and they go once the
    /// store can write. The bug: opening a deactivated agent that is signed in sends its check and its activation at once,
    /// beside a write that waits, where the Mac waits.</summary>
    [TestMethod]
    public async Task The_check_and_the_activation_wait_while_the_store_cannot_write()
    {
        var rig = new Rig(State(Fleet(irisActive: false)) with { Sending = true });
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true));
        var setup = rig.SignIn.Of(rig.State, "iris", Now)!;
        await setup.StepAsync();
        Assert.AreEqual(("settingUp", 0), (ManagerSetupScreens.Of(setup.View).Name, rig.Calls.Routes.Count), "a write on its way: no check");
        rig.State = rig.State with { Sending = false };
        await setup.StepAsync();
        CollectionAssert.AreEqual(new[] { "ui/machines/iris/check" }, rig.Calls.Routes, "the store can write: its check");
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true, check: Check(4), verify: Passed(4)));
        rig.State = rig.State with { StorageError = "The disk is full." };
        await setup.StepAsync();
        Assert.AreEqual(1, rig.Calls.Routes.Count, "a store that cannot keep its files: no activation");
        rig.State = rig.State with { StorageError = null };
        await setup.StepAsync();
        CollectionAssert.AreEqual(new[] { "ui/machines/iris/check", "ui/team/agents/iris" }, rig.Calls.Routes, "then its activation");
    }

    /// <summary>**The owner's store reads the whole hub again only while the page waits for an agent that signs in again or
    /// gets its first server** (the Mac's <c>poll</c>: <c>signingInAgain || placing</c>; the readers of U5c): an agent that
    /// is not active waits for its check under "Setting up", and its own reads show it. The bug: a full GET /ui/mobile at
    /// each turn of 2 seconds for as long as a check runs.</summary>
    [TestMethod]
    public async Task The_whole_hub_is_read_again_only_for_an_agent_that_signs_in_again()
    {
        var refreshes = 0;
        var rig = new Rig(State(Fleet(irisActive: false)), refresh: _ => { Interlocked.Increment(ref refreshes); return Task.CompletedTask; });
        rig.Calls.Machines = Machines(Machine("iris", "worker-3", signedIn: true,
                                              check: "{\"id\": 4, \"state\": \"requested\", \"requested_at\": 1763700095}"));
        var setup = rig.SignIn.Of(rig.State, "iris", Now)!;
        for (var turn = 0; turn < 3; turn++) await setup.StepAsync();
        Assert.AreEqual(("settingUp", 0), (ManagerSetupScreens.Of(setup.View).Name, refreshes), "its check runs: no full read");
        var signIn = new Rig(State(Fleet(AgentSignIn.SignedOut)), refresh: _ => { Interlocked.Increment(ref refreshes); return Task.CompletedTask; });
        signIn.Calls.Machines = Machines(Machine("juno", "worker-2", signedIn: false));
        var again = signIn.SignIn.Of(signIn.State, "juno", Now)!;
        await again.StepAsync();
        signIn.Calls.Machines = Machines(Machine("juno", "worker-2", signedIn: true));
        signIn.State = State(Fleet());
        await again.StepAsync();
        Assert.AreEqual(1, refreshes, "signed in again: the read that ends its page");
    }
}
