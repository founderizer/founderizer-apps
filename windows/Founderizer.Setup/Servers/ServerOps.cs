using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Remote;
using Founderizer.Setup.FirstRun;
using Founderizer.Setup.Install;
using Founderizer.Setup.RootJobs;

namespace Founderizer.Setup.Servers;

// Server page SSH operations on the owner's PC (Wave C, piece L8b): faithful port of the Mac's
// MachineChecksSection.swift (MachineOps, MachineChecksModel) and InstallTarget's host-key/port/user security guards.
//
// Three security invariants hold on EVERY SSH call driven from a server's page:
//   1. macServer = !linux (93d95edfb): a server not reported as Linux (Mac, or unknown kind with no non-macOS reading)
//      NEVER gets HostKeyRule.TakeNew — always HostKeyRule.Known, even on port 22 or an owner-typed port.
//   2. Owner-given port rule (22 November 2026): a non-22 port from the hub's own record (or a kept record with no
//      owner word for this host) NEVER gets HostKeyRule.TakeNew; re-entering the hub's port unchanged still refuses
//      TakeNew. Only a port explicitly typed/changed by the owner for this host (or port 22 on Linux) gets TakeNew.
//   3. Keeps(target) rule (23 November 2026, M1): a non-root SSH user that came from the hub's record is NEVER saved
//      into KeptConnections, even if re-entered unchanged, so a compromised hub cannot poison saved root-job targets.

/// <summary>The SSH operation a server's page is driving now (the Mac's <c>MachineOps.Operation</c>).</summary>
public abstract record ServerOp
{
    private ServerOp() { }

    /// <summary>No SSH operation is running.</summary>
    public sealed record Idle : ServerOp
    {
        public static readonly Idle Instance = new();
    }

    /// <summary>A closer look (<c>verify --json</c>) is running.</summary>
    public sealed record Checking : ServerOp
    {
        public static readonly Checking Instance = new();
    }

    /// <summary>A server restart is running, with the current step's line in the owner's words.</summary>
    public sealed record Restarting(string Says) : ServerOp;

    /// <summary>An update of one agent's helper is running, with the current step's line in the owner's words.</summary>
    public sealed record Updating(string Agent, string Says) : ServerOp;
}

/// <summary>**The SSH steps of a server's page, as one value** (the Mac's <c>MachineOps</c> in
/// <c>MachineChecksSection.swift</c>): none, a closer look, a restart, or an update runs — never two — and each run has
/// its own number. A progress line counts only for the run that sent it and only in strict ascending order; a restart
/// or update that went through sets its timestamp, while one that failed sets none (so a failed restart or update never
/// hides the action row).</summary>
public struct MachineOps : IEquatable<MachineOps>
{
    private ServerOp? current;
    private int order;

    /// <summary>The operation currently running, or <see cref="ServerOp.Idle.Instance"/>.</summary>
    public readonly ServerOp Current => current ?? ServerOp.Idle.Instance;

    /// <summary>Whether any SSH operation is currently running.</summary>
    public readonly bool Busy => Current is not ServerOp.Idle;

    /// <summary>Unix timestamp when a restart driven by this PC last succeeded, or null.</summary>
    public double? RestartedAt { get; private set; }

    /// <summary>Unix timestamp when a helper update driven by this PC last succeeded, or null.</summary>
    public double? UpdatedAt { get; private set; }

    /// <summary>The sequential number of the current or most recent run.</summary>
    public int Run { get; private set; }

    /// <summary>Starts <paramref name="operation"/> when idle, returning its run number; returns null if another
    /// operation is already running or <paramref name="operation"/> is <see cref="ServerOp.Idle"/>.</summary>
    public int? Begin(ServerOp operation)
    {
        ArgumentNullException.ThrowIfNull(operation);
        if (Current is not ServerOp.Idle || operation is ServerOp.Idle) return null;
        Run++;
        order = 0;
        current = operation;
        return Run;
    }

    /// <summary>Applies a progress line from <paramref name="run"/> at sequence <paramref name="stepOrder"/>. Lines
    /// from an earlier run, or arriving out of order, are ignored.</summary>
    public bool Step(string says, int run, int stepOrder)
    {
        if (run != Run || stepOrder <= order) return false;
        order = stepOrder;
        switch (Current)
        {
            case ServerOp.Restarting:
                current = new ServerOp.Restarting(says);
                return true;
            case ServerOp.Updating updating:
                current = updating with { Says = says };
                return true;
            default:
                return false;
        }
    }

    /// <summary>Ends <paramref name="run"/> at Unix time <paramref name="at"/>. Only a run that succeeded
    /// (<paramref name="ok"/> true) records <see cref="RestartedAt"/> or <see cref="UpdatedAt"/>; ending an idle or
    /// mismatched run is a no-op.</summary>
    public bool End(int run, bool ok, double at)
    {
        if (run != Run || Current is ServerOp.Idle) return false;
        if (ok)
        {
            switch (Current)
            {
                case ServerOp.Restarting:
                    RestartedAt = at;
                    break;
                case ServerOp.Updating:
                    UpdatedAt = at;
                    break;
            }
        }
        current = ServerOp.Idle.Instance;
        return true;
    }

    public readonly bool Equals(MachineOps other) =>
        Equals(Current, other.Current) &&
        EqualityComparer<double?>.Default.Equals(RestartedAt, other.RestartedAt) &&
        EqualityComparer<double?>.Default.Equals(UpdatedAt, other.UpdatedAt) &&
        Run == other.Run && order == other.order;

    public readonly override bool Equals(object? obj) => obj is MachineOps other && Equals(other);

    public readonly override int GetHashCode() => HashCode.Combine(Current, RestartedAt, UpdatedAt, Run, order);

    public static bool operator ==(MachineOps left, MachineOps right) => left.Equals(right);
    public static bool operator !=(MachineOps left, MachineOps right) => !left.Equals(right);
}

/// <summary>Why a server refused this PC's SSH login and what one-time step (<see cref="PasswordOnce"/>) enrolls this
/// PC's own key.</summary>
public enum LoginPromptKind
{
    /// <summary>No login prompt is needed.</summary>
    None,
    /// <summary>The server refused this PC's key and may accept a password or the owner's key once.</summary>
    PasswordOrKey,
    /// <summary>The server accepts SSH keys only (no passwords): the owner's key once is the way in.</summary>
    KeysOnly,
    /// <summary>The login user is not root and <c>sudo</c> requires a password.</summary>
    SudoPassword,
}

/// <summary>Where the server page's SSH target was resolved from.</summary>
public enum ReachSource
{
    /// <summary>No connection is settled yet.</summary>
    None,
    /// <summary>A connection kept by this PC in <see cref="KeptConnections"/>.</summary>
    Kept,
    /// <summary>The hub's own access record (<see cref="MachineReach"/>).</summary>
    FleetRecord,
    /// <summary>Connection details entered by the owner in the server page's fields.</summary>
    OwnerEntered,
}

/// <summary>**The resolved SSH target for one server's page** (matching <c>MachineChecksSection.swift</c>): resolves
/// from <see cref="KeptConnections"/> first (moving a kept public IP to the server's private address via
/// <see cref="MachineReach.Reaching"/>), then from the hub's access record (<see cref="MachineReach"/>), then from
/// owner-entered details, enforcing all three host-key, port, and user security rules.</summary>
public sealed record ReachResolution(
    InstallTarget Target,
    ReachSource Source,
    HostKeyRule HostKeyRule,
    bool Linux,
    bool KeepsConnection,
    bool AsksForItsPort,
    string? ConnectionWords)
{
    /// <summary>Whether the resolved target is syntactically valid for an SSH call.</summary>
    public bool IsValid => Target.IsValid;

    /// <summary>Whether the server is treated as a Mac or unknown system (not reported as Linux), so no first host key
    /// is ever accepted automatically.</summary>
    public bool MacServer => !Linux;

    /// <summary>**The fleet's record of one server out of the readings already held by the app** (the Mac's
    /// <c>ServerRecords.held</c>): the list of machines first, then the server's own row
    /// (<see cref="MachineReach.Row"/>), then the hub's own vault record (only when <c>server.Hub</c> is true and
    /// neither of the first two named the server).</summary>
    public static MachineReach? HeldRecord(ServerEntry server, IReadOnlyList<MachineAccess>? machines = null,
                                           Func<OwnServer?>? own = null)
    {
        ArgumentNullException.ThrowIfNull(server);
        var listed = machines is null ? null : MachineReach.Of(server.Name, machines);
        var row = MachineReach.Row(server);
        var hub = listed is null && row is null && server.Hub ? own?.Invoke() : null;
        return FleetRecord.Named(server.Name, listed, row, hub);
    }

    /// <summary>**Resolves a server's SSH target in precedence order**:
    /// <list type="number">
    /// <item><paramref name="kept"/> from <see cref="KeptConnections"/> (moving a kept public IP to the fleet's
    /// private address while preserving <see cref="InstallTarget.PortGivenFor"/>'s original host so a non-22 port does
    /// not automatically gain trust on a hub-reported address),</item>
    /// <item><paramref name="fleetRecord"/> from the hub's access record (with <see cref="InstallTarget.PortGivenFor"/>
    /// always null, <see cref="HostKeyRule.Known"/> on any non-22 port or non-Linux server, and
    /// <see cref="KeepsConnection"/> false whenever the user is not <c>root</c>),</item>
    /// <item><paramref name="ownerEntered"/> details (still enforcing <paramref name="recordPort"/> so re-entering the
    /// hub's non-22 port unchanged does not make it owner-given, and <paramref name="recordUser"/> so re-entering the
    /// hub's non-root user unchanged does not persist it).</item>
    /// </list></summary>
    public static ReachResolution Resolve(
        string machine,
        bool linux,
        InstallTarget? kept = null,
        MachineReach? fleetRecord = null,
        string? serverAddress = null,
        InstallTarget? ownerEntered = null,
        string? recordPort = null,
        string? recordUser = null)
    {
        if (kept is { IsValid: true })
        {
            var moved = new MachineReach(fleetRecord?.Address ?? serverAddress)
                .Reaching(kept with { BecomeRoot = kept.User != "root" });
            return Build(machine, moved, ReachSource.Kept, linux, keepsConnection: true, fleetHasNoConnection: false);
        }

        if (fleetRecord?.OnRecord is { } known)
        {
            var target = new InstallTarget(known.Address, known.User, known.Port, BecomeRoot: known.User != "root");
            return Build(machine, target, ReachSource.FleetRecord, linux,
                         keepsConnection: ServerOps.Keeps(target, known.User), fleetHasNoConnection: false);
        }

        if (ownerEntered is not null)
        {
            var effectivePortGivenFor = ownerEntered.PortGivenFor;
            if (ownerEntered.Port != 22 &&
                ServerOps.SamePort(ownerEntered.Port.ToString(CultureInfo.InvariantCulture), recordPort))
            {
                effectivePortGivenFor = null;
            }
            var target = ownerEntered with
            {
                BecomeRoot = ownerEntered.User != "root",
                PortGivenFor = effectivePortGivenFor,
            };
            var fleetMissing = fleetRecord is not null && fleetRecord.OnRecord is null;
            return Build(machine, target, ReachSource.OwnerEntered, linux,
                         keepsConnection: ServerOps.Keeps(target, recordUser), fleetHasNoConnection: fleetMissing);
        }

        var missingRecord = fleetRecord is not null && fleetRecord.OnRecord is null;
        return new ReachResolution(
            new InstallTarget(serverAddress ?? "", "", 22),
            ReachSource.None,
            HostKeyRule.Known,
            linux,
            KeepsConnection: false,
            AsksForItsPort: false,
            ConnectionWords: missingRecord ? ServerOps.NothingOnRecord(machine) : null);
    }

    internal static ReachResolution Build(string machine, InstallTarget target, ReachSource source, bool linux,
                                          bool keepsConnection, bool fleetHasNoConnection)
    {
        var asksForPort = ServerOps.AsksForItsPort(target);
        var words = asksForPort
            ? null
            : target.IsValid
                ? ServerOps.ConnectionSentence(machine, target.User, target.Host, target.Port)
                : fleetHasNoConnection
                    ? ServerOps.NothingOnRecord(machine)
                    : null;
        return new ReachResolution(
            target,
            source,
            ServerOps.HostKeyRuleFor(target, linux),
            linux,
            keepsConnection,
            asksForPort,
            words);
    }
}

/// <summary>**Pure security rules and helpers for server page SSH operations** (matching
/// <c>InstallTarget</c>, <c>ServerEntry.reportsLinux</c>, <c>ServersPage.checkout</c>, and
/// <c>MachineReach</c> in <c>FleetCore</c>).</summary>
public static class ServerOps
{
    /// <summary>**Whether the hub's report says that this server is a Linux machine** (the Mac's
    /// <c>ServerEntry.reportsLinux</c>, commit <c>93d95edfb</c>): its <see cref="ServerEntry.Kind"/> is <c>"linux"</c>,
    /// or its kind is absent and a machine reading names a non-macOS system. A Mac, and a server with no kind and no
    /// reading yet, return false so no first host key is ever auto-accepted.</summary>
    public static bool ReportsLinux(ServerEntry server, IReadOnlyList<MachineStatus>? readings = null)
    {
        ArgumentNullException.ThrowIfNull(server);
        if (server.Kind is not null) return server.Kind == "linux";
        var osName = MachineOsName(server.Name, readings);
        return !string.IsNullOrEmpty(osName) && !osName.StartsWith("macOS", StringComparison.Ordinal);
    }

    /// <summary>Derives which checkout layout <c>verify --json</c> uses for <paramref name="server"/> (the Mac's
    /// <c>ServersPage.checkout</c>).</summary>
    public static MachineCheckout CheckoutOf(ServerEntry server, IReadOnlyList<MachineStatus>? readings = null)
    {
        ArgumentNullException.ThrowIfNull(server);
        if (server.Hub) return MachineCheckout.Hub;
        if (server.IsMac) return MachineCheckout.MacWorker;
        if (server.Kind is null && MachineOsName(server.Name, readings) is { } os &&
            os.Contains("mac", StringComparison.OrdinalIgnoreCase))
            return MachineCheckout.MacWorker;
        return MachineCheckout.LinuxWorker;
    }

    /// <summary>**The host key rule for a server page SSH call** (Security Rules 1 &amp; 2):
    /// <list type="bullet">
    /// <item>Non-Linux server (<paramref name="linux"/> false, i.e. <c>macServer: true</c>): ALWAYS
    /// <see cref="HostKeyRule.Known"/>, at port 22 and every other port.</item>
    /// <item>Non-22 port not given by the owner for this exact host (<c>!target.Remote.PortIsOwners</c>): ALWAYS
    /// <see cref="HostKeyRule.Known"/>.</item>
    /// <item>Linux server at port 22 or an owner-given port for this exact host:
    /// <see cref="HostKeyRule.TakeNew"/>.</item>
    /// </list></summary>
    public static HostKeyRule HostKeyRuleFor(InstallTarget target, bool linux)
    {
        ArgumentNullException.ThrowIfNull(target);
        return linux && target.Remote.PortIsOwners ? HostKeyRule.TakeNew : HostKeyRule.Known;
    }

    /// <summary>Whether a refused host key at <paramref name="target"/> asks the owner to type the server's SSH port
    /// (the Mac's <c>InstallTarget.asksForItsPort</c>): a port other than 22 that the owner did not give for this host.</summary>
    public static bool AsksForItsPort(InstallTarget target)
    {
        ArgumentNullException.ThrowIfNull(target);
        return !target.Remote.PortIsOwners && target.Port != 22;
    }

    /// <summary>The owner's step when a host key is refused at a hub-supplied non-22 port (the Mac's
    /// <c>InstallTarget.typeItsPort</c>).</summary>
    public static string TypeItsPort(string server) =>
        $"Type the port that the SSH of {server} listens on, on its page in Servers, then check again.";

    /// <summary>What the page says when the fleet reports a server with no SSH user on record (the Mac's
    /// <c>MachineReach.nothingOnRecord</c>).</summary>
    public static string NothingOnRecord(string machine) =>
        $"The fleet has no connection to {machine} on record: it knows no SSH user for that server. Give the one you reach it with.";

    /// <summary>One-line description of how this PC reaches <paramref name="machine"/>.</summary>
    public static string ConnectionSentence(string machine, string user, string address, int port) =>
        port == 22
            ? $"Founderizer reaches {machine} as {user} at {address}."
            : $"Founderizer reaches {machine} as {user} at {address} on port {port}.";

    /// <summary>**Security Rule 3 (<c>MachineChecksModel.keeps</c>, 23 November 2026 M1)**: whether a successful server
    /// page operation may persist <paramref name="target"/> into <see cref="KeptConnections"/>. A non-<c>root</c> user
    /// supplied by the hub's record (<paramref name="recordUser"/>) is NEVER persisted, even if re-entered unchanged;
    /// <c>root</c> and any user explicitly chosen by the owner different from <paramref name="recordUser"/> may be
    /// kept.</summary>
    public static bool Keeps(InstallTarget target, string? recordUser)
    {
        ArgumentNullException.ThrowIfNull(target);
        var user = target.User.Trim();
        var recorded = recordUser?.Trim();
        return user == "root" || !string.Equals(user, recorded, StringComparison.Ordinal);
    }

    /// <summary>What the server page says when an account's <c>sudo</c> requires a password on every command: server
    /// page operations (<c>Check</c>, <c>Restart</c>, <c>Update</c>) run non-interactively with <c>sudo -n</c> and
    /// never retain passwords, so the account must be <c>root</c> or have passwordless <c>sudo</c>.</summary>
    public static string SudoRequiresPassword(string user, string server) =>
        $"The user {user} on {server} requires a sudo password for each command. Use root or an account with passwordless sudo.";

    /// <summary>Whether <paramref name="field"/> names the same SSH port as <paramref name="recordPort"/> (including
    /// alternate spellings such as leading zeros like <c>"02222"</c> for <c>"2222"</c> and surrounding whitespace).</summary>
    internal static bool SamePort(string field, string? recordPort)
    {
        if (recordPort is null) return false;
        var a = field.Trim();
        var b = recordPort.Trim();
        if (string.Equals(a, b, StringComparison.Ordinal)) return true;
        return ServerCheck.WholeNumber(a, out var entered) &&
               ServerCheck.WholeNumber(b, out var recorded) &&
               entered == recorded;
    }

    private static string? MachineOsName(string machine, IReadOnlyList<MachineStatus>? readings)
    {
        if (readings is null) return null;
        var reading = readings.FirstOrDefault(r => r.Machine == machine);
        if (reading is null || reading.Os.ValueKind != JsonValueKind.Object) return null;
        return reading.Os.TryGetProperty("name", out var name) && name.ValueKind == JsonValueKind.String
            ? name.GetString()
            : null;
    }
}

/// <summary>**Server page SSH operations model** (the Mac's <c>MachineChecksModel</c> in
/// <c>MachineChecksSection.swift</c>): drives <see cref="InstallPlan.Check"/>, <see cref="InstallPlan.Restart"/>, and
/// <see cref="InstallPlan.Update"/> over <see cref="IRemote"/> + <see cref="Installer"/>, resolves connections from
/// <see cref="KeptConnections"/> and hub records (<see cref="MachineReach"/> / <see cref="ServerRecords"/>), persists
/// checklists in <see cref="ServerChecksStore"/>, supports one-time key enrollment via <see cref="PasswordOnce"/>, and
/// strictly enforces all three host-key, port, and user security guards.
///
/// One SSH operation runs at a time; a second request while <see cref="Busy"/> is true does nothing and leaves existing
/// errors and timestamps untouched. Thread-safe.</summary>
public sealed class ServerOpsModel
{
    private readonly object gate = new();
    private readonly IRemote remote;
    private readonly KeptConnections? keptConnections;
    private readonly ServerChecksStore? checksStore;
    private readonly InstallerClock clock;
    private readonly ServerCheck.PolicyPlace? policy;

    private string host = "";
    private string user = "";
    private string port = "22";
    private MachineCheckout kind;
    private bool linux;
    private VerifyChecklist? checks;
    private MachineOps ops;
    private string? failure;
    private string? updateFailure;
    private bool asksForTheMachine;
    private MachineReach? fleetReach;
    private bool fleetHasNoConnection;
    private bool lookedNow;
    private bool settled;
    private ReachSource source = ReachSource.None;
    private LoginPromptKind loginNeeded = LoginPromptKind.None;

    // Security state for Rules 2 & 3 (matching MachineChecksModel in MachineChecksSection.swift):
    private string? portGivenFor;
    private bool typedPort;
    private string? recordPort;
    private string? recordUser;
    private long connectionVersion;

    /// <summary>Raised outside the internal lock whenever observable model state changes.</summary>
    public event EventHandler? Changed;

    /// <summary>Creates a server operations model for <paramref name="machine"/> on <paramref name="hub"/>, loading any
    /// cached checklist from <paramref name="checksStore"/> and any saved connection from
    /// <paramref name="keptConnections"/>.</summary>
    public ServerOpsModel(
        string machine,
        Uri hub,
        MachineCheckout kind,
        IRemote remote,
        bool linux = false,
        KeptConnections? keptConnections = null,
        ServerChecksStore? checksStore = null,
        InstallerClock? clock = null,
        ServerCheck.PolicyPlace? policy = null,
        ServerEntry? server = null)
    {
        ArgumentException.ThrowIfNullOrEmpty(machine);
        ArgumentNullException.ThrowIfNull(hub);
        ArgumentNullException.ThrowIfNull(remote);
        Machine = machine;
        Hub = hub;
        this.kind = kind;
        this.linux = linux;
        this.remote = remote;
        this.keptConnections = keptConnections;
        this.checksStore = checksStore;
        this.clock = clock ?? InstallerClock.System;
        this.policy = policy;

        checks = checksStore?.Read(machine, hub);
        var kept = server is not null ? keptConnections?.Of(server, hub) : keptConnections?.Target(machine, hub);
        if (kept is not null)
        {
            host = kept.Host;
            user = kept.User;
            port = kept.Port.ToString(CultureInfo.InvariantCulture);
            portGivenFor = kept.PortGivenFor;
            if (!kept.Remote.PortIsOwners) recordPort = port;
            settled = true;
            source = ReachSource.Kept;
        }
    }

    public string Machine { get; }
    public Uri Hub { get; }

    /// <summary>Which checkout layout <c>verify --json</c> uses for this server.</summary>
    public MachineCheckout Kind
    {
        get { lock (gate) return kind; }
        set { lock (gate) kind = value; Notify(); }
    }

    /// <summary>Whether the hub reports this server as Linux (<see cref="ServerOps.ReportsLinux"/>). When false
    /// (<see cref="MacServer"/> true), no SSH call ever uses <see cref="HostKeyRule.TakeNew"/>.</summary>
    public bool Linux
    {
        get { lock (gate) return linux; }
        set { lock (gate) linux = value; Notify(); }
    }

    /// <summary>Whether the server is treated as non-Linux (Mac or unknown), enforcing <see cref="HostKeyRule.Known"/>
    /// on every SSH call.</summary>
    public bool MacServer { get { lock (gate) return !linux; } }

    /// <summary>The server host or IP address currently in the model's fields.</summary>
    public string Host
    {
        get { lock (gate) return host; }
        set
        {
            lock (gate)
            {
                host = value ?? "";
                loginNeeded = LoginPromptKind.None;
                if (asksForTheMachine || !settled) source = ReachSource.OwnerEntered;
                connectionVersion++;
            }
            Notify();
        }
    }

    /// <summary>The SSH user currently in the model's fields. Changing it never clears <c>recordUser</c>, so
    /// re-entering the hub's non-root user unchanged still refuses to persist it into <see cref="KeptConnections"/>.</summary>
    public string User
    {
        get { lock (gate) return user; }
        set
        {
            lock (gate)
            {
                user = value ?? "";
                loginNeeded = LoginPromptKind.None;
                if (asksForTheMachine || !settled) source = ReachSource.OwnerEntered;
                connectionVersion++;
            }
            Notify();
        }
    }

    /// <summary>The SSH port field text (empty string stands for placeholder 22). Update via
    /// <see cref="TypedPort"/> so owner-typed port provenance is tracked accurately.</summary>
    public string Port { get { lock (gate) return port; } }

    /// <summary>Whether the owner is editing connection details directly in the fields.</summary>
    public bool AsksForTheMachine
    {
        get { lock (gate) return asksForTheMachine; }
        set { lock (gate) { asksForTheMachine = value; connectionVersion++; } Notify(); }
    }

    /// <summary>The most recent <see cref="VerifyChecklist"/> read for this server (from disk cache or a live run).</summary>
    public VerifyChecklist? Checks { get { lock (gate) return checks; } }

    /// <summary>The operation currently running, or <see cref="ServerOp.Idle.Instance"/>.</summary>
    public ServerOp RunningOp { get { lock (gate) return ops.Current; } }

    /// <summary>Whether an SSH operation is currently running (one operation at a time).</summary>
    public bool Busy { get { lock (gate) return ops.Busy; } }

    /// <summary>Whether a closer look (<c>verify --json</c>) is running now.</summary>
    public bool Reading { get { lock (gate) return ops.Current is ServerOp.Checking; } }

    /// <summary>The current step line of a running restart, or null.</summary>
    public string? Restarting { get { lock (gate) return ops.Current is ServerOp.Restarting r ? r.Says : null; } }

    /// <summary>Unix timestamp of the last restart that succeeded, or null.</summary>
    public double? RestartedAt { get { lock (gate) return ops.RestartedAt; } }

    /// <summary>The current step line of a running helper update, or null.</summary>
    public string? Updating { get { lock (gate) return ops.Current is ServerOp.Updating u ? u.Says : null; } }

    /// <summary>Unix timestamp of the last helper update that succeeded, or null.</summary>
    public double? UpdatedAt { get { lock (gate) return ops.UpdatedAt; } }

    /// <summary>What stopped the last check, restart, or enrollment; kept separate from <see cref="UpdateFailure"/>.</summary>
    public string? Failure { get { lock (gate) return failure; } }

    /// <summary>What stopped the last helper update; stays in the update row so the server state row keeps the last
    /// checklist.</summary>
    public string? UpdateFailure
    {
        get { lock (gate) return updateFailure; }
        set { lock (gate) updateFailure = value; Notify(); }
    }

    /// <summary>The fleet's last reported <see cref="MachineReach"/> for this server, or null.</summary>
    public MachineReach? FleetReach { get { lock (gate) return fleetReach; } }

    /// <summary>Whether the fleet reported this server without an SSH connection on record.</summary>
    public bool FleetHasNoConnection { get { lock (gate) return fleetHasNoConnection; } }

    /// <summary>Whether a closer look succeeded in this session (distinguishes live looks from cached checklists).</summary>
    public bool LookedNow { get { lock (gate) return lookedNow; } }

    /// <summary>What one-time login enrollment is currently needed after a login refusal.</summary>
    public LoginPromptKind LoginNeeded { get { lock (gate) return loginNeeded; } }

    /// <summary>Whether the server refused this PC's SSH key (or <c>sudo</c> asked for a password) and needs
    /// <see cref="PasswordOnce"/> enrollment.</summary>
    public bool NeedsLogin { get { lock (gate) return loginNeeded != LoginPromptKind.None; } }

    /// <summary>Whether a refused host key on a hub-supplied non-22 port currently requires the owner to type the
    /// server's SSH port (<see cref="PortStepIsDue"/>).</summary>
    public bool NeedsPort => PortStepIsDue();

    /// <summary>The current SSH target derived from the model's fields and owner-given port provenance.</summary>
    public InstallTarget Target { get { lock (gate) return BuildTargetLocked(); } }

    /// <summary>The <see cref="Founderizer.Remote.HostKeyRule"/> enforced for the current target and server kind.</summary>
    public HostKeyRule HostKeyRule { get { lock (gate) return ServerOps.HostKeyRuleFor(BuildTargetLocked(), linux); } }

    /// <summary>Whether the current target uses a non-22 port that was not given by the owner for this host.</summary>
    public bool AsksForItsPort { get { lock (gate) return ServerOps.AsksForItsPort(BuildTargetLocked()); } }

    /// <summary>The one-line summary of how this PC reaches this server, or null when the port is a hub-supplied non-22
    /// port (<see cref="AsksForItsPort"/>) or nothing is known yet.</summary>
    public string? ConnectionWords => Resolution.ConnectionWords;

    /// <summary>Whether the owner needs a way to enter another connection.</summary>
    public bool OffersAnotherConnection
    {
        get { lock (gate) return !asksForTheMachine && (failure is not null || !BuildTargetLocked().IsValid); }
    }

    /// <summary>Snapshot of the current resolved connection and its security posture.</summary>
    public ReachResolution Resolution
    {
        get
        {
            lock (gate)
            {
                var target = BuildTargetLocked();
                var currentSource = asksForTheMachine
                    ? ReachSource.OwnerEntered
                    : source != ReachSource.None
                        ? source
                        : target.IsValid ? ReachSource.OwnerEntered : ReachSource.None;
                return ReachResolution.Build(Machine, target, currentSource, linux, KeepsLocked(target), fleetHasNoConnection);
            }
        }
    }

    /// <summary>**Security Rule 3**: whether a successful operation may persist <paramref name="target"/> into
    /// <see cref="KeptConnections"/> (never for a non-<c>root</c> user from the hub's record, even re-entered
    /// unchanged).</summary>
    public bool Keeps(InstallTarget target)
    {
        ArgumentNullException.ThrowIfNull(target);
        lock (gate) return KeepsLocked(target);
    }

    /// <summary>**Owner typed in the port field** (the Mac's <c>MachineChecksModel.typed(port:)</c>): marks the port as
    /// owner-typed, except that re-entering <c>recordPort</c> unchanged still never counts as owner-given.</summary>
    public void TypedPort(string value)
    {
        lock (gate)
        {
            typedPort = true;
            port = value ?? "";
            loginNeeded = LoginPromptKind.None;
            if (asksForTheMachine || !settled) source = ReachSource.OwnerEntered;
            connectionVersion++;
        }
        Notify();
    }

    /// <summary>**"Use a different connection"** (the Mac's <c>MachineChecksModel.askForTheConnection</c>): opens the
    /// fields. At a port that the owner did not give other than 22 (<see cref="AsksForItsPort"/>), the port field opens
    /// empty (placeholder 22) and clears <c>recordPort</c> so any non-22 port typed into it must be typed from scratch
    /// by the owner and never copied from the hub's value.</summary>
    public void AskForTheConnection()
    {
        lock (gate)
        {
            if (ServerOps.AsksForItsPort(BuildTargetLocked()))
            {
                port = "";
                recordPort = null;
                typedPort = false;
            }
            asksForTheMachine = true;
            loginNeeded = LoginPromptKind.None;
            connectionVersion++;
        }
        Notify();
    }

    /// <summary>**Updates the model from what the hub reports about reaching this server** (the Mac's
    /// <c>MachineChecksModel.fleetSays</c>). Moves a kept public IP to the server's private address via
    /// <see cref="MachineReach.Reaching"/> (without promoting its port to owner-given on the new address), and fills
    /// the connection from the fleet's record once if no kept or owner connection is already settled.</summary>
    public void FleetSays(MachineReach? reach, string? address = null)
    {
        lock (gate)
        {
            if (!asksForTheMachine)
            {
                var current = BuildTargetLocked();
                var moved = new MachineReach(reach?.Address ?? address).Reaching(current);
                if (!string.Equals(moved.Host, current.Host, StringComparison.Ordinal))
                {
                    host = moved.Host;
                    typedPort = false;
                    if (!moved.Remote.PortIsOwners) recordPort = port.Trim();
                    connectionVersion++;
                }
            }
            if (reach is not null)
            {
                fleetReach = reach;
                fleetHasNoConnection = reach.OnRecord is null;
                if (!settled && !asksForTheMachine && source != ReachSource.OwnerEntered && reach.OnRecord is { } known)
                {
                    settled = true;
                    host = known.Address;
                    user = known.User;
                    port = known.Port.ToString(CultureInfo.InvariantCulture);
                    portGivenFor = null;
                    typedPort = false;
                    recordPort = port;
                    recordUser = user;
                    source = ReachSource.FleetRecord;
                    connectionVersion++;
                }
            }
        }
        Notify();
    }

    /// <summary>Updates <see cref="Kind"/>, <see cref="Linux"/>, and the fleet's reach record directly from a
    /// <see cref="ServerEntry"/> and already-held readings (<see cref="ReachResolution.HeldRecord"/>).</summary>
    public void FleetSays(ServerEntry server, IReadOnlyList<MachineAccess>? machines = null,
                          Func<OwnServer?>? own = null, IReadOnlyList<MachineStatus>? readings = null)
    {
        ArgumentNullException.ThrowIfNull(server);
        UpdateServer(server, readings);
        FleetSays(ReachResolution.HeldRecord(server, machines, own), server.Address);
    }

    /// <summary>Updates <see cref="Kind"/> and <see cref="Linux"/> when a later reading settles the server's system
    /// (the Mac's <c>FleetStore.checksModel</c>), without altering any settled connection.</summary>
    public void UpdateServer(ServerEntry server, IReadOnlyList<MachineStatus>? readings = null)
    {
        ArgumentNullException.ThrowIfNull(server);
        var nextKind = ServerOps.CheckoutOf(server, readings);
        var nextLinux = ServerOps.ReportsLinux(server, readings);
        lock (gate)
        {
            kind = nextKind;
            linux = nextLinux;
        }
        Notify();
    }

    /// <summary>**"Use the fleet's connection"** (the Mac's <c>MachineChecksModel.useTheFleetsConnection</c>): reverts
    /// to the hub's record, wiping any earlier <c>portGivenFor</c> and restoring <c>recordPort</c> and
    /// <c>recordUser</c> so the hub's port and non-root user remain guarded.</summary>
    public void UseTheFleetsConnection()
    {
        lock (gate)
        {
            if (fleetReach?.OnRecord is not { } known) return;
            host = known.Address;
            user = known.User;
            port = known.Port.ToString(CultureInfo.InvariantCulture);
            portGivenFor = null;
            typedPort = false;
            recordPort = port;
            recordUser = user;
            asksForTheMachine = false;
            source = ReachSource.FleetRecord;
            loginNeeded = LoginPromptKind.None;
            connectionVersion++;
        }
        Notify();
    }

    /// <summary>**Whether a refused host key whose way out is typing the port is on record** (the Mac's
    /// <c>MachineChecksModel.portStepIsDue(vault:)</c>): true only when <see cref="AsksForItsPort"/> is true and
    /// <see cref="Failure"/>, <see cref="UpdateFailure"/>, or any vault stop in <paramref name="vaultStops"/> contains
    /// <see cref="ServerOps.TypeItsPort"/> for either this target's host or this server's name.</summary>
    public bool PortStepIsDue(IEnumerable<string>? vaultStops = null)
    {
        string byHost, byMachine;
        string? pageFailure, helperFailure;
        lock (gate)
        {
            var current = BuildTargetLocked();
            if (!ServerOps.AsksForItsPort(current)) return false;
            byHost = ServerOps.TypeItsPort(current.Host);
            byMachine = ServerOps.TypeItsPort(Machine);
            pageFailure = failure;
            helperFailure = updateFailure;
        }
        bool Matches(string? stop) =>
            stop is not null && (stop.Contains(byHost, StringComparison.Ordinal) ||
                                 stop.Contains(byMachine, StringComparison.Ordinal));
        if (Matches(pageFailure) || Matches(helperFailure)) return true;
        return vaultStops is not null && vaultStops.Any(Matches);
    }

    /// <summary>Routes an error message to <see cref="UpdateFailure"/> when an update is running, otherwise to
    /// <see cref="Failure"/> (the Mac's <c>MachineChecksModel.problem</c>).</summary>
    public void Problem(string says)
    {
        ArgumentNullException.ThrowIfNull(says);
        lock (gate) ProblemLocked(says);
        Notify();
    }

    // ------------------------------------------------------------ SSH operations

    /// <summary>Runs <see cref="InstallPlan.Check"/> (<c>verify --json</c>) over SSH and caches the resulting checklist.
    /// Returns false if busy, target is invalid, or the check failed.</summary>
    public Task<bool> CheckAsync(CancellationToken cancel = default)
    {
        if (!TryBegin(ServerOp.Checking.Instance, out var started)) return Task.FromResult(false);
        return RunPlanAsync((t, k) => InstallPlan.Check(t, k), started, cancel);
    }

    /// <summary>Runs <see cref="InstallPlan.Restart"/> (mark boot, reboot, wait for boot, verify) over SSH. Records
    /// <see cref="RestartedAt"/> only on success.</summary>
    public Task<bool> RestartAsync(CancellationToken cancel = default)
    {
        var op = new ServerOp.Restarting($"Restarting {Machine}…");
        if (!TryBegin(op, out var started)) return Task.FromResult(false);
        return RunPlanAsync((t, k) => InstallPlan.Restart(t, k), started, cancel);
    }

    /// <summary>Runs <see cref="InstallPlan.Update"/> (fetch, fast-forward onto config ref, restart agent service,
    /// verify) for <paramref name="agent"/> over SSH. Records <see cref="UpdatedAt"/> only on success, and routes any
    /// failure to <see cref="UpdateFailure"/> without overwriting <see cref="Failure"/>.</summary>
    public Task<bool> UpdateAsync(string agent, string? label = null, CancellationToken cancel = default)
    {
        if (string.IsNullOrEmpty(agent) || !ServerNames.IsServer(agent)) return Task.FromResult(false);
        var who = label ?? AgentBook.Capitalized(agent);
        var op = new ServerOp.Updating(agent, $"Updating Founderizer on {who}'s server…");
        if (!TryBegin(op, out var started)) return Task.FromResult(false);
        return RunPlanAsync((t, k) => InstallPlan.Update(t, k, agent, who), started, cancel);
    }

    /// <summary>Enrolls this PC's own SSH public key onto the server once using <see cref="PasswordOnce.RunAsync"/>,
    /// enforcing the same host-key security guard (<see cref="ServerOps.HostKeyRuleFor"/>) on every SSH call. Always
    /// clears <paramref name="password"/> before returning, on every exit path including validation errors,
    /// exceptions, and cancellation.</summary>
    public async Task<bool> EnrollWithPasswordAsync(char[] password, string appPublicLine, CancellationToken cancel = default)
    {
        var run = 0;
        try
        {
            ArgumentNullException.ThrowIfNull(password);
            ArgumentException.ThrowIfNullOrEmpty(appPublicLine);
            var priorLogin = LoginNeeded;
            var need = priorLogin == LoginPromptKind.SudoPassword ? ServerCheck.PasswordNeed.Sudo : ServerCheck.PasswordNeed.Ssh;
            if (!TryBegin(ServerOp.Checking.Instance, out var started)) return false;
            run = started.Run;
            Notify();
            var rule = ServerOps.HostKeyRuleFor(started.Target, started.Linux);
            var guarded = new GuardedRemote(remote, rule);
            var outcome = await PasswordOnce.RunAsync(guarded, started.Target, need, password, appPublicLine, cancel).ConfigureAwait(false);
            return ApplyEnrollmentOutcome(outcome, guarded, started.Target, sudoGiven: need == ServerCheck.PasswordNeed.Sudo,
                                          fallbackLogin: priorLogin == LoginPromptKind.None ? LoginPromptKind.PasswordOrKey : priorLogin);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (ArgumentException)
        {
            throw;
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            if (run != 0) lock (gate) ProblemLocked(e.Message);
            return false;
        }
        finally
        {
            if (password is not null) Array.Clear(password);
            if (run != 0)
            {
                lock (gate) ops.End(run, ok: false, at: Now());
                Notify();
            }
        }
    }

    /// <summary>Enrolls this PC's own SSH public key onto the server once using the owner's chosen key file via
    /// <see cref="PasswordOnce.KeyAsync"/>, enforcing the same host-key security guard
    /// (<see cref="ServerOps.HostKeyRuleFor"/>) on every SSH call. Always clears the key bytes, passphrase, and
    /// <paramref name="sudoPassword"/> before returning, on every exit path including validation errors, exceptions,
    /// and cancellation.</summary>
    public async Task<bool> EnrollWithKeyAsync(RemoteLogin.KeyOnce key, char[]? sudoPassword, string appPublicLine,
                                               CancellationToken cancel = default)
    {
        var run = 0;
        try
        {
            ArgumentNullException.ThrowIfNull(key);
            ArgumentException.ThrowIfNullOrEmpty(appPublicLine);
            var priorLogin = LoginNeeded;
            if (!TryBegin(ServerOp.Checking.Instance, out var started)) return false;
            run = started.Run;
            Notify();
            var rule = ServerOps.HostKeyRuleFor(started.Target, started.Linux);
            var guarded = new GuardedRemote(remote, rule);
            var outcome = await PasswordOnce.KeyAsync(guarded, started.Target, key, sudoPassword, appPublicLine, cancel).ConfigureAwait(false);
            return ApplyEnrollmentOutcome(outcome, guarded, started.Target, sudoGiven: sudoPassword is { Length: > 0 },
                                          fallbackLogin: priorLogin == LoginPromptKind.None ? LoginPromptKind.KeysOnly : priorLogin);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (ArgumentException)
        {
            throw;
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            if (run != 0) lock (gate) ProblemLocked(e.Message);
            return false;
        }
        finally
        {
            if (key is not null) ClearKey(key, sudoPassword);
            else if (sudoPassword is not null) Array.Clear(sudoPassword);
            if (run != 0)
            {
                lock (gate) ops.End(run, ok: false, at: Now());
                Notify();
            }
        }
    }

    private async Task<bool> RunPlanAsync(Func<InstallTarget, MachineCheckout, InstallPlan> makePlan,
                                          RunSnapshot started, CancellationToken cancel)
    {
        var ok = false;
        var stepOrder = 0;
        try
        {
            Notify();
            var plan = makePlan(started.Target, started.Kind);
            var rule = ServerOps.HostKeyRuleFor(started.Target, started.Linux);
            var guarded = new GuardedRemote(remote, rule);
            var installer = new Installer(plan, authKey: null, sudoPassword: null, claim: null, readHub: null,
                                          clock: clock, firstRun: false, policy: policy);
            try
            {
                var answer = await installer.RunAsync(guarded, progress =>
                {
                    if (progress.State != ProgressState.Running) return;
                    var nextOrder = Interlocked.Increment(ref stepOrder);
                    var updated = false;
                    lock (gate) updated = ops.Step(progress.Says, started.Run, nextOrder);
                    if (updated) Notify();
                }, cancel).ConfigureAwait(false);

                ok = true;
                lock (gate)
                {
                    checks = answer;
                    lookedNow = true;
                    loginNeeded = LoginPromptKind.None;
                    if (connectionVersion == started.ConnectionVersion)
                    {
                        asksForTheMachine = false;
                        settled = true;
                        portGivenFor = started.Target.PortGivenFor;
                        typedPort = false;
                        if (started.Target.Remote.PortIsOwners) recordPort = null;
                        if (started.MayKeep) source = ReachSource.Kept;
                        else if (source == ReachSource.None) source = ReachSource.OwnerEntered;
                    }
                }
                checksStore?.Save(answer, Machine, Hub);
                if (started.MayKeep) keptConnections?.Remember(started.Target, Machine, Hub);
                return true;
            }
            catch (InstallError error)
            {
                var (says, prompt) = FormatFailure(error, started.Target, guarded.LastFailure, guarded.LastLoginWays,
                                                   guarded.LastSudoPasswordRequired);
                lock (gate)
                {
                    loginNeeded = prompt;
                    ProblemLocked(says);
                }
                return false;
            }
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            lock (gate) ProblemLocked(e.Message);
            return false;
        }
        finally
        {
            lock (gate) ops.End(started.Run, ok, at: Now());
            Notify();
        }
    }

    private bool ApplyEnrollmentOutcome(PasswordOnce.Outcome outcome, GuardedRemote guarded, InstallTarget target,
                                        bool sudoGiven, LoginPromptKind fallbackLogin)
    {
        switch (outcome)
        {
            case PasswordOnce.Outcome.Ready ready:
                if (ready.KeepsPassword)
                {
                    // Check/Restart/Update run with sudo -n and never retain passwords; stop here instead of looping.
                    lock (gate)
                    {
                        loginNeeded = LoginPromptKind.None;
                        ProblemLocked(ServerOps.SudoRequiresPassword(target.User, target.Host));
                    }
                    return false;
                }
                lock (gate)
                {
                    loginNeeded = LoginPromptKind.None;
                    failure = null;
                }
                return true;
            case PasswordOnce.Outcome.Refused refused:
                lock (gate)
                {
                    if (guarded.LastFailure is RemoteFailure.HostKeyUnknown or RemoteFailure.HostKeyChanged)
                    {
                        loginNeeded = LoginPromptKind.None;
                        ProblemLocked(FormatHostKeyFailure(target, guarded.LastFailure.Value));
                    }
                    else if (guarded.LastFailure == RemoteFailure.LoginNotOffered)
                    {
                        loginNeeded = LoginPromptKind.KeysOnly;
                        ProblemLocked(ServerCheck.KeysOnly(target.Host));
                    }
                    else if (guarded.LastFailure == RemoteFailure.LoginRefused)
                    {
                        loginNeeded = fallbackLogin;
                        ProblemLocked(refused.Says);
                    }
                    else if (guarded.LastFailure is { } unreached)
                    {
                        loginNeeded = LoginPromptKind.None;
                        ProblemLocked(ServerCheck.Failed(target.Host, target.Port, target.User, unreached,
                                                         new RemoteLogin.AppKey(), firstRun: false, policy));
                    }
                    else if (string.Equals(refused.Says, PasswordOnce.SudoRefused(target.Host), StringComparison.Ordinal))
                    {
                        loginNeeded = LoginPromptKind.SudoPassword;
                        ProblemLocked(refused.Says);
                    }
                    else if (!sudoGiven && target.User != "root" &&
                             string.Equals(refused.Says, ServerCheck.NotRoot(target.User), StringComparison.Ordinal))
                    {
                        loginNeeded = LoginPromptKind.SudoPassword;
                        ProblemLocked(InstallError.NeedsPassword(ServerCheck.PasswordNeed.Sudo).Description);
                    }
                    else
                    {
                        ProblemLocked(refused.Says);
                    }
                }
                return false;
            default:
                return false;
        }
    }

    private (string Says, LoginPromptKind Prompt) FormatFailure(
        InstallError error,
        InstallTarget target,
        RemoteFailure? remoteFailure,
        IReadOnlyList<string>? loginWays,
        bool sudoPasswordRequired)
    {
        if (error.Kind == InstallErrorKind.TimedOut)
            return (error.Description, LoginPromptKind.None);

        var way = error.Failure ?? (error.Kind == InstallErrorKind.NoChecklist ? remoteFailure : null);
        if (way is RemoteFailure.HostKeyUnknown or RemoteFailure.HostKeyChanged)
            return (FormatHostKeyFailure(target, way.Value), LoginPromptKind.None);

        if (way == RemoteFailure.LoginRefused)
        {
            var prompt = ServerCheck.TakesPassword(loginWays) ? LoginPromptKind.PasswordOrKey : LoginPromptKind.KeysOnly;
            var says = prompt == LoginPromptKind.KeysOnly
                ? ServerCheck.KeysOnly(target.Host)
                : ServerCheck.KeyRefused(target.Host);
            return (says, prompt);
        }

        if (way == RemoteFailure.LoginNotOffered)
            return (ServerCheck.KeysOnly(target.Host), LoginPromptKind.KeysOnly);

        if (way == RemoteFailure.TimedOut)
            return (InstallError.TimedOut("Check the server").Description, LoginPromptKind.None);

        if (way is { } unreached)
        {
            var says = ServerCheck.Failed(target.Host, target.Port, target.User, unreached,
                                          new RemoteLogin.AppKey(), firstRun: false, policy);
            return (says, LoginPromptKind.None);
        }

        if (target.BecomeRoot &&
            ((error.Kind is InstallErrorKind.NoChecklist or InstallErrorKind.Step && sudoPasswordRequired) ||
             (error.Says is not null && error.Says.Contains("sudo: a password is required", StringComparison.OrdinalIgnoreCase))))
        {
            return (InstallError.NeedsPassword(ServerCheck.PasswordNeed.Sudo).Description, LoginPromptKind.SudoPassword);
        }

        return (error.Description, LoginPromptKind.None);
    }

    private static string FormatHostKeyFailure(InstallTarget target, RemoteFailure failure)
    {
        if (ServerOps.AsksForItsPort(target)) return ServerOps.TypeItsPort(target.Host);
        return failure == RemoteFailure.HostKeyChanged
            ? ServerCheck.HostKeyChanged(target.Host, firstRun: false)
            : ServerCheck.HostKeyUnknown(target.Host, firstRun: false);
    }

    private readonly record struct RunSnapshot(
        int Run,
        InstallTarget Target,
        MachineCheckout Kind,
        bool Linux,
        bool MayKeep,
        long ConnectionVersion);

    private bool TryBegin(ServerOp operation, out RunSnapshot snapshot)
    {
        var notifyInvalid = false;
        lock (gate)
        {
            snapshot = default;
            var target = BuildTargetLocked();
            if (ops.Busy) return false;
            if (!target.IsValid)
            {
                failure = target.Problem;
                notifyInvalid = true;
            }
            else if (ops.Begin(operation) is { } started)
            {
                snapshot = new RunSnapshot(started, target, kind, linux, KeepsLocked(target), connectionVersion);
                if (operation is ServerOp.Updating) updateFailure = null;
                else failure = null;
                loginNeeded = LoginPromptKind.None;
                return true;
            }
        }
        if (notifyInvalid) Notify();
        return false;
    }

    private InstallTarget BuildTargetLocked()
    {
        var trimmedHost = host.Trim();
        var trimmedUser = user.Trim();
        var field = port.Trim();
        var portNumber = field.Length == 0
            ? 22
            : ServerCheck.WholeNumber(field, out var parsed) ? parsed : 0;
        string? ownerPortHost;
        if ((asksForTheMachine || !settled) && typedPort)
        {
            ownerPortHost = field.Length > 0 && !ServerOps.SamePort(field, recordPort) && trimmedHost.Length > 0
                ? trimmedHost
                : portGivenFor;
        }
        else
        {
            ownerPortHost = portGivenFor;
        }
        return new InstallTarget(trimmedHost, trimmedUser, portNumber, BecomeRoot: trimmedUser != "root")
        {
            PortGivenFor = ownerPortHost,
        };
    }

    private bool KeepsLocked(InstallTarget target) => ServerOps.Keeps(target, recordUser);

    private void ProblemLocked(string says)
    {
        if (ops.Current is ServerOp.Updating) updateFailure = says;
        else failure = says;
    }

    private double Now() => clock.Now.ToUnixTimeMilliseconds() / 1000.0;

    private void Notify() => Changed?.Invoke(this, EventArgs.Empty);

    private static void ClearKey(RemoteLogin.KeyOnce key, char[]? sudoPassword)
    {
        if (key.KeyFile is not null) CryptographicOperations.ZeroMemory(key.KeyFile);
        if (key.Passphrase is not null) Array.Clear(key.Passphrase);
        if (sudoPassword is not null) Array.Clear(sudoPassword);
    }

    /// <summary>Wraps <see cref="IRemote"/> for a single server page operation so that every call (whether from
    /// <see cref="Installer"/> or <see cref="PasswordOnce"/>) enforces <paramref name="hostKeyRule"/> and records the
    /// exact <see cref="RemoteFailure"/> and <see cref="RemoteResult.LoginWays"/> of the last call.</summary>
    private sealed class GuardedRemote(IRemote inner, HostKeyRule hostKeyRule) : IRemote
    {
        private readonly object lockObject = new();
        private RemoteFailure? lastFailure;
        private IReadOnlyList<string>? lastLoginWays;
        private bool lastSudoPasswordRequired;

        public RemoteFailure? LastFailure { get { lock (lockObject) return lastFailure; } }
        public IReadOnlyList<string>? LastLoginWays { get { lock (lockObject) return lastLoginWays; } }
        public bool LastSudoPasswordRequired { get { lock (lockObject) return lastSudoPasswordRequired; } }

        public async Task<RemoteResult> RunAsync(RemoteCall call, Action<string>? line, CancellationToken cancel)
        {
            lock (lockObject)
            {
                lastFailure = null;
                lastLoginWays = null;
                lastSudoPasswordRequired = false;
            }
            try
            {
                var guarded = call with { HostKey = hostKeyRule };
                var result = await inner.RunAsync(guarded, line, cancel).ConfigureAwait(false);
                var sudoRequired = result.Failure is null && result.ExitStatus != 0 &&
                    (result.Errors.Contains("sudo: a password is required", StringComparison.OrdinalIgnoreCase) ||
                     result.Output.Contains("sudo: a password is required", StringComparison.OrdinalIgnoreCase));
                lock (lockObject)
                {
                    lastFailure = result.Failure;
                    lastLoginWays = result.LoginWays;
                    lastSudoPasswordRequired = sudoRequired;
                }
                return result;
            }
            finally
            {
                switch (call.Login)
                {
                    case RemoteLogin.PasswordOnce p when p.Password is not null:
                        Array.Clear(p.Password);
                        break;
                    case RemoteLogin.KeyOnce k:
                        if (k.KeyFile is not null) CryptographicOperations.ZeroMemory(k.KeyFile);
                        if (k.Passphrase is not null) Array.Clear(k.Passphrase);
                        break;
                }
            }
        }

        public ValueTask DisposeAsync() => default;
    }
}
