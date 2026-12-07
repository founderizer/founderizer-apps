using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Setup.Cloud;
using Founderizer.Setup.Install;
using Founderizer.Setup.Network;

namespace Founderizer.Setup.FirstRun;

/// <summary>**One server's line on the first run's build page** (the Mac's FleetCore/FleetBuild.swift; the owner's "that
/// is brilliant!" of 16 November 2026): what runs there now in a few words, the minutes left, and a bar of four parts
/// (<see cref="InstallPhases.Names"/>), each from 0 to 1. The owner's turn, the manager's sign-in, has its words in the
/// dot's orange and no minutes; a server that is ready shows none of the three.</summary>
public sealed record FleetBuildRow(string? Words, int? Minutes, IReadOnlyList<double>? Parts, bool OwnersTurn)
{
    /// <summary>The seconds of a provider's build before its install: about 75 from the press to the server on the
    /// private network, the last 30 of them the server that starts and comes on that network.</summary>
    public const int BuildSeconds = 75, StartSeconds = 30;
    /// <summary>The bar's first part once the provider's server starts.</summary>
    public const double StartShare = 0.6;

    /// <summary>The provider makes the server, or the server starts and comes on the private network.</summary>
    public static FleetBuildRow Building(bool joining, IReadOnlyList<string> plan) =>
        new(joining ? "Starting your server" : "Making your server", MinutesOf((joining ? StartSeconds : BuildSeconds) + SecondsOf(plan)),
            [joining ? StartShare : 0.2, 0, 0, 0], false);

    /// <summary>The manager's own server is on the private network, and the hub does not answer yet.</summary>
    public static FleetBuildRow WaitsForHub(IReadOnlyList<string> plan) =>
        new("Waiting for your hub", MinutesOf(SecondsOf(plan)), [StartShare, 0, 0, 0], false);

    /// <summary>An install that began and has no step yet: the bar's first part where the provider's build left it.</summary>
    public static FleetBuildRow Starting(IReadOnlyList<string> plan, bool afterBuild) =>
        new("Starting your server", MinutesOf(SecondsOf(plan)), [afterBuild ? StartShare : 0, 0, 0, 0], false);

    /// <summary>**An install that runs**: its words, minutes and parts. The words are the one table's
    /// (<see cref="InstallPhases.Status"/>, F4 piece 4), and the checks of an agent's server name that server. An install whose steps are all done has no words and no
    /// minutes, and one whose step that runs has passed its estimate has its words and no minutes
    /// (<see cref="InstallPhases.MinutesLeft"/>).</summary>
    public static FleetBuildRow Installing(InstallPhases phases, string? joinFor = null, bool afterBuild = false)
    {
        var parts = phases.Parts.ToList();
        if (afterBuild && parts.Count > 0) parts[0] = StartShare + (1 - StartShare) * parts[0];
        var words = phases.Status;
        if (joinFor is not null && phases.Step == "verify") words = $"Checking {joinFor}'s server";
        return new FleetBuildRow(words, phases.Step is null || phases.MinutesLeft is not { } left ? null : Math.Max(1, left),
                                 parts, false);
    }

    /// <summary>The hub puts the manager on its server with its AI program.</summary>
    public static FleetBuildRow SettingUp(string program) => new($"Installing {program}", 1, [1, 1, 1, 0.5], false);

    /// <summary>The manager's sign-in is the owner's turn: in orange, with no minutes.</summary>
    public static FleetBuildRow SignIn { get; } = new("Waiting for your sign-in", null, [1, 1, 1, 1], true);

    /// <summary>A server that is ready: no words, no minutes and no bar.</summary>
    public static FleetBuildRow Ready { get; } = new(null, null, null, false);

    internal static int SecondsOf(IReadOnlyList<string> plan) =>
        plan.Sum(step => InstallPhases.Seconds.TryGetValue(step, out var s) ? s : InstallPhases.OtherStep);

    internal static int MinutesOf(int seconds) => Math.Max(1, (int)Math.Ceiling(seconds / 60.0));

    public bool Equals(FleetBuildRow? other) =>
        other is not null && Words == other.Words && Minutes == other.Minutes && OwnersTurn == other.OwnersTurn &&
        (Parts is null ? other.Parts is null : other.Parts is not null && Parts.SequenceEqual(other.Parts));

    public override int GetHashCode() => HashCode.Combine(Words, Minutes, OwnersTurn, Parts?.Count);
}

/// <summary>The names of the servers that the PC makes (the Mac's <c>FleetOnTailscale.freeName</c>).</summary>
public static class ServerNamesOfPc
{
    /// <summary>**A name no device of the network has**, nor this PC, nor a build of this PC that may still stand at its
    /// provider: the first free <c>worker-N</c>. A device's own host name counts as its name too: a server that Tailscale
    /// calls "worker-1-1" keeps "worker-1" there, and a new "worker-1" would be one more of that name.</summary>
    public static string Free(string statusJson, IEnumerable<string> taken)
    {
        var names = new HashSet<string>(StringComparer.Ordinal);
        foreach (var device in PcNetwork.Devices(statusJson))
        {
            names.Add(device.Name);
            if (device.Host.Length > 0) names.Add(device.Host);
        }
        if (PcNetwork.OwnName(statusJson) is { } own) names.Add(own);
        foreach (var name in taken) names.Add(name.ToLowerInvariant());
        for (var n = 1; n <= names.Count + 1; n++)
            if (!names.Contains($"worker-{n}")) return $"worker-{n}";
        return $"worker-{names.Count + 1}";
    }

    /// <summary>**A new server's name from a reading of this PC's network now** (the Mac's
    /// <c>FleetOnTailscale.freeName(live:)</c>), with the address of each device of that reading; null with no such reading
    /// (<see cref="PcNetwork.Live"/>). A Tailscale that does not answer, that is stopped or still starting shows no device,
    /// and "not known" is never "free": the new server would take the name of a device that is there.</summary>
    public static (string Name, IReadOnlySet<string> Before)? FreeLive(string? output, IEnumerable<string> taken)
    {
        if (output is null || PcNetwork.Live(output) is not { } devices) return null;
        var json = output[output.IndexOf('{')..];
        return (Free(json, taken), devices.Select(d => d.Address).ToHashSet(StringComparer.Ordinal));
    }
}

/// <summary>**A build had no reading of this PC's network to name its server by** (the Mac's <c>NoNetworkReading</c>): it
/// stops before the join key and before the provider is asked, with the line of a PC that is not on its private network
/// (<see cref="Founderizer.Core.PairingCode.NotOnNetworkWords"/>), and the page reads its list again.</summary>
public sealed class NoNetworkReading() : Exception(Founderizer.Core.PairingCode.NotOnNetworkWords);

/// <summary>**What the first run needs of Tailscale's API with the fleet's key** (<see cref="TailscaleApi"/>, piece L2): one
/// interface, so that a test gives a stand-in of the tailnet.</summary>
public interface IFleetNet
{
    bool IsHeld { get; }
    Task<FleetKeySetup> MakeFleetClientAsync(string accessToken, CancellationToken cancel = default);
    Task<string> AuthKeyAsync(string hostname, int lifeSeconds, CancellationToken cancel = default);
    Task<JoinedDevice?> JoinedAsync(string hostname, DateTimeOffset since, CancellationToken cancel = default);
    Task<IReadOnlyList<FleetDevice>> DevicesAsync(CancellationToken cancel = default);
    Task DeleteDeviceAsync(string id, CancellationToken cancel = default);
}

/// <summary>The tailnet of the fleet's key, through L2's <see cref="TailscaleApi"/>.</summary>
public sealed class FleetNet(TailscaleApi api) : IFleetNet
{
    public bool IsHeld => api.IsHeld;
    public Task<FleetKeySetup> MakeFleetClientAsync(string accessToken, CancellationToken cancel = default) => api.MakeFleetClientAsync(accessToken, cancel);
    public Task<string> AuthKeyAsync(string hostname, int lifeSeconds, CancellationToken cancel = default) => api.AuthKeyAsync(hostname, lifeSeconds, cancel);
    public Task<JoinedDevice?> JoinedAsync(string hostname, DateTimeOffset since, CancellationToken cancel = default) => api.JoinedAsync(hostname, since, cancel);
    public Task<IReadOnlyList<FleetDevice>> DevicesAsync(CancellationToken cancel = default) => api.DevicesAsync(cancel);
    public Task DeleteDeviceAsync(string id, CancellationToken cancel = default) => api.DeleteDeviceAsync(id, cancel);
}

/// <summary>What the provider's build of one server needs from the PC: the provider, the fleet's Tailscale key, this
/// PC's network, the app's SSH key, the records, and the clock.</summary>
public sealed record CloudDeps(
    Func<CloudProvider, ICloud> Cloud,
    IFleetNet Tailscale,
    Func<CancellationToken, Task<string?>> Status,
    Func<string> AppPublicLine,
    KeptRecords<BuildRecord> Builds,
    Func<DateTimeOffset> Now,
    Func<TimeSpan, CancellationToken, Task> Pause,
    PolicyPlace? Policy = null);

/// <summary>**A VPS made at a provider** (the Mac's <c>FleetCloudModel</c>): the token, the choice of the new server (and
/// the account's servers) before anything is made, and the build of exactly the server that the owner said yes to, with
/// its record kept from the moment the provider is asked. One build or one read at a time: a press while one runs does
/// nothing.</summary>
public sealed class CloudStep(CloudDeps deps)
{
    /// <summary><c>Choosing</c>: the provider's own servers and the new one, of which the owner chooses one before
    /// anything is made.</summary>
    public enum Stage { Token, Choosing, Making, Joining }

    /// <summary>What a page reads of this step.</summary>
    public sealed record View(Stage Stage, Stage? Stopped, string? Failure, CloudProvider? Provider, CloudServerUse Use, CloudOffer? Offer,
                              IReadOnlyList<CloudOffer> Choices, IReadOnlyList<CloudExisting> Existing, string? Chosen, bool TokenTaken,
                              bool AccountFull, int Listing, bool Lists, bool KeyEnded = false, bool AnotherProject = false)
    {
        public CloudExisting? ChosenServer => Existing.FirstOrDefault(s => s.Id == Chosen);
    }

    /// <summary>**What "Use this server" does with the chosen server of a provider's list** (the Mac's
    /// <c>useExisting</c>): hand a ready free server straight to a waiting agent, start the app-key install on a server
    /// this PC made, or open Other VPS's check at the server's address.</summary>
    public abstract record UseAction
    {
        private UseAction() { }

        /// <summary>The waiting agent takes this free server of the fleet, with no install.</summary>
        public sealed record Place(string Server) : UseAction;

        /// <summary>This PC made the server (behind a closed firewall, with the app's SSH key): install as root at its
        /// private address with no Other VPS check.</summary>
        public sealed record InstallDirect(CloudProvider Provider, string ServerId, string Name, InstallTarget Target) : UseAction;

        /// <summary>Check the server through Other VPS at <paramref name="Address"/> (its private address for a reuse of
        /// a server another client added, or its public IPv4 for a non-Founderizer server).</summary>
        public sealed record CheckVps(CloudProvider Provider, string ServerId, string Name, string Address) : UseAction;
    }

    /// <summary>A list that could not be read is read again by itself, a minute apart, at most this many times.</summary>
    public const int ReadsAgain = 30;
    public static readonly TimeSpan ReadAgainAfter = TimeSpan.FromSeconds(60);

    // Everything below changes under the gate only. A run (a read or a build) owns its CancellationTokenSource from Begin
    // to its own End, which disposes it; Cancel lets it go at once (work = null), and from then on nothing of that run
    // reaches the view (SetIf): a run that ended its turn writes nothing over the step that Cancel set back.
    private readonly object gate = new();
    private View now = new(Stage.Token, null, null, null, CloudServerUse.Hub, null, [], [], null, false, false, 0, true);
    private CancellationTokenSource? work;
    private bool readsAgain;                                                  // true while ReadAsync waits between rounds
    private readonly HashSet<string> taken = new(StringComparer.Ordinal);     // offers refused as taken in this choice
    private string? wanted;                                                   // the owner's type in the list, kept across reads

    /// <summary>Called after each change, outside the step's lock.</summary>
    public event Action? Changed;

    public View Now { get { lock (gate) return now; } }

    /// <summary>A build or a read runs now.</summary>
    public bool Busy { get { lock (gate) return work is not null; } }

    /// <summary>This PC holds a token of the provider, and the owner has not asked to replace it with another project's
    /// token (<see cref="AskAnotherProject"/>).</summary>
    public bool Holds(CloudProvider provider)
    {
        lock (gate) if (now.AnotherProject && now.Provider == provider) return false;
        return deps.Cloud(provider).IsHeld;
    }

    /// <summary>A change that the owner's press makes.</summary>
    private void Set(Func<View, View> change)
    {
        lock (gate) now = change(now);
        Changed?.Invoke();
    }

    /// <summary>A change that a run makes: none once the run is not the step's own any more (Cancel, or its own end).</summary>
    private bool SetIf(CancellationTokenSource run, Func<View, View> change)
    {
        lock (gate)
        {
            if (work != run) return false;
            now = change(now);
        }
        Changed?.Invoke();
        return true;
    }

    /// <summary>A run starts with its first change, both or neither: null while another runs, except that a new choice
    /// (<paramref name="newChoice"/>) takes over a read that waits between its rounds (<see cref="ReadsAgain"/>), ending
    /// that wait. A new choice also forgets the offers refused as taken and the owner's type.</summary>
    private CancellationTokenSource? Begin(Func<View, View>? change, bool newChoice)
    {
        CancellationTokenSource run;
        CancellationTokenSource? replaced = null;
        var changed = false;
        View previous;
        lock (gate)
        {
            if (work is not null)
            {
                if (!newChoice || !readsAgain) return null;
                replaced = work;
                readsAgain = false;
            }
            previous = now;
            run = work = new CancellationTokenSource();
            if (newChoice) { taken.Clear(); wanted = null; }
            if (change is not null)
            {
                var next = change(now);
                changed = !ReferenceEquals(next, now);
                now = next;
            }
        }
        try { replaced?.Cancel(); }
        catch (ObjectDisposedException) { }
        if (changed)
        {
            try { Changed?.Invoke(); }
            catch
            {
                lock (gate)
                {
                    if (work == run)
                    {
                        work = null;
                        readsAgain = false;
                        now = previous;
                    }
                }
                run.Dispose();
                throw;
            }
        }
        return run;
    }

    /// <summary>The run's end: its turn goes, with its last change when it still has the turn, and its token source is
    /// disposed. Each run calls it once, in its own finally; a Cancel before it took the turn already.</summary>
    private void End(CancellationTokenSource run, Func<View, View>? last = null)
    {
        var changed = false;
        lock (gate)
        {
            if (work == run)
            {
                work = null;
                readsAgain = false;
                if (last is not null) { now = last(now); changed = true; }
            }
        }
        run.Dispose();
        if (changed) Changed?.Invoke();
    }

    /// <summary>A token goes once; once the provider took it, the choice opens. The token is kept in the box by the
    /// provider's own check, and nowhere else.</summary>
    public async Task SendTokenAsync(CloudProvider provider, string token, CloudServerUse use, bool lists = true)
    {
        if (token.Trim().Length == 0) return;
        if (Begin(v => v with { Listing = v.Listing + 1, Failure = null, Stopped = null, Provider = provider, Use = use, Lists = lists, AccountFull = false,
                                Offer = null, Choices = [], Existing = [], Chosen = null, Stage = Stage.Choosing, KeyEnded = false,
                                AnotherProject = v.Provider == provider && v.AnotherProject },
                  newChoice: true) is not { } run) return;
        var cancel = run.Token;
        try
        {
            try { await deps.Cloud(provider).CheckTokenAsync(token.Trim(), cancel).ConfigureAwait(false); }
            catch (Exception error) when (error is not OperationCanceledException)
            {
                if (cancel.IsCancellationRequested) return;
                SetIf(run, v => v with { Failure = error.Message, Stopped = Stage.Token, Stage = Stage.Token });
                return;
            }
            if (cancel.IsCancellationRequested || !SetIf(run, v => v with { TokenTaken = true, AnotherProject = false })) return;
            await ReadAsync(run, provider, use, lists).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { }
        finally { End(run); }
    }

    /// <summary>**Before anything is made: the new server's offer and the account's servers, with its price.**</summary>
    public async Task OpenAsync(CloudProvider provider, CloudServerUse use, bool lists = true)
    {
        if (Begin(v => v with { Listing = v.Listing + 1, Failure = null, Stopped = null, Provider = provider, Use = use, TokenTaken = true, Lists = lists,
                                AccountFull = false, Offer = null, Choices = [], Existing = [], Chosen = null, Stage = Stage.Choosing, KeyEnded = false,
                                AnotherProject = false },
                  newChoice: true) is not { } run) return;
        try { await ReadAsync(run, provider, use, lists).ConfigureAwait(false); }
        catch (OperationCanceledException) { }
        finally { End(run); }
    }

    /// <summary>The offer and the account's servers, read together: a list that cannot be read fails the read, as the
    /// offer does, and the read goes again by itself. The token's own refusal asks for a token again.</summary>
    private async Task ReadAsync(CancellationTokenSource run, CloudProvider provider, CloudServerUse use, bool lists)
    {
        var cancel = run.Token;
        var cloud = deps.Cloud(provider);
        for (var round = 0; round <= ReadsAgain; round++)
        {
            if (round > 0)
            {
                lock (gate) { if (work == run) readsAgain = true; }
                try { await deps.Pause(ReadAgainAfter, cancel).ConfigureAwait(false); }
                finally { lock (gate) { if (work == run) readsAgain = false; } }
            }
            cancel.ThrowIfCancellationRequested();
            try
            {
                IReadOnlySet<string> except;
                lock (gate) except = taken.ToHashSet(StringComparer.Ordinal);
                var offers = await cloud.OffersAsync(use, except, cancel).ConfigureAwait(false);
                var existing = lists ? await cloud.ServersAsync(cancel).ConfigureAwait(false) : [];
                cancel.ThrowIfCancellationRequested();
                if (offers.Count == 0) throw new CloudException(CloudFailure.NoRoom, provider);
                SetIf(run, v =>
                {
                    // Under the gate: the owner's type of now, which a press may have changed while the read ran.
                    var kept = offers.FirstOrDefault(o => o.Kind == wanted);
                    if (kept is null) wanted = null;
                    return v with { Failure = round > 0 ? null : v.Failure, Stopped = round > 0 ? null : v.Stopped, Offer = kept ?? offers[0],
                                    Choices = offers, Existing = existing };
                });
                return;
            }
            catch (Exception error) when (error is not OperationCanceledException)
            {
                cancel.ThrowIfCancellationRequested();
                if (CloudStop.RefusesToken(error))
                {
                    SetIf(run, v => v with { Failure = error.Message, Stopped = Stage.Token, TokenTaken = false, Stage = Stage.Token });
                    return;
                }
                if (!SetIf(run, v => v with { Failure = error.Message, Stopped = Stage.Choosing })) return;
            }
        }
        SetIf(run, v => v with { Stage = Stage.Token });
    }

    /// <summary>The owner's type in the list under a server: the press then makes it or nothing.</summary>
    public void Choose(CloudOffer offer)
    {
        lock (gate)
        {
            if (now is not { Stage: Stage.Choosing } v || !v.Choices.Contains(offer)) return;
            wanted = offer.Kind;
            now = v with { Offer = offer };
        }
        Changed?.Invoke();
    }

    /// <summary>A server of the account's list, or null for the new one.</summary>
    public void ChooseExisting(string? id) => Set(v => v.Stage == Stage.Choosing ? v with { Chosen = id } : v);

    /// <summary>A server of the account's list, or null for the new one, applied only while the step is still on
    /// <paramref name="expectedListing"/>.</summary>
    public void ChooseExisting(string? id, int expectedListing) =>
        Set(v => v.Stage == Stage.Choosing && v.Listing == expectedListing ? v with { Chosen = id } : v);

    /// <summary>**Why the press made nothing**, over the press of the choice, which stays; null takes the line away.</summary>
    public void Stop(string? why)
    {
        lock (gate)
        {
            if (work is not null || now.Stage != Stage.Choosing) return;
            now = now with { Failure = why, Stopped = why is null ? null : Stage.Choosing };
        }
        Changed?.Invoke();
    }

    /// <summary>Ends a build or a choice.</summary>
    public void Cancel()
    {
        CancellationTokenSource? run;
        lock (gate)
        {
            // The run's turn ends here, with the step set back; the run disposes its own token source at its end.
            run = work;
            work = null;
            readsAgain = false;
            taken.Clear();
            wanted = null;
            now = new View(Stage.Token, null, null, null, now.Use, null, [], [], null, false, false, now.Listing + 1, now.Lists);
        }
        try { run?.Cancel(); }
        catch (ObjectDisposedException) { }     // the run ended between the gate and here
        Changed?.Invoke();
    }

    /// <summary>**"Servers in another project?"** (the Mac's <c>FleetCloudModel.askAnotherProject</c>): back to the token's
    /// field so a token of another Hetzner project can replace the one this PC holds (a Hetzner token sees its own project
    /// only). Ends a read that waits between its rounds (<see cref="ReadsAgain"/>), bumps <see cref="View.Listing"/> so any
    /// press that waited on the previous list makes nothing, and returns false while a token check, an active read or a
    /// build runs.</summary>
    public bool AskAnotherProject()
    {
        CancellationTokenSource? replaced = null;
        lock (gate)
        {
            if (work is not null)
            {
                if (!readsAgain) return false;
                replaced = work;
                work = null;
                readsAgain = false;
            }
            taken.Clear();
            wanted = null;
            now = now with
            {
                Stage = Stage.Token,
                Stopped = null,
                Failure = null,
                AnotherProject = true,
                TokenTaken = false,
                AccountFull = false,
                Offer = null,
                Choices = [],
                Existing = [],
                Chosen = null,
                KeyEnded = false,
                Listing = now.Listing + 1,
            };
        }
        try { replaced?.Cancel(); }
        catch (ObjectDisposedException) { }
        Changed?.Invoke();
        return true;
    }

    /// <summary>**"Use this server"**: resolves the chosen server of the provider's list atomically under the step's lock
    /// (preventing a stale listing, a switched row, an empty reuse target, or an unfit row from starting an install or
    /// check), resets the step when accepted (bumping <see cref="View.Listing"/>), and returns the action to run; returns
    /// null without changing the step when nothing valid is chosen or the list changed.</summary>
    public UseAction? UseChosen(InstallJob job, IReadOnlySet<string> fleet, CloudReuse? reuse,
                                IReadOnlySet<string>? made = null, FleetKnown? known = null, bool placing = false,
                                int? expectedListing = null, string? expectedServerId = null)
    {
        UseAction? action;
        lock (gate)
        {
            if (work is not null || now is not { Stage: Stage.Choosing, Provider: { } provider, ChosenServer: { } server }) return null;
            if (expectedListing is { } listing && now.Listing != listing) return null;
            if (expectedServerId is not null && server.Id != expectedServerId) return null;
            switch (reuse)
            {
                case CloudReuse.Place place:
                    if (!placing || string.IsNullOrWhiteSpace(place.Server)) return null;
                    action = new UseAction.Place(place.Server);
                    break;
                case CloudReuse.Install install:
                    if (string.IsNullOrWhiteSpace(install.Address)) return null;
                    var lower = server.Name.ToLowerInvariant();
                    var direct = job == InstallJob.Hub ||
                                 (made is not null && made.Any(m => string.Equals(m, lower, StringComparison.OrdinalIgnoreCase)));
                    action = direct
                        ? new UseAction.InstallDirect(provider, server.Id, server.Name, new InstallTarget(install.Address))
                        : new UseAction.CheckVps(provider, server.Id, server.Name, install.Address);
                    break;
                default:
                    if (server.Unfit(job, fleet, known) is not null || string.IsNullOrEmpty(server.Ipv4)) return null;
                    action = new UseAction.CheckVps(provider, server.Id, server.Name, server.Ipv4);
                    break;
            }
            taken.Clear();
            wanted = null;
            now = new View(Stage.Token, null, null, null, now.Use, null, [], [], null, false, false, now.Listing + 1, now.Lists);
        }
        Changed?.Invoke();
        return action;
    }

    /// <summary>**Make the server**: the new one, exactly as the step showed it, and nothing else. <paramref name="made"/>
    /// gets the new server's name right before its provider is asked for it, and again with the provider's id.
    /// <paramref name="hub"/>: the hub that the server is made for; none for the hub's own server of a first run, which
    /// is kept under the hub's address to be once it is on the private network. <paramref name="install"/> gets the server
    /// at its address on the private network, as root, when it joined. False when nothing was started.</summary>
    public bool MakeNew(string? hub, Action<string, string?>? made, Func<InstallTarget, Task> install) =>
        MakeNew(hub, made, install, expectedListing: null);

    /// <summary>**Make the server, guarded against a stale choice**: starts the build only when the step is still on
    /// <see cref="Stage.Choosing"/> with no existing server chosen, and (when supplied) still on
    /// <paramref name="expectedListing"/>, <paramref name="expectedProvider"/> and <paramref name="expectedOffer"/>,
    /// checked atomically under the step's lock so switching projects, reloading the list or choosing another row while
    /// waiting on the hub never creates the wrong server.</summary>
    public bool MakeNew(string? hub, Action<string, string?>? made, Func<InstallTarget, Task> install,
                        int? expectedListing, CloudProvider? expectedProvider = null, CloudOffer? expectedOffer = null)
    {
        if (Now is not { Stage: Stage.Choosing, Chosen: null, Provider: not null, Offer: not null } before ||
            (expectedListing is { } checkListing && before.Listing != checkListing) ||
            (expectedProvider is { } checkProvider && before.Provider != checkProvider) ||
            (expectedOffer is not null && before.Offer != expectedOffer))
            return false;
        View? v = null;
        var run = Begin(x =>
        {
            if (x is not { Stage: Stage.Choosing, Chosen: null, Provider: not null, Offer: not null } ||
                (expectedListing is { } listing && x.Listing != listing) ||
                (expectedProvider is { } expected && x.Provider != expected) ||
                (expectedOffer is not null && x.Offer != expectedOffer))
                return x;
            v = x;
            return x with { Failure = null, Stopped = null, Stage = Stage.Making, KeyEnded = false };
        }, newChoice: false);
        if (run is null) return false;
        if (v is not { Provider: { } provider, Offer: { } offer })
        {
            End(run);       // nothing to make: the turn goes back at once
            return false;
        }
        var use = v.Use;
        _ = Task.Run(async () =>
        {
            try { await BuildAsync(run, provider, use, offer, hub, made, install).ConfigureAwait(false); }
            finally { End(run); }
        });
        return true;
    }

    /// <summary>**The server, made with nothing typed** (the Mac's <c>build</c>): a name no device of the network has, the
    /// app's own SSH key, a join key for that one server from the fleet's Tailscale key, and the provider's firewall with
    /// no way in. The build keeps its own record from the moment the provider is asked, at each of its moments, so a
    /// server that was made and never joined is still known afterwards.</summary>
    private async Task BuildAsync(CancellationTokenSource run, CloudProvider provider, CloudServerUse use, CloudOffer offer, string? hub,
                                  Action<string, string?>? made, Func<InstallTarget, Task> install)
    {
        var cancel = run.Token;
        var started = deps.Now();
        var reached = Stage.Making;
        BuildRecord? kept = null;
        Exception? stoppedBy = null;
        void Keep() { if (kept is not null) deps.Builds.Write(kept); }
        string failure;
        try
        {
            // A name only from a reading of this PC's network: with none, the build stops here, before any key or call.
            var (name, before) = await NewNameAsync(cancel).ConfigureAwait(false);
            var publicKey = deps.AppPublicLine();
            var authKey = await deps.Tailscale.AuthKeyAsync(name, CloudJoin.KeyLife, cancel).ConfigureAwait(false);
            made?.Invoke(name, null);
            kept = BuildRecord.Begin(provider.Raw(), use == CloudServerUse.Hub ? "hub" : "agent", hub, name, AppLaunchOf(deps), deps.Now());
            Keep();
            var server = await deps.Cloud(provider).MakeAsync(new CloudOrder(name, use, publicKey, authKey, offer), cancel).ConfigureAwait(false);
            made?.Invoke(name, server.Id);
            kept = kept.Made(server.Id, deps.Now(), server.Type, server.MonthlyPrice, server.Currency);
            Keep();
            SetIf(run, v => v with { Stage = Stage.Joining });
            reached = Stage.Joining;
            var end = await CloudJoin.WaitAsync(name, deps.Now(), deps.Status,
                                                c => deps.Tailscale.JoinedAsync(name, started, c), deps.Now, deps.Pause, cancel, before).ConfigureAwait(false);
            cancel.ThrowIfCancellationRequested();
            if (end is CloudJoin.End.Online online)
            {
                var future = hub is null && use == CloudServerUse.Hub ? StartAgain.HubAddress(online.Address) : null;
                kept = kept.Joined(deps.Now(), future);
                Keep();
                // The build is done: its turn goes with the step back on Token, together, so no page reads a step that is
                // on Token and still busy; the install that follows is the caller's own.
                End(run, v => v with { Stage = Stage.Token });
                await install(new InstallTarget(online.Address)).ConfigureAwait(false);
                return;
            }
            JoinedDevice? listed = (end as CloudJoin.End.Listed)?.Device;
            listed ??= await deps.Tailscale.JoinedAsync(name, started, cancel).ConfigureAwait(false);
            if (listed is not null)
            {
                var now = await deps.Status(cancel).ConfigureAwait(false) ?? "";
                var words = FleetReach.Keeps(listed, now) ? FleetReach.Hidden(name, use == CloudServerUse.Hub, deps.Policy) : FleetReach.Unseen(name);
                kept = kept.End(deps.Now(), onNetwork: true);
                Keep();
                SetIf(run, v => v with { Failure = words, Stopped = reached, Stage = Stage.Token });
                return;
            }
            failure = CloudJoin.NotJoined(name, provider);
        }
        catch (OperationCanceledException)
        {
            if (kept is not null) { kept = kept.End(deps.Now(), cancelled: true); Keep(); }
            return;
        }
        catch (Exception error) when (cancel.IsCancellationRequested)
        {
            // **A cancel ended this build** (Cancel set the step back already): what the end threw is no failure, and
            // nothing of the page changes; the record says what the call left (the Mac's build). A stop of the call for
            // the server ends as the provider's call with no answer (CloudServers.CreateCallAsync).
            if (kept is not null) { kept = kept.CallEnded(After(error)).End(deps.Now(), cancelled: true); Keep(); }
            return;
        }
        catch (Exception error)
        {
            failure = error.Message;
            if (kept is not null) kept = kept.CallEnded(After(error));
            stoppedBy = error;
        }
        if (kept is not null) { kept = kept.End(deps.Now()); Keep(); }
        var full = stoppedBy is CloudException { Failure: CloudFailure.Full };
        if (reached == Stage.Making && stoppedBy is { } why && CloudStop.ReadsListAgain(why, kept is not null))
        {
            var lists = true;
            var still = SetIf(run, v =>
            {
                if (why is CloudException { Failure: CloudFailure.Taken }) taken.Add(offer.Key);
                lists = v.Lists;
                return v with { Failure = failure, Stopped = reached, AccountFull = full, Listing = v.Listing + 1, Offer = null, Choices = [],
                                Existing = [], Chosen = null, Stage = Stage.Choosing };
            });
            if (!still) return;
            try { await ReadAsync(run, provider, use, lists).ConfigureAwait(false); }
            catch (OperationCanceledException) { }
            return;
        }
        SetIf(run, v => v with { Failure = failure, Stopped = reached, AccountFull = full, Stage = Stage.Token,
                          TokenTaken = stoppedBy is not null && CloudStop.RefusesToken(stoppedBy) ? false : v.TokenTaken,
                          KeyEnded = stoppedBy is FleetKeyException { Failure: FleetKeyFailure.FleetKeyEnded } });
    }

    private static string AppLaunchOf(CloudDeps deps) => deps.Builds.Launch;

    /// <summary>The reads of this PC's network that name a new server, and the pause between two (the Mac's
    /// <c>CloudServers.nameReads</c> and <c>nameReadEvery</c>): a Tailscale that is still starting gets that long.</summary>
    public const int NameReads = 5;
    public static readonly TimeSpan NameReadEvery = TimeSpan.FromSeconds(2);

    /// <summary>**A new server's name, from a reading of this PC's network** (the Mac's <c>CloudServers.newName</c>;
    /// <see cref="ServerNamesOfPc.FreeLive"/>), and the address of each device of that reading, which the join's wait never
    /// takes as the new server. With no reading after <see cref="NameReads"/> reads the build stops
    /// (<see cref="NoNetworkReading"/>).</summary>
    private async Task<(string Name, IReadOnlySet<string> Before)> NewNameAsync(CancellationToken cancel)
    {
        var taken = BuildRecord.NamesInUse(deps.Builds.All(), deps.Now(), StartAgain.DeviceWindow);
        for (var read = 1; ; read++)
        {
            cancel.ThrowIfCancellationRequested();
            if (ServerNamesOfPc.FreeLive(await deps.Status(cancel).ConfigureAwait(false), taken) is { } named) return named;
            if (read >= NameReads) throw new NoNetworkReading();
            await deps.Pause(NameReadEvery, cancel).ConfigureAwait(false);
        }
    }

    /// <summary>What a call that ended with this error left at the provider (the Mac's <c>AtProvider.after</c>). A
    /// provider's own fault answer (a 5xx), no answer, or a success with no id that this app reads, to the call for the
    /// server is <c>Nothing</c> only when the provider held the server that it made and this app deleted it
    /// (<c>TakenBack</c>, <c>UnreadTakenBack</c>); its other end (<c>Unsure</c>, <c>Unread</c>) is <c>NotKnown</c>, and
    /// the name stays in use.</summary>
    public static AtProvider After(Exception error) => error switch
    {
        OperationCanceledException => AtProvider.Nothing,
        CloudException { Failure: CloudFailure.LeftBehind } => AtProvider.LeftBehind,
        CloudException { Failure: CloudFailure.Unreachable or CloudFailure.NotUnderstood or CloudFailure.Unsure or CloudFailure.Unread } => AtProvider.NotKnown,
        CloudException => AtProvider.Nothing,
        _ => AtProvider.NotKnown,
    };
}
