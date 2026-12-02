using System;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;
using Founderizer.Remote;
using Founderizer.Setup.Install;

namespace Founderizer.Setup.RootJobs;

/// <summary>**What one round of the central vault gets** (the window's <c>Fleet/RootRounds.cs</c> makes it new for each
/// round, piece U4b-2). Each part is of this round only: a part that is the same for the whole life of the app (the owner
/// key's store, the release keys, the folder of the pins) is the vault round's own, from its constructor.
///
/// <list type="bullet">
/// <item><see cref="Hub"/> and <see cref="Generation"/>: the hub and the generation (<c>db</c>) that the round is for. The
/// round's token is cancelled when the store shows another hub or another generation.</item>
/// <item><see cref="Calls"/>: the store's vault calls held to that hub and that generation
/// (<see cref="IVaultCalls.Held"/>): no call goes once the store shows another.</item>
/// <item><see cref="Servers"/>: a new <see cref="ServerRecords"/> for this round, as the Mac's (the list of machines is read
/// once a round, never kept from an earlier one), made with <see cref="KeptOf"/>.</item>
/// <item><see cref="KeptOf"/>: the connection that this PC keeps for a server from its install or its join, with its
/// <see cref="InstallTarget.PortGivenFor"/>, or null.</item>
/// <item><see cref="Remote"/>: SSH on the first run's <c>HostKeys</c> folder, so a key that an install kept is the key that
/// this round reads; every root call goes with <see cref="HostKeyRule.Known"/> (<see cref="RootCall"/>).</item>
/// <item><see cref="TailscaleStatus"/>: this PC's <c>tailscale status --json</c>, read for this round, or null when Tailscale
/// does not answer.</item>
/// <item><see cref="Now"/>: this PC's clock, in seconds since 1970.</item>
/// <item><see cref="Log"/>: one line for the rounds' log. A line holds no secret and no value of a key.</item>
/// <item><see cref="FollowRenames"/>: the kept connections follow the renames of the hub's list of servers that the round
/// reads (<c>KeptConnections.FollowRenames</c>), or null.</item>
/// </list></summary>
public sealed record VaultRoundContext(
    Uri Hub,
    string Generation,
    IVaultCalls Calls,
    ServerRecords Servers,
    Func<ServerEntry, InstallTarget?> KeptOf,
    IRemote Remote,
    string? TailscaleStatus,
    Func<double> Now,
    Action<string> Log,
    Action<Uri, System.Collections.Generic.IReadOnlyList<ServerEntry>>? FollowRenames = null);

/// <summary>What one round of the central vault came to, for the time of the next round. <see cref="Served"/>: the hub
/// serves <c>GET /ui/vault</c> (true), answers it with 404 (false: a hub with no vault, whose next round is in 300 s and not
/// in 60 s), or the round does not know (null: the next round is in 60 s, as the Mac's model before its first read).</summary>
public sealed record VaultRoundResult(bool? Served)
{
    public static readonly VaultRoundResult Unknown = new((bool?)null);
}

/// <summary>**One round of the central vault, by itself** (the Mac's <c>CentralVaultModel.rounds</c>: read, decide, act,
/// and again; install, recover, update, trust each server, the pools). The window calls it once a minute, or every five
/// minutes on a hub with no vault (<see cref="VaultRoundResult.Served"/>), and at once at each new boot or state count of
/// the hub's change token on a hub that serves the vault (the Mac's wake); never two vault rounds at a time, while the
/// access line's and the root round's run beside it. A cancel ends it at its next step: the hub, the generation or the role
/// changed, the app ends, or the round ran longer than an hour (the window's limit of each round). After the cancel,
/// <see cref="VaultRoundContext"/>'s SSH starts no call. The window's lock against a second copy of the app
/// (<c>root-rounds.lock</c>) is a guard, not a promise: a process that hangs, or a copy that another user of the PC runs,
/// is outside it, so the round must not count on the lock alone (its own files take their own locks).</summary>
public interface IVaultRound
{
    /// <summary>One round. It throws only on a cancel (<see cref="OperationCanceledException"/>) or a fault of its own code;
    /// a step that fails is a line of <see cref="VaultRoundContext.Log"/> and a try of its own count.</summary>
    Task<VaultRoundResult> RunAsync(VaultRoundContext context, CancellationToken cancel);
}

/// <summary>**The vault round that does nothing**, until the vault's own round is on <c>main</c> (piece U4b-1,
/// <c>VaultRound.cs</c>): it reads nothing, sends nothing and writes nothing.</summary>
public sealed class NoVaultRound : IVaultRound
{
    public static readonly NoVaultRound Shared = new();

    public Task<VaultRoundResult> RunAsync(VaultRoundContext context, CancellationToken cancel) => Task.FromResult(VaultRoundResult.Unknown);
}
