using System;
using System.Threading;
using System.Threading.Tasks;

namespace Founderizer.Owner.Vault;

/// <summary>**The read grant of an agent on a key** (PC piece U5f; the Mac's <c>ModelAccountGrant.give</c>, the AI providers
/// build, spec 3.1 step 4): the owner's signed grant first, then the hub's, as <see cref="SecretAccess"/> orders them, so
/// that the vault never seals a key that team.json does not give. The setup of such an agent gives it again under the hood
/// when its check found no key (the Mac's <c>grantAgain</c>).</summary>
public static class ModelKeyGrant
{
    /// <summary>The grant of <paramref name="reference"/> to <paramref name="agent"/> at the level Read, and nothing wider.
    /// False when it did not go (no owner key here, a refusal, no answer): the agent's next check says it again, with no
    /// line of its own (the Mac's <c>try?</c>).</summary>
    public static async Task<bool> GiveAsync(IVaultCalls calls, VaultSigning signing, string reference, string agent, string agentLabel,
                                             CancellationToken cancel = default)
    {
        try
        {
            await SecretAccess.ChangeAsync(calls, signing, reference, agent, agentLabel, SecretGrant.Read, cancel).ConfigureAwait(false);
            return true;
        }
        catch (Exception e) when (e is not (OperationCanceledException or OutOfMemoryException))
        {
            return false;
        }
    }
}
