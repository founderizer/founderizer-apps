using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Setup.Agents;
using Founderizer.Setup.FirstRun;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Setup.Tests;

/// <summary>**The setup of an agent on a key or a model server** (PC piece U5f; the Mac's <c>AgentSetupFlow</c> with
/// <c>modelProvider</c>, and <c>AgentSetupWizard</c>'s <c>accountPage</c>, <c>installStopped</c>, <c>installAgain</c> and
/// <c>grantAgain</c>; the owner's picture 8, "Yes, as shown"): its install, then "Setting up" while it is checked and
/// activated, with no sign-in and no provider page; and Try again of a stop, over stand-ins of the hub's owner routes.</summary>
[TestClass]
public sealed class AccountSetupTests
{
    private static readonly Uri Hub = new("http://100.64.0.9:8765/");
    private static readonly string[] Features = ["servers", "machines", "machine_signin", "agent_setup", "manager_server", ModelProviders.Feature];
    private const string KeyReference = "bws://00000003-0000-4000-8000-000000000003", OtherReference = "bws://00000004-0000-4000-8000-000000000004";

    /// <summary>The manager, and Iris, a worker on a key of Gemini that a team card added: OpenCode runs her.</summary>
    private static MobileSnapshot Fleet(bool irisActive, string runtime = "opencode") =>
        new(1, "db-1", 1763700100, [new MobileAgent("juno", "manager", "claude", 0, [], Active: true, Alive: "manager"),
                                    new MobileAgent("iris", "worker", runtime, 0, [], Active: irisActive)],
            [], [], [], [], [], UiFeatures: Features);

    private const string Lines = "[{\"agent\": \"juno\", \"role\": \"manager\"}, {\"agent\": \"iris\", \"role\": \"ROLE\", \"reports_to\": \"juno\", \"account\": \"iris-gemini\"}]";
    private const string Accounts = "{\"iris-gemini\": {\"provider\": \"google\", \"title\": \"Gemini\", \"kind\": \"key\", \"secret\": \"" + KeyReference + "\"}}";

    private static string Servers(string job) =>
        "{\"db\": \"db-1\", \"time\": 1763700100, \"servers\": [" +
        "{\"name\": \"worker-1\", \"hub\": true, \"joined\": true, \"agents\": [], \"available\": false, \"why\": []}, " +
        $"{{\"name\": \"worker-3\", \"hub\": false, \"joined\": true, \"agents\": [\"iris\"], \"available\": false, \"why\": [], \"job\": {job}}}]}}";

    /// <summary>The install of an agent on an account: its four steps and no sign-in (owner API 1.186).</summary>
    private static string Job(string state, string step, string more = "") =>
        $"{{\"id\": 9, \"kind\": \"install\", \"state\": \"{state}\", \"created\": 1763700000, \"updated\": 1763700090, \"agent\": \"iris\", " +
        $"\"runtime\": \"opencode\", \"step\": \"{step}\", \"steps\": [\"user\", \"checkout\", \"runtime\", \"service\"], \"sign_in\": \"none\"{more}}}";

    /// <summary>Iris's machine on worker-3, which OpenCode runs and nothing signs in, with its newest check and its result.</summary>
    private static string Machines(string? check = null, string? verify = null) =>
        "{\"db\": \"db-1\", \"desired_revision\": \"" + new string('a', 40) + "\", \"machines\": [{\"agent\": \"iris\", \"machine\": \"worker-3\", " +
        "\"role\": \"worker\", \"update\": {\"state\": \"current\"}, \"security\": {}, \"os\": {}, \"reported_at\": 1763700090, \"stale\": false, " +
        "\"settings_pending\": false, \"revision\": \"" + new string('a', 40) + "\", \"runtime\": {\"name\": \"opencode\"}" +
        (check is null ? "" : ", \"check\": " + check) + (verify is null ? "" : ", \"verify\": " + verify) + "}]}";

    private static string Check(long id, string state) =>
        $"{{\"id\": {id}, \"state\": \"{state}\", \"requested_at\": 1763700095" + (state == "requested" ? "" : ", \"completed_at\": 1763700098") + "}";

    /// <summary>The check's result: its account item passed, or stopped with <paramref name="code"/> and the hub's words.</summary>
    private static string Verify(long check, string? code = null, string detail = "") =>
        $"{{\"check\": {check}, \"checked_at\": 1763700098, \"revision\": \"{new string('a', 40)}\", \"holds\": true, \"items\": [" +
        "{\"kind\": \"service\", \"ref\": \"fleet_service\", \"state\": \"ok\", \"detail\": \"\", \"required\": true}, " +
        $"{{\"kind\": \"account\", \"ref\": \"iris-gemini\", \"state\": \"{(code is null ? "ok" : "missing")}\", \"detail\": \"{detail}\", \"required\": true" +
        (code is null ? "" : $", \"code\": \"{code}\"") + "}]}";

    private static SetupHub Hub3(string job, string role = "worker") =>
        new() { Servers = Servers(job), Machines = Machines(), TeamLines = Lines.Replace("ROLE", role), TeamAccounts = Accounts };

    private static readonly DateTimeOffset Now = DateTimeOffset.FromUnixTimeSeconds(1763700100);

    /// <summary>The owner's store with a current reading of <paramref name="fleet"/>, in front with Iris's chat open;
    /// <paramref name="sending"/>: a write is on its way, so none other can go now; <paramref name="front"/> false: the
    /// window is behind.</summary>
    private static StoreState State(MobileSnapshot fleet, bool sending = false, bool front = true) =>
        new() { Hub = Hub, Role = HubRole.Owner, Fleet = fleet, LastRead = Now, SnapshotAt = Now.AddHours(-20), Clock = Now,
                OpenChat = "iris", Front = front, Sending = sending };

    /// <summary>**Iris's page in place of her chat, through the window's own gate** (<see cref="AgentSignIn"/>, U5c's, with
    /// U5f's account branch), with the key's grant of <paramref name="grant"/>.</summary>
    private static ManagerSetup Gate(OwnerReads.ICalls hub, Func<StoreState> state, Func<Task>? refresh = null,
                                     Func<ModelAccount, string, CancellationToken, Task<bool>>? grant = null)
    {
        var gate = new AgentSignIn(new AgentSignInSettings
        {
            Calls = hub, State = state, Choices = new MemoryChoices(), Refresh = refresh, Now = () => Now, GrantKey = grant,
            Pause = (_, cancel) => Task.Delay(Timeout.Infinite, cancel),
        });
        var setup = gate.Of(state(), "iris", Now);
        Assert.IsNotNull(setup, "the gate gives Iris her setup in place of her chat");
        return setup;
    }

    /// <summary>The stand-in hub, whose next read of the servers waits after it was armed (<see cref="Arm"/>): a read after a
    /// press's write that has not answered yet.</summary>
    private sealed class HeldReads(SetupHub hub) : OwnerReads.ICalls
    {
        private TaskCompletionSource? armed;
        public TaskCompletionSource? Held { get; private set; }
        public void Arm() => armed = Held = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        public string? Database => hub.Database;

        public async Task<OwnerAnswer<T>> GetAsync<T>(string route, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type, int limit,
                                                      CancellationToken cancel) where T : class
        {
            if (route == "ui/servers" && Interlocked.Exchange(ref armed, null) is { } wait) await wait.Task;
            return await hub.GetAsync(route, type, limit, cancel);
        }

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body,
            System.Text.Json.Serialization.Metadata.JsonTypeInfo<TBody> bodyType,
            System.Text.Json.Serialization.Metadata.JsonTypeInfo<TAnswer> answerType, Guid? requestId, CancellationToken cancel) where TAnswer : class =>
            hub.PostAsync(route, body, bodyType, answerType, requestId, cancel);
    }

    private static ManagerSetup Iris(SetupHub hub, Func<MobileSnapshot?> fleet, Func<Task>? refresh = null,
                                     Func<ModelAccount, string, CancellationToken, Task<bool>>? grant = null) =>
        ManagerSetup.ForAgent(new ManagerSetupSettings { Calls = hub, Fleet = fleet, Choices = new MemoryChoices(), Refresh = refresh, GrantKey = grant },
                              Hub, "db-1", "iris");

    /// <summary>**An agent on a key goes from its install to its first session with no press**, through the window's gate,
    /// its AI named as the owner picked it: "Installing Gemini on worker-3" with the four steps of its install, then "Setting
    /// up Iris" while its machine's check and its activation go by themselves, then its chat. The bugs that this catches: no
    /// setup at all for an agent of OpenCode (the PC's gate took Claude Code and Codex only, so the agent stayed in setup
    /// with its chat); the provider page of an agent that no card can sign in, where its setup stood for ever; a sign-in
    /// asked of it; and its program named in place of its AI.</summary>
    [TestMethod]
    public async Task An_agent_on_a_key_goes_from_its_install_to_its_first_session_with_no_press()
    {
        var state = State(Fleet(irisActive: false));
        var hub = Hub3(Job("running", "checkout"));
        var setup = Gate(hub, () => state, () =>
        {
            state = State(Fleet(irisActive: hub.PostsTo("ui/team/agents/iris").Count > 0));
            return Task.CompletedTask;
        });
        await setup.StepAsync();
        var screen = ManagerSetupScreens.Of(setup.View);
        Assert.IsTrue(setup.View.TakesChat, "its setup in place of its chat");
        Assert.AreEqual(("installing", "Installing Gemini on worker-3", null as string), (screen.Name, screen.Title, screen.Logo));
        CollectionAssert.AreEqual(new[] { "User", "Checkout", "AI provider", "Service" },
                                  screen.Controls.Single(c => c.Kind == SetupControlKind.Bar).Lines!.ToArray(), "its install's own steps");

        // Installed: the check goes by itself, with no sign-in.
        hub.Servers = Servers(Job("done", "service"));
        await setup.StepAsync();
        await setup.StepAsync();
        screen = ManagerSetupScreens.Of(setup.View);
        Assert.AreEqual(("settingUp", "Setting up Iris", true), (screen.Name, screen.Title, screen.Waits));
        CollectionAssert.AreEqual(new[] { "{\"agent\":\"iris\",\"note\":\"\"}" }, hub.PostsTo("ui/machines/iris/check"), "one check");

        hub.Machines = Machines(Check(4, "completed"), Verify(4));
        await setup.StepAsync();
        await setup.StepAsync();
        Assert.IsTrue(setup.View is { Ended: true, TakesChat: false }, "active: its chat");
        CollectionAssert.AreEqual(new[] { "ui/machines/iris/check", "ui/team/agents/iris" }, hub.Routes, "no sign-in and no other write");
    }

    /// <summary>**A stopped install says why in one orange line over Try again, which runs it again on the same account**
    /// (the Mac's <c>installStopped</c> and <c>installAgain</c>): the AI that the owner picked by the hub's code, and the
    /// Mac's body with the account, the team's base and the agent's role. Nothing is checked while it stands. The bugs that
    /// this catches: the program's or the hub's raw words in place of the AI's; a check that runs over an install that
    /// failed; Try again that sends a provider in place of the account, or another role, or that sends nothing.</summary>
    [TestMethod]
    public async Task A_stopped_install_says_why_and_Try_again_runs_it_again_on_its_account()
    {
        var names = ", \"code\": \"install_offline\", \"names\": {\"provider\": \"Gemini\", \"server\": \"worker-3\"}, " +
                    "\"detail\": \"Gemini did not install: worker-3 could not reach the internet. Try again when it can.\"";
        var fleet = Fleet(irisActive: false);
        var hub = Hub3(Job("failed", "runtime", names), role: "lead");
        var setup = Iris(hub, () => fleet);
        await setup.StepAsync();
        await setup.StepAsync();
        var screen = ManagerSetupScreens.Of(setup.View);
        Assert.AreEqual(("activate", "Activate Iris", "Gemini did not install: worker-3 could not reach the internet."),
                        (screen.Name, screen.Title, screen.Warning));
        Assert.AreEqual("agent-setup-again", screen.Controls.Single().Id);
        Assert.AreEqual(0, hub.Routes.Count, "no check while the install stands stopped");

        await setup.TryAgainAsync();
        CollectionAssert.AreEqual(new[] { "{\"base_sha256\":\"" + new string('b', 64) + "\",\"agent\":\"iris\",\"account\":\"iris-gemini\",\"role\":\"lead\",\"reports_to\":null}" },
                                  hub.PostsTo("ui/servers/worker-3/agents"));
        CollectionAssert.AreEqual(new[] { "ui/servers/worker-3/agents" }, hub.Routes, "the install again, and nothing else");

        // A team whose line has no account at the press: the Mac's words, and nothing goes.
        var model = new AgentSetupModel(hub, "iris", placing: false);
        var reading = await model.ReadAsync(fleet);
        hub.TeamLines = Lines.Replace(", \"account\": \"iris-gemini\"", "").Replace("ROLE", "worker");
        await model.InstallAgainOnAccountAsync(reading);
        Assert.AreEqual(AgentSetupModel.CannotReadTeam, model.Refusal);
        Assert.AreEqual(1, hub.PostsTo("ui/servers/worker-3/agents").Count);
    }

    /// <summary>**The words of a stopped install of an agent on an account** (the Mac's <c>AgentSetupFlow.stopped</c> with a
    /// provider): by the hub's code, the AI that the owner picked and the server of its names, its machine, or none; the
    /// system's code of no internet in the hub's words; and else the hub's words without their step. An agent on a plan
    /// keeps its words of before. The bugs that this catches: the program's name ("Opencode"), the step "Try again" twice,
    /// and a sign-in's line taken for the stop of an agent that has no sign-in.</summary>
    [TestMethod]
    public void The_words_of_a_stopped_install_name_the_AI_that_the_owner_picked()
    {
        ServerJob Failed(string? code, string? names = null, string? detail = null)
        {
            var json = Job("failed", "runtime", (code is null ? "" : $", \"code\": \"{code}\"") + (names is null ? "" : ", \"names\": " + names) +
                                                (detail is null ? "" : $", \"detail\": \"{detail}\""));
            return System.Text.Json.JsonSerializer.Deserialize(json, ReadsJson.Default.ServerJob)!;
        }
        var machine = System.Text.Json.JsonSerializer.Deserialize(Machines(), ReadsJson.Default.MachineList)!.Of("iris");
        Assert.AreEqual("Gemini did not install: worker-3 could not reach the internet.",
                        AgentSetupFlow.Stopped("opencode", Failed("install_offline", "{\"server\": \"worker-3\"}"), null, ModelProvider.Gemini));
        Assert.AreEqual("Grok did not install: worker-3 could not reach the internet.",
                        AgentSetupFlow.Stopped("grok", Failed("install_offline", "{\"server\": 3}"), machine, ModelProvider.Grok), "its machine, for names of another type");
        Assert.AreEqual("Model server did not install: its server could not reach the internet.",
                        AgentSetupFlow.Stopped("opencode", Failed("install_offline"), null, ModelProvider.Own));
        Assert.AreEqual("OpenRouter did not install.", AgentSetupFlow.Stopped("opencode", Failed("install_failed"), machine, ModelProvider.OpenRouter));
        Assert.AreEqual("Ollama Cloud did not install: worker-3 could not reach the internet.",
                        AgentSetupFlow.Stopped("opencode", Failed(null, detail: "npm could not reach the registry (ETIMEDOUT). Try again."), machine, ModelProvider.OllamaCloud));
        Assert.AreEqual("The server said no.", AgentSetupFlow.Stopped("opencode", Failed("later_code", detail: "The server said no. Try again."), machine, ModelProvider.Gemini));
        Assert.AreEqual("The install stopped.", AgentSetupFlow.Stopped("opencode", Failed(null), machine, ModelProvider.Gemini));
        Assert.AreEqual("Codex did not install: worker-3 could not reach the internet.",
                        AgentSetupFlow.Stopped("codex", Failed(null, detail: "npm (ETIMEDOUT)"), machine), "an agent on a plan as before");
    }

    /// <summary>**A check that found no key gives the key's grant again before the next check** (the Mac's <c>grantAgain</c>,
    /// review M4), under the hood, through the window's gate and its Try again (<c>agent-setup-again</c>): the reference of
    /// its account's key, read from the team at the press, and the agent, then the check. Another stop of the
    /// check, or an agent whose account the team does not say, gives no grant. The bugs that this catches: an agent whose
    /// grant failed at its add, whose every Try again checks again and finds no key for ever; a grant of another key or to
    /// another agent; and a grant at each stop of a check.</summary>
    [TestMethod]
    public async Task A_check_that_found_no_key_gives_the_key_again_before_the_check()
    {
        var state = State(Fleet(irisActive: false));
        var hub = Hub3(Job("done", "service"));
        var grants = new List<(string Key, string Agent, int Writes)>();
        var providers = new List<ModelProvider>();
        var setup = Gate(hub, () => state, grant: (account, agent, _) =>
        {
            grants.Add((account.Secret!, agent, hub.Routes.Count));
            providers.Add(account.Provider);
            return Task.FromResult(true);
        });
        await setup.StepAsync();
        hub.Machines = Machines(Check(4, "completed"), Verify(4, "no_key", "The vault gave no key for this account."));
        await setup.StepAsync();
        var screen = ManagerSetupScreens.Of(setup.View);
        Assert.AreEqual(("activate", "The vault gave no key for this account."), (screen.Name, screen.Warning));
        var checks = hub.PostsTo("ui/machines/iris/check").Count;
        // the account's key and provider changed since the setup's last read: the grant gives the key and the provider that
        // the team says at the press; the hub's own text of a site and an address crosses nothing: the grant gets the
        // account's provider, whose site comes from the app's own table (owner API 1.430)
        hub.TeamAccounts = Accounts.Replace(KeyReference, OtherReference).Replace("\"provider\": \"google\"", "\"provider\": \"xai\"")
                                   .Replace("\"kind\": \"key\"", "\"kind\": \"key\", \"site\": \"https://keys.example.com\", \"address\": \"https://keys.example.com\"");

        await setup.PressAsync("agent-setup-again");
        CollectionAssert.AreEqual(new[] { (OtherReference, "iris", checks) }, grants, "the grant of its key, before the next check");
        CollectionAssert.AreEqual(new[] { ModelProvider.Grok }, providers, "with the account's provider at the press, for the table's site");
        Assert.AreEqual(checks + 1, hub.PostsTo("ui/machines/iris/check").Count, "then the check");

        // A second press on the same check that found no key, with no newer check: no second grant.
        await setup.PressAsync("agent-setup-again");
        Assert.AreEqual(1, grants.Count, "one grant for one check");

        // Another stop: no grant.
        grants.Clear();
        hub.Machines = Machines(Check(5, "completed"), Verify(5, "key_refused", "The provider refused the key."));
        await setup.StepAsync();
        await setup.PressAsync("agent-setup-again");
        Assert.AreEqual(0, grants.Count, "a key that the provider refused is no key to give again");
    }

    /// <summary>**Two presses of Try again give one install again, and one grant** (the Mac's <c>guard !busy</c>; the readers
    /// of U5f, round 2): the press holds the page busy through its write and the read after it, so a second press while it
    /// runs does nothing. The bugs that this catches: a second POST of the install that the hub refuses with 409, whose line
    /// then stays and stops the check for good; and a second signed grant of the key, from the same old reading.</summary>
    [TestMethod]
    public async Task Two_presses_of_Try_again_give_one_install_again_and_one_grant()
    {
        var names = ", \"code\": \"install_failed\", \"detail\": \"Gemini did not install.\"";
        var hub = Hub3(Job("failed", "runtime", names));
        var calls = new HeldReads(hub);
        var state = State(Fleet(irisActive: false));
        var setup = Gate(calls, () => state);
        await setup.StepAsync();
        await setup.StepAsync();
        Assert.AreEqual("Gemini did not install.", ManagerSetupScreens.Of(setup.View).Warning);
        // the hub takes the install again: the server's job waits in its queue, and the read after the write is held
        hub.BeforeAnswer = route =>
        {
            if (!route.EndsWith("/agents", StringComparison.Ordinal)) return;
            hub.Servers = Servers(Job("queued", "user"));
            calls.Arm();
        };
        var first = setup.PressAsync("agent-setup-again");
        var second = setup.PressAsync("agent-setup-again");
        Assert.IsTrue(second.IsCompleted, "a second press while the first one's read waits does nothing");
        calls.Held!.SetResult();
        await first;
        Assert.AreEqual(1, hub.PostsTo("ui/servers/worker-3/agents").Count, "one install again");
        Assert.IsNull(setup.View.Refusal, "no refusal of a second install stays");
        Assert.AreEqual("installing", ManagerSetupScreens.Of(setup.View).Name);

        // the grant: the first press's grant has not ended yet when the second press comes
        var keyHub = Hub3(Job("done", "service"));
        var grants = 0;
        var granted = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var keySetup = Gate(keyHub, () => state, grant: (_, _, _) =>
        {
            Interlocked.Increment(ref grants);
            return granted.Task;
        });
        await keySetup.StepAsync();
        keyHub.Machines = Machines(Check(4, "completed"), Verify(4, "no_key", "The vault gave no key for this account."));
        await keySetup.StepAsync();
        var press = keySetup.PressAsync("agent-setup-again");
        var again = keySetup.PressAsync("agent-setup-again");
        Assert.IsTrue(again.IsCompleted, "a second press while the grant runs does nothing");
        granted.SetResult(true);
        await press;
        Assert.AreEqual(1, grants, "one grant");
    }

    /// <summary>**Try again writes nothing while the owner's store cannot send a write, or from a window behind** (the Mac's
    /// <c>store.canWrite</c> and <c>store.isFresh</c>; the readers of U5f, round 2, and the Vault area): no install again and
    /// no grant while a write is on its way, or while the window is not in front. The bugs that this catches: a grant signed
    /// and sent beside a write that waits, an install sent where the store holds its writes, and a write decided on a reading
    /// that the window took while it was behind.</summary>
    [TestMethod]
    public async Task Try_again_writes_nothing_while_the_store_cannot_send_a_write()
    {
        var names = ", \"code\": \"install_failed\", \"detail\": \"Gemini did not install.\"";
        var hub = Hub3(Job("failed", "runtime", names));
        var state = State(Fleet(irisActive: false));
        var setup = Gate(hub, () => state);
        await setup.StepAsync();
        state = State(Fleet(irisActive: false), sending: true);
        await setup.PressAsync("agent-setup-again");
        Assert.AreEqual(0, hub.PostsTo("ui/servers/worker-3/agents").Count, "no install again");
        // the window behind: its reading is not one to write from (the Vault area's read of U5f)
        state = State(Fleet(irisActive: false), front: false);
        await setup.PressAsync("agent-setup-again");
        Assert.AreEqual(0, hub.PostsTo("ui/servers/worker-3/agents").Count, "no install again from the window behind");
        // another generation of the hub: this setup's reading is not of it
        state = State(Fleet(irisActive: false) with { Db = "db-2" });
        await setup.PressAsync("agent-setup-again");
        Assert.AreEqual(0, hub.PostsTo("ui/servers/worker-3/agents").Count, "no install again in another generation");
        // a new visit of the page: no press before this visit's own read
        state = State(Fleet(irisActive: false));
        setup.Visit();
        await setup.PressAsync("agent-setup-again");
        Assert.AreEqual(0, hub.PostsTo("ui/servers/worker-3/agents").Count, "no install again before this visit's read");

        var keyHub = Hub3(Job("done", "service"));
        var grants = 0;
        state = State(Fleet(irisActive: false));
        var keySetup = Gate(keyHub, () => state, grant: (_, _, _) => { grants++; return Task.FromResult(true); });
        await keySetup.StepAsync();
        keyHub.Machines = Machines(Check(4, "completed"), Verify(4, "no_key", "The vault gave no key for this account."));
        await keySetup.StepAsync();
        state = State(Fleet(irisActive: false), sending: true);
        await keySetup.PressAsync("agent-setup-again");
        Assert.AreEqual(0, grants, "no grant");
        state = State(Fleet(irisActive: false), front: false);
        await keySetup.PressAsync("agent-setup-again");
        Assert.AreEqual(0, grants, "no grant from the window behind");
    }

    /// <summary>**A second press before a read answers writes nothing again** (the readers of U5f, round 3): the first
    /// press's read after its write did not come (the window went behind), so the setup still shows the same failed job,
    /// and a second press sends no second install. The bug that this catches: a second POST of the install, which the hub
    /// refuses with 409, whose line then stays and stops the check for good.</summary>
    [TestMethod]
    public async Task A_second_press_before_a_read_answers_writes_nothing_again()
    {
        var names = ", \"code\": \"install_failed\", \"detail\": \"Gemini did not install.\"";
        var hub = Hub3(Job("failed", "runtime", names));
        var state = State(Fleet(irisActive: false));
        var setup = Gate(hub, () => state);
        await setup.StepAsync();
        hub.BeforeAnswer = route =>
        {
            if (route.EndsWith("/agents", StringComparison.Ordinal)) state = State(Fleet(irisActive: false), front: false);
        };
        await setup.PressAsync("agent-setup-again");
        Assert.AreEqual(1, hub.PostsTo("ui/servers/worker-3/agents").Count);
        // the window in front again, and the hub's list still shows the failed job
        state = State(Fleet(irisActive: false));
        await setup.PressAsync("agent-setup-again");
        Assert.AreEqual(1, hub.PostsTo("ui/servers/worker-3/agents").Count, "one install again for one failed job");
        Assert.IsNull(setup.View.Refusal, "no refusal line");
    }

    /// <summary>**An agent of OpenCode whose team says no account keeps its chat, after one read** (the readers of U5f,
    /// round 3; the Mac's <c>shows</c>, false for it): Grok on a plan, or a provider that this PC does not know, has no setup
    /// of an account. Its setup ends on its first read, and the gate gives its chat from then on, with no new setup and no
    /// read, until an activation or another program. The bug that this catches: a setup that ends on its read and comes back
    /// at each ask, so that the owner never sees the chat and the PC reads the hub without end.</summary>
    [TestMethod]
    public async Task An_agent_of_OpenCode_with_no_account_keeps_its_chat_after_one_read()
    {
        var hub = Hub3(Job("running", "checkout"));
        hub.TeamLines = Lines.Replace(", \"account\": \"iris-gemini\"", "").Replace("ROLE", "worker");
        var state = State(Fleet(irisActive: false));
        var gate = new AgentSignIn(new AgentSignInSettings
        {
            Calls = hub, State = () => state, Choices = new MemoryChoices(), Now = () => Now,
            Pause = (_, cancel) => Task.Delay(Timeout.Infinite, cancel),
        });
        var setup = gate.Of(state, "iris", Now);
        Assert.IsNotNull(setup, "its setup reads its team");
        await setup.StepAsync();
        Assert.IsTrue(setup.View.Ended, "no account with a kind: no setup");
        var reads = hub.Reads;
        Assert.IsNull(gate.Of(state, "iris", Now), "its chat");
        Assert.IsNull(gate.Of(state, "iris", Now), "and no new setup at the next ask");
        Assert.AreEqual(reads, hub.Reads, "no read without end");
        Assert.IsNull(gate.Of(State(Fleet(irisActive: true)), "iris", Now), "active: no setup");
        Assert.IsNotNull(gate.Of(state, "iris", Now), "after an activation, in setup again: its team is read again");
    }

    /// <summary>A gate over the stand-in hub, with the owner's store of <paramref name="state"/>.</summary>
    private static AgentSignIn GateOf(SetupHub hub, Func<StoreState> state) => new(new AgentSignInSettings
    {
        Calls = hub, State = state, Choices = new MemoryChoices(), Now = () => Now, Pause = (_, cancel) => Task.Delay(Timeout.Infinite, cancel),
    });

    /// <summary>**An agent deleted while her setup shows, then added again on a key, gets her setup** (the readers of U5f,
    /// round 4): a setup that ended because the agent went marks nothing, so the gate gives the new agent her setup. The
    /// bug that this catches: the owner deletes Iris (the hub's line said to delete her and add her again with another
    /// model) and adds her again on a key; the gate keeps her chat, and she stays in setup with no page that can activate
    /// her.</summary>
    [TestMethod]
    public async Task An_agent_deleted_while_her_setup_shows_then_added_again_gets_her_setup()
    {
        var hub = Hub3(Job("running", "checkout"));
        var state = State(Fleet(irisActive: false));
        var gate = GateOf(hub, () => state);
        var setup = gate.Of(state, "iris", Now)!;
        await setup.StepAsync();
        Assert.AreEqual("installing", ManagerSetupScreens.Of(setup.View).Name);
        // the owner deletes Iris: the hub's reading has her no more, and her setup ends on its own read
        var without = Fleet(irisActive: false);
        state = State(without with { Agents = without.Agents.Where(a => a.Name != "iris").ToList() });
        await setup.StepAsync();
        Assert.IsTrue(setup.View.Ended);
        // added again on a key before the window asks again
        state = State(Fleet(irisActive: false));
        Assert.IsNotNull(gate.Of(state, "iris", Now), "her setup, not her chat");
    }

    /// <summary>**A team that gives a marked agent a key brings its setup back** (the readers of U5f, round 4): its chat's
    /// watch in front reads its team, and a model account there takes the mark away and calls the window. The bug that this
    /// catches: a Grok agent on a plan that gets a key account on the Mac, whose PC shows its chat in place of its setup
    /// until the app starts again.</summary>
    [TestMethod]
    public async Task A_team_that_gives_a_marked_agent_a_key_brings_its_setup_back()
    {
        var hub = Hub3(Job("running", "checkout"));
        hub.TeamLines = Lines.Replace(", \"account\": \"iris-gemini\"", "").Replace("ROLE", "worker");
        var state = State(Fleet(irisActive: false));
        var gate = GateOf(hub, () => state);
        var setup = gate.Of(state, "iris", Now)!;
        await setup.StepAsync();
        Assert.IsNull(gate.Of(state, "iris", Now), "no account: its chat, marked");
        // the owner gives Iris a key account on the Mac; her chat is open in front
        hub.TeamLines = Lines.Replace("ROLE", "worker");
        var changed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        gate.Changed += (_, _) => changed.TrySetResult();
        gate.Note(state);
        Assert.AreSame(changed.Task, await Task.WhenAny(changed.Task, Task.Delay(TimeSpan.FromSeconds(10))), "the watch calls the window");
        Assert.IsNotNull(gate.Of(state, "iris", Now), "her setup again");
        gate.Note(state with { OpenChat = null });
    }

    /// <summary>**No check runs over a failed install while the team has not said the agent's AI** (the readers of U5f,
    /// round 2): an agent of OpenCode whose install failed waits under "Setting up" for its team, and its machine is not
    /// checked. The bug that this catches: a check of a machine whose install failed, whose stop then takes the place of the
    /// install's own words and of its Try again.</summary>
    [TestMethod]
    public async Task No_check_runs_over_a_failed_install_while_the_team_is_unread()
    {
        var hub = Hub3(Job("failed", "runtime", ", \"code\": \"install_failed\""));
        hub.Throws = route => route == "ui/team" ? HubException.NoAnswer() : null;
        var fleet = Fleet(irisActive: false);
        var setup = Iris(hub, () => fleet);
        await setup.StepAsync();
        await setup.StepAsync();
        Assert.AreEqual(0, hub.Routes.Count, "no check");
        Assert.AreEqual("settingUp", ManagerSetupScreens.Of(setup.View).Name);
    }

    /// <summary>**Which agent has this setup** (the Mac's <c>shows</c> and <c>addingEnds</c> with <c>modelProvider</c>):
    /// an agent on an account only while it is not active, whatever its machine says of a sign-in; until a read of the team
    /// says its AI, an agent of OpenCode is taken for one, under the moving "Setting up"; and the setup of a Claude Code
    /// agent reads no team. The bugs that this catches: the setup of an agent on a key that ends at once on a read of the
    /// team that failed; an active agent on a key held in setup by a machine that reports no sign-in; and a team read every
    /// 30 seconds for each signed-out agent of a plan.</summary>
    [TestMethod]
    public async Task Only_an_agent_on_an_account_that_is_not_active_has_this_setup()
    {
        var onKey = new SetupAgent("iris", "worker", "opencode", false, true, false, Provider: ModelProvider.Gemini);
        Assert.IsTrue(AgentSetupFlow.Shows(onKey, Features));
        Assert.IsFalse(AgentSetupFlow.Shows(onKey with { Active = true }, Features), "active and signed out: no sign-in to show");
        Assert.IsTrue(AgentSetupFlow.AddingEnds(onKey with { Active = true, ChatReady = false }, Features), "no chat to wait for");
        Assert.IsFalse(AgentSetupFlow.Shows(onKey with { Provider = null }, Features), "an OpenCode agent with no account: no sign-in, no setup");
        Assert.IsTrue(AgentSetupFlow.Shows(onKey with { Provider = null, AccountUnread = true }, Features));

        var reads = new List<string>();
        var fleet = Fleet(irisActive: false);
        var hub = Hub3(Job("running", "checkout"));
        hub.Throws = route =>
        {
            reads.Add(route);
            return route == "ui/team" ? HubException.NoAnswer() : null;
        };
        var setup = Iris(hub, () => fleet);
        await setup.StepAsync();
        Assert.IsTrue(setup.View is { TakesChat: true, Ended: false }, "a team that did not read ends nothing");
        Assert.AreEqual("settingUp", ManagerSetupScreens.Of(setup.View).Name, "and its install waits under \"Setting up\" for its AI's name");
        hub.Throws = route =>
        {
            reads.Add(route);
            return null;
        };
        await setup.StepAsync();
        Assert.AreEqual("Installing Gemini on worker-3", ManagerSetupScreens.Of(setup.View).Title);

        reads.Clear();
        var plan = new AgentSetupModel(hub, "iris", placing: false);
        await plan.ReadAsync(Fleet(irisActive: true, runtime: "claude"));
        CollectionAssert.AreEqual(new[] { "ui/servers", "ui/machines" }, reads, "no team for an agent of Claude Code");
    }
}
