using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Agents;
using Founderizer.Owner.Reads;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>**Agent lifecycle (move, rename, remove), runtime switch and server runtime prepare** (Wave C L7a).
/// Every test names the believable bug that makes it fail. Example data only.</summary>
[TestClass]
public sealed class AgentLifecycleTests
{
    private const string Db = "db-1";
    private static readonly string Sha1 = new('a', 64);
    private static readonly string Sha2 = new('b', 64);
    private static readonly string Rev1 = new('c', 40);

    private sealed class FakeAgentsCalls : IAgentsCalls
    {
        public string? Database { get; set; } = Db;
        public List<(string Route, int Limit)> Gets { get; } = [];
        public List<(string Route, string Body, Guid RequestId)> Posts { get; } = [];
        public Func<string, OwnerAnswer<string>>? OnGet { get; set; }
        public Func<string, string, Guid, OwnerAnswer<string>>? OnPost { get; set; }

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type,
                                                IReadOnlyList<(string Name, string Value)>? query, int limit,
                                                CancellationToken cancel) where T : class
        {
            Gets.Add((route, limit));
            var raw = OnGet!(route);
            return raw.IsGenerationChanged
                ? Task.FromResult(OwnerAnswer<T>.GenerationChanged)
                : Task.FromResult(new OwnerAnswer<T>(JsonSerializer.Deserialize(raw.Value!, type)));
        }

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body,
                                                                    JsonTypeInfo<TBody> bodyType,
                                                                    JsonTypeInfo<TAnswer> answerType, Guid? requestId,
                                                                    CancellationToken cancel) where TAnswer : class
        {
            var id = requestId ?? Guid.NewGuid();
            var serialized = JsonSerializer.Serialize(body, bodyType);
            Posts.Add((route, serialized, id));
            var raw = OnPost!(route, serialized, id);
            if (raw.IsGenerationChanged) return Task.FromResult(OwnerAnswer<TAnswer>.GenerationChanged);
            var json = raw.Value!.Replace("REQUEST", id.ToString("D"), StringComparison.Ordinal);
            return Task.FromResult(new OwnerAnswer<TAnswer>(JsonSerializer.Deserialize(json, answerType)));
        }
    }

    private static MoveTargets DecodeTargets(string? waitingJson = null)
    {
        var extra = waitingJson is null ? "" : $",\"waiting\":{waitingJson}";
        var json = $$"""
            {"db":"{{Db}}","time":1000,"agent":"nova","server":"nova-box","servers":[
              {"name":"main-box","kind":"linux","hub":true,"agents":0,"to":true,"why":[],"waits":["service"],"share_hub":true},
              {"name":"nova-box","kind":"linux","hub":false,"agents":1,"to":false,"why":["runs_here"],"waits":[],"share_hub":false},
              {"name":"lead-box","kind":"linux","hub":false,"agents":2,"to":true,"why":[],"waits":["turn"],"share_hub":false},
              {"name":"studio-mac","kind":"mac","hub":false,"agents":1,"to":false,"why":["one_per_mac"],"waits":[],"share_hub":false},
              {"name":"spare-1","kind":"linux","hub":false,"agents":0,"to":true,"why":[],"waits":[],"share_hub":false},
              {"name":"ops-box","kind":"linux","hub":false,"agents":1,"to":false,"why":["door_caller"],"waits":[],"share_hub":false}]{{extra}}}
            """;
        return JsonSerializer.Deserialize(json, AgentsJson.Default.MoveTargets)!;
    }

    private static ServerList MakeServerList(string boxAgentsJson = "[\"scout\"]", string jobJson = "null")
    {
        var json = $$"""
            {"db":"{{Db}}","time":1000,"servers":[
              {"name":"hub","hub":true,"joined":true,"agents":["manager"],"available":false,"why":["hub_machine"]},
              {"name":"box","hub":false,"joined":true,"agents":{{boxAgentsJson}},"available":false,"why":["has_agent"],"job":{{jobJson}}}]}
            """;
        return JsonSerializer.Deserialize(json, ReadsJson.Default.ServerList)!;
    }

    /// <summary>**MoveMenu orders own server first and hub last, enforces <c>HubMoveHeld = true</c>, handles
    /// waiting moves, refusal clearing, <c>stays</c> and post-root-step sends.** Bug: while F1 P8 is held, a hub
    /// server requiring confirmation or root step leaks into the menu; or a waiting move shows no clock or wrong
    /// line; or an agent with <c>stays: ["logins"]</c> still offers moves that would drop its signed logins.</summary>
    [TestMethod]
    public void MoveTargets_and_MoveMenu_respect_HubMoveHeld_ordering_waiting_stays_and_root_step()
    {
        static bool CheckBool(bool value) => value;
        Assert.IsTrue(CheckBool(MoveMenu.HubMoveHeld), "F1 P8 is held by default");

        // With held = false (P8 enabled): own first, valid non-hub targets in hub order, hub server last.
        var unheld = MoveMenu.Rows(DecodeTargets(), held: false);
        CollectionAssert.AreEqual(new[] { "nova-box", "lead-box", "spare-1", "main-box" },
                                  unheld.Select(r => r.Server).ToArray());
        CollectionAssert.AreEqual(new[] { true, false, false, false }, unheld.Select(r => r.Here).ToArray());
        CollectionAssert.AreEqual(new[] { false, false, false, true }, unheld.Select(r => r.Hub).ToArray());
        CollectionAssert.AreEqual(new[] { false, false, false, true }, unheld.Select(r => r.Confirms).ToArray());
        CollectionAssert.AreEqual(new[] { false, false, false, true }, unheld.Select(r => r.Service).ToArray());

        MovePress PressOf(string server) => MoveMenu.Press(unheld.FirstOrDefault(r => r.Server == server));
        CollectionAssert.AreEqual(
            new[] { MovePress.Nothing, MovePress.Move, MovePress.Move, MovePress.Confirm, MovePress.Nothing },
            new[] { PressOf("nova-box"), PressOf("lead-box"), PressOf("spare-1"), PressOf("main-box"), PressOf("nowhere") });
        Assert.AreEqual(MovePress.RootStepFirst,
                        MoveMenu.Press(new MoveMenu.Row("main-box", false, true, false, false, false, true)));

        // With default HubMoveHeld (true): hub rows with share_hub or needsService are excluded, while a plain
        // already-shared hub server with service stays a normal target.
        static MoveTargets HubCase(bool share, string waits) =>
            JsonSerializer.Deserialize(
                $$"""{"db":"{{Db}}","agent":"nova","server":"nova-box","servers":[{"name":"main-box","kind":"linux","hub":true,"agents":1,"to":true,"why":[],"waits":{{waits}},"share_hub":{{(share ? "true" : "false")}}}]}""",
                AgentsJson.Default.MoveTargets)!;
        foreach (var (share, waits) in new[] { (true, "[\"service\"]"), (true, "[]"), (false, "[\"service\"]") })
        {
            var rows = MoveMenu.Rows(HubCase(share, waits));
            CollectionAssert.AreEqual(new[] { "nova-box" }, rows.Select(r => r.Server).ToArray());
            Assert.IsTrue(rows.All(r => MoveMenu.Press(r) == MovePress.Nothing));
        }
        var plainHub = MoveMenu.Rows(HubCase(false, "[]"));
        CollectionAssert.AreEqual(new[] { "nova-box", "main-box" }, plainHub.Select(r => r.Server).ToArray());
        Assert.AreEqual(MovePress.Move, MoveMenu.Press(plainHub[1]));

        // SendsAfterRootStep waits only for service / no_reading / offline.
        static MoveTarget Row(bool to, string why = "[]", string waits = "[]") =>
            JsonSerializer.Deserialize(
                $$"""{"name":"main-box","kind":"linux","hub":true,"agents":1,"to":{{(to ? "true" : "false")}},"why":{{why}},"waits":{{waits}}}""",
                AgentsJson.Default.MoveTarget)!;
        Assert.IsTrue(MoveMenu.SendsAfterRootStep(Row(true)));
        Assert.IsTrue(MoveMenu.SendsAfterRootStep(Row(true, waits: "[\"turn\"]")));
        Assert.IsFalse(MoveMenu.SendsAfterRootStep(Row(true, waits: "[\"service\"]")));
        Assert.IsFalse(MoveMenu.SendsAfterRootStep(Row(false, why: "[\"no_reading\"]")));
        Assert.IsFalse(MoveMenu.SendsAfterRootStep(Row(false, why: "[\"offline\"]")));
        Assert.IsTrue(MoveMenu.SendsAfterRootStep(Row(false, why: "[\"offline\",\"door_caller\"]")));
        Assert.IsTrue(MoveMenu.SendsAfterRootStep(null));

        // Stays disables OffersMoves when non-empty.
        Assert.IsTrue(DecodeTargets().OffersMoves);
        var stays = JsonSerializer.Deserialize(
            $$"""{"db":"{{Db}}","agent":"nova","server":"nova-box","servers":[],"stays":["logins"]}""",
            AgentsJson.Default.MoveTargets)!;
        Assert.IsFalse(stays.OffersMoves);

        // RefusalEnded clears only when target takes agent with no waits, or agent already runs there.
        var targets = DecodeTargets();
        Assert.IsTrue(MoveMenu.RefusalEnded("spare-1", targets));
        Assert.IsFalse(MoveMenu.RefusalEnded("lead-box", targets));
        Assert.IsFalse(MoveMenu.RefusalEnded("ops-box", targets));
        Assert.IsFalse(MoveMenu.RefusalEnded("nowhere", targets));
        Assert.IsTrue(MoveMenu.RefusalEnded("nova-box", targets));

        // Waiting move puts clock on target row and renders the right muted line.
        var waiting = DecodeTargets("""{"server":"spare-1","waits":["turn","job"]}""");
        CollectionAssert.AreEqual(new[] { "spare-1" }, MoveMenu.Rows(waiting).Where(r => r.WaitsHere).Select(r => r.Server).ToArray());
        Assert.AreEqual("Moves to spare-1 when its turn ends", MoveMenu.Line(waiting));
        Assert.AreEqual("Moves to spare-1 when spare-1 is free", MoveMenu.Line(DecodeTargets("""{"server":"spare-1","waits":["job"]}""")));
        Assert.AreEqual("Moves to spare-1 when spare-1 answers", MoveMenu.Line(DecodeTargets("""{"server":"spare-1","waits":["reading"]}""")));
        Assert.AreEqual("Moves to spare-1 when spare-1 is ready", MoveMenu.Line(DecodeTargets("""{"server":"spare-1","waits":["service"]}""")));
        Assert.IsNull(MoveMenu.Line(targets));
        Assert.IsNull(MoveMenu.Line(null));
    }

    /// <summary>**AgentRename validates names and tracks only open/failed rename jobs for that agent.** Bug:
    /// reserved names (<c>owner</c>, <c>hub</c>), uppercase or duplicate names slip through client-side, or a
    /// completed/unrelated job shows as an active rename failure.</summary>
    [TestMethod]
    public void AgentRename_validates_names_and_filters_server_jobs()
    {
        Assert.AreEqual("agent_rename", new string(AgentRename.Feature.AsSpan()));
        var team = new[] { "manager", "scout", "mia" };
        Assert.IsNull(AgentRename.Problem("max", "scout", team));
        Assert.IsNull(AgentRename.Problem("scout", "scout", team));
        Assert.AreEqual("An agent with this name exists.", AgentRename.Problem("mia", "scout", team));
        foreach (var bad in new[] { "Max", "m", "max ", "1max", "owner", "hub", "" })
            Assert.AreEqual("Use a name of 2 to 31 characters: a-z, 0-9 and -, starting with a letter.",
                            AgentRename.Problem(bad, "scout", team), bad);

        static string Job(string kind, string agent, string state, string? detail = null) =>
            $$"""{"id":7,"kind":"{{kind}}","agent":"{{agent}}","runtime":"codex","state":"{{state}}","step":"service","detail":{{(detail is null ? "null" : $"\"{detail}\"")}},"created":900,"updated":990}""";

        Assert.IsTrue(AgentRename.Job("scout", MakeServerList(jobJson: Job("rename", "scout", "running")))?.IsOpen == true);
        Assert.IsTrue(AgentRename.Job("scout", MakeServerList(jobJson: Job("rename", "scout", "queued")))?.IsOpen == true);
        var failed = AgentRename.Job("scout", MakeServerList(jobJson: Job("rename", "scout", "failed", "No network.")));
        Assert.AreEqual("failed", failed?.State);
        Assert.AreEqual("No network.", failed?.Detail);
        Assert.IsNull(AgentRename.Job("scout", MakeServerList(jobJson: Job("rename", "scout", "done"))));
        Assert.IsNull(AgentRename.Job("scout", MakeServerList(jobJson: Job("install", "scout", "running"))));
        Assert.IsNull(AgentRename.Job("scout", MakeServerList(jobJson: Job("prepare", "scout", "failed"))));
        Assert.IsNull(AgentRename.Job("nobody", MakeServerList(jobJson: Job("rename", "scout", "running"))));
        Assert.IsNull(AgentRename.Job("scout", null));
    }

    /// <summary>**AgentRemoval never offers deletion for the manager and names the server and staying agents.**
    /// Bug: Delete offered for the manager or on a hub without <c>agent_remove</c>, or confirmation omits co-located
    /// agents or uses wrong singular/plural grammar.</summary>
    [TestMethod]
    public void AgentRemoval_offers_only_non_managers_and_formats_confirmation_lines()
    {
        Assert.AreEqual("agent_remove", new string(AgentRemoval.Feature.AsSpan()));
        string[] features = [AgentRemoval.Feature, "servers"];
        Assert.IsTrue(AgentRemoval.Offered("worker", features));
        Assert.IsTrue(AgentRemoval.Offered("lead", features));
        Assert.IsFalse(AgentRemoval.Offered("manager", features));
        Assert.IsFalse(AgentRemoval.Offered("worker", ["servers"]));
        Assert.IsFalse(AgentRemoval.Offered("worker", null));
        Assert.IsFalse(AgentRemoval.Offered(null, features));

        Assert.AreEqual("Delete Juno?", AgentRemoval.Question("juno"));
        Assert.AreEqual("Its account and files on box go too.", AgentRemoval.Line("scout", MakeServerList()));
        Assert.AreEqual("Its account and files on box go too. Mia stays.",
                        AgentRemoval.Line("scout", MakeServerList("""["scout","mia"]""")));
        Assert.AreEqual("Its account and files on box go too. Scout and Leo stay.",
                        AgentRemoval.Line("mia", MakeServerList("""["scout","mia","leo"]""")));
        Assert.IsNull(AgentRemoval.Line("nobody", MakeServerList()));
        Assert.IsNull(AgentRemoval.Line("scout", null));
    }

    /// <summary>**RuntimeSwitch decodes leniently, formats machine/agent-aware reasons, tracks prepare jobs and
    /// confirms loaded provider state.** Bug: malformed <c>runtime_switch</c> or unsupported target (<c>grok</c>)
    /// breaks team decoding or reads as ready, or a stale/pending machine reading falsely confirms a switch.</summary>
    [TestMethod]
    public void RuntimeSwitch_and_ProviderState_decode_format_and_confirm_switches()
    {
        Assert.AreEqual("runtime_switch", new string(RuntimeSwitch.Feature.AsSpan()));
        Assert.AreEqual("server_prepare", new string(RuntimeSwitch.PrepareFeature.AsSpan()));
        Assert.AreEqual("Claude Code", RuntimeSwitch.ProviderName("claude"));
        Assert.AreEqual("Codex", RuntimeSwitch.ProviderName("codex"));
        Assert.AreEqual("Grok Build", RuntimeSwitch.ProviderName("grok"));
        Assert.AreEqual("Opencode", RuntimeSwitch.ProviderName("opencode"));
        Assert.AreEqual("Extra high", RuntimeSwitch.ReasoningName("xhigh"));
        Assert.AreEqual("High", RuntimeSwitch.ReasoningName("high"));
        Assert.AreEqual("Automatic", new string(RuntimeSwitch.AutomaticChoice.AsSpan()));

        static RuntimeSwitch Parse(string json) => JsonSerializer.Deserialize(json, AgentsJson.Default.RuntimeSwitch)!;

        // Busy with tasks, chats, and integer desktop task id.
        var busy = Parse("""{"to":"claude","ready":false,"missing":["agent_busy"],"busy":{"open_tasks":["T-90","T-91"],"chats_waiting":1,"desktop":42}}""");
        Assert.AreEqual("claude", busy.To);
        Assert.IsFalse(busy.Ready);
        Assert.AreEqual("T-42", busy.Busy?.Desktop);
        CollectionAssert.AreEqual(new[] { "Busy: 2 tasks open, 1 chat waiting, its desktop in use." },
                                  busy.Reasons("codex").ToArray());

        // Ready switch has no reasons and does not need setup.
        var ready = Parse("""{"to":"codex","ready":true,"missing":[],"busy":null}""");
        Assert.IsTrue(ready.Ready);
        Assert.IsFalse(ready.NeedsSetup);
        Assert.AreEqual(0, ready.Reasons("claude").Count);

        // Unreadable JSON and unsupported target ("grok") never throw and never count as ready.
        var unreadable = Parse("\"ready\"");
        Assert.IsFalse(unreadable.Ready);
        Assert.IsNull(unreadable.To);
        CollectionAssert.AreEqual(new[] { "Founderizer cannot tell yet." }, unreadable.Reasons("codex").ToArray());

        var grokTarget = Parse("""{"to":"grok","ready":true,"missing":[]}""");
        Assert.IsFalse(grokTarget.Ready);
        Assert.IsNull(grokTarget.To);

        // NeedsSetup and RowReasons name the machine and the agent.
        var setupNeeded = Parse("""{"to":"codex","ready":false,"missing":["runtime_not_installed","access_not_equivalent"]}""");
        Assert.IsTrue(setupNeeded.NeedsSetup);
        CollectionAssert.AreEqual(
            new[] { "Codex is not installed.", "Codex cannot do everything this agent does." },
            setupNeeded.Reasons("claude").ToArray());
        CollectionAssert.AreEqual(
            new[] { "Not installed on hub.", "Codex cannot do everything Studio does." },
            setupNeeded.RowReasons("claude", "hub", "studio").ToArray());

        // Unavailable checks offered + readiness.
        Assert.AreEqual("This hub cannot switch providers.", RuntimeSwitch.Unavailable(false, ready));
        Assert.AreEqual("No switch status yet.", RuntimeSwitch.Unavailable(true, null));
        Assert.IsNull(RuntimeSwitch.Unavailable(true, ready));

        // Shows(job): only prepare jobs for target runtime while open, failed, or done-with-NeedsSetup.
        ServerJob PrepareJob(string state, string runtime = "codex", string kind = "prepare") =>
            new(5, kind, state, 100, 110, Agent: "vps", Runtime: runtime);
        Assert.IsNotNull(setupNeeded.Shows(PrepareJob("running")));
        Assert.IsNotNull(setupNeeded.Shows(PrepareJob("failed")));
        Assert.IsNotNull(setupNeeded.Shows(PrepareJob("done")), "done stays visible until helper reading clears NeedsSetup");
        Assert.IsNull(ready.Shows(PrepareJob("done")), "once ready, done prepare job hides");
        Assert.IsNull(setupNeeded.Shows(PrepareJob("running", runtime: "claude")), "wrong runtime");
        Assert.IsNull(setupNeeded.Shows(PrepareJob("running", kind: "install")), "wrong job kind");

        // ProviderState confirms only on current reading with matching loaded runtime and settings_pending == false.
        static MachineStatus Machine(string? loaded, bool pending = false, double reported = 9970)
        {
            var rt = loaded is null ? "{}" : $$"""{"name":"{{loaded}}","signed_in":true}""";
            var json = $$"""{"agent":"vps","machine":"vps","role":"worker","update":{},"security":{},"os":{},"runtime":{{rt}},"reported_at":{{reported}},"settings_pending":{{(pending ? "true" : "false")}}}""";
            return JsonSerializer.Deserialize(json, ReadsJson.Default.MachineStatus)!;
        }
        var confirmed = new ProviderState("claude", Machine("claude"), 10_000);
        Assert.IsTrue(confirmed.IsConfirmed);
        Assert.IsNull(confirmed.SwitchingFrom);

        var switching = new ProviderState("claude", Machine("codex", pending: true), 10_000);
        Assert.IsFalse(switching.IsConfirmed);
        Assert.AreEqual("codex", switching.SwitchingFrom);

        Assert.IsFalse(new ProviderState("claude", Machine("claude", pending: true), 10_000).IsConfirmed);
        var stale = new ProviderState("claude", Machine("codex", reported: 9100), 10_000);
        Assert.IsFalse(stale.Known);
        Assert.IsFalse(stale.IsConfirmed);
        Assert.IsNull(stale.SwitchingFrom);
    }

    /// <summary>**AgentsClient sends exact move/rename/remove/prepare wire bodies and refuses bad inputs or mismatched
    /// receipts.** Bug: sending <c>share_hub: false</c> (which hub.py rejects with 400), accepting an unasked
    /// <c>root_step</c> receipt, omitting <c>agent</c> on <c>/prepare</c>, or accepting a receipt for another agent.</summary>
    [TestMethod]
    public async Task AgentsClient_move_rename_remove_and_prepare_validate_inputs_bodies_and_receipts()
    {
        // 1. MoveTargetsAsync validates db, agent, and response matching.
        var targetCalls = new FakeAgentsCalls
        {
            OnGet = route => route == "ui/team/agents/nova/move"
                ? new($$"""{"db":"{{Db}}","agent":"nova","server":"nova-box","servers":[]}""")
                : new($$"""{"db":"{{Db}}","agent":"other","server":"nova-box","servers":[]}"""),
        };
        var client = new AgentsClient(targetCalls);
        var targets = (await client.MoveTargetsAsync(Db, "nova")).Value!;
        Assert.AreEqual("nova-box", targets.Server);
        Assert.AreEqual(("ui/team/agents/nova/move", AgentsClient.MoveTargetsLimit), targetCalls.Gets[0]);
        await Assert.ThrowsExactlyAsync<HubException>(() => client.MoveTargetsAsync(Db, "juno"), "mismatched agent in response");
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.MoveTargetsAsync("other-db", "nova"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.MoveTargetsAsync("", "nova"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.MoveTargetsAsync(Db, "Nova"));

        // 2. MoveAgentAsync omits runtime and share_hub when absent/false, handles HubShareReceipt ONLY when shareHub: true.
        var moveCalls = new FakeAgentsCalls
        {
            OnPost = (_, body, _) => body.Contains("\"share_hub\":true", StringComparison.Ordinal)
                ? new($$"""{"ok":true,"request_id":"REQUEST","agent":"nova","server":"main-box","was":"nova-box","runtime":"claude","hub_shared":true,"root_step":true,"revision":"{{Rev1}}","sha256":"{{Sha2}}"}""")
                : new($$"""{"ok":true,"request_id":"REQUEST","agent":"nova","server":"spare-1","was":"nova-box","runtime":"claude","job":7,"revision":"{{Rev1}}","sha256":"{{Sha2}}"}"""),
        };
        var moveClient = new AgentsClient(moveCalls);
        var moved = (await moveClient.MoveAgentAsync("nova", "spare-1", Sha1)).Value!;
        Assert.IsInstanceOfType<MenuMoveResult.Moved>(moved);
        Assert.AreEqual(7, ((MenuMoveResult.Moved)moved).Receipt.Job);
        Assert.DoesNotContain("runtime", moveCalls.Posts[0].Body);
        Assert.DoesNotContain("share_hub", moveCalls.Posts[0].Body);

        var rootStep = (await moveClient.MoveAgentAsync("nova", "main-box", Sha1, shareHub: true)).Value!;
        Assert.IsInstanceOfType<MenuMoveResult.RootStep>(rootStep);
        Assert.Contains("\"share_hub\":true", moveCalls.Posts[1].Body);

        // Unasked root_step receipt (shareHub: false) MUST be refused.
        var unaskedCalls = new FakeAgentsCalls
        {
            OnPost = (_, _, _) => new($$"""{"ok":true,"request_id":"REQUEST","agent":"nova","server":"main-box","hub_shared":true,"root_step":true,"revision":"{{Rev1}}","sha256":"{{Sha2}}"}"""),
        };
        await Assert.ThrowsExactlyAsync<HubException>(() =>
            new AgentsClient(unaskedCalls).MoveAgentAsync("nova", "main-box", Sha1, shareHub: false));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => moveClient.MoveAgentAsync("Nova", "spare-1", Sha1));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => moveClient.MoveAgentAsync("nova", "bad server", Sha1));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => moveClient.MoveAgentAsync("nova", "spare-1", Sha1, runtime: "grok"));

        // 3. RenameAgentAsync sends name + optional spelling, maps was/agent -> OldName/Name, and rejects bad inputs/receipts.
        var renameCalls = new FakeAgentsCalls
        {
            OnPost = (_, body, _) => body.Contains("\"name\":\"scout\"", StringComparison.Ordinal)
                ? new($$"""{"ok":true,"request_id":"REQUEST","agent":"scout","was":"scout","server":null,"job":null,"revision":"{{Rev1}}","sha256":"{{Sha2}}","spelling":"Scout"}""")
                : new($$"""{"ok":true,"request_id":"REQUEST","agent":"max","was":"scout","server":"box","job":9,"revision":"{{Rev1}}","sha256":"{{Sha2}}","spelling":"Max"}"""),
        };
        var renameClient = new AgentsClient(renameCalls);
        var renamed = (await renameClient.RenameAgentAsync("scout", "max", Sha1, spelling: "Max")).Value!;
        Assert.AreEqual("scout", renamed.OldName);
        Assert.AreEqual("max", renamed.Name);
        Assert.AreEqual("Max", renamed.Spelling);
        Assert.AreEqual("box", renamed.Server);
        Assert.AreEqual(9, renamed.Job);
        Assert.AreEqual("ui/team/agents/scout/rename", renameCalls.Posts[0].Route);
        Assert.Contains("\"spelling\":\"Max\"", renameCalls.Posts[0].Body);

        var respelled = (await renameClient.RenameAgentAsync("scout", "scout", Sha1, spelling: "Scout")).Value!;
        Assert.IsNull(respelled.Server);
        Assert.IsNull(respelled.Job);
        Assert.AreEqual("Scout", respelled.Spelling);

        await Assert.ThrowsExactlyAsync<ArgumentException>(() => renameClient.RenameAgentAsync("scout", "scout", Sha1));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => renameClient.RenameAgentAsync("scout", "owner", Sha1));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => renameClient.RenameAgentAsync("scout", "max", Sha1, spelling: "Other"));

        // 4. RemoveAgentAsync handles both placed (with job) and unplaced (null server/job) agents.
        var removeCalls = new FakeAgentsCalls
        {
            OnPost = (route, _, _) => route == "ui/team/agents/juno/remove"
                ? new($$"""{"ok":true,"request_id":"REQUEST","agent":"juno","server":"box","job":12,"revision":"{{Rev1}}","sha256":"{{Sha2}}"}""")
                : new($$"""{"ok":true,"request_id":"REQUEST","agent":"mia","server":null,"job":null,"revision":"{{Rev1}}","sha256":"{{Sha2}}"}"""),
        };
        var removeClient = new AgentsClient(removeCalls);
        var removedPlaced = (await removeClient.RemoveAgentAsync("juno", Sha1)).Value!;
        Assert.AreEqual("box", removedPlaced.Server);
        Assert.AreEqual(12, removedPlaced.Job);
        var removedUnplaced = (await removeClient.RemoveAgentAsync("mia", Sha1)).Value!;
        Assert.IsNull(removedUnplaced.Server);
        Assert.IsNull(removedUnplaced.Job);
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => removeClient.RemoveAgentAsync("Juno", Sha1));

        // 5. PrepareRuntimeAsync sends {agent, runtime} to ui/servers/<server>/prepare and rejects invalid inputs/receipts.
        var prepareCalls = new FakeAgentsCalls
        {
            OnPost = (_, _, _) => new("""{"ok":true,"request_id":"REQUEST","agent":"vps","server":"worker-2","runtime":"codex","job":14}"""),
        };
        var prepareClient = new AgentsClient(prepareCalls);
        var prepared = (await prepareClient.PrepareRuntimeAsync("worker-2", "vps", "codex")).Value!;
        Assert.AreEqual(14, prepared.Job);
        Assert.AreEqual("ui/servers/worker-2/prepare", prepareCalls.Posts[0].Route);
        Assert.AreEqual("{\"agent\":\"vps\",\"runtime\":\"codex\"}", prepareCalls.Posts[0].Body);
        await Assert.ThrowsExactlyAsync<HubException>(() => prepareClient.PrepareRuntimeAsync("worker-3", "vps", "codex"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => prepareClient.PrepareRuntimeAsync("worker-2", "vps", "grok"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => prepareClient.PrepareRuntimeAsync("worker 2", "vps", "codex"));
    }
}
