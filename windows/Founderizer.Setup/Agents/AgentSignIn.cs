using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Setup.FirstRun;

namespace Founderizer.Setup.Agents;

/// <summary>What the sign-in of a signed-out agent needs from the PC (the window gives each; a test gives stand-ins).</summary>
public sealed class AgentSignInSettings
{
    /// <summary>The owner's calls of the hub (<see cref="OwnerReads.Of"/> of the owner's store).</summary>
    public required OwnerReads.ICalls Calls { get; init; }
    /// <summary>The owner's store as it is now.</summary>
    public required Func<StoreState> State { get; init; }
    /// <summary>The first run's kept answers, which the setup's settings need: the sign-in writes no mark there.</summary>
    public required ISetupChoices Choices { get; init; }
    /// <summary>The owner's store reads the hub again now (the Mac's <c>store.refresh</c> while the sign-in ends).</summary>
    public Func<Task>? Refresh { get; init; }
    public Func<TimeSpan, CancellationToken, Task> Pause { get; init; } = Task.Delay;
    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;
    /// <summary>The key's grant again of an agent on a key whose check found none (PC piece U5f,
    /// <see cref="ManagerSetupSettings.GrantKey"/>); null: no grant goes.</summary>
    public Func<ModelAccount, string, CancellationToken, Task<bool>>? GrantKey { get; init; }
}

/// <summary>**The sign-in of an active agent that its provider signed out, in place of its chat** (windows-app-plan-v2.md,
/// piece U6a; the Mac's <c>AgentSetupFlow.shows</c> with <c>signed_in</c> false and <c>AgentSetupWizard</c> with
/// <c>signingInAgain</c>, which the Mac draws in the agent's page with the sidebar, not over the window): the provider's
/// page with the card of the provider that the agent has now, its sign-in, and "Signing in to &lt;provider&gt;" until a
/// reading shows it signed in; then its chat. With no Activate (<see cref="ManagerSetup.ForSignIn"/>). And **the setup of an
/// agent that is not active**, in the same place (piece U5c).
///
/// <list type="bullet">
/// <item>**The manager**: the hub's own word in each reading of the owner's store, <c>manager_warning</c> of kind
/// <c>signed_out</c> (its machine reports its own provider signed out), and only in a current reading (<see
/// cref="StoreState.IsFresh"/>): the store keeps its last reading between two starts, and an old word must not open the
/// page at a start with no hub. Each other kind keeps the chat. No read of its own.</item>
/// <item>**An agent that is not active** (piece U5c: a team card added it, or the owner deactivated it): <c>active</c>
/// false in a current reading, which the daily read gives, so no read of its own. Its page is L4b's whole setup (<see
/// cref="ManagerSetup.ForAgent"/>): its install, its sign-in, then the machine's check and its activation by themselves,
/// with no press but the sign-in (the Mac's <c>AgentSetupFlow.fillsWindow</c>: "An agent that ran before, signed out or
/// deactivated, keeps its setup in its own page: active is false for a new agent and for a deactivated one alike").</item>
/// <item>**Another agent that is active**: GET /ui/servers and GET /ui/machines (<see cref="AgentSetupModel.ReadAsync"/>)
/// once when its chat opens, and again every 30 seconds while the window is in front with that chat open; not behind, and
/// not while another page is open (<see cref="Note"/>, from the store's own <see cref="StoreState.OpenChat"/> and <see
/// cref="StoreState.Front"/>). Its machine's sign-in is false: the page. A read that fails, or whose machine is stale or
/// not listed, changes nothing.</item>
/// </list>
///
/// The page shows only on a PC that is the owner's computer of the hub (<see cref="HubRole.Owner"/>: the owner's reads need
/// its key), on a hub that serves the setup's features (<see cref="AgentSetupFlow.Features"/>), for an agent with a
/// provider that signs in. Once it shows, it stays until its own reading ends it (<see cref="ManagerSetupView.Ended"/>),
/// also over a reading that is not current while its page shows (<see cref="ManagerSetup.Runs"/>). Its reads and presses go
/// only while the window is in front (<see cref="ManagerSetupSettings.InFront"/>), and a new visit of its page starts from
/// its own read. The end of the manager's page keeps the warning's episode (its <c>since</c>):
/// the same episode does not open the page again, so a warning that the hub ends a little later than the machine's
/// sign-in does not bring the owner back to a finished sign-in. A new episode opens it again.</summary>
public sealed class AgentSignIn(AgentSignInSettings settings)
{
    /// <summary>The kind of the manager's warning that opens its sign-in (owner API 1.65, <c>manager_warning</c>).</summary>
    public const string SignedOut = "signed_out";

    /// <summary>The time between two reads of another agent's sign-in while its chat is open in front.</summary>
    public static readonly TimeSpan Every = TimeSpan.FromSeconds(30);

    /// <summary>The time before the next look while the owner's store has no current reading: no read goes then.</summary>
    public static readonly TimeSpan NotCurrent = TimeSpan.FromSeconds(2);

    private readonly object gate = new();
    /// <summary>The sign-ins that show now or showed, by agent, with the warning's episode that opened the manager's.</summary>
    private readonly Dictionary<string, (ManagerSetup Setup, string? Episode)> setups = [];
    /// <summary>**The setups of an account's program that ended on their own read** (PC piece U5f; the readers of round 3):
    /// the hub, the generation, the agent and its program. Such an agent whose team says no account with a kind (Grok on a
    /// plan, or a provider that this PC does not know) has no setup, as on the Mac, so its chat shows while its row stays
    /// inactive on that program; another program, an activation or another hub or generation takes the mark away.</summary>
    private readonly HashSet<(string Hub, string Db, string Agent, string Runtime)> endedOnAccount = [];
    /// <summary>The account's mark of each account's setup that shows now, by agent.</summary>
    private readonly Dictionary<string, (string Hub, string Db, string Agent, string Runtime)> onAccountSetups = [];
    /// <summary>The manager's warning episodes whose sign-in ended: hub, generation, agent and <c>since</c>.</summary>
    private readonly HashSet<string> endedEpisodes = [];
    /// <summary>What the reads of another agent said last, by agent: the hub, the generation, and signed out on its server.</summary>
    private readonly Dictionary<string, (string Hub, string Db, bool SignedOut)> read = [];
    /// <summary>The chat that is open in the window while the window is in front, or null.</summary>
    private string? watched;
    private CancellationTokenSource? loop;

    /// <summary>Called when a read of another agent changes whether its sign-in shows, on no thread in particular.</summary>
    public event EventHandler? Changed;

    /// <summary>**The setup that shows in place of <paramref name="agent"/>'s chat now**: its sign-in, or for an agent that
    /// is not active its whole setup; null for its chat.</summary>
    public ManagerSetup? Of(StoreState state, string agent, DateTimeOffset now)
    {
        if (state.Role != HubRole.Owner || state.Hub is not { } hub || state.Fleet is not { } fleet) return null;
        lock (gate)
        {
            if (setups.TryGetValue(agent, out var kept))
            {
                if (kept.Setup.Mark.IsOf(hub, fleet.Db) && !kept.Setup.View.Ended)
                {
                    // On a reading that is not current it stays only while its page shows now: a page that opens again on
                    // an old reading would show a page that the agent may have left since.
                    return state.IsFresh(now) || kept.Setup.Runs ? kept.Setup : null;
                }
                setups.Remove(agent);
                var wasOnAccount = onAccountSetups.Remove(agent, out var accountMark);
                if (kept.Setup.View.Ended)
                {
                    // The sign-in ended on its own reading: the word that opened it does not open it again.
                    if (kept.Episode is { } episode) endedEpisodes.Add(episode);
                    // An account's setup marks the chat only when its own last reading showed the agent there, on that
                    // program, with no account with a kind (the readers of U5f, round 4): not when it ended because the
                    // agent went (deleted, then added again on a key) or became active.
                    if (wasOnAccount && kept.Setup.View.Reading?.Agent is { OnAccount: false, Active: false } last &&
                        last.Runtime == accountMark.Runtime)
                        endedOnAccount.Add(accountMark);
                    read.Remove(agent);
                }
            }
            // A row that is missing or active in this reading takes the agent's account marks away (the readers of U5f,
            // round 4): an agent deleted and added again, or activated and deactivated elsewhere, reads its team again.
            if (fleet.Agents.FirstOrDefault(a => a.Name == agent) is not { Active: false }) endedOnAccount.RemoveWhere(m => m.Agent == agent);
            if (!state.IsFresh(now) || !AgentSetupFlow.Features.All(fleet.Offers)) return null;
            if (fleet.Agents.FirstOrDefault(a => a.Name == agent) is not { } row) return null;
            // **An inactive agent of an account's program on a hub with accounts with a kind** (PC piece U5f): its setup has no
            // sign-in, and its own read of the team says its AI; any other agent needs a provider that signs in.
            var onAccount = row.Active == false && fleet.Offers(ModelProviders.Feature) && ModelProviders.IsAccountProgram(row.Runtime);
            var mark = (Key(hub), fleet.Db, agent, row.Runtime);
            // Its setup ended on its own read, because its team says no account with a kind: its chat, with no read loop.
            if (onAccount && endedOnAccount.Contains(mark)) return null;
            if (!onAccount && !MachineLogin.CanSignIn(row.Runtime)) return null;
            if (row.Active == false)
            {
                // Not active: its whole setup, with the check and the activation (piece U5c).
                var setupOf = ManagerSetup.ForAgent(SetupSettings(), hub, fleet.Db, agent);
                setups[agent] = (setupOf, null);
                if (onAccount) onAccountSetups[agent] = mark;
                return setupOf;
            }
            if (row.Active != true) return null;
            string? opens = null;
            if (row.Role == "manager")
            {
                if (fleet.ManagerWarning is not { Kind: SignedOut } warning) return null;
                opens = Episode(hub, fleet.Db, agent, warning.Since);
                if (endedEpisodes.Contains(opens)) return null;
            }
            else if (!read.TryGetValue(agent, out var last) || last != (Key(hub), fleet.Db, true)) return null;
            var setup = ManagerSetup.ForSignIn(SetupSettings(), hub, fleet.Db, agent);
            setups[agent] = (setup, opens);
            return setup;
        }
    }

    /// <summary>The setup's own reads and presses: the owner's calls, while the owner's store holds a current reading and the
    /// window is in front (<see cref="ManagerSetupSettings.InFront"/>).</summary>
    private ManagerSetupSettings SetupSettings() => new()
    {
        Calls = settings.Calls,
        Fleet = () => settings.State().Fleet,
        Hub = () => settings.State().Hub,
        Choices = settings.Choices,
        Refresh = settings.Refresh,
        Fresh = ManagerSetupSettings.InFront(settings.State, settings.Now),
        // The check and the activation go only while the owner's store can send a write (the Mac's `store.canWrite`).
        CanWrite = () => settings.State().CanWrite(settings.Now()),
        Pause = settings.Pause,
        GrantKey = settings.GrantKey,
    };

    private static string Key(Uri hub) => hub.GetLeftPart(UriPartial.Authority);

    private static string Episode(Uri hub, string db, string agent, double since) =>
        Key(hub) + "|" + db + "|" + agent + "|" + since.ToString("R", System.Globalization.CultureInfo.InvariantCulture);

    /// <summary>**A state of the owner's store**: the chat that the window shows (<see cref="StoreState.OpenChat"/>) while it
    /// is in front (<see cref="StoreState.Front"/>: shown, and not minimized). The reads of that agent's sign-in start when
    /// its chat opens or the window comes to the front, and stop when the chat closes or the window goes behind. The same
    /// chat in front again changes nothing.</summary>
    public void Note(StoreState state)
    {
        var agent = state.Front ? state.OpenChat : null;
        CancellationTokenSource? next = null;
        lock (gate)
        {
            if (watched == agent) return;
            // What the reads of a chat that closes said goes with it: its next opening reads again.
            if (watched is { } before) read.Remove(before);
            watched = agent;
            loop?.Cancel();
            loop = null;
            if (agent is not null) loop = next = new CancellationTokenSource();
        }
        if (next is not null) _ = RunAsync(agent!, next.Token);
    }

    /// <summary>One read now, then one each 30 seconds, until the chat closes or the window goes behind. While the owner's
    /// store has no current reading, no read goes, and the next look comes sooner.</summary>
    private async Task RunAsync(string agent, CancellationToken cancel)
    {
        var model = new AgentSetupModel(settings.Calls, agent, placing: false);
        while (!cancel.IsCancellationRequested)
        {
            bool current;
            try { current = await ReadAsync(model, agent, cancel).ConfigureAwait(false); }
            catch (OperationCanceledException) { return; }
            catch (Exception e) when (e is not OutOfMemoryException) { current = true; }
            try { await settings.Pause(current ? Every : NotCurrent, cancel).ConfigureAwait(false); }
            catch (OperationCanceledException) { return; }
        }
    }

    /// <summary>One read of another agent's sign-in, when it is one to read: false while the owner's store has no current
    /// reading.</summary>
    private async Task<bool> ReadAsync(AgentSetupModel model, string agent, CancellationToken cancel)
    {
        var state = settings.State();
        if (state.Role != HubRole.Owner || state.Hub is not { } hub || state.Fleet is not { } fleet) return true;
        // Only the chat that is open in front: a read never outlives its chat or the window's place in front.
        if (!state.Front || state.OpenChat != agent) return true;
        if (!state.IsFresh(settings.Now())) return false;
        if (!AgentSetupFlow.Features.All(fleet.Offers)) return true;
        // **A marked agent's team, read again** (PC piece U5f, the readers of round 4): its chat stands because its team gave
        // it no account with a kind; a team that gives it one now (a key that the owner gave it on the Mac) takes the mark
        // away, so its setup comes back at the window's next ask.
        if (fleet.Agents.FirstOrDefault(a => a.Name == agent) is { Active: false } inactive)
        {
            var mark = (Key(hub), fleet.Db, agent, inactive.Runtime);
            bool marked;
            lock (gate) marked = endedOnAccount.Contains(mark);
            if (!marked) return true;
            TeamReading? team;
            try { team = (await OwnerReads.TeamAsync(settings.Calls, cancel).ConfigureAwait(false)).Value; }
            catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { return true; }
            if (team?.ModelAccountOf(agent) is null) return true;
            bool dropped;
            lock (gate) dropped = !cancel.IsCancellationRequested && endedOnAccount.Remove(mark);
            if (dropped) Changed?.Invoke(this, EventArgs.Empty);
            return true;
        }
        if (fleet.Agents.FirstOrDefault(a => a.Name == agent) is not { Active: true, Role: not "manager" } row ||
            !MachineLogin.CanSignIn(row.Runtime))
            return true;
        var reading = await model.ReadAsync(fleet, cancel).ConfigureAwait(false);
        // A read that failed, or a machine that is stale or not listed, says nothing of its sign-in.
        if (reading.Agent is not { SignedIn: { } signedIn } line) return true;
        var now = (Hub: Key(hub), fleet.Db, SignedOut: line.Placed && !signedIn);
        bool changed;
        lock (gate)
        {
            // A read whose chat closed meanwhile keeps nothing: Note takes the chat's reading away and ends its reads under
            // this same lock, so the check here, and not one before it, sees each close (the readers of U6a).
            if (cancel.IsCancellationRequested) return true;
            var was = read.TryGetValue(agent, out var before) && before.Hub == now.Hub && before.Db == now.Db && before.SignedOut;
            changed = was != now.SignedOut;
            read[agent] = now;
        }
        // Only a change of what the chat's place shows calls the window.
        if (changed) Changed?.Invoke(this, EventArgs.Empty);
        return true;
    }
}
