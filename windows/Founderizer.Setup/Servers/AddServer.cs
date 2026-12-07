using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Remote;
using Founderizer.Setup.Agents;
using Founderizer.Setup.Cloud;
using Founderizer.Setup.FirstRun;
using Founderizer.Setup.Install;
using Founderizer.Setup.Network;
using Founderizer.Setup.RootJobs;

namespace Founderizer.Setup.Servers;

/// <summary>What <see cref="AddServerModel"/> needs from the PC (the window gives each; a test gives stand-ins).</summary>
public sealed class AddServerSettings
{
    /// <summary>The hub that the server joins.</summary>
    public required Uri Hub { get; init; }
    /// <summary>The owner's calls against <see cref="Hub"/>.</summary>
    public required OwnerReads.ICalls Calls { get; init; }
    public required ISecretBox Box { get; init; }
    /// <summary>SSH from the PC.</summary>
    public required IRemote Remote { get; init; }
    public required SetupRecords Records { get; init; }
    /// <summary>Tailscale's API with the fleet's key.</summary>
    public required IFleetNet Tailscale { get; init; }
    /// <summary>A cloud provider.</summary>
    public required Func<CloudProvider, ICloud> Cloud { get; init; }
    /// <summary>This PC's <c>tailscale status --json</c>, or null with no Tailscale running.</summary>
    public required Func<CancellationToken, Task<string?>> Status { get; init; }
    public ISetupChoices Choices { get; init; } = new MemoryChoices();
    /// <summary>Servers this PC made at providers for each hub; defaults to the folder of <see cref="SetupRecords.Connections"/>.</summary>
    public MadeServers? MadeServers { get; init; }
    /// <summary>Installs this PC saw end for each hub; defaults to the folder of <see cref="SetupRecords.Connections"/>.</summary>
    public InstallEnds? InstallEnds { get; init; }
    /// <summary>Optional reader of another client's install-ended address on a hub's <see cref="ServerEntry"/>.</summary>
    public Func<ServerEntry, string?>? HubInstallEnd { get; init; }
    /// <summary>Whether the store is still on <see cref="Hub"/> and the same generation; a move stops builds, joins and hand-overs.</summary>
    public Func<bool> SameHub { get; init; } = () => true;
    /// <summary>Whether the hub's reading is fresh (gates <see cref="FleetKnown"/> and background list reads).</summary>
    public Func<bool> Fresh { get; init; } = () => true;
    /// <summary>Refreshes the store's hub generation after a 409 conflict during the pre-build hub check.</summary>
    public Func<CancellationToken, Task>? Refresh { get; init; }
    /// <summary>Hand-over for placing mode (e.g. an agent waiting for its first server): receives the ready server's name.
    /// Null in standalone Add server mode.</summary>
    public Func<string, CancellationToken, Task<bool>>? PlaceServer { get; init; }
    /// <summary>Display name of the agent waiting for this server when placing, shown in progress lines.</summary>
    public string? PlacingAgent { get; init; }
    /// <summary>Called at the end of a join with the server's name in the fleet (e.g. to persist a mark before hand-over).</summary>
    public Action<string>? NoteJoined { get; init; }
    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;
    public Func<TimeSpan, CancellationToken, Task> Pause { get; init; } = Task.Delay;
    /// <summary>The clock of the join's installer (the system's, unless a test gives its own).</summary>
    public InstallerClock? JoinClock { get; init; }
    /// <summary>How many reads wait for the hub to offer the server that joined, and how long between two (the Mac's 40 and 3 s).</summary>
    public int HandOverReads { get; init; } = 40;
    public TimeSpan HandOverEvery { get; init; } = TimeSpan.FromSeconds(3);
    /// <summary>Wait between two checks of a busy Other VPS (15 s in production).</summary>
    public TimeSpan VpsWaitEvery { get; init; } = TimeSpan.FromSeconds(15);
}

/// <summary>**Where Add server stands** (<see cref="AddServerView.Phase"/>): one state at a time for both standalone
/// Servers UI and placing an agent that needs a server.</summary>
public enum AddServerPhase
{
    /// <summary>The four cloud provider cards and Other VPS.</summary>
    Providers,
    /// <summary>The fleet's own Tailscale key, asked before a provider's page or after a join that stopped for it.</summary>
    Key,
    /// <summary>A provider's token page, or its list of existing servers and new server offer.</summary>
    Provider,
    /// <summary>The press asks the hub whether it answers before paying for a new cloud server.</summary>
    AsksHub,
    /// <summary>The provider makes the server, or it starts and comes on the private network.</summary>
    Building,
    /// <summary>Other VPS: address, check, password once or owner key once, and Install.</summary>
    Vps,
    /// <summary>The server joins the fleet.</summary>
    Joining,
    /// <summary>The join stopped: its words over Try again (or over the fleet's key).</summary>
    JoinStopped,
    /// <summary>The server joined, and the model waits until the hub offers it to the waiting agent.</summary>
    HandsOver,
    /// <summary>Standalone Add server completed: the server joined and passed its checks.</summary>
    Installed,
}

/// <summary>One existing server row in a provider's list, with its unfit words, reuse action and selection state.</summary>
public sealed record AddServerExistingRow(CloudExisting Server, string? Unfit, CloudReuse? Reuse, bool Chosen)
{
    /// <summary>Whether "Use this server" may act on this row.</summary>
    public bool Usable => Reuse is not null || (Unfit is null && !string.IsNullOrEmpty(Server.Ipv4));

    /// <summary>The row's detail line: the server's summary joined with its unfit reason when present (matching the Mac's
    /// <c>CloudChoice</c>: <c>"CX23 · 4 GB · Ubuntu 24.04 · Off"</c>).</summary>
    public string Detail => string.Join(" · ", new[] { Server.Summary, Unfit }.Where(s => !string.IsNullOrEmpty(s)));
}

/// <summary>**Add server as its window reads it**: an immutable snapshot produced on each change of
/// <see cref="AddServerModel"/>.</summary>
public sealed record AddServerView
{
    /// <summary>The provider whose token, server list or build shows; null on Providers, Other VPS, or after completion.</summary>
    public CloudProvider? Provider { get; init; }
    public required CloudStep.View Cloud { get; init; }
    /// <summary>Other VPS shows (either directly from Providers or via "Use this server" on an existing cloud server).</summary>
    public bool VpsOpen { get; init; }
    public VpsView Vps { get; init; } = VpsView.Start;
    /// <summary>The fleet's own Tailscale key is asked before the provider's page or after a join stopped for it.</summary>
    public bool AsksKey { get; init; }
    public KeyView Key { get; init; } = KeyView.Start;
    /// <summary>The hub is asked whether it answers before a new cloud server is paid for.</summary>
    public bool AsksHub { get; init; }
    /// <summary>The join of the server to the fleet: its steps while it runs, its stop, its checklist.</summary>
    public InstallView Install { get; init; } = InstallView.None;
    /// <summary>Whether the current join started right after a cloud build (drives the progress bar's first-part share).</summary>
    public bool BuiltByProvider { get; init; }
    /// <summary>Placing mode: the server joined and waits for the hub to offer it to the waiting agent.</summary>
    public bool HandsOver { get; init; }
    /// <summary>Standalone mode: the server joined and passed its checks.</summary>
    public bool Installed { get; init; }
    /// <summary>Standalone mode: the name of the server that joined, when known.</summary>
    public string? InstalledServer { get; init; }
    /// <summary>The newest hub server list read by or given to this model.</summary>
    public ServerList? Servers { get; init; }
    /// <summary>Devices of this PC's Tailscale network from its newest reading.</summary>
    public IReadOnlyList<PcNetwork.Device> Devices { get; init; } = [];
    /// <summary>What the hub and this PC's network agree on for "In your fleet" / "Not in this fleet" rows.</summary>
    public FleetKnown? Known { get; init; }
    /// <summary>The provider's existing servers evaluated against the fleet, made servers, and ended installs.</summary>
    public IReadOnlyList<AddServerExistingRow> ExistingRows { get; init; } = [];
    /// <summary>True when placing an agent waiting for a server; false in standalone Add server mode.</summary>
    public bool Placing { get; init; }
    /// <summary>Display name of the agent waiting for this server when placing, if any.</summary>
    public string? PlacingAgent { get; init; }

    /// <summary>The provider makes the server, or it starts and comes on the private network.</summary>
    public bool Builds => Cloud.Stage is CloudStep.Stage.Making or CloudStep.Stage.Joining;

    /// <summary>**A pre-build check, build, join or hand-over runs: Back is disabled** so a paid server is never orphaned.</summary>
    public bool Runs => Builds || Install.Running || HandsOver || AsksHub;

    /// <summary>"Servers in another project?" is shown for Hetzner while its choice or list retry stands and nothing runs.</summary>
    public bool CanAskAnotherProject =>
        Provider == CloudProvider.Hetzner && !Runs && !AsksKey && !VpsOpen &&
        Cloud.Stage == CloudStep.Stage.Choosing && Cloud.TokenTaken;

    /// <summary>The chosen existing server row, or null when "New server" is chosen.</summary>
    public AddServerExistingRow? ChosenRow =>
        Cloud.Chosen is { } id ? ExistingRows.FirstOrDefault(r => r.Server.Id == id) : null;

    /// <summary>Whether the primary press on the provider's choice page can act now.</summary>
    public bool CanPressChoice =>
        !Runs && !AsksKey && !VpsOpen && Cloud.Stage == CloudStep.Stage.Choosing &&
        (Cloud.Chosen is null ? Cloud.Offer is not null : ChosenRow is { Usable: true });

    /// <summary>The primary button's label on the provider's choice page: "Use this server" or "Make the server".</summary>
    public string PressLabel => Cloud.ChosenServer is not null ? "Use this server" : "Make the server";

    /// <summary>The current phase of Add server.</summary>
    public AddServerPhase Phase =>
        Install.Running ? AddServerPhase.Joining
        : HandsOver ? AddServerPhase.HandsOver
        : Installed ? AddServerPhase.Installed
        : Install.Failure is not null ? AddServerPhase.JoinStopped
        : VpsOpen ? AddServerPhase.Vps
        : Provider is null ? AddServerPhase.Providers
        : AsksKey ? AddServerPhase.Key
        : Builds ? AddServerPhase.Building
        : AsksHub ? AddServerPhase.AsksHub
        : AddServerPhase.Provider;

    /// <summary>Progress line (<see cref="FleetBuildRow"/>) while building, joining, handing over or installed; null on
    /// selection/input pages.</summary>
    public FleetBuildRow? Progress(DateTimeOffset now)
    {
        if (Installed || HandsOver) return FleetBuildRow.Ready;
        if (Builds) return FleetBuildRow.Building(Cloud.Stage == CloudStep.Stage.Joining, JoinPlanIds);
        if (Install.Running)
        {
            var since = Math.Max(0, (now - Install.RunningSince).TotalSeconds);
            return Install.Phases(since) is { } phases
                ? FleetBuildRow.Installing(phases, PlacingAgent, afterBuild: BuiltByProvider)
                : FleetBuildRow.Starting(JoinPlanIds, afterBuild: BuiltByProvider);
        }
        return null;
    }

    internal static readonly IReadOnlyList<string> JoinPlanIds =
        InstallPlan.Join(new InstallTarget("server"), "", "", null).Steps.Select(s => s.Id).ToList();
}

/// <summary>**Reusable Add server model for a running hub** (the Mac's <c>AddMachineView</c> and <c>AddServerEngine</c>,
/// Wave C piece L8c): supports both the cloud provider flow (creating a new server after checking hub reachability,
/// reusing an existing server via "Use this server" and <see cref="CloudReuse"/>, and Hetzner "Servers in another
/// project?") and the Other VPS flow (<see cref="ServerCheck"/>, <see cref="PasswordOnce"/>,
/// <see cref="RemoteLogin.KeyOnce"/>, and <see cref="InstallPlan.Join"/> over <see cref="IRemote"/>).
///
/// Ready for both Wave C's Servers UI and agent placement flows (<see cref="AddServerSettings.PlaceServer"/>). Nothing
/// here draws or calls WinUI; all secrets (passwords, sudo passwords, owner SSH keys and passphrases) live in memory only
/// and are cryptographically cleared on every exit, reset, error and <see cref="Dispose"/>.</summary>
public sealed class AddServerModel : IDisposable
{
    private const string PolicyChoice = "tailscalePolicyPlace";

    private readonly AddServerSettings settings;
    private readonly string hub;
    private readonly MadeServers madeServers;
    private readonly InstallEnds installEnds;
    private readonly CloudStep cloud;
    private readonly CancellationTokenSource life = new();
    private readonly CancellationToken ends;
    private int closed;

    private readonly object gate = new();
    private readonly WorkSlot vpsWork;
    private AddServerView view;

    private ServerList? servers;
    private IReadOnlyList<PcNetwork.Device> devices = [];
    private IReadOnlyList<PcNetwork.Device>? live;
    private string? tailnet;
    private IReadOnlyDictionary<string, string> madeKept;
    private IReadOnlyDictionary<string, string> ended;
    private int suggestedListing = -1;
    private int refreshedListing = -1;
    private int keyRun;

    private bool joins;
    private bool keyEnded;
    private (InstallTarget Target, string? Name, bool BuiltByProvider)? joined;
    private (CloudProvider Provider, string Id, string Address)? reusedServer;

    // Secrets for Other VPS: memory only, cleared on every completion, refusal, reset or Dispose.
    private char[]? sudoPassword;
    private byte[]? ownerKey;
    private char[]? ownerPassphrase;

    /// <summary>Called after each change of <see cref="Now"/>, outside the model's lock and on no thread in particular.</summary>
    public event Action? Changed;

    private sealed class WorkSlot(object gate)
    {
        private CancellationTokenSource? current;
        private bool closed;

        public CancellationTokenSource? Begin()
        {
            lock (gate)
            {
                if (closed || current is not null) return null;
                return current = new CancellationTokenSource();
            }
        }

        public bool Owns(CancellationTokenSource run)
        {
            lock (gate) return !closed && current == run;
        }

        public void End(CancellationTokenSource run)
        {
            lock (gate) if (current == run) current = null;
            run.Dispose();
        }

        public void Cancel()
        {
            CancellationTokenSource? run;
            lock (gate) { run = current; current = null; }
            try { run?.Cancel(); }
            catch (ObjectDisposedException) { }
        }

        public void Close()
        {
            CancellationTokenSource? run;
            lock (gate) { closed = true; run = current; current = null; }
            try { run?.Cancel(); }
            catch (ObjectDisposedException) { }
        }
    }

    public AddServerModel(AddServerSettings settings)
    {
        this.settings = settings;
        hub = ChoiceStoreFiles.HubKey(settings.Hub);
        var folder = Path.GetDirectoryName(settings.Records.Connections.Path) ?? AppContext.BaseDirectory;
        madeServers = settings.MadeServers ?? new MadeServers(folder, settings.Records.Log);
        installEnds = settings.InstallEnds ?? new InstallEnds(folder, settings.Records.Log);
        ends = life.Token;
        vpsWork = new WorkSlot(gate);
        madeKept = madeServers.Kept(settings.Hub);
        ended = installEnds.Ended(settings.Hub);

        cloud = new CloudStep(new CloudDeps(
            settings.Cloud, settings.Tailscale, settings.Status, AppPublicLine, settings.Records.Builds,
            settings.Now, settings.Pause, PolicyPlace.FromKept(settings.Choices.Get(PolicyChoice))));
        view = BuildView(new AddServerView
        {
            Cloud = cloud.Now,
            Placing = settings.PlaceServer is not null,
            PlacingAgent = settings.PlacingAgent,
        });
        cloud.Changed += OnCloudChanged;
    }

    public AddServerView Now { get { lock (gate) return view; } }

    /// <summary>The cloud step holds a token for <paramref name="provider"/> (false while switching Hetzner projects).</summary>
    public bool HoldsProviderToken(CloudProvider provider) => cloud.Holds(provider);

    internal bool HoldsOwnerKey { get { lock (gate) return ownerKey is not null || ownerPassphrase is not null; } }
    internal bool HoldsSudoPassword { get { lock (gate) return sudoPassword is not null; } }
    internal (CloudProvider Provider, string Id, string Address)? ReusedServer { get { lock (gate) return reusedServer; } }

    private bool Placing => settings.PlaceServer is not null;
    private bool KeyEnded { get { lock (gate) return keyEnded; } }

    private ServerCheck.PolicyPlace? Policy() =>
        PolicyPlace.FromKept(settings.Choices.Get(PolicyChoice)) is { } place
            ? new ServerCheck.PolicyPlace(place.Address, place.Tool)
            : null;

    /// <summary>The app's own SSH key's public line: made once, its private half only in the secret box.</summary>
    private string AppPublicLine()
    {
        if (settings.Box.Read(AppSshKey.BoxName) is { } kept)
            try { return AppSshKey.PublicLine(kept); }
            finally { CryptographicOperations.ZeroMemory(kept); }
        var made = AppSshKey.Make();
        try
        {
            settings.Box.Write(AppSshKey.BoxName, made.PrivateKey);
            return made.PublicLine;
        }
        finally { CryptographicOperations.ZeroMemory(made.PrivateKey); }
    }

    private void NotifyChanged()
    {
        if (Volatile.Read(ref closed) == 0) Changed?.Invoke();
    }

    private void OnCloudChanged()
    {
        var now = cloud.Now;
        string? autoSuggest;
        int suggestListing;
        var startRefresh = false;
        lock (gate)
        {
            if (closed != 0) return;
            if (now.KeyEnded) keyEnded = true;
            view = BuildView(view with { Cloud = now, AsksKey = view.AsksKey || now.KeyEnded });
            (autoSuggest, suggestListing) = TryTakeAutoSuggestLocked();
            if (now is { Stage: CloudStep.Stage.Choosing, Offer: not null } && refreshedListing != now.Listing)
            {
                refreshedListing = now.Listing;
                startRefresh = true;
            }
        }
        if (startRefresh) _ = RefreshFleetSafeAsync();
        if (autoSuggest is not null)
        {
            cloud.ChooseExisting(autoSuggest, suggestListing);
            return;
        }
        NotifyChanged();
    }

    private async Task RefreshFleetSafeAsync()
    {
        try { await RefreshFleetAsync(forceServers: false, ends).ConfigureAwait(false); }
        catch (Exception e) when (e is not OutOfMemoryException) { }
    }

    private void Set(Func<AddServerView, AddServerView> change)
    {
        string? autoSuggest;
        int suggestListing;
        lock (gate)
        {
            if (closed != 0) return;
            view = BuildView(change(view));
            (autoSuggest, suggestListing) = TryTakeAutoSuggestLocked();
        }
        if (autoSuggest is not null)
        {
            cloud.ChooseExisting(autoSuggest, suggestListing);
            return;
        }
        NotifyChanged();
    }

    private bool SetVps(CancellationTokenSource run, Func<AddServerView, AddServerView> change)
    {
        lock (gate)
        {
            if (closed != 0 || !vpsWork.Owns(run)) return false;
            view = BuildView(change(view));
        }
        NotifyChanged();
        return true;
    }

    /// <summary>Computes <see cref="AddServerView.Known"/> and <see cref="AddServerView.ExistingRows"/> from the latest
    /// cloud list, hub server list, network reading, made servers, and ended installs. Must run under <see cref="gate"/>.</summary>
    private AddServerView BuildView(AddServerView basis)
    {
        var list = servers;
        var netDevices = devices;
        var netLive = live;
        var known = settings.Fresh() && list is not null
            ? FleetKnown.Of(list.Servers, settings.Hub.IsAbsoluteUri ? settings.Hub.DnsSafeHost : null, netLive)
            : null;
        var fleet = FleetNames(list);
        var finished = InstallEnds.Finished(list?.Servers ?? [], ended, settings.HubInstallEnd);
        var made = MadeNames(basis.Cloud.Existing, madeKept);
        var rows = new List<AddServerExistingRow>(basis.Cloud.Existing.Count);
        foreach (var server in basis.Cloud.Existing)
        {
            var unfit = server.Unfit(InstallJob.Join, fleet, known);
            var reuse = server.Reuse(InstallJob.Join, list?.Servers, netDevices, finished, made, Placing);
            rows.Add(new AddServerExistingRow(server, unfit, reuse, basis.Cloud.Chosen == server.Id));
        }
        return basis with
        {
            Servers = list,
            Devices = netDevices,
            Known = known,
            ExistingRows = rows,
        };
    }

    /// <summary>In placing mode, auto-selects the first reusable existing server once per listing so the waiting agent
    /// takes it before paying for another VPS (the Mac's <c>firstToReuse</c>). Must run under <see cref="gate"/>.</summary>
    private (string? Id, int Listing) TryTakeAutoSuggestLocked()
    {
        if (!Placing || view.Cloud.Stage != CloudStep.Stage.Choosing || view.Cloud.Chosen is not null ||
            view.Cloud.Existing.Count == 0 || suggestedListing == view.Cloud.Listing)
            return (null, 0);
        var first = view.ExistingRows.FirstOrDefault(r => r.Reuse is not null)?.Server.Id;
        if (first is null) return (null, 0);
        suggestedListing = view.Cloud.Listing;
        return (first, view.Cloud.Listing);
    }

    private static HashSet<string> FleetNames(ServerList? list)
    {
        var fleet = new HashSet<string>(StringComparer.Ordinal);
        if (list is not null)
            foreach (var s in list.Servers) fleet.Add(s.Name.ToLowerInvariant());
        return fleet;
    }

    private HashSet<string> MadeNames(IReadOnlyList<CloudExisting> existing, IReadOnlyDictionary<string, string> kept)
    {
        var names = new HashSet<string>(StringComparer.Ordinal);
        if (existing.Count == 0 || kept.Count == 0) return names;
        var hubsOwn = MadeServers.HubsOwn(settings.Hub, settings.Records.Builds.All());
        foreach (var server in existing)
            if (MadeServers.Holds(server, kept) && !hubsOwn.Contains(server.Id))
                names.Add(server.Name.ToLowerInvariant());
        return names;
    }

    // ---------------------------------------------------------------- fleet & network readings

    /// <summary>Feeds a newer hub server list (for example from <c>OwnerStore</c>) into the model, recomputing existing
    /// server rows and <see cref="FleetKnown"/>.</summary>
    public void SetServers(ServerList? list)
    {
        string? autoSuggest;
        int suggestListing;
        lock (gate)
        {
            if (closed != 0) return;
            servers = list;
            view = BuildView(view);
            (autoSuggest, suggestListing) = TryTakeAutoSuggestLocked();
        }
        if (autoSuggest is not null)
        {
            cloud.ChooseExisting(autoSuggest, suggestListing);
            return;
        }
        NotifyChanged();
    }

    /// <summary>**Reads this PC's network, made servers, ended installs, and (when missing or forced) the hub's server
    /// list** (the Mac's <c>readFleet</c>), updating existing-server reuse and unfit rows.</summary>
    public async Task RefreshFleetAsync(bool forceServers = false, CancellationToken cancel = default)
    {
        if (Volatile.Read(ref closed) != 0) return;
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(ends, cancel);
        var token = linked.Token;
        string? status = null;
        try { status = await settings.Status(token).ConfigureAwait(false); }
        catch (Exception e) when (e is not OutOfMemoryException and not OperationCanceledException) { }
        if (token.IsCancellationRequested || Volatile.Read(ref closed) != 0) return;
        var netDevices = PcNetwork.Devices(status ?? "{}");
        var netLive = PcNetwork.Live(status);
        var netTailnet = PcNetwork.State(status).Tailnet;

        ServerList? readList = null;
        bool hasList;
        lock (gate) hasList = servers is not null;
        if ((forceServers || !hasList) && settings.Fresh() && settings.SameHub())
        {
            try { readList = (await OwnerReads.ServersAsync(settings.Calls, token).ConfigureAwait(false)).Value; }
            catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { return; }
        }
        if (token.IsCancellationRequested || Volatile.Read(ref closed) != 0) return;
        // Read disk stores AFTER network awaits so concurrent Note() writes during the await are never overwritten.
        var kept = madeServers.Kept(settings.Hub);
        var endedNow = installEnds.Ended(settings.Hub);
        string? autoSuggest;
        int suggestListing;
        lock (gate)
        {
            if (closed != 0) return;
            madeKept = kept;
            ended = endedNow;
            devices = netDevices;
            live = netLive;
            if (!string.IsNullOrEmpty(netTailnet)) tailnet = netTailnet;
            if (readList is not null) servers = readList;
            view = BuildView(view);
            (autoSuggest, suggestListing) = TryTakeAutoSuggestLocked();
        }
        if (autoSuggest is not null)
        {
            cloud.ChooseExisting(autoSuggest, suggestListing);
            return;
        }
        NotifyChanged();
    }

    // ---------------------------------------------------------------- provider flow

    /// <summary>**A provider's card**: opens its server list and new server offer immediately when this PC holds its token,
    /// or asks for the token; asks for the fleet's Tailscale key first when missing or ended.</summary>
    public void ChooseProvider(CloudProvider provider)
    {
        if (Volatile.Read(ref closed) != 0 || Now.Runs) return;
        ResetVps();
        cloud.Cancel();
        var asks = !settings.Tailscale.IsHeld || KeyEnded;
        lock (gate)
        {
            if (closed != 0 || view.Runs) return;
            keyRun++;
            reusedServer = null;
            madeKept = madeServers.Kept(settings.Hub);
            ended = installEnds.Ended(settings.Hub);
            view = BuildView(view with
            {
                Provider = provider,
                VpsOpen = false,
                AsksKey = asks,
                Key = KeyView.Start,
                Install = InstallView.None,
                Installed = false,
                InstalledServer = null,
                BuiltByProvider = false,
            });
        }
        NotifyChanged();
        if (!asks) OpenProvider(provider);
    }

    private void OpenProvider(CloudProvider provider)
    {
        if (Volatile.Read(ref closed) == 0 && cloud.Holds(provider))
            _ = cloud.OpenAsync(provider, CloudServerUse.Agent, lists: true);
    }

    /// <summary>**The pasted Tailscale access token makes the fleet's key and goes**: once made, continues to the chosen
    /// provider's choice or retries a join that stopped for the network key.</summary>
    public async Task SendKeyAsync(string token, CancellationToken cancel = default)
    {
        var given = token.Trim();
        if (given.Length == 0) return;
        AddServerView asked;
        int runId;
        lock (gate)
        {
            if (closed != 0 || view is not { AsksKey: true, Key.Busy: false, Runs: false }) return;
            asked = view;
            runId = ++keyRun;
            view = BuildView(view with { Key = new KeyView(true, null, null, null) });
        }
        try { NotifyChanged(); }
        catch
        {
            lock (gate) if (closed == 0 && keyRun == runId) view = BuildView(view with { Key = KeyView.Start });
            throw;
        }
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(ends, cancel);
        try
        {
            var setup = await settings.Tailscale.MakeFleetClientAsync(given, linked.Token).ConfigureAwait(false);
            if (setup.KeyMade) settings.Choices.Set(PolicyChoice, setup.Place.Kept);
            var made = setup.KeyMade && setup.LinesToAdd is null;
            CloudProvider? openProvider = null;
            var retryJoin = false;
            lock (gate)
            {
                if (made) keyEnded = false;
                if (closed != 0 || keyRun != runId) return;
                view = BuildView(view with { Key = new KeyView(false, null, setup.LinesToAdd, setup.Asks, made), AsksKey = !made });
                if (made)
                {
                    if (asked.Install.Failure is not null) retryJoin = true;
                    else if (asked.Provider is { } provider && view.Provider == provider) openProvider = provider;
                }
            }
            NotifyChanged();
            if (retryJoin) JoinAgain();
            else if (openProvider is { } open) OpenProvider(open);
        }
        catch (Exception error) when (error is not OperationCanceledException)
        {
            lock (gate)
            {
                if (closed != 0 || keyRun != runId) return;
                view = BuildView(view with { Key = new KeyView(false, error.Message, null, null) });
            }
            NotifyChanged();
        }
        catch (OperationCanceledException)
        {
            lock (gate)
            {
                if (closed != 0 || keyRun != runId) return;
                view = BuildView(view with { Key = KeyView.Start });
            }
            NotifyChanged();
        }
    }

    /// <summary>Sends the chosen provider's API token once; on success replaces any held token and loads the server list
    /// and new server offer.</summary>
    public Task SendTokenAsync(string token) =>
        Volatile.Read(ref closed) == 0 && Now is { Runs: false, AsksKey: false, VpsOpen: false, Provider: { } provider }
            ? cloud.SendTokenAsync(provider, token, CloudServerUse.Agent, lists: true)
            : Task.CompletedTask;

    /// <summary>**"Servers in another project?"** (Hetzner only): returns to the token field so a token from another
    /// project replaces the held token cleanly, bumping <see cref="CloudStep.View.Listing"/>.</summary>
    public bool AskAnotherProject()
    {
        if (Volatile.Read(ref closed) != 0 || !Now.CanAskAnotherProject) return false;
        return cloud.AskAnotherProject();
    }

    /// <summary>Selects a server type in the provider's offer list.</summary>
    public void ChooseOffer(CloudOffer offer)
    {
        if (Volatile.Read(ref closed) != 0) return;
        cloud.Choose(offer);
    }

    /// <summary>Selects an existing server of the provider's list by its id, or null for "New server".</summary>
    public void ChooseExisting(string? id)
    {
        if (Volatile.Read(ref closed) != 0 || Now.Runs) return;
        lock (gate)
        {
            if (closed != 0 || view.Runs) return;
            suggestedListing = cloud.Now.Listing;
        }
        cloud.ChooseExisting(id);
    }

    private abstract record HubCheck
    {
        private HubCheck() { }
        public sealed record Ok(ServerList List) : HubCheck;
        public sealed record Silent(string Words) : HubCheck;
        public sealed record NoHub : HubCheck;
    }

    /// <summary>**Pre-build hub reachability check** (the Mac's <c>AddServerEngine.askHub</c>): verifies the hub answers
    /// before paying for a new cloud server. On a 409 generation conflict, refreshes once when
    /// <see cref="AddServerSettings.Refresh"/> is supplied and retries.</summary>
    private async Task<HubCheck> AskHubAsync(CancellationToken cancel)
    {
        for (var attempt = 0; attempt < 2; attempt++)
        {
            if (!settings.SameHub() || cancel.IsCancellationRequested) return new HubCheck.NoHub();
            var conflict = false;
            try
            {
                var answer = await OwnerReads.ServersAsync(settings.Calls, cancel).ConfigureAwait(false);
                if (answer.Value is { } list) return new HubCheck.Ok(list);
                conflict = true;
            }
            catch (OperationCanceledException) when (cancel.IsCancellationRequested)
            {
                return new HubCheck.NoHub();
            }
            catch (HubException error) when (error.Kind == HubErrorKind.Refusal && error.Status == 409)
            {
                conflict = true;
            }
            catch (Exception error) when (error is HubException or InvalidOperationException or System.Text.Json.JsonException or OperationCanceledException)
            {
                return new HubCheck.Silent(HubWords.Of(error, settings.Hub));
            }

            if (!conflict || attempt != 0 || settings.Refresh is null) return new HubCheck.NoHub();
            try
            {
                await settings.Refresh(cancel).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (cancel.IsCancellationRequested)
            {
                return new HubCheck.NoHub();
            }
            catch (Exception error) when (error is HubException or InvalidOperationException or System.Text.Json.JsonException or OperationCanceledException)
            {
                return new HubCheck.Silent(HubWords.Of(error, settings.Hub));
            }
        }
        return new HubCheck.NoHub();
    }

    /// <summary>**"Make the server"**: verifies the hub answers BEFORE paying for a cloud server (the Mac's
    /// <c>makeServer</c>), refuses if the listing, provider, offer or choice changed while waiting on the hub, suggests a
    /// reusable existing server in placing mode if the hub's list arrived only now, records the server in
    /// <see cref="MadeServers"/> before and after cloud creation, and starts the join once online. Returns false when no
    /// server creation was started.</summary>
    public async Task<bool> MakeServerAsync(CancellationToken cancel = default)
    {
        CloudProvider provider;
        CloudOffer offer;
        int listing;
        bool hadList;
        var askKeyNow = false;
        lock (gate)
        {
            if (closed != 0 || view is not { Runs: false, AsksKey: false, VpsOpen: false, Provider: { } currentProvider,
                                             Cloud: { Stage: CloudStep.Stage.Choosing, Chosen: null, Offer: { } currentOffer } currentCloud })
                return false;
            if (keyEnded)
            {
                view = BuildView(view with { AsksKey = true, Key = KeyView.Start });
                askKeyNow = true;
                provider = currentProvider;
                offer = currentOffer;
                listing = currentCloud.Listing;
                hadList = false;
            }
            else
            {
                provider = currentProvider;
                offer = currentOffer;
                listing = currentCloud.Listing;
                hadList = view.Servers is not null;
                view = BuildView(view with { AsksHub = true });
            }
        }
        if (askKeyNow)
        {
            NotifyChanged();
            return false;
        }
        try { NotifyChanged(); }
        catch
        {
            lock (gate) if (closed == 0) view = BuildView(view with { AsksHub = false });
            throw;
        }
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(ends, cancel);
        var token = linked.Token;
        try
        {
            cloud.Stop(null);
            switch (await AskHubAsync(token).ConfigureAwait(false))
            {
                case HubCheck.NoHub:
                    return false;
                case HubCheck.Silent silent:
                    if (!token.IsCancellationRequested && Volatile.Read(ref closed) == 0) cloud.Stop(silent.Words);
                    return false;
                case HubCheck.Ok ok:
                    string? lateReuse = null;
                    lock (gate)
                    {
                        if (closed != 0) return false;
                        servers = ok.List;
                        view = BuildView(view);
                        if (!hadList && Placing)
                            lateReuse = view.ExistingRows.FirstOrDefault(r => r.Reuse is not null)?.Server.Id;
                    }
                    if (token.IsCancellationRequested || !settings.SameHub() || Volatile.Read(ref closed) != 0) return false;
                    if (cloud.Now is not { Stage: CloudStep.Stage.Choosing, Chosen: null } now ||
                        now.Listing != listing || now.Provider != provider || now.Offer != offer)
                        return false;
                    if (lateReuse is not null)
                    {
                        // The hub's list came only now and holds a server the fleet can take again: select it and return
                        // control to the owner instead of paying for a second VPS.
                        lock (gate) suggestedListing = listing;
                        cloud.ChooseExisting(lateReuse, listing);
                        return false;
                    }
                    string? madeName = null;
                    return cloud.MakeNew(
                        hub,
                        (name, id) =>
                        {
                            madeName = name;
                            madeServers.Note(name, id, settings.Hub);
                            var refreshed = madeServers.Kept(settings.Hub);
                            lock (gate) { if (closed == 0) { madeKept = refreshed; view = BuildView(view); } }
                        },
                        target =>
                        {
                            if (settings.SameHub() && !ends.IsCancellationRequested && Volatile.Read(ref closed) == 0)
                                Join(target, madeName, builtByProvider: true);
                            return Task.CompletedTask;
                        },
                        expectedListing: listing,
                        expectedProvider: provider,
                        expectedOffer: offer);
                default:
                    return false;
            }
        }
        finally
        {
            Set(v => v with { AsksHub = false });
        }
    }

    /// <summary>**"Use this server"**: acts on the chosen existing server of the provider's list:
    /// <list type="bullet">
    /// <item><see cref="CloudReuse.Place"/> (placing mode): hands the free server straight to <see cref="AddServerSettings.PlaceServer"/> with no install.</item>
    /// <item><see cref="CloudReuse.Install"/> on a server this PC made: joins directly as root with the app's SSH key on the private network.</item>
    /// <item><see cref="CloudReuse.Install"/> on another server, or a fit non-Founderizer server: opens Other VPS and runs its check at the server's address.</item>
    /// </list>
    /// Returns false when nothing usable is chosen or the list changed.</summary>
    public async Task<bool> UseExistingAsync(CancellationToken cancel = default)
    {
        AddServerView snap;
        HashSet<string> fleet;
        HashSet<string> made;
        FleetKnown? known;
        CloudReuse? reuse;
        int listing;
        string serverId;
        lock (gate)
        {
            if (closed != 0) return false;
            snap = view;
            if (snap.Runs || snap.AsksKey || snap.VpsOpen ||
                snap.Cloud is not { Stage: CloudStep.Stage.Choosing, ChosenServer: not null } ||
                snap.ChosenRow is not { Usable: true } row)
                return false;
            listing = snap.Cloud.Listing;
            serverId = row.Server.Id;
            fleet = FleetNames(servers);
            made = MadeNames(snap.Cloud.Existing, madeKept);
            known = snap.Known;
            reuse = row.Reuse;
        }

        var action = cloud.UseChosen(InstallJob.Join, fleet, reuse, made, known, Placing, expectedListing: listing, expectedServerId: serverId);
        switch (action)
        {
            case null:
                return false;
            case CloudStep.UseAction.Place place:
                if (settings.PlaceServer is not { } give) return false;
                lock (gate)
                {
                    if (closed != 0) return false;
                    reusedServer = null;
                    view = BuildView(view with { Provider = null, VpsOpen = false, HandsOver = true });
                }
                try { NotifyChanged(); }
                catch
                {
                    lock (gate) if (closed == 0) view = BuildView(view with { HandsOver = false });
                    throw;
                }
                using (var linked = CancellationTokenSource.CreateLinkedTokenSource(ends, cancel))
                {
                    try
                    {
                        if (!settings.SameHub() || linked.Token.IsCancellationRequested || Volatile.Read(ref closed) != 0) return false;
                        return await give(place.Server, linked.Token).ConfigureAwait(false);
                    }
                    catch (OperationCanceledException) when (linked.Token.IsCancellationRequested) { return false; }
                    finally { Set(v => v with { HandsOver = false }); }
                }
            case CloudStep.UseAction.InstallDirect direct:
                lock (gate)
                {
                    if (closed != 0) return false;
                    reusedServer = (direct.Provider, direct.ServerId, direct.Target.Host);
                }
                Set(v => v with { Provider = null, VpsOpen = false });
                return Join(direct.Target, direct.Name, builtByProvider: false);
            case CloudStep.UseAction.CheckVps check:
                ResetVps();
                lock (gate)
                {
                    if (closed != 0) return false;
                    reusedServer = (check.Provider, check.ServerId, check.Address);
                }
                Set(v => v with
                {
                    Provider = null,
                    VpsOpen = true,
                    Vps = VpsView.Start with { Address = check.Address },
                    Install = InstallView.None,
                    Installed = false,
                    InstalledServer = null,
                    BuiltByProvider = false,
                });
                await CheckVpsAsync(check.Address).ConfigureAwait(false);
                return true;
            default:
                return false;
        }
    }

    // ---------------------------------------------------------------- Other VPS flow

    /// <summary>Opens the Other VPS page from Providers.</summary>
    public void ChooseOtherVps()
    {
        if (Volatile.Read(ref closed) != 0 || Now.Runs) return;
        cloud.Cancel();
        ResetVps();
        lock (gate)
        {
            if (closed != 0 || view.Runs) return;
            keyRun++;
            reusedServer = null;
        }
        Set(v => v with
        {
            Provider = null,
            VpsOpen = true,
            AsksKey = false,
            Key = KeyView.Start,
            Install = InstallView.None,
            Installed = false,
            InstalledServer = null,
            BuiltByProvider = false,
        });
    }

    private void ResetVps()
    {
        vpsWork.Cancel();
        ClearSudo();
        ClearKey();
        Set(v => v with { Vps = VpsView.Start });
    }

    private void ClearSudo()
    {
        char[]? old;
        lock (gate) { old = sudoPassword; sudoPassword = null; }
        if (old is not null) Array.Clear(old);
    }

    private void ClearKey(bool notify = true)
    {
        byte[]? key;
        char[]? passphrase;
        lock (gate) { key = ownerKey; passphrase = ownerPassphrase; ownerKey = null; ownerPassphrase = null; }
        var heldKey = key is not null || passphrase is not null;
        if (key is not null) CryptographicOperations.ZeroMemory(key);
        if (passphrase is not null) Array.Clear(passphrase);
        if (!notify || Volatile.Read(ref closed) != 0) return;
        var current = Now.Vps;
        if (current is { KeyName: not null } or { KeyAsksPassphrase: true } || (heldKey && current.AsksSudo))
            Set(v => v with { Vps = SetupStore.WithoutKey(v.Vps, heldKey) });
    }

    /// <summary>**Checks any VPS by address** (<c>host</c> or <c>user@host:port</c>): runs <see cref="ServerCheck"/> for
    /// <see cref="InstallJob.Join"/> with the app's own key, retries automatically while busy, and lands on Ready, Password,
    /// KeysOnly/Stopped.</summary>
    public async Task CheckVpsAsync(string address)
    {
        var typed = address.Trim();
        if (typed.Length == 0 || Volatile.Read(ref closed) != 0 || Now is not { Runs: false, VpsOpen: true } ||
            vpsWork.Begin() is not { } run)
            return;
        try
        {
            var target = SetupStore.Target(typed);
            ClearKey();
            ClearSudo();
            SetVps(run, v => v with
            {
                Vps = v.Vps with
                {
                    Phase = VpsPhase.Checking,
                    Address = typed,
                    Target = target,
                    Why = null,
                    Summary = null,
                    Changes = null,
                    HoldsSudo = false,
                    KeysOnly = false,
                    KeyWarning = null,
                },
            });
            if (target.Problem is { } problem)
            {
                SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Stopped, Why = problem } });
                return;
            }
            await ReadVpsAsync(run, target).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { }
        catch (Exception) { VpsFailed(run, Now.Vps.Target); }
        finally { vpsWork.End(run); }
    }

    private async Task ReadVpsAsync(CancellationTokenSource run, InstallTarget target)
    {
        var cancel = run.Token;
        AppPublicLine();
        string? knownTailnet;
        lock (gate) knownTailnet = tailnet;
        if (knownTailnet is null)
        {
            try
            {
                var status = await settings.Status(cancel).ConfigureAwait(false);
                knownTailnet = PcNetwork.State(status).Tailnet;
                if (!string.IsNullOrEmpty(knownTailnet)) lock (gate) tailnet = knownTailnet;
            }
            catch (Exception e) when (e is not OutOfMemoryException and not OperationCanceledException) { }
        }
        while (!cancel.IsCancellationRequested)
        {
            var result = await ServerCheck.RunAsync(settings.Remote, target, InstallJob.Join, new RemoteLogin.AppKey(),
                                                    HoldsSudoPassword, knownTailnet, firstRun: false, Policy(), cancel)
                                          .ConfigureAwait(false);
            switch (result.Verdict)
            {
                case ServerCheck.Verdict.Ready ready:
                    ClearKey();
                    SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Ready, Summary = ready.Summary, Changes = ready.Changes, Why = null } });
                    return;
                case ServerCheck.Verdict.NeedsPassword needs:
                    SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Password, Need = needs.Need, Why = null, KeysOnly = false } });
                    return;
                case ServerCheck.Verdict.KeysOnly keys:
                    SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Stopped, Why = keys.Says, KeysOnly = true } });
                    return;
                case ServerCheck.Verdict.Stop stop:
                    SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Stopped, Why = stop.Says, KeysOnly = false } });
                    return;
                case ServerCheck.Verdict.Wait wait:
                    SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Waiting, Why = wait.Says, KeysOnly = false } });
                    await settings.Pause(settings.VpsWaitEvery, cancel).ConfigureAwait(false);
                    break;
            }
        }
    }

    /// <summary>**The password, once**: installs the app's own SSH key on the VPS via <see cref="PasswordOnce"/>, then
    /// re-runs the check. Always clears <paramref name="password"/> unless kept in memory for sudo during the join that
    /// follows (which clears it when done).</summary>
    public async Task GivePasswordAsync(char[] password)
    {
        var snap = Now;
        if (Volatile.Read(ref closed) != 0 || snap.Runs || !snap.VpsOpen ||
            snap.Vps is not { Phase: VpsPhase.Password, Need: { } need, Target: { } target } ||
            password.Length == 0 || vpsWork.Begin() is not { } run)
        {
            Array.Clear(password);
            return;
        }
        var cancel = run.Token;
        try
        {
            if (snap.Vps.AsksSudo && HoldsOwnerKey)
            {
                var given = password;
                password = [];
                await AddWithKeyAsync(run, target, given).ConfigureAwait(false);
                return;
            }
            if (need == ServerCheck.PasswordNeed.Ssh) ClearKey();
            SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Checking, KeyWarning = null } });
            var outcome = await PasswordOnce.RunAsync(settings.Remote, target, need, password, AppPublicLine(), cancel)
                                            .ConfigureAwait(false);
            if (outcome is PasswordOnce.Outcome.Refused refused)
            {
                SetVps(run, v => v with
                {
                    Vps = v.Vps with
                    {
                        Phase = VpsPhase.Stopped,
                        Why = refused.Says,
                        KeysOnly = refused.Says == ServerCheck.KeysOnly(target.Host),
                    },
                });
                return;
            }
            if (outcome is PasswordOnce.Outcome.Ready { KeepsPassword: true })
            {
                lock (gate)
                {
                    if (vpsWork.Owns(run))
                    {
                        if (sudoPassword is not null) Array.Clear(sudoPassword);
                        sudoPassword = password;
                        password = [];
                    }
                }
            }
            SetVps(run, v => v with { Vps = v.Vps with { HoldsSudo = HoldsSudoPassword } });
            await ReadVpsAsync(run, target).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { }
        catch (Exception) { VpsFailed(run, target); }
        finally
        {
            if (password.Length > 0) Array.Clear(password);
            vpsWork.End(run);
        }
    }

    /// <summary>**The owner's SSH private key, once** (<see cref="RemoteLogin.KeyOnce"/>): validates the key bytes off the
    /// calling thread, asks for a passphrase if encrypted, or immediately adds the app's SSH key to the server and re-checks.
    /// The model takes ownership of <paramref name="file"/> and zeros it on every exit.</summary>
    public async Task ChooseKeyAsync(byte[] file, string name)
    {
        if (Volatile.Read(ref closed) != 0 || Now is not { Runs: false, VpsOpen: true, Vps: { TakesKey: true, Target: { } target } } ||
            file.Length > OwnerKeyFile.MaxLength || vpsWork.Begin() is not { } run)
        {
            CryptographicOperations.ZeroMemory(file);
            return;
        }
        var cancel = run.Token;
        try
        {
            ClearKey();
            var check = await Task.Run(() => OwnerKeyFile.Check(file, null), cancel).ConfigureAwait(false);
            if (check is OwnerKeyCheck.NotAKey)
            {
                CryptographicOperations.ZeroMemory(file);
                SetVps(run, v => v with { Vps = v.Vps with { KeyName = null, KeyAsksPassphrase = false, KeyWarning = SetupScreens.NotAKey } });
                return;
            }
            lock (gate)
            {
                if (!vpsWork.Owns(run)) throw new OperationCanceledException(cancel);
                ownerKey = file;
            }
            SetVps(run, v => v with { Vps = v.Vps with { KeyName = name, KeyAsksPassphrase = check is not OwnerKeyCheck.Usable, KeyWarning = null } });
            if (check is OwnerKeyCheck.Usable) await AddWithKeyAsync(run, target, null).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            CryptographicOperations.ZeroMemory(file);
            if (vpsWork.Owns(run)) ClearKey();
        }
        catch (Exception)
        {
            CryptographicOperations.ZeroMemory(file);
            VpsFailed(run, target);
        }
        finally { vpsWork.End(run); }
    }

    /// <summary>**The passphrase of the chosen owner key**: validates locally before touching the server, then installs the
    /// app's SSH key via <see cref="PasswordOnce.KeyAsync"/>. Always clears <paramref name="passphrase"/>.</summary>
    public async Task GiveKeyPassphraseAsync(char[] passphrase)
    {
        byte[]? key;
        lock (gate) key = ownerKey;
        if (Volatile.Read(ref closed) != 0 || key is null ||
            Now is not { Runs: false, VpsOpen: true, Vps: { KeyAsksPassphrase: true, TakesKey: true, Target: { } target } } ||
            passphrase.Length == 0 || vpsWork.Begin() is not { } run)
        {
            Array.Clear(passphrase);
            return;
        }
        var cancel = run.Token;
        var taken = false;
        try
        {
            var check = await Task.Run(() => OwnerKeyFile.Check(key, passphrase), cancel).ConfigureAwait(false);
            if (check is not OwnerKeyCheck.Usable)
            {
                var notAKey = check is OwnerKeyCheck.NotAKey;
                if (notAKey) ClearKey();
                SetVps(run, v => v with { Vps = v.Vps with { KeyWarning = notAKey ? SetupScreens.NotAKey : SetupScreens.WrongPassphrase } });
                return;
            }
            lock (gate)
            {
                if (!vpsWork.Owns(run) || !ReferenceEquals(ownerKey, key)) throw new OperationCanceledException(cancel);
                if (ownerPassphrase is not null) Array.Clear(ownerPassphrase);
                ownerPassphrase = passphrase;
                taken = true;
            }
            SetVps(run, v => v with { Vps = v.Vps with { KeyWarning = null } });
            await AddWithKeyAsync(run, target, null).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            if (vpsWork.Owns(run)) ClearKey();
        }
        catch (Exception) { VpsFailed(run, target); }
        finally
        {
            if (!taken) Array.Clear(passphrase);
            vpsWork.End(run);
        }
    }

    /// <summary>Forgets the chosen owner key, its passphrase and its name.</summary>
    public void ForgetKey()
    {
        if (Volatile.Read(ref closed) != 0) return;
        ClearKey();
        Set(v => v with { Vps = v.Vps with { KeyWarning = null } });
    }

    private async Task AddWithKeyAsync(CancellationTokenSource run, InstallTarget target, char[]? sudo)
    {
        var cancel = run.Token;
        byte[]? file = null;
        char[]? passphrase = null;
        try
        {
            lock (gate)
            {
                if (!vpsWork.Owns(run) || ownerKey is null) return;
                file = (byte[])ownerKey.Clone();
                passphrase = ownerPassphrase is null ? null : (char[])ownerPassphrase.Clone();
            }
            SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Checking, KeyWarning = null } });
            var outcome = await PasswordOnce.KeyAsync(settings.Remote, target, new RemoteLogin.KeyOnce(file, passphrase), sudo, AppPublicLine(), cancel)
                                            .ConfigureAwait(false);
            switch (outcome)
            {
                case PasswordOnce.Outcome.Refused refused when sudo is null && target.User != "root" && refused.Says == ServerCheck.NotRoot(target.User):
                    SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Password, Need = ServerCheck.PasswordNeed.Sudo, Why = null } });
                    return;
                case PasswordOnce.Outcome.Refused refused:
                    ClearKey();
                    SetVps(run, v => v with
                    {
                        Vps = v.Vps.KeysOnly
                            ? v.Vps with { Phase = VpsPhase.Stopped, KeyWarning = refused.Says }
                            : v.Vps with { Phase = VpsPhase.Password, Need = ServerCheck.PasswordNeed.Ssh, Why = null, KeyWarning = refused.Says },
                    });
                    return;
                case PasswordOnce.Outcome.Ready ready:
                    if (ready.KeepsPassword && sudo is not null)
                    {
                        lock (gate)
                        {
                            if (vpsWork.Owns(run))
                            {
                                if (sudoPassword is not null) Array.Clear(sudoPassword);
                                sudoPassword = sudo;
                                sudo = null;
                            }
                        }
                    }
                    ClearKey();
                    SetVps(run, v => v with { Vps = v.Vps with { HoldsSudo = HoldsSudoPassword, KeysOnly = false } });
                    await ReadVpsAsync(run, target).ConfigureAwait(false);
                    return;
            }
        }
        finally
        {
            if (file is not null) CryptographicOperations.ZeroMemory(file);
            if (passphrase is not null) Array.Clear(passphrase);
            if (sudo is not null) Array.Clear(sudo);
        }
    }

    /// <summary>Try again of a stop on Other VPS: checks the same server again.</summary>
    public async Task VpsAgainAsync()
    {
        if (Volatile.Read(ref closed) != 0 || Now is not { Runs: false, VpsOpen: true } snap) return;
        if (snap.Vps.Target is not { } target) { ResetVps(); return; }
        if (vpsWork.Begin() is not { } run) return;
        try
        {
            SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Checking, Why = null } });
            await ReadVpsAsync(run, target).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { }
        catch (Exception) { VpsFailed(run, target); }
        finally { vpsWork.End(run); }
    }

    private void VpsFailed(CancellationTokenSource run, InstallTarget? target)
    {
        if (!vpsWork.Owns(run)) return;
        ClearKey();
        var host = target?.Host ?? Now.Vps.Host;
        SetVps(run, v => v with { Vps = v.Vps with { Phase = VpsPhase.Stopped, Why = ServerCheck.Unreached(host), KeysOnly = false, KeyWarning = null } });
    }

    /// <summary>Starts the join of an Other VPS that passed its check, taking any held sudo password.</summary>
    public bool InstallVps()
    {
        InstallTarget target;
        char[]? sudo;
        lock (gate)
        {
            if (closed != 0 || view.Runs || !view.VpsOpen || view.Vps is not { Phase: VpsPhase.Ready, Target: { } readyTarget })
                return false;
            target = readyTarget;
            sudo = sudoPassword;
            sudoPassword = null;
        }
        var handed = false;
        try
        {
            ClearKey();
            Set(v => v with { VpsOpen = false, Vps = VpsView.Start });
            var started = Join(target, name: null, sudo: sudo, builtByProvider: false);
            handed = true;
            return started;
        }
        finally
        {
            if (!handed && sudo is not null) Array.Clear(sudo);
        }
    }

    // ---------------------------------------------------------------- join, retries & hand-over

    /// <summary>**Joins a server to this fleet** over <see cref="IRemote"/> using <see cref="InstallPlan.Join"/>:
    /// runs automatic retries for transient failures (never after a sudo password), records <see cref="InstallEnds"/> and
    /// <see cref="KeptConnections"/> on success, and either hands over to <see cref="AddServerSettings.PlaceServer"/> or
    /// completes in <see cref="AddServerPhase.Installed"/>. Returns false when a join is already running or the model is
    /// disposed (always clearing <paramref name="sudo"/>).</summary>
    public bool Join(InstallTarget target, string? name = null, char[]? sudo = null, bool builtByProvider = false)
    {
        lock (gate)
        {
            if (joins || closed != 0 || ends.IsCancellationRequested)
            {
                if (sudo is not null) Array.Clear(sudo);
                return false;
            }
            joins = true;
            joined = (target, name, builtByProvider);
        }
        var launched = false;
        try
        {
            Set(v => v with
            {
                Install = new InstallView(true, [], [], settings.Now(), null, null, null, false, name, hub),
                BuiltByProvider = builtByProvider,
                HandsOver = false,
                Installed = false,
                InstalledServer = null,
                AsksKey = false,
                VpsOpen = false,
            });
            var taskSudo = sudo;
            sudo = null;
            launched = true;
            _ = Task.Run(async () =>
            {
                try { await JoinAsync(target, name, taskSudo).ConfigureAwait(false); }
                finally { lock (gate) joins = false; }
            });
            return true;
        }
        finally
        {
            if (!launched)
            {
                if (sudo is not null) Array.Clear(sudo);
                lock (gate)
                {
                    joins = false;
                    if (closed == 0)
                        view = BuildView(view with { Install = InstallView.None, HandsOver = false, BuiltByProvider = false });
                }
            }
        }
    }

    /// <summary>Try again of a join that stopped: starts the same join on the same server from its first step.</summary>
    public bool JoinAgain()
    {
        (InstallTarget Target, string? Name, bool BuiltByProvider)? last;
        lock (gate) last = joined;
        return Now.Install is { Running: false, Failure: not null } && last is { } server &&
               Join(server.Target, server.Name, sudo: null, builtByProvider: server.BuiltByProvider);
    }

    private async Task JoinAsync(InstallTarget target, string? name, char[]? sudo)
    {
        var log = new InstallLog(InstallKind.Join, hub, target.Host, settings.Records.Installs.Launch, settings.Now());
        void Keep() => settings.Records.Installs.Write(log.Record);
        Keep();
        var usedSudo = sudo is not null;
        JoinCode? code = null;
        var freshCode = false;
        InstallTarget reached = target;
        VerifyChecklist checklist;
        try
        {
            for (var tries = 1; ; tries++)
            {
                string? authKey = null;
                FleetKeyException? keyRefused = null;
                var failed = new InstallRetry.FailedStep();
                try
                {
                    if (!settings.SameHub() || ends.IsCancellationRequested || Volatile.Read(ref closed) != 0)
                    {
                        if (log.Cancel(settings.Now())) Keep();
                        Set(v => v with { Install = InstallView.None, HandsOver = false, BuiltByProvider = false });
                        return;
                    }
                    // Ensure the app's own SSH key exists in the secret box before IRemote uses RemoteLogin.AppKey.
                    AppPublicLine();
                    if (freshCode || code is null || !InstallRetry.KeepsCode(code.ExpiresAt, settings.Now().ToUnixTimeMilliseconds() / 1000.0))
                    {
                        freshCode = false;
                        code = null;
                        var made = (await OwnerReads.JoinCodeAsync(settings.Calls, cancel: ends).ConfigureAwait(false)).Value;
                        code = made is { Line: not null, Code: not null } ? made : throw InstallError.CannotStart(SetupStore.NoJoinLine);
                    }
                    try
                    {
                        if (settings.Tailscale.IsHeld)
                            authKey = await settings.Tailscale.AuthKeyAsync(target.Host, TailscaleApi.KeyLifeSeconds, ends).ConfigureAwait(false);
                    }
                    catch (FleetKeyException refused)
                    {
                        if (refused.Failure == FleetKeyFailure.FleetKeyEnded) lock (gate) keyEnded = true;
                        if (NetworkSignIn.Tags(code.Line!).Count == 0) { keyRefused = refused; throw; }
                    }
                    var plan = InstallPlan.Join(target, code.Line!, code.Code!, authKey);
                    log.Hide(plan.Redactions);
                    Set(v => v with { Install = v.Install with { Planned = plan.Steps.Select(p => p.Id).ToList() } });
                    var installer = new Installer(plan, authKey, sudo, clock: settings.JoinClock, firstRun: false, policy: Policy());
                    sudo = null;    // Installer clears sudo when it ends.
                    checklist = await installer.RunAsync(settings.Remote, progress =>
                    {
                        failed.Note(progress);
                        if (log.Note(progress.Step, Recorded(progress.State), settings.Now())) Keep();
                        Set(v => v with { Install = v.Install.Reported(progress, settings.Now()) });
                    }, ends).ConfigureAwait(false);
                    reached = installer.Reached;
                    if (log.Done(settings.Now())) Keep();
                    break;
                }
                catch (OperationCanceledException) when (ends.IsCancellationRequested)
                {
                    if (log.Cancel(settings.Now())) Keep();
                    Set(v => v with { Install = InstallView.None, HandsOver = false, BuiltByProvider = false });
                    return;
                }
                catch (Exception error)
                {
                    var stopped = InstallRetry.StoppedBy(error, keyRefused is not null, authKey is null);
                    var again = InstallRetry.Decision(stopped.Stop, stopped.Cause, InstallJob.Join, failed.Value, tries, stopped.NeedsNetworkKey, usedSudo);
                    if (again is null)
                    {
                        if (log.Stop(stopped.Stop, InstallRecord.WordsOf(error, target.Host), stopped.Cause, stopped.NeedsNetworkKey, settings.Now())) Keep();
                        var words = error switch
                        {
                            InstallError e => e.Plain(target.Host),
                            OperationCanceledException => ServerCheck.Unreached(target.Host),
                            _ => error.Message,
                        };
                        Set(v => v with
                        {
                            Install = v.Install with
                            {
                                Running = false,
                                Failure = words,
                                NeedsNetworkKey = stopped.NeedsNetworkKey,
                                NetworkFailure = keyRefused?.Message,
                            },
                            AsksKey = stopped.NeedsNetworkKey,
                            Key = KeyView.Start,
                        });
                        return;
                    }
                    freshCode = again.FreshCode;
                    if (log.Retry(stopped.Stop, stopped.Cause)) Keep();
                    Set(v => v with { Install = v.Install with { Steps = [] } });
                    try
                    {
                        await InstallRetry.WaitAsync(again.Waits, () => settings.Pause(TimeSpan.FromSeconds(InstallRetry.ReadEvery), ends),
                                                     HubAnswersAsync, () => ends.IsCancellationRequested).ConfigureAwait(false);
                    }
                    catch (OperationCanceledException) when (ends.IsCancellationRequested) { }
                }
            }
        }
        finally
        {
            if (sudo is not null) Array.Clear(sudo);
        }

        if (Volatile.Read(ref closed) != 0 || ends.IsCancellationRequested) return;

        if (Placing)
        {
            Set(v => v with { Install = v.Install with { Running = false, Checklist = checklist }, HandsOver = true });
            if (name is not null)
            {
                RememberEnd(reached, name);
                settings.NoteJoined?.Invoke(name);
            }
            await HandOverAsync(code, name, reached).ConfigureAwait(false);
        }
        else
        {
            await FinishStandaloneAsync(code, name, reached, checklist).ConfigureAwait(false);
        }
    }

    private async Task<bool> HubAnswersAsync()
    {
        try
        {
            await OwnerReads.ServersAsync(settings.Calls, ends).ConfigureAwait(false);
            return true;
        }
        catch (HubException e) { return e.Kind != HubErrorKind.NoAnswer; }
        catch (Exception e) when (e is InvalidOperationException or System.Text.Json.JsonException) { return false; }
    }

    private async Task HandOverAsync(JoinCode code, string? name, InstallTarget reached)
    {
        try
        {
            var server = name;
            for (var read = 0; read < settings.HandOverReads; read++)
            {
                if (read > 0) await settings.Pause(settings.HandOverEvery, ends).ConfigureAwait(false);
                if (!settings.SameHub() || ends.IsCancellationRequested) return;
                ServerList? list = null;
                try { list = (await OwnerReads.ServersAsync(settings.Calls, ends).ConfigureAwait(false)).Value; }
                catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException) { }
                if (list is null) continue;
                lock (gate) { servers = list; view = BuildView(view); }
                server = ResolveServerName(list, code, reached, server);
                if (server is not null && list.Servers.FirstOrDefault(s => s.Name == server) is { } row && AgentSetupFlow.IsFree(row))
                    break;
            }
            if (server is not null)
            {
                RememberEnd(reached, server);
                if (server != name) settings.NoteJoined?.Invoke(server);
                if (settings.SameHub() && !ends.IsCancellationRequested && settings.PlaceServer is { } give)
                    await give(server, ends).ConfigureAwait(false);
            }
        }
        catch (Exception e) when (e is not OutOfMemoryException) { }
        finally
        {
            lock (gate) { joined = null; reusedServer = null; }
            cloud.Cancel();
            Set(v => v with { HandsOver = false, Install = InstallView.None, Provider = null, VpsOpen = false, BuiltByProvider = false });
        }
    }

    private async Task FinishStandaloneAsync(JoinCode code, string? name, InstallTarget reached, VerifyChecklist checklist)
    {
        var server = name;
        if (settings.SameHub() && !ends.IsCancellationRequested)
        {
            try
            {
                if ((await OwnerReads.ServersAsync(settings.Calls, ends).ConfigureAwait(false)).Value is { } list)
                {
                    lock (gate) { servers = list; }
                    server = ResolveServerName(list, code, reached, server);
                }
            }
            catch (Exception e) when (e is HubException or InvalidOperationException or System.Text.Json.JsonException or OperationCanceledException) { }
        }
        if (Volatile.Read(ref closed) != 0 || ends.IsCancellationRequested) return;
        if (server is not null)
        {
            RememberEnd(reached, server);
            settings.NoteJoined?.Invoke(server);
        }
        lock (gate) { joined = null; reusedServer = null; }
        cloud.Cancel();
        Set(v => v with
        {
            Install = v.Install with { Running = false, Checklist = checklist, Server = server ?? v.Install.Server },
            HandsOver = false,
            Installed = true,
            InstalledServer = server,
            Provider = null,
            VpsOpen = false,
        });
    }

    private static string? ResolveServerName(ServerList list, JoinCode code, InstallTarget reached, string? fallback)
    {
        if (list.Join is { State: "joined", Server: { } hubs } join && join.IsOf(code.Name, code.Kind, code.ExpiresAt))
            return hubs;
        if (fallback is null && list.Servers.FirstOrDefault(s => s.Address == reached.Host) is { } byAddress)
            return byAddress.Name;
        return fallback;
    }

    private void RememberEnd(InstallTarget reached, string server)
    {
        try
        {
            installEnds.Note(server, reached.Host, settings.Hub);
            var refreshed = installEnds.Ended(settings.Hub);
            lock (gate) ended = refreshed;
        }
        catch (Exception e) when (e is not OutOfMemoryException) { }
        try { settings.Records.Connections.Remember(reached, server, settings.Hub); }
        catch (Exception e) when (e is not OutOfMemoryException) { }
    }

    private static RecordStepState Recorded(ProgressState state) => state switch
    {
        ProgressState.Done => RecordStepState.Done,
        ProgressState.Failed => RecordStepState.Failed,
        _ => RecordStepState.Running,
    };

    // ---------------------------------------------------------------- navigation & disposal

    /// <summary>**One step back**: returns to Providers from a provider's page, the key page, Other VPS, a stopped join, or
    /// the finished screen; returns false and changes nothing while a pre-build hub check, build, join or hand-over runs, or
    /// when already on Providers.</summary>
    public bool Back()
    {
        lock (gate)
        {
            if (closed != 0 || view.Runs || view.Phase == AddServerPhase.Providers) return false;
            keyRun++;
            joined = null;
            reusedServer = null;
        }
        ResetVps();
        cloud.Cancel();
        Set(v => v with
        {
            Provider = null,
            VpsOpen = false,
            Vps = VpsView.Start,
            AsksKey = false,
            Key = KeyView.Start,
            Install = InstallView.None,
            Installed = false,
            InstalledServer = null,
            BuiltByProvider = false,
        });
        return true;
    }

    /// <summary>Ends any active check, build, join or hand-over, clears every in-memory secret, and prevents further work.</summary>
    public void Dispose()
    {
        lock (gate)
        {
            if (Interlocked.Exchange(ref closed, 1) != 0) return;
            keyRun++;
        }
        cloud.Changed -= OnCloudChanged;
        life.Cancel();
        vpsWork.Close();
        cloud.Cancel();
        ClearSudo();
        ClearKey(notify: false);
        life.Dispose();
    }
}
