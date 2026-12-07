using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>**The key's grant again of an agent on a key** (PC piece U5f; the Mac's <c>ModelAccountGrant.give</c>; the typed
/// model-key grant, owner API 1.430), over the vault save tests' stand-in hub.</summary>
public sealed partial class VaultSaveTests
{
    /// <summary>Atlas's account of Gemini as the hub names it: its key, and an address and a site of the hub's own text,
    /// which no grant takes.</summary>
    private static ModelAccount AtlasGemini(ModelProvider provider = ModelProvider.Gemini) =>
        new("atlas-gemini", provider, provider == ModelProvider.Own ? "server" : "key", Held, "https://keys.example.com/any");

    private static List<string> Signed(Hub hub) => hub.Routes.Where(r => r.StartsWith("SIGN", System.StringComparison.Ordinal) ||
                                                                 r.StartsWith("POST", System.StringComparison.Ordinal)).ToList();

    /// <summary>**The key's grant again is the owner's signed model_grant of that key to that agent and its server, with the
    /// provider's site of this app's own table, then the hub's read grant** (the Mac's order; owner API 1.430): the statement
    /// names the key, the agent, the machine that the hub names for it and the table's site, never the account's own text;
    /// and the hub's grant is Read. A grant that this PC cannot sign, or that the hub refuses, gives false and throws nothing,
    /// and an unsigned give never reaches the hub. The bugs that this catches: a plain grant where the hub names the key,
    /// which a broken hub could point at any secret of the vault; a site taken from the hub's text; a grant of another level
    /// (Use); and the hub's grant before the vault's signed one.</summary>
    [TestMethod]
    public async Task The_keys_grant_again_is_a_signed_model_grant_with_the_tables_site_then_the_hubs_read_grant()
    {
        var (_, hub, key, _) = Make();
        Assert.IsTrue(await ModelKeyGrant.GiveAsync(hub, new VaultSigning(hub, _ => key, new MemoryClock()), AtlasGemini(), "atlas", "Atlas"));
        CollectionAssert.AreEqual(new[] { "SIGN model_grant", "POST ui/vault/grant", "POST ui/secrets/grant" }, Signed(hub));
        using (var said = JsonDocument.Parse(hub.Body("POST ui/vault/grant").GetProperty("statement").GetString()!))
            Assert.AreEqual((Held, "atlas", "worker-1", "https://generativelanguage.googleapis.com"),
                            (said.RootElement.GetProperty("login").GetString(), said.RootElement.GetProperty("agent").GetString(),
                             said.RootElement.GetProperty("machine").GetString(), said.RootElement.GetProperty("site").GetString()));
        var given = hub.Body("POST ui/secrets/grant");
        Assert.AreEqual(("read", "atlas", Held), (given.GetProperty("grant").GetString(), given.GetProperty("agent").GetString(),
                                                  given.GetProperty("login").GetString()));

        hub.Log.Clear();
        Assert.IsFalse(await ModelKeyGrant.GiveAsync(hub, new VaultSigning(hub, _ => null, new MemoryClock()), AtlasGemini(), "atlas", "Atlas"),
                       "no owner key on this PC");
        Assert.AreEqual(0, hub.Writes.Count, "an unsigned give never reaches the hub");
        hub.Refuse["POST ui/secrets/grant"] = _ => Busy;
        Assert.IsFalse(await ModelKeyGrant.GiveAsync(hub, new VaultSigning(hub, _ => key, new MemoryClock()), AtlasGemini(), "atlas", "Atlas"),
                       "a hub that refuses its grant");
    }

    /// <summary>**No plain grant takes a refused model_grant's place, and the owner's own model server's key gets nothing
    /// here** (owner API 1.430: a hub before it refuses the kind with 400, a central vault before it with 409): the press
    /// gives false, the hub's grant is not written, and nothing else is signed; the agent's check then says, in its words
    /// of before, that the vault gave no key. An account of the owner's own model server has no provider site, so nothing
    /// is signed or sent. The bugs that this catches: a fallback to a plain grant after the refusal, which gives the
    /// hub's named key with no check of its site; and a grant of the model server's key that the hub named.</summary>
    [TestMethod]
    public async Task No_plain_grant_takes_a_refused_model_grants_place_and_a_model_servers_key_gets_nothing()
    {
        foreach (var (status, words) in new[] { (400, "an unknown statement kind"), (409, "the central vault refused: unknown operation") })
        {
            var (_, hub, key, _) = Make();
            hub.Refuse["POST ui/vault/grant"] = _ => HubException.Refusal(status, null, words);
            Assert.IsFalse(await ModelKeyGrant.GiveAsync(hub, new VaultSigning(hub, _ => key, new MemoryClock()), AtlasGemini(), "atlas", "Atlas"));
            CollectionAssert.AreEqual(new[] { "SIGN model_grant", "POST ui/vault/grant" }, Signed(hub), $"{status}: one model_grant, and no plain grant after it");
        }
        var (_, own, ownKey, _) = Make();
        Assert.IsFalse(await ModelKeyGrant.GiveAsync(own, new VaultSigning(own, _ => ownKey, new MemoryClock()), AtlasGemini(ModelProvider.Own), "atlas", "Atlas"));
        Assert.AreEqual(0, Signed(own).Count, "the model server's key: nothing signed or sent");
    }

    /// <summary>**The model_grant of each key provider is the vault's, byte for byte** (<c>app/vectors/owner-model-grant.json</c>,
    /// which the Mac's signer holds too): the canonical statement with the login in small letters and this app's table's
    /// site for the vector's provider, and a signature that the vectors' key made over those very bytes. The bugs that this
    /// catches: a login of the hub's capitals, which the vault reads as another secret; a site of the table that is not the
    /// vault's MODEL_SITES; and a statement of other bytes, whose signature the vault refuses.</summary>
    [TestMethod]
    public void The_model_grant_of_each_key_provider_is_the_vaults()
    {
        var vector = Vectors.Read("owner-model-grant.json");
        var cases = vector.GetProperty("cases").EnumerateArray().ToList();
        Assert.AreEqual(5, cases.Count, "each key provider");
        foreach (var row in cases)
        {
            var fields = row.GetProperty("fields");
            var provider = ModelProviders.Of(row.Text("provider"));
            Assert.IsNotNull(provider, row.Text("provider"));
            Assert.AreEqual(fields.Text("site"), provider.Value.KeySite(), "the table's site is the vault's");
            var statement = OwnerStatement.ModelGrant(fields.Text("fleet")!, row.Text("login_given")!, fields.Text("agent")!,
                                                      fields.Text("machine")!, provider.Value.KeySite(), fields.GetProperty("at").GetInt64());
            Assert.AreEqual(row.Text("statement"), statement, row.Text("provider"));
            Assert.IsTrue(OwnerSignature.Verify(vector.Text("public_key")!, statement, row.Text("signature")!), row.Text("provider"));
        }
    }
}
