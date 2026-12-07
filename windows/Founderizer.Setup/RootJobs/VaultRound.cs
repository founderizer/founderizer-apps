using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;
using Founderizer.Remote;
using Founderizer.Setup.Install;

namespace Founderizer.Setup.RootJobs;

// The central vault, kept by the owner's PC by itself (windows-app-plan-v2.md, pieces L6 and U4b-1; the Mac's
// CentralVaultModel in CentralVaultSection.swift). Nothing here waits for a page or a button, and nothing of it is on a
// page: what a round did is a line of the rounds' log. Only this build's own programs run as root (rule 12).

/// <summary>What the PC's store of owner keys holds for a fleet (the Mac's <c>OwnerKeychain.Lookup</c>).</summary>
public enum OwnerKeyFound
{
    /// <summary>The key, which this PC can sign with now.</summary>
    Held,
    /// <summary>The store says that it holds no key for the fleet: the one state in which a new key may be made.</summary>
    None,
    /// <summary>A key is there, but the store could not give it now (a value that does not open, a TPM that is busy or
    /// not ready, any fault of the read). A later try can find it again, so nothing replaces it.</summary>
    NotNow,
    /// <summary>The store names a key that this PC can never use (the Mac's <c>otherMac</c>; on a PC a TPM key that the
    /// provider does not have). Only the owner's Set up replaces it.</summary>
    OtherPc,
}

/// <summary>One look of the store: the key when it is <see cref="OwnerKeyFound.Held"/>, and for the others Windows' code
/// (0 when none) and why, in words for a log, never a value.</summary>
public readonly record struct OwnerKeyLook(OwnerKeyFound Found, IOwnerKey? Key = null, int Code = 0, string Why = "");

/// <summary>**The owner key's store, as the vault's round uses it** (the window's <c>OwnerKeys</c>, U4: the TPM key, or the
/// software key where the TPM gives none). <see cref="Look"/> never makes a key. <see cref="Make"/> makes one only where
/// the store holds no value for the fleet, and throws otherwise. Each key that either gives is the round's: the round
/// disposes it (<see cref="IDisposable"/>) at its end.</summary>
public interface IOwnerKeyStore
{
    OwnerKeyLook Look(string fleet);
    IOwnerKey Make(string fleet);
}

/// <summary>**The PC's guard of a Mac server's pin, until root on that Mac signs its vault key** (the Mac's
/// <c>MacVaultPin</c>, VAULT.md limit 10). A Mac server's vault key is read in the agents' own SSH session, where a program
/// of that user can answer in the vault's place, and the hub's bound key is the only other word. So this PC keeps its own
/// record of the key that it last signed for each Mac server (<see cref="IMacVaultPins"/>). With a key in that record, it
/// signs that key only, and only when the read key and the hub's bound key are that key too: before the read when the hub
/// binds another key (<see cref="MayRead"/>, no SSH session), and after it when the read gives another key
/// (<see cref="Signs"/>). A server is covered when the hub's list or this PC's own Tailscale names it a Mac, or the record
/// holds a key for it, so the hub's word alone never takes the guard away. A Linux server by both words, with no record, is
/// not touched.</summary>
public sealed record MacVaultPin(bool Covered, string? Record)
{
    /// <summary><paramref name="kind"/>: the hub's word for the server; <paramref name="os"/>: this PC's Tailscale's.</summary>
    public static MacVaultPin Of(string? kind, IReadOnlySet<string> os, string? record) =>
        new(kind == "mac" || os.Contains("macOS") || record is not null, record);

    /// <summary>The trust step may read the server's key now: false when the record holds another key than the hub's bound
    /// key, and then no SSH session opens.</summary>
    public bool MayRead(string bound) => Record is null || Record == bound;

    /// <summary>The key that this PC signs after the read, or null for the stop: the read key must be the hub's bound key,
    /// and the record's key where the record holds one.</summary>
    public string? Signs(string found, string bound) => found == bound && (Record is null || Record == found) ? found : null;

    /// <summary>The record takes the key that this PC signed: for a server that the guard covers only.</summary>
    public bool Keeps => Covered;
}

/// <summary>**This PC's record of the key that it last signed for each Mac server** (the Mac's <c>MacVaultPins</c>), by hub
/// address, fleet and machine. Public keys only.</summary>
public interface IMacVaultPins
{
    /// <summary>The record's key for one server, or null. A record that does not read throws
    /// (<see cref="InvalidDataException"/>): a damaged record is not "no record", which would let any key in.</summary>
    string? Record(Uri hub, string fleet, string machine);

    /// <summary>The record takes the key that this PC signs for a covered server, before the pin leaves the PC. It throws
    /// when the record does not read or did not keep the key, and then no pin goes.</summary>
    void Signed(string recipient, string machine, Uri hub, string fleet);
}

/// <summary>The file form of <see cref="MacVaultPinsFile"/>.</summary>
[JsonSourceGenerationOptions(GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(Dictionary<string, Dictionary<string, string>>))]
internal sealed partial class MacPinsJson : JsonSerializerContext;

/// <summary>The record in one JSON file of the first run's folder, <c>{"&lt;hub&gt;|&lt;fleet&gt;": {"&lt;machine&gt;":
/// "age1…"}}</c>, the Mac's names, written whole. A value that is not a vault key is no record. A file that is there and
/// does not read throws, at a read and at a write.</summary>
public sealed class MacVaultPinsFile(string path) : IMacVaultPins
{
    public const string FileName = "mac-vault-pins.json";
    public const int LargestFile = 1024 * 1024;
    private static readonly object Gate = new();

    public string? Record(Uri hub, string fleet, string machine)
    {
        lock (Gate)
            return Read().TryGetValue(Name(hub, fleet), out var fleets) && fleets.TryGetValue(machine, out var key) && AgeRecipient.IsValid(key)
                ? key : null;
    }

    public void Signed(string recipient, string machine, Uri hub, string fleet)
    {
        if (!AgeRecipient.IsValid(recipient)) throw new ArgumentException("not a vault key", nameof(recipient));
        lock (Gate)
        {
            var all = Read();
            if (!all.TryGetValue(Name(hub, fleet), out var fleets)) all[Name(hub, fleet)] = fleets = new(StringComparer.Ordinal);
            if (fleets.GetValueOrDefault(machine) == recipient) return;
            fleets[machine] = recipient;
            RecordFiles.Write(path, JsonSerializer.SerializeToUtf8Bytes(all, MacPinsJson.Default.DictionaryStringDictionaryStringString));
            if (Read().GetValueOrDefault(Name(hub, fleet))?.GetValueOrDefault(machine) != recipient)
                throw new InvalidDataException("the record of Mac servers did not keep the key");
        }
    }

    private static string Name(Uri hub, string fleet) => $"{hub.AbsoluteUri}|{fleet}";

    private Dictionary<string, Dictionary<string, string>> Read()
    {
        if (RecordFiles.ReadStrict(path, LargestFile) is not { } bytes) return new(StringComparer.Ordinal);
        try
        {
            var read = JsonSerializer.Deserialize(bytes, MacPinsJson.Default.DictionaryStringDictionaryStringString)
                       ?? throw new InvalidDataException("the record of Mac servers is null");
            return new(read.Where(e => e.Value is not null)
                           .Select(e => KeyValuePair.Create(e.Key, new Dictionary<string, string>(e.Value.Where(m => m.Value is not null), StringComparer.Ordinal))),
                       StringComparer.Ordinal);
        }
        catch (JsonException e)
        {
            throw new InvalidDataException("the record of Mac servers does not read", e);
        }
    }
}

/// <summary>**The central vault, kept by this PC by itself, one round at a time** (owner feature <c>central_vault</c>; the
/// Mac's <c>CentralVaultModel</c>): it reads <c>GET /ui/vault</c> and does what <see cref="VaultPlan"/> decides. It installs
/// the central vault on the hub's own server over this PC's SSH connection with this PC's owner key, from root's own clone
/// at its one fixed place (<see cref="VaultInstall.RootKit"/>), and pins the key that the install printed there, so that
/// the hub's word is never the only word about it; it makes a recovery code, keeps it in this PC's secret box and nowhere
/// else, and sends its key, signed; it pins each server whose vault key it reads over SSH, at an address that this PC's own
/// Tailscale says is that server, and finds equal to the key the hub reports; when the vault runs another program than the
/// hub's release, it runs the install's root step again. With no step, it signs the pool statements that the hub's default
/// owes the vault (owner feature <c>pool_default</c>).
///
/// **Three rules of the Mac** (app/windows/README.md, "The root jobs"): the Mac server pin's guard comes before
/// <see cref="VaultPins.TrustAsync"/>, which signs inside it; an owner key is made only where the store says that none is
/// there, never after a read that failed (<see cref="OwnerKeyFound.NotNow"/> stops the step); the access key is not this
/// round's (the window takes it with <c>OwnerAccessKeeping.Kept</c>, which keeps a key on a read that failed).
///
/// **The tries** (<see cref="VaultTries"/>): a step that fails waits 10 minutes, at most 6 times in a row; then the plan
/// gives its row of the Secrets page (wave C) and the step waits for the owner's Retry, which this piece does not have. A
/// new generation of the hub clears the tries of the install, the recovery and the update; the tries of each server and
/// the time of each signature stay (the Mac's package 4). A new hub starts with nothing. Nothing of it is kept between two
/// starts of the app: a new start has six tries of each step again.
///
/// One object for the app's life (the window's <c>RootRounds</c>, piece U4b-2), and one round at a time: a call while a
/// round runs returns at once and does nothing.</summary>
public sealed class VaultRound : IVaultRound
{
    /// <summary>The most passes of a round, each one read and the step that it decides (the Mac's five), and then one last
    /// read: an install goes on to its recovery key and its servers in one round.</summary>
    public const int MostReads = 5;
    /// <summary>The time limit of the install and of the update (the Mac's 15 minutes: its <c>kit-clone</c> can make root's
    /// first clone).</summary>
    public static readonly TimeSpan InstallLimit = TimeSpan.FromSeconds(900);
    /// <summary>After an install, the hub reads the vault's status at most once a minute: three minutes of reads, every
    /// five seconds, for the key that the install printed.</summary>
    public const int HubReads = 36;
    public static readonly TimeSpan HubReadEvery = TimeSpan.FromSeconds(5);
    /// <summary>The files beside the rounds' log, in the first run's folder.</summary>
    public const string PinsFile = "vault-pins.json", ClockFile = "grant-clock.json";

    private readonly IOwnerKeyStore keys;
    private readonly ISecretBox box;
    private readonly string releaseKeys;
    private readonly ICentralVaultPins pins;
    private readonly IMacVaultPins macPins;
    private readonly IGrantClockRecord clock;
    private readonly Func<TimeSpan, CancellationToken, Task> pause;
    private int running;

    // What this object knows of the hub, as the Mac's model keeps it.
    private Uri? hub;
    private string? database;
    private VaultReading? reading;
    private VaultPlan plan = VaultPlan.None;
    private bool hubOnRecord;
    private bool otherOwner;
    private VaultTries? install, recovery, update;
    /// <summary>Since when (this PC's clock) the install or the update has had no connection to the hub's server, in this
    /// streak; null while it has one.</summary>
    private double? noRouteSince;

    /// <summary>How long an install or update with no connection to the hub's server counts no try (a new fleet's hub install
    /// runs on after the claim for up to half an hour, and the first run keeps its connection only at its end). After it the
    /// step counts its tries, as the Mac's, so a PC that never gets a route (a hub that a Mac installed, owned from a PC that
    /// keeps no connection to it) comes to its six tries and its row with Retry.</summary>
    public const double NoRouteGrace = 3600;
    private string? updateFor;
    private readonly Dictionary<string, VaultTries> servers = new(StringComparer.Ordinal);
    private readonly Dictionary<string, double> signedAt = new(StringComparer.Ordinal);
    private string? confirmedRecovery;
    private readonly Dictionary<string, string> confirmedPins = new(StringComparer.Ordinal);

    /// <summary>The round of the window: the owner keys' store (<c>new OwnerKeys(box)</c>), the secret box of the recovery
    /// code, this build's release keys (<c>ReleaseChannel.ShippedKeys</c>, one key on each line) and the first run's folder
    /// (<c>%LOCALAPPDATA%\Founderizer\setup</c>), which holds the pins (<see cref="PinsFile"/>), the record of Mac servers
    /// (<see cref="MacVaultPinsFile.FileName"/>) and the clock of the statements (<see cref="ClockFile"/>). The kept
    /// connections of that folder (<see cref="KeptConnections"/>) come in each round's context, as its <c>KeptOf</c>.</summary>
    public VaultRound(IOwnerKeyStore keys, ISecretBox box, string releaseKeys, string folder)
        : this(keys, box, releaseKeys, folder, null)
    {
    }

    /// <summary>The same round with its own wait between two reads after an install (<c>pause</c>): a test gives one that
    /// does not wait.</summary>
    internal VaultRound(IOwnerKeyStore keys, ISecretBox box, string releaseKeys, string folder,
                        Func<TimeSpan, CancellationToken, Task>? pause)
    {
        this.keys = keys;
        this.box = box;
        this.releaseKeys = releaseKeys;
        pins = new CentralVaultPinsFile(Path.Combine(folder, PinsFile));
        macPins = new MacVaultPinsFile(Path.Combine(folder, MacVaultPinsFile.FileName));
        clock = new GrantClockFile(Path.Combine(folder, ClockFile));
        this.pause = pause ?? ((wait, token) => Task.Delay(wait, token));
    }

    /// <summary>What the last reading decided (for a test and a later page).</summary>
    internal VaultPlan Plan => plan;
    internal IReadOnlyDictionary<string, VaultTries> ServerTries => servers;
    internal VaultTries? InstallTries => install;
    internal VaultTries? RecoveryTries => recovery;
    internal VaultTries? UpdateTries => update;

    // ------------------------------------------------------------------------------------------------- the round

    /// <summary>**One round**: read, decide, act, and again, at most <see cref="MostReads"/> passes of a read and its step,
    /// and then one last read. Each step leaves the
    /// facts changed, by its success or by its try, so the round ends. It ends at once when a read fails (a failed read
    /// keeps the last reading and decides nothing), when the hub or the generation changes (no try is counted), when the
    /// plan has no step (after the pool statements) or waits for the owner's Set up. A step that fails counts its own try
    /// and the round goes on to the next read. It throws only on a cancel.</summary>
    public async Task<VaultRoundResult> RunAsync(VaultRoundContext context, CancellationToken cancel)
    {
        if (Interlocked.Exchange(ref running, 1) == 1) return VaultRoundResult.Unknown;
        var round = new Round(this, context, cancel);
        try
        {
            if (hub != context.Hub) Forget(context.Hub);
            for (var read = 0; read < MostReads; read++)
            {
                cancel.ThrowIfCancellationRequested();
                if (!await ReadAsync(round).ConfigureAwait(false)) return round.Result();
                var step = plan.Step;
                if (step.Equals(VaultStep.Install)) await InstallOwnAsync(round).ConfigureAwait(false);
                else if (step.Equals(VaultStep.Recover)) await RecoverAsync(round).ConfigureAwait(false);
                else if (step.Equals(VaultStep.Update)) await UpdateOwnAsync(round).ConfigureAwait(false);
                else if (step is VaultStep.Trust trust)
                {
                    foreach (var machine in trust.Machines)
                    {
                        if (round.Moved) break;
                        await TrustAsync(round, machine).ConfigureAwait(false);
                    }
                }
                else
                {
                    if (step.Equals(VaultStep.Nothing)) await PoolsAsync(round).ConfigureAwait(false);
                    return round.Result();
                }
                if (round.Moved) return round.Result();
            }
            await ReadAsync(round).ConfigureAwait(false);
            return round.Result();
        }
        finally
        {
            round.Dispose();
            Volatile.Write(ref running, 0);
        }
    }

    /// <summary>Another hub: everything starts clean, as the Mac's model of another hub address.</summary>
    private void Forget(Uri next)
    {
        hub = next;
        database = null;
        reading = null;
        plan = VaultPlan.None;
        hubOnRecord = otherOwner = false;
        install = recovery = update = null;
        updateFor = null;
        servers.Clear();
        signedAt.Clear();
        confirmedRecovery = null;
        confirmedPins.Clear();
    }

    /// <summary>**One reading and the plan it gives.** A read that fails, or of another generation, keeps the last reading
    /// and decides nothing (false). A new generation starts the tries of the install, the recovery and the update again.</summary>
    private async Task<bool> ReadAsync(Round round)
    {
        if (round.Moved) return false;
        VaultReading? fresh;
        try
        {
            // null is an answer here: a hub without the vault (404). A failed read is not.
            fresh = await VaultRoutes.ReadingAsync(round.Calls, round.Cancel).ConfigureAwait(false);
        }
        catch (Exception e) when (round.Fails(e))
        {
            round.Log("the read of the central vault failed: " + Words(e));
            return false;
        }
        if (round.Moved) return false;
        round.Served = fresh is not null;
        if (database != round.Generation)
        {
            // Another generation starts clean. Each server's tries and the time of each signature stay: a hub that changes
            // its generation at each reading gets one SSH session for each wait, not one each minute.
            install = recovery = update = null;
            updateFor = null;
            otherOwner = false;
            confirmedRecovery = null;
            confirmedPins.Clear();
        }
        if (fresh?.Program != updateFor) update = null;       // the tries were for another release's program
        database = round.Generation;
        reading = fresh;
        if (fresh is { Central: null }) hubOnRecord = await HubOnRecordAsync(round, fresh).ConfigureAwait(false);
        VaultFacts facts;
        try
        {
            facts = Facts(round);
        }
        catch (Exception e) when (e is InvalidDataException or IOException or UnauthorizedAccessException)
        {
            // A pins file that does not read is not "no pin": nothing is decided until it reads again.
            round.Log("the central vault's pins do not read: " + Words(e));
            plan = VaultPlan.None;
            return false;
        }
        plan = VaultPlan.Of(fresh, facts);
        return true;
    }

    /// <summary>**Whether the install has a way to the hub's own server**: a connection that this PC keeps, or a whole
    /// record of the fleet (the Mac's <c>hubOnRecord</c>, without the root route of the Mac). A record of a user who is not
    /// root is a way here, as on the Mac: the install's step then stops with the words of no connection, which count no try
    /// for <see cref="NoRouteGrace"/> of a streak and then count, as on the Mac. A hub that does not name its own server gets
    /// no install from this PC.</summary>
    private async Task<bool> HubOnRecordAsync(Round round, VaultReading fresh)
    {
        if (fresh.Hub is not { } own) return false;
        var entry = await round.EntryAsync(own.Machine).ConfigureAwait(false);
        return round.KeptOf(entry) is not null || Reach(own).OnRecord is not null;
    }

    private static MachineReach Reach(VaultHub own) =>
        new(own.Address, own.User, own.Port is { } port && port is >= int.MinValue and <= int.MaxValue ? (int)port : null);

    private VaultFacts Facts(Round round)
    {
        var fleet = reading?.FleetId;
        var look = fleet is null ? new OwnerKeyLook(OwnerKeyFound.None) : round.Look(fleet);
        return new VaultFacts
        {
            KeyHeld = look.Found is OwnerKeyFound.Held or OwnerKeyFound.NotNow,
            KeyOtherPc = look.Found == OwnerKeyFound.OtherPc,
            Pin = fleet is null ? null : pins.Recipient(round.Hub, fleet),
            HubOnRecord = hubOnRecord,
            OtherOwner = otherOwner,
            ConfirmedRecovery = confirmedRecovery,
            ConfirmedPins = new Dictionary<string, string>(confirmedPins, StringComparer.Ordinal),
            SignedAt = new Dictionary<string, double>(signedAt, StringComparer.Ordinal),
            Install = install,
            Recovery = recovery,
            Servers = new Dictionary<string, VaultTries>(servers, StringComparer.Ordinal),
            Update = update,
            Now = round.Now(),
        };
    }

    // ------------------------------------------------------------------------------------------------- the steps

    private enum Outcome { Done, Stopped, OtherOwner, WaitsForSetUp, Moved, NoConnection }

    /// <summary>The app's own install, and its try.</summary>
    private async Task InstallOwnAsync(Round round)
    {
        var (outcome, says) = await InstalledAsync(round, own: true, release: null).ConfigureAwait(false);
        switch (outcome)
        {
            case Outcome.Done:
                install = null;
                otherOwner = false;
                round.Log("the central vault is installed, and its key is pinned");
                break;
            case Outcome.Stopped:
                install = VaultTries.Failed(install, round.Now(), says);
                round.Log("the central vault's install stopped: " + says);
                break;
            case Outcome.OtherOwner:
                otherOwner = true;
                round.Log("the central vault on the hub's server holds another owner key: it waits for the owner's Set up");
                break;
            case Outcome.WaitsForSetUp:
                round.Log("this PC holds an owner key that it cannot use: the install waits for the owner's Set up");
                break;
            case Outcome.NoConnection:
                if (NoRouteCounts(round, "install", says)) install = VaultTries.Failed(install, round.Now(), says);
                return;
        }
        noRouteSince = null;
    }

    /// <summary>**An install or update with no connection to the hub's server**: in the first <see cref="NoRouteGrace"/> of a
    /// streak it waits and counts no try, with one line of the log for the streak (a new fleet's vault does not spend its six
    /// tries while its hub's install still runs); after it, it counts its try as the Mac's, with a line each time.</summary>
    private bool NoRouteCounts(Round round, string step, string says)
    {
        var now = round.Now();
        if (noRouteSince is not { } since)
        {
            noRouteSince = now;
            round.Log($"the central vault's {step} waits for a connection to the hub's server: {says}");
            return false;
        }
        if (now - since < NoRouteGrace) return false;
        round.Log($"the central vault's {step} stopped: {says}");
        return true;
    }

    /// <summary>**The vault's update**, when it runs another program than the hub's release: the app's own install again
    /// (<c>--keep-owner</c>), done only once the hub reads the vault with the release's program. Its tries are for that one
    /// program: the next release's starts them again.</summary>
    private async Task UpdateOwnAsync(Round round)
    {
        if (reading?.Program is not { } program) return;
        var (outcome, says) = await InstalledAsync(round, own: true, release: program).ConfigureAwait(false);
        switch (outcome)
        {
            case Outcome.WaitsForSetUp:
            case Outcome.Moved:
                return;
            case Outcome.NoConnection:
                if (NoRouteCounts(round, "update", says))
                {
                    update = VaultTries.Failed(updateFor == program ? update : null, round.Now(), says);
                    updateFor = program;
                }
                return;
            case Outcome.Done:
                update = null;
                noRouteSince = null;
                round.Log("the central vault runs the program of the hub's release");
                break;
            case Outcome.Stopped:
                update = VaultTries.Failed(updateFor == program ? update : null, round.Now(), says);
                round.Log("the central vault's update stopped: " + says);
                break;
            case Outcome.OtherOwner:
                update = VaultTries.Failed(updateFor == program ? update : null, round.Now(), VaultPlan.OtherOwner);
                round.Log("the central vault's update stopped: " + VaultPlan.OtherOwner);
                break;
        }
        updateFor = program;
    }

    /// <summary>**The install on the hub's own server**, from root's own clone there, the pin of the key that it printed,
    /// and the hub's reading of that same key. It runs only on the node that this PC's own Tailscale names as both the
    /// connection's host and the hub's address (<see cref="VaultInstall.HubMachineStop"/>). <paramref name="own"/>: the app's
    /// own install, which leaves a vault that another computer's key holds as it is. <paramref name="release"/>: the update
    /// to that program, which is done only when the hub reads the vault running it.</summary>
    private async Task<(Outcome, string)> InstalledAsync(Round round, bool own, string? release)
    {
        try
        {
            if (round.Moved) throw new Stop(VaultRoundWords.NoStatus);
            var fresh = await VaultRoutes.ReadingAsync(round.Calls, round.Cancel).ConfigureAwait(false)
                        ?? throw new Stop(VaultRoundWords.NoVault);
            var fleet = fresh.FleetId ?? throw new Stop(VaultRoundWords.NoFleet);
            if (fresh.Hub is not { } server) throw new Stop(VaultRoundWords.NoStatus);
            var machine = server.Machine;
            // The key that this run prints is the pin: only from the node that this PC's own Tailscale names as the hub's.
            // The route comes first, so a round with none opens no owner key (a key in the TPM at each wake).
            var target = await HubTargetAsync(round, server).ConfigureAwait(false);
            // A new owner key only where the store says that none is there: a read that fails now stops here and keeps the
            // key, so no passing fault gives the hub a new identity (the Mac's OwnerKeychain.lookup, 09edee16b).
            var look = round.Look(fleet);
            IOwnerKey key;
            switch (look.Found)
            {
                case OwnerKeyFound.Held:
                    key = look.Key!;
                    break;
                case OwnerKeyFound.None:
                    key = round.Make(fleet);
                    break;
                case OwnerKeyFound.OtherPc:
                    return (Outcome.WaitsForSetUp, "");          // only the owner's Set up replaces it
                default:
                    throw new Stop(VaultRoundWords.KeyNotNow(look.Code));
            }
            var program = VaultInstall.Program(key.PublicKey, keepOwner: own, releaseKeys) ?? throw new Stop(VaultRoundWords.NoProgram);
            // No cancel of the round cuts `hubsetup.py central-vault` in the middle (the Mac's vault model never cancels its
            // SSH runs; the server's CENTRAL_LOCK keeps two runs apart). Only the app's end does: SSH runs in this process,
            // where the Mac's ssh child goes on after Quit, and the next start runs the install again under that lock. A
            // round that moved meanwhile pins nothing and counts no try: the next round reads again.
            var answer = await RootCall.AnswerAsync(round.Remote, target, program, InstallLimit, Runs.Root, CancellationToken.None).ConfigureAwait(false);
            if (round.Moved) return (Outcome.Moved, "");
            string recipient;
            switch (VaultInstall.Installed(answer.Output))
            {
                case VaultInstalled.Ready ready:
                    if (ready.Fleet != fleet) throw new Stop(VaultRoundWords.OtherFleet(machine, ready.Fleet, fleet));
                    recipient = ready.Recipient;
                    break;
                case VaultInstalled.OtherOwner:
                    return (Outcome.OtherOwner, "");
                case VaultInstalled.Refused refused:
                    throw new Stop(VaultRoundWords.InstallStopped(machine, refused.Says));
                default:
                    throw new Stop(VaultRoundWords.Unread(answer.Failure, machine, VaultRoundWords.InstallAnswer));
            }
            // The pin, only where the rule lets it: an update, and the app's own install, never move a pin that this PC
            // holds. Nothing is sealed to the vault before the hub names that same key.
            if (pins.Pin(recipient, round.Hub, fleet, setUp: !own) is { } refusal) throw new Stop(refusal);
            for (var read = 0; read < HubReads; read++)
            {
                if (round.Moved) return (Outcome.Moved, "");
                VaultReading? after = null;
                try { after = await VaultRoutes.ReadingAsync(round.Calls, round.Cancel).ConfigureAwait(false); }
                catch (Exception e) when (round.Fails(e)) { }
                if (after?.Central is { Ok: true } central && central.Recipient == recipient && (release is null || central.Source == release))
                    return (Outcome.Done, "");
                await pause(HubReadEvery, round.Cancel).ConfigureAwait(false);
            }
            throw new Stop(release is null ? VaultRoundWords.KeyNotRead(machine) : VaultRoundWords.ProgramNotRead(machine));
        }
        catch (Exception e) when (e is Stop || round.Fails(e))
        {
            // A step of another generation, or one that the hub refused for that, is no failure of the step: no try counts.
            return round.Moved || e is HubException { IsGenerationChanged: true } ? (Outcome.Moved, "")
                 : e is NoRoute ? (Outcome.NoConnection, Words(e))
                 : (Outcome.Stopped, Words(e));
        }
    }

    /// <summary>**How this PC reaches the hub's own server as root** (the Mac's <c>hubTarget</c> without its root route): the
    /// connection that this PC keeps, else the fleet's record of root, and only where this PC's own Tailscale names the
    /// connection's host and the host of the hub's address as one node.</summary>
    private static async Task<InstallTarget> HubTargetAsync(Round round, VaultHub server)
    {
        var entry = await round.EntryAsync(server.Machine).ConfigureAwait(false);
        InstallTarget target;
        try
        {
            target = await round.Servers.ConnectionAsync(entry, round.KeptOf(entry)).ConfigureAwait(false);
        }
        catch (RootUnreached unreached)
        {
            if (unreached.Message == RootUnreached.NoConnection().Message) throw new NoRoute(VaultPins.NoConnection(server.Machine));
            throw new Stop(VaultRoundWords.NoStatus);
        }
        if (VaultInstall.HubMachineStop(target.Host, round.Hub, server.Machine, round.Context.TailscaleStatus) is { } stop) throw new Stop(stop);
        return target;
    }

    /// <summary>**The recovery key**: the code that this PC keeps in its secret box for the fleet, made now only when the box
    /// says that it keeps none (<see cref="RecoveryKeeping.Kept"/>), and its key signed and sent. The code itself goes
    /// nowhere.</summary>
    private async Task RecoverAsync(Round round)
    {
        try
        {
            if (round.Moved || reading?.FleetId is not { } fleet || round.Look(fleet) is not { Found: OwnerKeyFound.Held, Key: { } key })
                throw new Stop(VaultRoundWords.NoStatusOrKey);
            var code = RecoveryKeeping.Kept(box, fleet);
            var statement = OwnerStatement.Recovery(fleet, code.Recipient, (long)round.Now());
            await VaultRoutes.RecoveryAsync(round.Calls, statement, key.Sign(statement), Guid.NewGuid(), round.Cancel).ConfigureAwait(false);
            confirmedRecovery = code.Recipient;
            recovery = null;
            round.Log("the central vault has its recovery key");
        }
        catch (Exception e) when (e is Stop || round.Fails(e))
        {
            if (round.Moved || e is HubException { IsGenerationChanged: true }) return;
            recovery = VaultTries.Failed(recovery, round.Now(), Words(e));
            round.Log("the central vault's recovery key stopped: " + Words(e));
        }
    }

    /// <summary>**One server**: its vault key read over SSH, and pinned when it is the key the hub reports for it, at an
    /// address that this PC's own Tailscale says is that server (<see cref="VaultPins.TrustAsync"/>). A Mac server whose key
    /// this PC signed before gets no other key: <see cref="MacVaultPin"/> asks before the read, with no SSH session, and
    /// again with the read key, and the record takes each key that it signs before the pin leaves this PC.</summary>
    private async Task TrustAsync(Round round, string name)
    {
        try
        {
            if (round.Moved || reading?.FleetId is not { } fleet || round.Look(fleet) is not { Found: OwnerKeyFound.Held, Key: { } key })
                throw new Stop(VaultRoundWords.NoStatusOrKey);
            if (reading.Machines.FirstOrDefault(m => m.Machine == name) is not { BrokerRecipient: { } reported } machine || !machine.CanBeTrusted)
                throw new Stop(VaultRoundWords.NoKeyReported(name));
            var clocks = await VaultRoutes.ClockAsync(round.Calls, round.Cancel).ConfigureAwait(false);
            if (VaultPlan.ClockProblem(clocks.HubTime, clocks.ReadAt) is { } skew) throw new Stop(skew);
            var entry = await round.EntryAsync(name).ConfigureAwait(false);
            var kept = round.KeptOf(entry);
            var record = await round.Servers.RecordAsync(entry.Name, entry.Hub, MachineReach.Row(entry)).ConfigureAwait(false);
            var target = ServerRecords.Target(entry, kept, (record as FleetRecord.Reach)?.Machine, rootOnly: false)
                         ?? throw new Stop(VaultPins.NoConnection(name));
            var os = TailnetNodes.Peer(target.Host, round.Context.TailscaleStatus)?.Os ?? new HashSet<string>(StringComparer.Ordinal);
            // The guard first: another bound key stops here, with no SSH session (VAULT.md limit 10).
            var guard = MacVaultPin.Of(entry.Kind, os, macPins.Record(round.Hub, fleet, name));
            if (!guard.MayRead(reported)) throw new Stop(VaultPins.OtherVaultKey(name));
            var outcome = await VaultPins.TrustAsync(new PinAsk(name, reported, target, entry.Kind, kept is not null), fleet,
                                                     round.Context.TailscaleStatus, null, key, (long)round.Now(),
                                                     (to, program, limit) => RootCall.AnswerAsync(round.Remote, to, program, limit, Runs.Root, round.Cancel))
                                         .ConfigureAwait(false);
            if (outcome is not PinOutcome.Signed signed) throw new Stop(((PinOutcome.Stop)outcome).Says);
            if (guard.Signs(signed.Recipient, reported) is null) throw new Stop(VaultPins.OtherVaultKey(name));
            // The record takes the key before the signature leaves this PC: a hub that refuses the pin has it all the same.
            if (guard.Keeps) macPins.Signed(signed.Recipient, name, round.Hub, fleet);
            await VaultRoutes.PinAsync(round.Calls, signed.Statement, signed.Signature, Guid.NewGuid(), round.Cancel).ConfigureAwait(false);
            confirmedPins[name] = signed.Recipient;
            signedAt[name] = round.Now();
            servers.Remove(name);
            round.Log($"{name}: its vault key is pinned");
        }
        catch (Exception e) when (e is Stop || round.Fails(e))
        {
            if (round.Moved || e is HubException { IsGenerationChanged: true }) return;
            servers[name] = VaultTries.Failed(servers.GetValueOrDefault(name), round.Now(), Words(e));
            round.Log($"{name}: its vault key is not pinned: {Words(e)}");
        }
    }

    /// <summary>**The pool statements that the hub's default owes the central vault** (owner feature <c>pool_default</c>, the
    /// Mac's <c>poolRound</c>), only with no step: at most <see cref="VaultSigning.PoolBatch"/> of them, signed with the owner
    /// key that this round looked up, under its rules (<see cref="VaultSigning.PoolsAsync"/>).</summary>
    private async Task PoolsAsync(Round round)
    {
        if (round.Moved || reading?.FleetId is not { } fleet || reading.PoolDue.Count == 0) return;
        // Mirror Mac GrantSigning.pools: only sign default_pool/unpool statements when central vault answers ok and
        // matches this PC's pinned central vault key (CLI-01).
        string? pin;
        try { pin = pins.Recipient(round.Hub, fleet); }
        catch (Exception e) when (e is InvalidDataException or IOException or UnauthorizedAccessException) { return; }
        if (reading.Trusted(pin) is null) return;
        var signing = new VaultSigning(
            round.Calls,
            f => f == fleet && round.Look(f) is { Found: OwnerKeyFound.Held, Key: { } key } ? key : null,
            clock,
            f => f == fleet ? pins.Recipient(round.Hub, f) : null);
        var sent = await signing.PoolsAsync(reading.PoolDue, round.Cancel).ConfigureAwait(false);
        if (sent > 0) round.Log($"the central vault took {sent} pool statements of the hub's default");
    }

    /// <summary>A stop of a step, in the owner's words.</summary>
    private class Stop(string says) : Exception(says);

    /// <summary>The step has no connection to the hub's server yet (the first run keeps it only when the hub's install, which
    /// runs on after the claim, ends): it waits and counts no try.</summary>
    private sealed class NoRoute(string says) : Stop(says);

    /// <summary>A failure's words for a try and the log. A fault of a file gives its type and code alone: its message can
    /// hold a path, which names the Windows user.</summary>
    private static string Words(Exception e) => e switch
    {
        HubException hub => hub.HubWords ?? hub.Message,
        IOException or UnauthorizedAccessException => $"{e.GetType().Name} 0x{e.HResult:X8}",
        _ => e.Message,
    };

    // ------------------------------------------------------------------------------------------------- one round's parts

    /// <summary>What one round holds: its context, the owner key that it looked up for each fleet (once a round, and each
    /// key disposed at its end), and the hub's list of servers, read once when a step needs it.</summary>
    private sealed class Round(VaultRound owner, VaultRoundContext context, CancellationToken cancel) : IDisposable
    {
        private readonly Dictionary<string, OwnerKeyLook> looks = new(StringComparer.Ordinal);
        private readonly List<IOwnerKey> opened = [];
        private IReadOnlyList<ServerEntry>? list;
        private bool listRead;

        public VaultRoundContext Context => context;
        public Uri Hub => context.Hub;
        public string Generation => context.Generation;
        public IVaultCalls Calls => context.Calls;
        public ServerRecords Servers => context.Servers;
        public IRemote Remote => context.Remote;
        public CancellationToken Cancel => cancel;
        public bool? Served { get; set; }

        public double Now() => context.Now();

        public void Log(string line)
        {
            try { context.Log(line); }
            catch (Exception e) when (e is not OutOfMemoryException) { }
        }

        /// <summary>The store shows another hub or another generation than the round's: no call goes, and no try counts.</summary>
        public bool Moved => cancel.IsCancellationRequested || Calls.Hub != Hub || Calls.Database != Generation;

        /// <summary>A failure that a step counts as its own: each but a cancel of this round and a lack of memory.</summary>
        public bool Fails(Exception e) => e is not OutOfMemoryException && !(e is OperationCanceledException && cancel.IsCancellationRequested);

        public VaultRoundResult Result() => new(Served);

        public InstallTarget? KeptOf(ServerEntry entry)
        {
            try { return context.KeptOf(entry); }
            catch (Exception e) when (e is not OutOfMemoryException) { return null; }
        }

        /// <summary>The store's key for the fleet, looked up once a round. A look that throws is a read that failed.</summary>
        public OwnerKeyLook Look(string fleet)
        {
            if (looks.TryGetValue(fleet, out var known)) return known;
            OwnerKeyLook look;
            try
            {
                look = owner.keys.Look(fleet);
            }
            catch (Exception e) when (e is not OutOfMemoryException)
            {
                look = new OwnerKeyLook(OwnerKeyFound.NotNow, Code: e.HResult, Why: e.GetType().Name);
            }
            if (look.Key is { } key) opened.Add(key);
            if (look.Found == OwnerKeyFound.Held && look.Key is null) look = new OwnerKeyLook(OwnerKeyFound.NotNow, Why: "the store gave no key");
            looks[fleet] = look;
            return look;
        }

        /// <summary>A new owner key, only after this round's look said <see cref="OwnerKeyFound.None"/>.</summary>
        public IOwnerKey Make(string fleet)
        {
            if (Look(fleet).Found != OwnerKeyFound.None) throw new InvalidOperationException("an owner key is made only where the store holds none");
            var made = owner.keys.Make(fleet);
            opened.Add(made);
            looks[fleet] = new OwnerKeyLook(OwnerKeyFound.Held, made);
            return made;
        }

        /// <summary>The row of the hub's list for a server, as the list gives it; or, when the list does not name it or did not
        /// answer, a row of its name alone (its kind not known), which is the hub's own when <c>GET /ui/vault</c> names it so.
        /// The list is read once a round, and its renames go to <see cref="VaultRoundContext.FollowRenames"/> (the kept
        /// connections follow them) before the round reaches a server.</summary>
        public async Task<ServerEntry> EntryAsync(string name)
        {
            if (!listRead)
            {
                listRead = true;
                try
                {
                    list = (await OwnerReads.ServersAsync(new ReadCalls(Calls), cancel).ConfigureAwait(false)).Value?.Servers;
                }
                catch (Exception e) when (Fails(e)) { list = null; }
                // A server renamed in Tailscale keeps its kept connection before this round reaches it.
                if (list is not null) context.FollowRenames?.Invoke(Hub, list);
            }
            if (list?.FirstOrDefault(s => s.Name == name) is { } row) return row;
            var isHub = owner.reading?.Hub?.Machine == name;
            var address = isHub ? owner.reading?.Hub?.Address : null;
            return new ServerEntry(name, isHub, Joined: true, Agents: [], Available: false, Why: [], Address: address);
        }

        public void Dispose()
        {
            foreach (var key in opened.Distinct()) (key as IDisposable)?.Dispose();
            opened.Clear();
        }
    }

    /// <summary>The vault's calls as the reads of the setup take them (GET only).</summary>
    private sealed class ReadCalls(IVaultCalls calls) : OwnerReads.ICalls
    {
        public string? Database => calls.Database;

        public async Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type, int limit, CancellationToken cancel) where T : class
        {
            var answer = await calls.GetAsync(route, null, limit, cancel).ConfigureAwait(false);
            if (answer.Value is not { } document) return OwnerAnswer<T>.GenerationChanged;
            using (document) return new OwnerAnswer<T>(document.RootElement.Deserialize(type));
        }

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body, JsonTypeInfo<TBody> bodyType,
                                                                    JsonTypeInfo<TAnswer> answerType, Guid? requestId, CancellationToken cancel)
            where TAnswer : class =>
            throw new NotSupportedException("the vault's round writes no setup route");
    }
}

/// <summary>**The vault round's sentences** (the Mac's, with "PC" for "Mac", rule 14): the Mac's vault section is a view
/// file, so a test holds each to the Mac's string catalog (<c>RootCatalogTests</c>). <see cref="KeyNotNow"/> is the PC's
/// own: the Mac's names its keychain.</summary>
internal static class VaultRoundWords
{
    public const string NoStatus = "Founderizer has no current status of the hub.";
    public const string NoStatusOrKey = "Founderizer has no current status of the hub, or no owner key for it.";
    public const string NoVault = "This hub has no central vault.";
    public const string NoFleet = "The hub did not say which fleet this is.";
    public const string NoProgram = "Founderizer cannot write the install for this owner key.";
    public const string InstallAnswer = "the install's answer";

    public static string OtherFleet(string machine, string printed, string fleet) =>
        $"The vault on {machine} belongs to the fleet {printed}, and the hub is {fleet}. Founderizer pinned nothing.";
    public static string InstallStopped(string machine, string says) => $"The install on {machine} stopped: {says}";
    public static string KeyNotRead(string machine) => $"The hub has not read the vault on {machine} with the key its install printed.";
    public static string ProgramNotRead(string machine) => $"The hub has not read the vault on {machine} with the program of its release.";
    public static string NoKeyReported(string machine) => $"The hub reports no vault key for {machine} now.";
    public static string KeyNotNow(int code) => $"This PC's key store did not give the owner key now ({code}).";

    /// <summary>What an answer over SSH says when it lacks the line that Founderizer reads: the host key that this PC does
    /// not know (the steps check it strictly), or the plain words.</summary>
    public static string Unread(RemoteFailure? failure, string machine, string what) => failure switch
    {
        RemoteFailure.HostKeyUnknown => ServerCheck.HostKeyUnknown(machine, firstRun: false),
        RemoteFailure.HostKeyChanged => ServerCheck.HostKeyChanged(machine, firstRun: false),
        _ => VaultPins.CannotRead(what, machine),
    };
}
