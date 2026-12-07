using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Founderizer.Owner.Agents;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>**The decode twin of the Agents owner family** (Wave C L7a): GET /ui/team with its extended fields
/// (<c>boxes</c>, <c>runtime_switch</c>, <c>vault</c>, <c>vault_create</c>, <c>machines</c>, <c>default_models</c>,
/// <c>accounts</c>) and GET /ui/team/agents/vps/move of the scratch hub of <c>app_decode.py</c>, read through
/// <see cref="AgentsClient"/> as the owner's computer. Runs only from <c>python3 app_decode.py --windows</c> (or
/// <c>--windows-only</c>); otherwise inconclusive.</summary>
[TestClass]
[TestCategory("OwnerDecode")]
public sealed class AgentsTwin
{
    private static readonly string? HubText = Environment.GetEnvironmentVariable("FLEET_E2E_HUB");
    private static Uri Hub => new(HubText!.TrimEnd('/') + "/");
    private static string Database => Environment.GetEnvironmentVariable("FLEET_E2E_DB") ?? "";

    /// <summary>The extended team reading and the move-targets reading of <c>vps</c> decode and validate against the
    /// live scratch hub: a hub field whose wire type disagrees with our decoders or converters fails here before any
    /// PC reads it.</summary>
    [TestMethod]
    public async Task team_extended_fields_and_vps_move_targets_as_the_owners_computer()
    {
        if (HubText is null) Assert.Inconclusive("FLEET_E2E_HUB is not set: the twin runs from app_decode.py --windows");
        var key = Environment.GetEnvironmentVariable("FLEET_E2E_OWNER_KEY");
        if (string.IsNullOrEmpty(key)) Assert.Fail("FLEET_E2E_OWNER_KEY is not set: app_decode.py gives the owner run's key");
        var box = new MemorySecretBox();
        OwnerPcKey.Promote(box, Hub, key);
        var folder = Directory.CreateTempSubdirectory("founderizer-agents-twin-").FullName;
        try
        {
            await using var store = new OwnerStore(new StoreSettings
            {
                Folder = folder, Keys = new MemoryKeyStore(), Box = box, ClientLabel = "Founderizer for Windows (decode twin)",
            });
            await store.ConnectOwnerAsync(Hub);
            if (store.State.ReadError is { } e) Assert.Fail($"{e.Read ?? e.Kind.ToString()}: {e.Message} {e.HubWords}");

            var client = AgentsClient.On(store);
            var team = (await client.TeamAsync()).Value;
            Assert.IsNotNull(team);
            Assert.AreEqual(Database, team!.Db);
            Assert.IsNotNull(team.Manager, "the scratch team has its manager");

            var vps = team.LineOf("vps");
            Assert.IsNotNull(vps, "the scratch team has agent vps");
            Assert.AreEqual("vps", vps!.Placement?.Machine);
            Assert.IsNotNull(vps.Boxes, "the hub sends tools boxes");
            Assert.IsNotNull(vps.RuntimeSwitch, "the hub sends runtime_switch readiness");
            Assert.IsNotNull(vps.Vault, "the hub sends vault mode");
            Assert.IsNotNull(vps.VaultCreate, "the hub sends vault_create flag");
            Assert.IsNotNull(team.Machines, "the hub sends machines readiness");
            Assert.IsTrue(team.Machines!.ContainsKey("vps"), "machines lists vps");
            Assert.IsNotNull(team.DefaultModels, "the hub sends default_models");

            var accounts = team.TeamAccounts();
            Assert.IsTrue(accounts.ContainsKey("gemini"), "the scratch team has the gemini key account");
            Assert.IsTrue(accounts.ContainsKey("spark"), "the scratch team has the spark model-server account");

            var tree = new ReportingTree(team.Lines, name => name.Length * 7.0);
            Assert.AreEqual(team.Manager!.Agent, tree.Manager);
            Assert.IsTrue(tree.Nodes.Any(n => n.Agent == "vps" && n.Linked));

            var targets = (await client.MoveTargetsAsync(Database, "vps")).Value;
            Assert.IsNotNull(targets);
            Assert.AreEqual(Database, targets!.Db);
            Assert.AreEqual("vps", targets.Agent);
            Assert.AreEqual("vps", targets.Server);
            Assert.IsTrue(targets.Servers.Count > 0, "the scratch hub lists servers for move targets");
            Assert.IsTrue(MoveMenu.Rows(targets).Any(r => r.Server == "vps" && r.Here));
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }
}
