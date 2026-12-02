using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using Founderizer.Owner.Vault;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>**The key's grant again of an agent on a key** (PC piece U5f; the Mac's <c>ModelAccountGrant.give</c>), over the
/// vault save tests' stand-in hub.</summary>
public sealed partial class VaultSaveTests
{
    /// <summary>**The key's grant again is the owner's signed grant of that key to that agent and its server, then the hub's
    /// read grant** (the Mac's order; the Vault area's read of U5f): the statement names the key, the agent and the machine
    /// that the hub names for it, and the hub's grant is Read; a grant that this PC cannot sign, or that the hub refuses,
    /// gives false and throws nothing, and an unsigned give never reaches the hub. The bugs that this catches: a grant of
    /// another level (Use) to the agent's server; the hub's grant before the vault's signed one, so that the hub's list says
    /// that the agent has a key that the vault never seals for it; and a failure that ends the setup's press.</summary>
    [TestMethod]
    public async Task The_keys_grant_again_is_a_signed_grant_then_the_hubs_read_grant()
    {
        var (_, hub, key, _) = Make();
        Assert.IsTrue(await ModelKeyGrant.GiveAsync(hub, new VaultSigning(hub, _ => key, new MemoryClock()), Held, "atlas", "Atlas"));
        List<string> Steps() => hub.Routes.Where(r => r.StartsWith("SIGN", System.StringComparison.Ordinal) ||
                                                      r.StartsWith("POST", System.StringComparison.Ordinal)).ToList();
        CollectionAssert.AreEqual(new[] { "SIGN grant", "POST ui/vault/grant", "POST ui/secrets/grant" }, Steps());
        using (var said = JsonDocument.Parse(hub.Body("POST ui/vault/grant").GetProperty("statement").GetString()!))
            Assert.AreEqual((Held, "atlas", "worker-1"), (said.RootElement.GetProperty("login").GetString(),
                                                          said.RootElement.GetProperty("agent").GetString(),
                                                          said.RootElement.GetProperty("machine").GetString()));
        var given = hub.Body("POST ui/secrets/grant");
        Assert.AreEqual(("read", "atlas", Held), (given.GetProperty("grant").GetString(), given.GetProperty("agent").GetString(),
                                                  given.GetProperty("login").GetString()));

        hub.Log.Clear();
        Assert.IsFalse(await ModelKeyGrant.GiveAsync(hub, new VaultSigning(hub, _ => null, new MemoryClock()), Held, "atlas", "Atlas"),
                       "no owner key on this PC");
        Assert.AreEqual(0, hub.Writes.Count, "an unsigned give never reaches the hub");
        hub.Refuse["POST ui/secrets/grant"] = _ => Busy;
        Assert.IsFalse(await ModelKeyGrant.GiveAsync(hub, new VaultSigning(hub, _ => key, new MemoryClock()), Held, "atlas", "Atlas"),
                       "a hub that refuses its grant");
    }
}
