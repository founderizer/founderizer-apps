using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Founderizer.Owner.Agents;
using Founderizer.Owner.Reads;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>The live decode twin of slim <c>GET /ui/state</c> and <c>GET /ui/costs</c> account shares (Wave C L7c):
/// decodes the scratch hub of <c>app_decode.py</c> through <see cref="UsageClient"/> as the owner's computer, verifies
/// agent state, model accounts, account problems, usage bars, and account shares. Runs from
/// <c>python3 app_decode.py --windows</c> (or <c>--windows-only</c>); otherwise self-skips as inconclusive.</summary>
[TestClass]
[TestCategory("OwnerDecode")]
public sealed class UsageTwin
{
    private static readonly string? HubText = Environment.GetEnvironmentVariable("FLEET_E2E_HUB");
    private static Uri Hub => new(HubText!.TrimEnd('/') + "/");
    private static string Database => Environment.GetEnvironmentVariable("FLEET_E2E_DB") ?? "";

    /// <summary>Live <c>GET /ui/state</c> and <c>GET /ui/costs</c> decode cleanly through <see cref="UsageClient"/>:
    /// catches any wire-shape drift in agent usage, model accounts, account problems, or account shares before it hits
    /// a Windows user.</summary>
    [TestMethod]
    public async Task state_usage_and_account_shares_as_the_owners_computer()
    {
        if (HubText is null) Assert.Inconclusive("FLEET_E2E_HUB is not set: the twin runs from app_decode.py --windows");
        var key = Environment.GetEnvironmentVariable("FLEET_E2E_OWNER_KEY");
        if (string.IsNullOrEmpty(key)) Assert.Fail("FLEET_E2E_OWNER_KEY is not set: app_decode.py gives the owner run's key");
        var box = new MemorySecretBox();
        OwnerPcKey.Promote(box, Hub, key);
        var folder = Directory.CreateTempSubdirectory("founderizer-usage-twin-").FullName;
        try
        {
            await using var store = new OwnerStore(new StoreSettings
            {
                Folder = folder,
                Keys = new MemoryKeyStore(),
                Box = box,
                ClientLabel = "Founderizer for Windows (usage decode twin)",
            });
            await store.ConnectOwnerAsync(Hub);
            if (store.State.ReadError is { } e)
                Assert.Fail($"{e.Read ?? e.Kind.ToString()}: {e.Message} {e.HubWords}");

            var client = new UsageClient(store);
            var stateAnswer = await client.StateAsync();
            Assert.IsFalse(stateAnswer.IsGenerationChanged, "scratch hub generation stays stable");
            var state = stateAnswer.Value;
            Assert.IsNotNull(state);
            Assert.AreEqual(Database, state.Db);
            Assert.IsTrue(double.IsFinite(state.Time) && state.Time > 0, "state carries a finite hub timestamp");
            Assert.IsTrue(state.Offers(AccountLimits.EmailFeature), "scratch hub advertises account_email");
            Assert.IsTrue(state.Offers(AccountShares.CostsFeature), "scratch hub advertises costs");
            Assert.IsTrue(state.Agents.Count >= 4, "scratch hub seeds manager, vps, gem-1, and own-1");

            var manager = state.Agent("manager");
            Assert.IsNotNull(manager, "manager is present in /ui/state");
            Assert.AreEqual("manager", manager.Role);

            var gem = state.Agent("gem-1");
            Assert.IsNotNull(gem?.ModelAccount, "gem-1 carries its key model_account");
            Assert.AreEqual("key", gem.ModelAccount.Kind);
            Assert.AreEqual(ModelProvider.Gemini, gem.ModelProvider);
            Assert.AreEqual("Key", gem.ModelAccount.AccountWords);

            var own = state.Agent("own-1");
            Assert.IsNotNull(own?.ModelAccount, "own-1 carries its model server account");
            Assert.AreEqual("server", own.ModelAccount.Kind);
            Assert.AreEqual(ModelProvider.Own, own.ModelProvider);
            Assert.AreEqual("http://127.0.0.1:11434/v1", own.ModelAccount.AccountWords);
            Assert.AreEqual("Local model", own.ModelAccount.UsageWords);
            Assert.IsNotNull(own.AccountProblem, "own-1 carries its server_no_answer account_problem");
            Assert.AreEqual("server_no_answer", own.AccountProblem.Code);
            Assert.AreEqual("Its model server does not answer.", own.AccountProblem.Words);

            var bars = UsageBar.Bars(state.Agents, state.Time, isFresh: true);
            Assert.AreEqual(state.Agents.Count, bars.Count, "every agent produces a usage bar");
            foreach (var agent in state.Agents)
            {
                var facts = ProviderAccountFacts.Of(agent, bars[agent.Name], state.Time, isFresh: true, state.UiFeatures, agent.SignedIn);
                Assert.IsFalse(string.IsNullOrEmpty(facts.Title), $"facts title populated for {agent.Name}");
            }

            var sharesAnswer = await client.AccountSharesAsync(state.Time);
            Assert.IsFalse(sharesAnswer.IsGenerationChanged, "scratch hub generation stays stable");
            var shares = sharesAnswer.Value;
            Assert.IsNotNull(shares);
            Assert.AreEqual(Database, shares.Db);
            Assert.IsTrue(shares.Accounts.Count >= 2, "scratch hub seeds model account groups in /ui/costs");
            Assert.IsTrue(shares.Accounts.All(a => a.Account.Length > 0), "every account entry names its account key");
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }
}
