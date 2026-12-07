using System;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Owner.Reads;

namespace Founderizer.Owner.Vault;

/// <summary>**The read grant of an agent's model account's key** (PC piece U5f; the Mac's <c>ModelAccountGrant.give</c>, the AI
/// providers build, spec 3.1 step 4; the typed model-key grant, owner API 1.430): the owner's signed <c>model_grant</c>
/// first, then the hub's Read grant, so that the vault never seals a key that team.json does not give. The setup of such an
/// agent gives it again under the hood when its check found no key (the Mac's <c>grantAgain</c>).
///
/// **The hub names the account and its key here**, and the owner sees no key's name before the press. So the statement is a
/// <c>model_grant</c> with the site of the account's provider from this app's own table (<see cref="ModelProviders.KeySite"/>),
/// never the hub's text of a site or an address, and the central vault keeps it only for a key saved for that site. No
/// plain <c>grant</c> takes its place, also after a refusal: a hub before 1.430 refuses the kind (400), a central vault before
/// it refuses it (409), and the agent's check then says, in its words of before, that the vault gave no key, until Try
/// again after the vault's update. The owner's own model server has no provider site: its key gets nothing here.</summary>
public static class ModelKeyGrant
{
    /// <summary>The grant of <paramref name="account"/>'s key to <paramref name="agent"/> at the level Read, and nothing wider.
    /// False when it did not go (an account with no provider site or no key, no owner key here, a refusal, no answer): the
    /// agent's next check says it again, with no line of its own (the Mac's <c>try?</c>).</summary>
    public static async Task<bool> GiveAsync(IVaultCalls calls, VaultSigning signing, ModelAccount account, string agent, string agentLabel,
                                             CancellationToken cancel = default)
    {
        // the site of this app's own table for the provider that the hub names; none: nothing is signed or sent
        var site = account.Provider.KeySite();
        if (site.Length == 0 || account.Secret is not { } reference) return false;
        try
        {
            await signing.ModelGrantAsync(reference, agent, agentLabel, site, cancel).ConfigureAwait(false);
            await VaultRoutes.GrantAsync(calls, reference, agent, SecretGrant.Read, Guid.NewGuid(), cancel).ConfigureAwait(false);
            return true;
        }
        catch (Exception e) when (e is not (OperationCanceledException or OutOfMemoryException))
        {
            return false;
        }
    }
}
