using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Agents;
using Founderizer.Owner.Reads;
using Founderizer.Setup.FirstRun;

namespace Founderizer.Setup.Agents;

/// <summary>**What the setup of one agent reads now** (the Mac's <c>AgentSetupWizard</c>'s reads): the agent's row of
/// GET /ui/mobile with the hub's features and time, GET /ui/servers and GET /ui/machines, and GET /ui/team for an agent
/// that can be on a key or a model server (PC piece U5f).</summary>
public sealed record AgentReading(SetupAgent? Agent, IReadOnlyList<string> Features, double Time, ServerList? Servers, MachineList? Machines,
                                  TeamReading? Team = null)
{
    public ServerEntry? Server(string agent) => Servers?.ServerOf(agent);
    public MachineStatus? Machine(string agent) => Machines?.Of(agent);
}

/// <summary>**The activation stopped** (the Mac's <c>ActivationState.stopped</c>): the hub's words or the check's own one
/// line, or none.</summary>
public sealed record ActivationStop(string? Why);

/// <summary>**The setup of one agent, as a model** (windows-app-plan-v2.md, pieces L4 and L4b; the Mac's
/// <c>AgentSetupWizard</c>): the page from the hub's own readings; for the manager of a new fleet, the server and the
/// provider that the first run gave it, placed by itself; the sign-in; and for an agent that is not active (one that a
/// team card added, for example), the machine's check and then its activation, both by themselves once its machine is
/// signed in. It reads through the owner's calls of the PC (<see cref="OwnerReads"/>). A change of provider is wave C's.
/// <paramref name="placing"/>: this PC saw the agent with no server on this generation of the hub (the Mac's
/// <c>FleetStore.placing</c>), which is the manager's first setup, by its mark; false for every other agent.
///
/// **One lock for all its state** (<paramref name="gate"/>): <see cref="ManagerSetup"/> gives its own, so that its pages'
/// reads and presses under that lock and the model's async steps, which run under the setup's turn, never see a half
/// change of the other. Each step takes the lock for each change and never across a wait.</summary>
public sealed class AgentSetupModel(OwnerReads.ICalls calls, string agent, bool placing = true, object? gate = null,
                                    IAgentsCalls? agentsCalls = null)
{
    private readonly object sync = gate ?? new object();
    private readonly AgentsClient agents = new(agentsCalls ?? new OwnerAgentsCalls(calls));

    // The model's state: read and written under `sync` only, through the properties below.
    private string label = AgentBook.Empty.Label(agent);
    private string? provider, joined, refusal, switchingTo;
    private bool placeRefused, askedSignIn, opened, askedActivation, activated;
    private double? sentFrom;
    private AgentReading? reading;
    private long? askedCheck;

    /// <summary>The agent of this setup.</summary>
    public string Agent { get; } = agent;

    /// <summary>The agent as the apps name it (<see cref="AgentBook.Label"/>), from the newest reading.</summary>
    public string Label { get { lock (sync) return label; } private set { lock (sync) label = value; } }

    /// <summary>The words of a step that the hub did not answer, of a server that the PC cannot read, of a code that did
    /// not reach the hub, and of a team that the activation could not read (the Mac's <c>AgentSetupWizard</c>).</summary>
    public const string NoAnswer = "The hub has not answered. Try again.";
    public const string CodeLost = "The code did not reach the hub. Paste it again.";
    public const string CannotReadTeam = "Founderizer cannot read the team now. Try again.";
    public static string CannotReadServer(string agent) => $"Founderizer cannot read {agent}'s server now.";

    /// <summary>**The provider cards of the setup's provider page**: both for an agent with no server yet (its provider
    /// goes with its first server), and for an agent on its server its own provider only, because a change to the other
    /// provider is a page of wave C on this PC, which no card offers yet.</summary>
    public IReadOnlyList<string> Cards(AgentReading reading) =>
        reading.Agent is { Placed: true } placed ? [placed.Runtime] : ["codex", "claude"];

    /// <summary>The provider that the first run chose for it, and the server that joined for it on this PC (the Mac's
    /// <c>FleetStore.chosenProvider</c> and <c>joinedServer</c>).</summary>
    public string? Provider { get { lock (sync) return provider; } set { lock (sync) provider = value; } }
    public string? Joined { get { lock (sync) return joined; } set { lock (sync) joined = value; } }

    /// <summary>The words of the hub when it refused a step, in orange under it, until the next attempt.</summary>
    public string? Refusal { get { lock (sync) return refusal; } private set { lock (sync) refusal = value; } }

    /// <summary>The other provider chosen on this visit for a runtime preparation or switch, until the agent runs it
    /// (the Mac's <c>switchAsk</c>).</summary>
    public string? SwitchingTo { get { lock (sync) return switchingTo; } private set { lock (sync) switchingTo = value; } }

    /// <summary>The hub refused the command that gives the agent its server: the provider's page shows again.</summary>
    public bool PlaceRefused { get { lock (sync) return placeRefused; } private set { lock (sync) placeRefused = value; } }

    /// <summary>The owner's own press on a provider's card asked for the sign-in on this visit.</summary>
    public bool AskedSignIn { get { lock (sync) return askedSignIn; } private set { lock (sync) askedSignIn = value; } }

    /// <summary>The sign-in's page was opened by itself once.</summary>
    public bool Opened { get { lock (sync) return opened; } set { lock (sync) opened = value; } }

    /// <summary>The sign-in's <c>updated_at</c> when the owner sent the code.</summary>
    public double? SentFrom { get { lock (sync) return sentFrom; } private set { lock (sync) sentFrom = value; } }

    public AgentReading? Reading { get { lock (sync) return reading; } private set { lock (sync) reading = value; } }

    /// <summary>Reads the servers and the machines, with the agent's row of the fleet that the store holds. Each read
    /// stands alone, as the Mac's <c>try?</c> of each (<c>AgentSetupWizard.read</c>): one that fails, or that is of
    /// another generation, keeps its last answer of this generation, and the other still comes. **The team too, for an
    /// agent of an account's program on a hub with accounts with a kind** (PC piece U5f): its account says its AI, which
    /// the Mac reads in GET /ui/state and GET /ui/mobile does not give. An agent of Claude Code or Codex never runs on such
    /// an account, so its setup reads no team (the sign-in's watch of an active agent reads every 30 seconds).</summary>
    public async Task<AgentReading> ReadAsync(MobileSnapshot fleet, CancellationToken cancel = default)
    {
        Label = AgentBook.Of(fleet).Label(Agent);
        var features = fleet.UiFeatures ?? [];
        var last = Reading;
        var servers = last?.Servers is { } lastServers && lastServers.Db == fleet.Db ? lastServers : null;
        var machines = last?.Machines is { } lastMachines && lastMachines.Db == fleet.Db ? lastMachines : null;
        var team = last?.Team is { } lastTeam && lastTeam.Db == fleet.Db ? lastTeam : null;
        if (features.Contains("servers"))
            try { servers = (await OwnerReads.ServersAsync(calls, cancel).ConfigureAwait(false)).Value ?? servers; }
            catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { }
        if (features.Contains("machines"))
            try { machines = (await OwnerReads.MachinesAsync(calls, cancel).ConfigureAwait(false)).Value ?? machines; }
            catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { }
        var row = fleet.Agents.FirstOrDefault(a => a.Name == Agent);
        var accounts = features.Contains(ModelProviders.Feature);
        if (accounts && row is not null && ModelProviders.IsAccountProgram(row.Runtime))
            try { team = (await OwnerReads.TeamAsync(calls, cancel).ConfigureAwait(false)).Value ?? team; }
            catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { }
        var read = new AgentReading(row is null ? null : SetupAgent.Of(row, servers, machines, team, accounts), features, fleet.Time, servers,
                                    machines, team);
        lock (sync)
        {
            reading = read;
            // The agent runs the provider it was switched to with no settings pending: the switch is over
            // (AgentSetupWizard.swift:825-827). Does not add any extra GET /ui/team for claude/codex agents.
            if (switchingTo is { } target)
            {
                var machine = read.Machine(Agent);
                var runtimeMatches = read.Agent?.Runtime == target;
                var teamMatches = read.Team is null || read.Team.LineOf(Agent)?.Placement?.Runtime is not { } teamRuntime || teamRuntime == target;
                if (runtimeMatches && teamMatches && machine is { Stale: not true } && machine.Runtime.Name == target &&
                    machine.SettingsPending == false)
                    switchingTo = null;
            }
        }
        return read;
    }

    /// <summary>**Another page of the setup shows** (the Mac's <c>.onChange(of: page)</c>): the provider's page is not
    /// open on it, no code is on its way, and the sign-in that a press asked for stands only through the pages that end in
    /// it (the install, a switch, the sign-in).</summary>
    public void PageChanged(AgentPage now)
    {
        lock (sync)
        {
            opened = false;
            sentFrom = null;
            if (now.Kind is not (AgentSetupPage.Installing or AgentSetupPage.Switching or AgentSetupPage.SignIn)) askedSignIn = false;
        }
    }

    /// <summary>The page's orange line goes (the Mac's <c>refusal = nil</c> of a Back).</summary>
    public void ForgetRefusal() => Refusal = null;

    /// <summary>**A new visit of the setup's page** (the Mac's view, whose states start again): no refusal, no command
    /// refused, no code on its way, no sign-in asked or opened, and no check or activation asked on this visit.</summary>
    public void NewVisit()
    {
        lock (sync)
        {
            refusal = null;
            switchingTo = null;
            placeRefused = false;
            sentFrom = null;
            opened = false;
            askedSignIn = false;
            askedCheck = null;
            askedActivation = false;
            activated = false;
        }
    }

    /// <summary>**The provider's own page is open** (the Mac's <c>openSignIn</c>): by itself once, or by the press on the
    /// first step's link; a press asks for nothing more after it.</summary>
    public void OpenedSignIn()
    {
        lock (sync)
        {
            opened = true;
            askedSignIn = false;
        }
    }

    /// <summary>**The server that joined for the agent, when it can still take it**: one that left the fleet, or that
    /// another agent took since, is not one to give it.</summary>
    public string? PlaceOn(AgentReading reading, ManagerSetupStart start)
    {
        if (start is ManagerSetupStart.OnHub onHub) return onHub.Machine;
        if (Joined is not { } joined) return null;
        if (reading.Servers is not { } list) return joined;
        return list.TakesFirst(Agent, joined) ? joined : null;
    }

    /// <summary>**What comes before the server's page of a manager with no server.**</summary>
    public ManagerSetupStart Start(AgentReading reading, bool named) =>
        ManagerSetupStart.Page(reading.Agent?.Role, reading.Agent?.Placed, Joined is not null, reading.Features, named, reading.Servers);

    /// <summary>**The page the setup shows now** (the Mac's <c>page</c>): with no server yet, its name, its provider, the
    /// fleet's servers, its server and the install that the server and the provider start together; once placed, the
    /// hub's job and the machine's sign-in.</summary>
    public AgentPage Page(AgentReading reading, bool named = true, bool renaming = false)
    {
        var line = reading.Agent;
        if (line?.Placed == false) return Start(reading, named).PageOf(renaming, Provider, PlaceOn(reading, Start(reading, named)), PlaceRefused);
        var job = AgentSetupFlow.Job(Agent, reading.Server(Agent), active: line?.Active == true && !Placing(reading));
        // An agent on a key or a model server: its install, then the activation (the Mac's `accountPage`).
        if (line is { OnAccount: true }) return AgentSetupFlow.AccountPage(job, line.Runtime);
        return AgentSetupFlow.Page(line?.Runtime ?? "codex", job, reading.Machine(Agent), SwitchingTo);
    }

    /// <summary>It gets its first server: its own install counts as an agent's in setup, and nothing activates it.</summary>
    public bool Placing(AgentReading reading) =>
        reading.Agent is { } a && AgentSetupFlow.Places(a, reading.Features, placing);

    /// <summary>It is active and only signed out (the Mac's <c>signingInAgain</c>): no machine check and no activation; its
    /// setup ends when its machine reports it signed in again.</summary>
    public bool SigningInAgain(AgentReading reading) => reading.Agent?.Active == true && !Placing(reading);

    /// <summary>**The sign-in page** of this setup, from the readings.</summary>
    public SignInPage SignInPage(AgentReading reading, string provider)
    {
        var job = AgentSetupFlow.Job(Agent, reading.Server(Agent), active: reading.Agent?.Active == true && !Placing(reading));
        return SignIn.Page(provider, job, reading.Machine(Agent), SentFrom, Refusal);
    }

    /// <summary>**The server and the provider that the owner chose, once both are there**, for the manager of a new
    /// fleet: by itself once the server is there. A refusal shows the provider's page again with its words.</summary>
    public async Task PlaceChosenAsync(AgentReading reading, bool named = true, CancellationToken cancel = default)
    {
        if (reading.Agent?.Placed != false || Provider is not { } provider || PlaceOn(reading, Start(reading, named)) is not { } server) return;
        await PlaceAsync(server, provider, named, cancel).ConfigureAwait(false);
        lock (sync)
        {
            placeRefused = refusal is not null;
            askedSignIn = refusal is null;
        }
    }

    /// <summary>**Its server and its provider, in one command** (owner API 1.82): a team.json that changed between the
    /// read and the press is read again, once, and so is the list of servers: the move goes again only while the server
    /// still takes the agent (the Mac's <c>place</c> and <c>stillTakes</c>); else the refusal's words show.</summary>
    private async Task PlaceAsync(string server, string provider, bool named, CancellationToken cancel)
    {
        Refusal = null;
        for (var attempt = 0; attempt < 2; attempt++)
        {
            try
            {
                var team = (await OwnerReads.TeamAsync(calls, cancel).ConfigureAwait(false)).Value;
                if (team is null) continue;
                var moved = await OwnerReads.MoveAsync(calls, Agent, team.Sha256, server, provider, cancel: cancel).ConfigureAwait(false);
                if (moved.Value is not null) return;
            }
            catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal)
            {
                if (refused is { Status: 409, Code: "team_changed" } && attempt == 0 &&
                    await StillTakesAsync(server, named, cancel).ConfigureAwait(false))
                    continue;
                Refusal = refused.HubWords ?? refused.Message;
                return;
            }
            // No answer, or one that is not of this request (the Mac's `catch`): the next read says where it stands.
            catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or System.Text.Json.JsonException)
            {
                Refusal = NoAnswer;
                return;
            }
        }
        Refusal ??= NoAnswer;
    }

    /// <summary>**After a refusal for a team.json that changed** (the Mac's <c>stillTakes</c>): the servers read again, kept
    /// for the pages, and true only while <paramref name="server"/> still takes this agent by the rule of its first server
    /// (<see cref="ServerList.TakesFirst"/>), or is the hub's own server that the manager of a new fleet goes to. A list that
    /// the hub does not give is no go.</summary>
    private async Task<bool> StillTakesAsync(string server, bool named, CancellationToken cancel)
    {
        ServerList? list;
        try { list = (await OwnerReads.ServersAsync(calls, cancel).ConfigureAwait(false)).Value; }
        catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { return false; }
        if (list is null) return false;
        AgentReading? now;
        lock (sync) now = reading = reading is { } last ? last with { Servers = list } : null;
        if (now is not null && Start(now, named) is ManagerSetupStart.OnHub onHub && onHub.Machine == server) return true;
        return list.TakesFirst(Agent, server);
    }

    /// <summary>**A press on a provider's card** (the Mac's <c>choose</c>): with no server yet the PC keeps the provider
    /// until the server is there; once placed, what the choice asks the hub to do now (<see
    /// cref="AgentSetupFlow.StartOf"/>), including preparing the other provider on the agent's server via
    /// <see cref="AgentsClient.PrepareRuntimeAsync"/> (<c>POST /ui/servers/&lt;server&gt;/prepare</c>).</summary>
    public async Task ChooseAsync(AgentReading reading, string provider, bool named = true, CancellationToken cancel = default)
    {
        Refusal = null;
        if (reading.Agent?.Placed == false)
        {
            lock (sync)
            {
                this.provider = provider;
                placeRefused = false;
            }
            await PlaceChosenAsync(reading, named, cancel).ConfigureAwait(false);
            return;
        }
        // An agent on a key or a model server has no provider page (the Mac's `accountPage`): Try again of its activation's
        // page runs its install again (TryAgainAsync).
        if (reading.Agent is { OnAccount: true }) return;
        var runtime = reading.Agent?.Runtime ?? "codex";
        var job = AgentSetupFlow.Job(Agent, reading.Server(Agent), active: reading.Agent?.Active == true && !Placing(reading));
        var start = AgentSetupFlow.StartOf(provider, runtime, job, reading.Machine(Agent));
        switch (start)
        {
            case AgentSetupFlow.Start.Activate:
                SwitchingTo = null;
                break;
            case AgentSetupFlow.Start.SignIn:
                SwitchingTo = null;
                try
                {
                    if ((await OwnerReads.SignInAsync(calls, Agent, provider, replace: false, cancel: cancel).ConfigureAwait(false)).Value is null)
                        Refusal = NoAnswer;
                }
                catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal) { Refusal = refused.HubWords ?? refused.Message; }
                catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or System.Text.Json.JsonException) { Refusal = NoAnswer; }
                break;
            case AgentSetupFlow.Start.InstallAgain when Placing(reading) && reading.Server(Agent) is { } server:
                SwitchingTo = null;
                await PlaceAsync(server.Name, provider, named, cancel).ConfigureAwait(false);
                break;
            case AgentSetupFlow.Start.InstallAgain when reading.Server(Agent) is { } server:
                SwitchingTo = null;
                await InstallAgainAsync(server.Name, provider, cancel).ConfigureAwait(false);
                break;
            case AgentSetupFlow.Start.InstallAgain:
                SwitchingTo = null;
                Refusal = CannotReadServer(Label);
                break;
            case AgentSetupFlow.Start.Prepare:
                SwitchingTo = provider;
                // Signed in to the target provider already: nothing to prepare, the switch goes now (AgentSetupWizard.swift).
                // Callers that did not pre-populate reading.Team still discover ready runtime switches here.
                var readyTeam = reading.Team;
                if (readyTeam is null)
                {
                    try { readyTeam = (await OwnerReads.TeamAsync(calls, cancel).ConfigureAwait(false)).Value; }
                    catch (OperationCanceledException)
                    {
                        SwitchingTo = null;
                        throw;
                    }
                    catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { }
                }
                if (readyTeam?.LineOf(Agent)?.RuntimeSwitch is { Ready: true } readySwitch && readySwitch.To == provider)
                    break;
                if (reading.Server(Agent) is not { } prepareServer)
                {
                    SwitchingTo = null;
                    Refusal = CannotReadServer(Label);
                    break;
                }
                try
                {
                    var prepared = await agents.PrepareRuntimeAsync(prepareServer.Name, Agent, provider, cancel: cancel).ConfigureAwait(false);
                    if (prepared.Value is null)
                    {
                        SwitchingTo = null;
                        Refusal = NoAnswer;
                    }
                }
                catch (OperationCanceledException)
                {
                    SwitchingTo = null;
                    throw;
                }
                catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal)
                {
                    SwitchingTo = null;
                    Refusal = refused.HubWords ?? refused.Message;
                }
                catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or System.Text.Json.JsonException)
                {
                    SwitchingTo = null;
                    Refusal = NoAnswer;
                }
                break;
        }
        lock (sync) askedSignIn = start.SignsIn() && refusal is null;
    }

    /// <summary>**Starts a runtime sign-in on this agent's machine** (<c>POST /ui/machines/&lt;agent&gt;/signin</c>;
    /// the Mac's <c>SignInWizard.start</c> and <c>MachineSignInSection</c>): with <paramref name="replace"/> true,
    /// signs out the live account of <paramref name="provider"/> first so another account can take its place. Returns
    /// true when the hub accepted the sign-in request.</summary>
    public async Task<bool> SignInAsync(string provider, bool replace = false, CancellationToken cancel = default)
    {
        lock (sync)
        {
            refusal = null;
            switchingTo = null;
        }
        try
        {
            var answer = await OwnerReads.SignInAsync(calls, Agent, provider, replace: replace, cancel: cancel).ConfigureAwait(false);
            if (answer.Value is null)
            {
                lock (sync)
                {
                    refusal = NoAnswer;
                    askedSignIn = false;
                }
                return false;
            }
            lock (sync)
            {
                askedSignIn = true;
                opened = false;
                sentFrom = null;
            }
            return true;
        }
        catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal)
        {
            lock (sync)
            {
                refusal = refused.HubWords ?? refused.Message;
                askedSignIn = false;
            }
            return false;
        }
        catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or System.Text.Json.JsonException)
        {
            lock (sync)
            {
                refusal = NoAnswer;
                askedSignIn = false;
            }
            return false;
        }
    }

    /// <summary>**Switches the live account of <paramref name="provider"/> on this agent's machine**
    /// (<c>POST /ui/machines/&lt;agent&gt;/signin</c> with <c>replace: true</c>; the Mac's <c>SignInWizard</c>
    /// "Switch account" / <c>MachineSignInSection</c>).</summary>
    public Task<bool> ReplaceSignInAsync(string provider, CancellationToken cancel = default) =>
        SignInAsync(provider, replace: true, cancel);

    /// <summary>**The install of an agent that is not placing, again** (the Mac's <c>choose</c> of <c>.installAgain</c>):
    /// the same command on the same server, with the provider it has and its role in the team, a lead as a lead and any
    /// other as a worker. The server repeats only what is missing, and its sign-in step gives the owner a new code.</summary>
    private async Task InstallAgainAsync(string server, string provider, CancellationToken cancel)
    {
        try
        {
            if ((await OwnerReads.TeamAsync(calls, cancel).ConfigureAwait(false)).Value is not { } team)
            {
                Refusal = NoAnswer;
                return;
            }
            var role = team.LineOf(Agent)?.Role == "lead" ? "lead" : "worker";
            await OwnerReads.AddAgentAsync(calls, server, team.Sha256, Agent, provider, role, cancel: cancel).ConfigureAwait(false);
        }
        catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal) { Refusal = refused.HubWords ?? refused.Message; }
        catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or System.Text.Json.JsonException)
        {
            Refusal = NoAnswer;
        }
    }

    // ---------------------------------------------------------------- the machine check and the activation

    /// <summary>The check that this visit asked for, by the id of the newest check before it (0 for none), so that each
    /// one is asked once (the Mac's <c>askedCheck</c>); null before the first.</summary>
    public long? AskedCheck { get { lock (sync) return askedCheck; } private set { lock (sync) askedCheck = value; } }

    /// <summary>This visit asked the hub to activate the agent: once, and again only by Try again (the Mac's
    /// <c>askedActivation</c>).</summary>
    public bool AskedActivation { get { lock (sync) return askedActivation; } private set { lock (sync) askedActivation = value; } }

    /// <summary>The hub took the activation: the page waits for the reading that says so (the Mac's <c>activated</c>).</summary>
    public bool Activated { get { lock (sync) return activated; } private set { lock (sync) activated = value; } }

    /// <summary>**The newest check of its machine passed for its saved settings, recently enough for the hub to activate
    /// it** (the Mac's <c>permits</c>, by the hub's own clock).</summary>
    public bool Permits(AgentReading reading) =>
        reading.Machine(Agent) is { Verify: { } verify } machine && verify.PermitsActivation(machine, reading.Machines?.DesiredRevision, reading.Time);

    /// <summary>A check of its machine waits for its result.</summary>
    private static bool Checking(MachineStatus? machine) => machine?.Check?.IsPending == true;

    /// <summary>The newest check of its machine has its result.</summary>
    private static bool Checked(MachineStatus? machine) =>
        machine?.Check is { State: "completed" } check && machine.Verify?.Check == check.Id;

    /// <summary>Its machine is still taking its new settings: a check now would check the old ones.</summary>
    private static bool Loading(MachineStatus? machine) =>
        machine is not null && (machine.SettingsPending == true || machine.Update.State != "current");

    /// <summary>**Where the activation stands** (the Mac's <c>activationState</c>): null while the check or the activation
    /// goes on, or goes next by itself; else it stopped, with the hub's words, or with the check's own one line (the first
    /// item that the activation needs and that did not pass, <see cref="AgentSetupFlow.Blocker"/>), or with no words for
    /// an activation that the hub took and that no reading shows yet. <paramref name="busy"/>: a press of this setup is on
    /// its way.</summary>
    public ActivationStop? Activation(AgentReading reading, bool busy)
    {
        var machine = reading.Machine(Agent);
        if (busy || Checking(machine) || Loading(machine)) return null;
        if (Refusal is { } refusal) return new ActivationStop(refusal);
        if (InstallStopped(reading) is { } stopped) return new ActivationStop(stopped);
        if (Permits(reading)) return AskedActivation && !Activated ? new ActivationStop(null) : null;
        if (AskedCheck is not { } asked || machine?.Check is not { } check || check.Id <= asked || check.IsPending) return null;
        return new ActivationStop(Checked(machine) ? AgentSetupFlow.Blocker(machine.Verify) : check.Detail);
    }

    /// <summary>**A check or an activation goes next by itself on the activation's page** (the Mac's <c>follow</c>), once on
    /// each visit: the machine's check, and the activation once a check passed. Not for an agent that is only signed out,
    /// nor for the manager of a new fleet, which is active from the start; not while a check waits or the machine loads its
    /// settings, and not after a stop, which only Try again ends.</summary>
    public bool ActivationDue(AgentReading reading, AgentPage page)
    {
        var machine = reading.Machine(Agent);
        if (page.Kind != AgentSetupPage.Activate || SigningInAgain(reading) || Placing(reading) || Checking(machine) || Loading(machine) ||
            Refusal is not null || AccountInstallFailed(reading))
            return false;
        return Permits(reading) ? !AskedActivation : AskedCheck is null;
    }

    /// <summary>**Runs it**: the activation when the newest check permits it, else the check. A command that a cancel ended
    /// may not have reached the hub, so the next read asks again: the hub keeps one check that waits, and an activation of
    /// an active agent changes nothing.</summary>
    public async Task FollowActivationAsync(AgentReading reading, AgentPage page, CancellationToken cancel = default)
    {
        if (!ActivationDue(reading, page)) return;
        try
        {
            if (Permits(reading))
            {
                AskedActivation = true;
                await ActivateAsync(reading, cancel).ConfigureAwait(false);
            }
            else await CheckAsync(reading, cancel).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            lock (sync)
            {
                askedActivation = false;
                askedCheck = null;
            }
            throw;
        }
    }

    /// <summary>**The machine's check** (the Mac's <c>check</c>): asked once for this visit. A refusal is the page's orange
    /// line. A check that got no answer is asked again at the next read: the Mac's request line sends such a command again
    /// by itself, and the PC has no such line for it (the hub keeps one check that waits, and a second ask gets that one).</summary>
    private async Task CheckAsync(AgentReading reading, CancellationToken cancel)
    {
        AskedCheck = reading.Machine(Agent)?.Check?.Id ?? 0;
        Refusal = null;
        try { await OwnerReads.CheckAsync(calls, Agent, cancel: cancel).ConfigureAwait(false); }
        catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal) { Refusal = refused.HubWords ?? refused.Message; }
        catch (HubException lost) when (lost.Kind == HubErrorKind.NoAnswer) { AskedCheck = null; }
        catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or System.Text.Json.JsonException) { }
    }

    /// <summary>**The activation, against the newest team.json** (the Mac's <c>activate</c>): the hub takes it only after a
    /// passed check of the saved settings, and the setup's page then waits for the reading that shows the agent active. A
    /// team.json that changed between the read and the press is read again, once, as the Mac's request line does.</summary>
    private async Task ActivateAsync(AgentReading reading, CancellationToken cancel)
    {
        if (!Permits(reading)) return;
        Refusal = null;
        for (var attempt = 0; attempt < 2; attempt++)
        {
            TeamReading? team;
            try { team = (await OwnerReads.TeamAsync(calls, cancel).ConfigureAwait(false)).Value; }
            catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { team = null; }
            if (team is null)
            {
                Refusal = CannotReadTeam;
                return;
            }
            try
            {
                if ((await OwnerReads.ActivateAsync(calls, Agent, team.Sha256, cancel: cancel).ConfigureAwait(false)).Value is not null)
                    Activated = true;
                return;
            }
            catch (HubException refused) when (refused is { Status: 409, Code: "team_changed" } && attempt == 0) { }
            catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal)
            {
                Refusal = refused.HubWords ?? refused.Message;
                return;
            }
            catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or System.Text.Json.JsonException)
            {
                Refusal = NoAnswer;
                return;
            }
        }
    }

    /// <summary>**Try again of a stop on the activation's page** (the Mac's <c>tryAgain</c>): the check and the activation
    /// run again by themselves, as on a first visit. For an agent on a key or a model server, the setup runs its install
    /// again first when it stopped (<see cref="InstallAgainOnAccountAsync"/>), or gives its key again when its check found
    /// none (<see cref="NoKeyGrant"/>).</summary>
    public void TryAgain()
    {
        lock (sync)
        {
            refusal = null;
            askedCheck = null;
            askedActivation = false;
            activated = false;
        }
    }

    // ---------------------------------------------------------------- an agent on a key or a model server (PC piece U5f)

    /// <summary>**The install of an agent on a key or a model server stopped** (the Mac's <c>installStopped</c>, picture 8:
    /// "If the check stops: Activate Iris, one orange line, Try again, as today"): the activation's page says why, in one
    /// orange line over Try again, which runs the install again. Null for any other agent, and while no install of it
    /// failed.</summary>
    public string? InstallStopped(AgentReading reading)
    {
        if (reading.Agent is not { Provider: { } provider } line) return null;
        var job = AgentSetupFlow.Job(Agent, reading.Server(Agent), active: line.Active == true && !Placing(reading));
        if (job is not { Kind: "install", State: "failed" }) return null;
        return AgentSetupFlow.Stopped(line.Runtime, job, reading.Machine(Agent), provider);
    }

    /// <summary>The failed job (its id and the time of its last change) and the check that a press of Try again last wrote for:
    /// the same one takes no second write.</summary>
    private (long Id, double Updated)? installedFor;
    private long? grantedFor;
    private (long Id, double Updated)? InstalledFor { get { lock (sync) return installedFor; } set { lock (sync) installedFor = value; } }
    private long? GrantedFor { get { lock (sync) return grantedFor; } set { lock (sync) grantedFor = value; } }

    /// <summary>**The install of an agent on a key or a model server failed**, also while no team has said its AI yet
    /// (<see cref="SetupAgent.AccountUnread"/>): no check runs over it, and Try again runs it again (the readers of U5f,
    /// round 2).</summary>
    public bool AccountInstallFailed(AgentReading reading) =>
        reading.Agent is { OnAccount: true } line &&
        AgentSetupFlow.Job(Agent, reading.Server(Agent), active: line.Active == true && !Placing(reading)) is { Kind: "install", State: "failed" };

    /// <summary>**The key's read grant again, with the key's reference from the team at the press** (the Mac's
    /// <c>grantAgain</c>, whose reference comes from its poll's team; here read again at the press, as the install again
    /// reads it; the readers of U5f, round 2): nothing for a team that does not answer, or for an agent whose account has
    /// no key. A grant that does not go leaves the next check to say it, with no line of its own.</summary>
    public async Task GrantAgainAsync(AgentReading reading, Func<ModelAccount, string, CancellationToken, Task<bool>> grant,
                                      CancellationToken cancel = default)
    {
        // **One grant for one check that found no key** (the readers of U5f, round 3): a press that comes before a read
        // answers, on the same check, writes nothing again.
        var check = reading.Machine(Agent)?.Verify?.Check;
        if (check is { } id && GrantedFor == id) return;
        TeamReading? team;
        try { team = (await OwnerReads.TeamAsync(calls, cancel).ConfigureAwait(false)).Value; }
        catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { return; }
        // the account as the team names it at the press: its key's reference and its provider, whose site the grant takes
        // from this app's own table (owner API 1.430, ModelKeyGrant)
        if (team?.ModelAccountOf(Agent) is not { Secret: not null } account) return;
        // only a grant that went counts: one that did not go is no write, and the next press may give it again
        if (await grant(account, Agent, cancel).ConfigureAwait(false)) GrantedFor = check;
    }

    /// <summary>**The key of this agent's account, when its last check stopped on the account item's <c>no_key</c>** (the
    /// Mac's <c>noKeyGrant</c>, review M4): a grant that failed after the add left team.json and the vault without it, so
    /// Try again gives it again first, under the hood. The reference of the key (<c>bws://…</c>), never the key.</summary>
    public string? NoKeyGrant(AgentReading reading)
    {
        if (reading.Agent is not { Provider: not null }) return null;
        if (reading.Machine(Agent)?.Verify?.Items.FirstOrDefault(i => i.Kind == "account") is not { } item || item.State == "ok" ||
            item.CodeName != "no_key")
            return null;
        return reading.Team?.ModelAccountOf(Agent)?.Secret;
    }

    /// <summary>**The install of an agent on a key or a model server again** (the Mac's <c>installAgain</c>): the same
    /// command, server and account, against the team.json that the hub gives now, with its role in the team, a lead as a
    /// lead and any other as a worker (<see cref="OwnerReads.AddAgentOnAccountAsync"/>). The server repeats only what is
    /// missing. A team whose line has no account says that the team cannot be read; a refusal is the page's orange line.
    /// Nothing goes for an agent with no server.</summary>
    public async Task InstallAgainOnAccountAsync(AgentReading reading, CancellationToken cancel = default)
    {
        if (reading.Server(Agent) is not { } server) return;
        // **One install again for one failed job** (the readers of U5f, round 3): a press that comes before a read answers
        // (the window went behind, the hub is slow, the read failed and kept the old list) sees the same failed job, and
        // writes nothing again for it, so no second POST gets the hub's 409 line. A job that ran again and failed again
        // has a new time of its last change, and takes a press again.
        var job = AgentSetupFlow.Job(Agent, server, active: reading.Agent?.Active == true && !Placing(reading));
        if (job is { } failed && InstalledFor == (failed.Id, failed.Updated)) return;
        Refusal = null;
        try
        {
            if ((await OwnerReads.TeamAsync(calls, cancel).ConfigureAwait(false)).Value is not { } team)
            {
                Refusal = NoAnswer;
                return;
            }
            if (team.LineOf(Agent)?.AccountId is not { } account)
            {
                Refusal = CannotReadTeam;
                return;
            }
            var role = team.LineOf(Agent)?.Role == "lead" ? "lead" : "worker";
            await OwnerReads.AddAgentOnAccountAsync(calls, server.Name, team.Sha256, Agent, account, role, cancel: cancel).ConfigureAwait(false);
            // only an install that the hub took counts: a refusal or no answer is no write that holds the next press
            if (job is not null) InstalledFor = (job.Id, job.Updated);
        }
        catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal) { Refusal = refused.HubWords ?? refused.Message; }
        catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or System.Text.Json.JsonException)
        {
            Refusal = NoAnswer;
        }
    }

    /// <summary>**Claude Code's code, to the machine, and then forgotten here**: only while the sign-in waits for it and
    /// no code is on its way.</summary>
    public async Task<bool> SendCodeAsync(AgentReading reading, string code, CancellationToken cancel = default)
    {
        if (MachineLogin.CodeOf(code) is null || reading.Machine(Agent)?.Login is not { } login) return false;
        lock (sync)
        {
            // The check and the note that a code is on its way, together: a second send never passes between them.
            if (login.CodeOnItsWay(sentFrom)) return false;
            refusal = null;
            sentFrom = login.UpdatedAt;
        }
        try
        {
            await OwnerReads.SignInCodeAsync(calls, Agent, code, cancel: cancel).ConfigureAwait(false);
            return true;
        }
        catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or System.Text.Json.JsonException)
        {
            SentFrom = null;
            Refusal = (e as HubException) is { Kind: HubErrorKind.Refusal } refused ? refused.HubWords ?? CodeLost : CodeLost;
            return false;
        }
    }

    /// <summary>**The provider's own page opens by itself** only for a sign-in that the owner's press asked for here, and
    /// only once; the window opens <see cref="Agents.SignInPage.Link"/>, which is only ever a link of the provider's own
    /// hosts.</summary>
    public bool OpensByItself(SignInPage page)
    {
        lock (sync) return AgentSetupFlow.OpensByItself(askedSignIn, opened, page.Link);
    }

    /// <summary>Adapts <see cref="OwnerReads.ICalls"/> to <see cref="IAgentsCalls"/> so callers that already supply
    /// <see cref="OwnerReads.ICalls"/> can run <see cref="AgentsClient.PrepareRuntimeAsync"/> with zero constructor
    /// churn.</summary>
    private sealed class OwnerAgentsCalls(OwnerReads.ICalls inner) : IAgentsCalls
    {
        public string? Database => inner.Database;

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type,
                                                IReadOnlyList<(string Name, string Value)>? query, int limit,
                                                CancellationToken cancel) where T : class =>
            query is { Count: > 0 }
                ? throw new NotSupportedException("OwnerReads.ICalls does not carry query parameters.")
                : inner.GetAsync(route, type, limit, cancel);

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body,
                                                                    JsonTypeInfo<TBody> bodyType,
                                                                    JsonTypeInfo<TAnswer> answerType,
                                                                    Guid? requestId,
                                                                    CancellationToken cancel) where TAnswer : class =>
            inner.PostAsync(route, body, bodyType, answerType, requestId, cancel);
    }
}
