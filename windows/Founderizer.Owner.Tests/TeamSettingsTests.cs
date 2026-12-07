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

/// <summary>**Team settings, reporting lines, vault controls, runtime models and ReportingTree layout** (Wave C L7a).
/// Every test names the believable bug that makes it fail. Example data only.</summary>
[TestClass]
public sealed class TeamSettingsTests
{
    private const string Db = "db-1";
    private static readonly string Sha1 = new('a', 64);
    private static readonly string Sha2 = new('b', 64);
    private static readonly string Sha3 = new('c', 64);
    private static readonly string Rev1 = new('d', 40);
    private static readonly string Rev2 = new('e', 40);

    private sealed class FakeAgentsCalls : IAgentsCalls
    {
        public string? Database { get; set; } = Db;
        public List<(string Route, IReadOnlyList<(string Name, string Value)>? Query, int Limit)> Gets { get; } = [];
        public List<(string Route, string Body, Guid RequestId)> Posts { get; } = [];
        public Func<string, int, OwnerAnswer<string>>? OnGet { get; set; }
        public Func<string, string, Guid, int, OwnerAnswer<string>>? OnPost { get; set; }

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type,
                                                IReadOnlyList<(string Name, string Value)>? query, int limit,
                                                CancellationToken cancel) where T : class
        {
            var index = Gets.Count;
            Gets.Add((route, query, limit));
            var raw = OnGet!(route, index);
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
            var index = Posts.Count;
            Posts.Add((route, serialized, id));
            var raw = OnPost!(route, serialized, id, index);
            if (raw.IsGenerationChanged) return Task.FromResult(OwnerAnswer<TAnswer>.GenerationChanged);
            var json = raw.Value!.Replace("REQUEST", id.ToString("D"), StringComparison.Ordinal);
            return Task.FromResult(new OwnerAnswer<TAnswer>(JsonSerializer.Deserialize(json, answerType)));
        }
    }

    private static TeamReading DecodeTeam(string json) =>
        JsonSerializer.Deserialize(json, AgentsJson.Default.TeamReading)!;

    private static string MakeTeamJson(string sha, string linesJson, string openTasksJson = "{}", string extra = "") =>
        $$"""{"db":"{{Db}}","revision":"{{Rev1}}","sha256":"{{sha}}","open_tasks":{{openTasksJson}},"lines":{{linesJson}}{{extra}}}""";

    private static string StandardLines(string workerModel = "\"sample\"", string workerEffort = "\"high\"",
                                        string workerCan = "[\"shell\",\"web\"]", string workerRole = "worker",
                                        string workerBoss = "manager") =>
        $$$"""
        [{"agent":"manager","role":"manager","reports_to":null},
         {"agent":"lead","role":"lead","reports_to":"manager"},
         {"agent":"worker","role":"{{{workerRole}}}","reports_to":"{{{workerBoss}}}","model":{{{workerModel}}},"effort":{{{workerEffort}}},"can":{{{workerCan}}},
          "screen":{"model":null,"effort":null}},
         {"agent":"busy","role":"worker","reports_to":"manager"}]
        """;

    /// <summary>**TeamLinesInput catches loops, missing/duplicate managers, workers as bosses, lead restrictions and
    /// open tasks, and orders its DFS tree from the manager.** Bug: a reporting-line cycle or a worker-under-worker
    /// graph accepted client-side, or a role change sent while the agent has open tasks, or vault/model fields leaked
    /// into a <c>POST /ui/team/lines</c> payload.</summary>
    [TestMethod]
    public void TeamLinesInput_validates_tree_rules_lead_rules_open_tasks_and_DFS_order()
    {
        var valid = new TeamLinesInput([
            new("worker", "worker", "lead"),
            new("manager", "manager", null),
            new("lead", "lead", "manager"),
        ]);
        Assert.IsTrue(valid.IsValid);
        CollectionAssert.AreEqual(new[] { "manager", "lead", "worker" }, valid.Tree.Select(t => t.Line.Agent).ToArray());
        CollectionAssert.AreEqual(new[] { 0, 1, 2 }, valid.Tree.Select(t => t.Depth).ToArray());

        var loop = new TeamLinesInput([
            new("manager", "manager", null),
            new("lead", "lead", "worker"),
            new("worker", "lead", "lead"),
        ]);
        Assert.AreEqual("Reporting lines cannot form a loop.", TeamLinesInput.Problem(loop.Lines));
        Assert.AreEqual(3, loop.Tree.Count);
        Assert.IsTrue(loop.Tree.All(t => t.Depth == 0));

        Assert.AreEqual("Each agent must report to the manager or a lead.",
                        TeamLinesInput.Problem([new("manager", "manager", null), new("a", "worker", "b"), new("b", "worker", "manager")]));
        Assert.AreEqual("The team must have one manager.",
                        TeamLinesInput.Problem([new("a", "worker", "b"), new("b", "worker", "a")]));
        Assert.AreEqual("The team must have one manager.",
                        TeamLinesInput.Problem([new("manager", "manager", "other"), new("other", "lead", "manager")]));
        Assert.AreEqual("The team contains an invalid or repeated agent.",
                        TeamLinesInput.Problem([new("manager", "manager", null), new("manager", "worker", "manager")]));

        var original = DecodeTeam(MakeTeamJson(Sha1,
            """[{"agent":"manager","role":"manager","reports_to":null,"vault":"file"},{"agent":"lead","role":"lead","reports_to":"manager"},{"agent":"worker","role":"worker","reports_to":"lead","vault":"broker"}]""",
            """{"worker":1}"""));

        // Reporting move with open tasks is allowed; role change with open tasks is refused; allowsLeads: false refuses role changes.
        var moveOnly = new TeamLinesInput([new("manager", "manager", null), new("lead", "lead", "manager"), new("worker", "worker", "manager")]);
        Assert.IsNull(moveOnly.Problem(original, allowsLeads: true));
        var roleChange = new TeamLinesInput([new("manager", "manager", null), new("lead", "lead", "manager"), new("worker", "lead", "manager")]);
        Assert.AreEqual("Worker has open tasks. Change its role when those tasks end.", roleChange.Problem(original, allowsLeads: true));

        var idle = DecodeTeam(MakeTeamJson(Sha1,
            """[{"agent":"manager","role":"manager","reports_to":null},{"agent":"lead","role":"lead","reports_to":"manager"},{"agent":"worker","role":"worker","reports_to":"lead"}]"""));
        Assert.IsNull(roleChange.Problem(idle, allowsLeads: true));
        Assert.AreEqual("Update the hub to change agent roles.", roleChange.Problem(idle, allowsLeads: false));

        var managerSwap = new TeamLinesInput([new("manager", "lead", "lead"), new("lead", "manager", null), new("worker", "worker", "lead")]);
        Assert.AreEqual("Refresh the team before saving.", managerSwap.Problem(idle, allowsLeads: true));

        // Serialization of TeamLinesInput carries only agent/role/reports_to (explicit null) and never vault/model.
        var fromTeam = TeamLinesInput.From(original.Lines);
        var payload = JsonSerializer.Serialize(fromTeam, AgentsJson.Default.TeamLinesInput);
        Assert.DoesNotContain("vault", payload);
        Assert.Contains("\"reports_to\":null", payload);
    }

    /// <summary>**AgentSettingEdit builds single-field requests, detects changes elsewhere and saves with 409 rebase.**
    /// Bug: a 409 conflict caused by another field changing loses the owner's click, OR a 409 caused by the same field
    /// changing silently overwrites the other writer's value, OR a non-stale 409 retries in a loop.</summary>
    [TestMethod]
    public async Task AgentSettingEdit_builds_requests_and_handles_409_rebase_and_changed_elsewhere()
    {
        var team = DecodeTeam(MakeTeamJson(Sha1, StandardLines(), """{"busy":1}"""));

        // Model edit keeps saved capabilities and omits screen.
        var modelReq = (AgentSettingRequest.Settings)new AgentSettingEdit.Model("small", null)
            .BuildRequest("worker", team, []);
        Assert.AreEqual("small", modelReq.Input.Model);
        Assert.IsNull(modelReq.Input.Effort);
        CollectionAssert.AreEqual(new[] { "shell", "web" }, modelReq.Input.Can.ToArray());
        Assert.IsNull(modelReq.Input.Screen);

        // Capabilities edit normalizes order and carries saved model/effort.
        var capReq = (AgentSettingRequest.Settings)new AgentSettingEdit.Capabilities(["browser", "web", "shell"])
            .BuildRequest("worker", team, []);
        Assert.AreEqual("sample", capReq.Input.Model);
        Assert.AreEqual("high", capReq.Input.Effort);
        CollectionAssert.AreEqual(new[] { "shell", "web", "browser" }, capReq.Input.Can.ToArray());

        // ReportsTo edit produces a Lines request touching only the target agent.
        var bossReq = (AgentSettingRequest.Lines)new AgentSettingEdit.ReportsTo("lead")
            .BuildRequest("worker", team, []);
        Assert.AreEqual("lead", bossReq.Input.Lines.Single(l => l.Agent == "worker").ReportsTo);
        Assert.AreEqual("manager", bossReq.Input.Lines.Single(l => l.Agent == "busy").ReportsTo);

        // Invalid model, open tasks on role change, and unknown agent throw SettingProblemException.
        Assert.ThrowsExactly<SettingProblemException>(() =>
            new AgentSettingEdit.Model("bad;cmd", null).BuildRequest("worker", team, []));
        var busyEx = Assert.ThrowsExactly<SettingProblemException>(() =>
            new AgentSettingEdit.Role("lead").BuildRequest("busy", team, []));
        Assert.AreEqual("Busy has open tasks. Change its role when those tasks end.", busyEx.Words);
        var missingEx = Assert.ThrowsExactly<SettingProblemException>(() =>
            new AgentSettingEdit.Role("lead").BuildRequest("unknown", team, []));
        Assert.AreEqual("Unknown is not in the team now.", missingEx.Words);

        // IsSaved and Changed detect same-field vs other-field edits.
        var before = team.LineOf("worker")!;
        var after = before with { Can = ["web", "shell"] };
        Assert.IsFalse(AgentSettingEdit.Changed(AgentSettingField.Capabilities, before, after));
        var afterCap = before with { Can = ["shell"] };
        Assert.IsTrue(AgentSettingEdit.Changed(AgentSettingField.Capabilities, before, afterCap));
        Assert.IsFalse(AgentSettingEdit.Changed(AgentSettingField.Model, before, afterCap));
        Assert.IsTrue(new AgentSettingEdit.Capabilities(["web", "shell"]).IsSaved(before, []));

        // 409 rebase scenario 1: another field (capabilities) changed on server -> rebase and save model!
        var rebaseCalls = new FakeAgentsCalls
        {
            OnGet = (_, i) => i == 0
                ? new(MakeTeamJson(Sha1, StandardLines(workerModel: "\"sample\"", workerCan: "[\"shell\",\"web\"]")))
                : new(MakeTeamJson(Sha2, StandardLines(workerModel: "\"sample\"", workerCan: "[\"shell\"]"))),
            OnPost = (_, _, _, i) => i == 0
                ? throw HubException.Refusal(409, null, "team.json changed", ManagerRename.TeamChanged)
                : new($$"""{"ok":true,"request_id":"REQUEST","agent":"worker","revision":"{{Rev2}}","sha256":"{{Sha3}}","changed":[{"field":"model","before":"sample","after":"small"},{"field":"effort","before":"high","after":null}],"updates_requested":["worker"],"settings_pending":true,"activation":null}"""),
        };
        var client = new AgentsClient(rebaseCalls);
        var rebased = await client.SaveEditAsync("worker", new AgentSettingEdit.Model("small", null), []);
        Assert.AreEqual(SettingSaveOutcomeKind.Saved, rebased.Kind);
        Assert.AreEqual(2, rebaseCalls.Posts.Count, "retried once against the newer team.json");
        Assert.Contains(Sha2, rebaseCalls.Posts[1].Body);
        Assert.Contains("\"can\":[\"shell\"]", rebaseCalls.Posts[1].Body);

        // 409 rebase scenario 2: same field (model) changed elsewhere to another value -> ChangedElsewhere!
        var clobberCalls = new FakeAgentsCalls
        {
            OnGet = (_, i) => i == 0
                ? new(MakeTeamJson(Sha1, StandardLines(workerModel: "\"sample\"")))
                : new(MakeTeamJson(Sha2, StandardLines(workerModel: "\"other-model\""))),
            OnPost = (_, _, _, _) => throw HubException.Refusal(409, null, "team.json changed", ManagerRename.TeamChanged),
        };
        var clobber = await new AgentsClient(clobberCalls).SaveEditAsync("worker", new AgentSettingEdit.Model("small", null), []);
        Assert.AreEqual(SettingSaveOutcomeKind.ChangedElsewhere, clobber.Kind);
        Assert.AreEqual(1, clobberCalls.Posts.Count, "never overwrites another writer's change to the same field");

        // 409 rebase scenario 3: same field already has the desired value -> Saved without a second POST!
        var alreadyCalls = new FakeAgentsCalls
        {
            OnGet = (_, i) => i == 0
                ? new(MakeTeamJson(Sha1, StandardLines(workerModel: "\"sample\"", workerEffort: "\"high\"")))
                : new(MakeTeamJson(Sha2, StandardLines(workerModel: "\"small\"", workerEffort: "null"))),
            OnPost = (_, _, _, _) => throw HubException.Refusal(409, null, "team.json changed", ManagerRename.TeamChanged),
        };
        var already = await new AgentsClient(alreadyCalls).SaveEditAsync("worker", new AgentSettingEdit.Model("small", null), []);
        Assert.AreEqual(SettingSaveOutcomeKind.Saved, already.Kind);
        Assert.AreEqual(1, alreadyCalls.Posts.Count);

        // 409 rebase scenario 4: non-stale 409 (same sha256 on re-read) -> stops immediately as Refused!
        var nonStaleCalls = new FakeAgentsCalls
        {
            OnGet = (_, _) => new(MakeTeamJson(Sha1, StandardLines())),
            OnPost = (_, _, _, _) => throw HubException.Refusal(409, null, "Shell box stays on."),
        };
        var refused = await new AgentsClient(nonStaleCalls).SaveEditAsync("worker", new AgentSettingEdit.Capabilities([]), []);
        Assert.AreEqual(SettingSaveOutcomeKind.Refused, refused.Kind);
        Assert.AreEqual("Shell box stays on.", refused.Reason);
        Assert.AreEqual(1, nonStaleCalls.Posts.Count, "same sha256 means the 409 was not a stale base");
    }

    /// <summary>**VaultAccessControl and LoginCreateControl gate changes on hub feature, role, broker callers and
    /// readiness.** Bug: revoking broker access when the broker cannot re-grant (<c>callers: false</c> or stale), or
    /// offering vault changes on the manager or in file mode, or returning raw snake_case codes to the owner.</summary>
    [TestMethod]
    public void VaultAccessControl_and_LoginCreateControl_enforce_paired_grant_revoke_and_plain_reasons()
    {
        var ready = new VaultGrant(true, []);
        var missing = new VaultGrant(false, ["agent_without_key", "no_vault_store"]);

        Assert.AreEqual(VaultAction.Revoke, new VaultAccessControl("worker", "broker", true, null, true).Action);
        Assert.AreEqual(VaultAction.Revoke, new VaultAccessControl("lead", "broker", true, null, true).Action);
        Assert.AreEqual(VaultAction.Grant, new VaultAccessControl("worker", "none", true, ready, true).Action);

        var blocked = new VaultAccessControl("worker", "none", true, missing, true);
        Assert.IsNull(blocked.Action);
        CollectionAssert.AreEqual(new[] { "This agent has no agent key yet.", "Its server has no vault store." },
                                  blocked.Reasons.ToArray());

        // Old or silent broker blocks BOTH grant and revoke and explains why.
        var oldBroker = new VaultAccessControl("worker", "broker", true, null, false);
        Assert.IsNull(oldBroker.Action);
        Assert.AreEqual("This server's vault needs its update before this access can change here.", oldBroker.Reasons[0]);
        var silentBroker = new VaultAccessControl("worker", "none", true, ready, null);
        Assert.IsNull(silentBroker.Action);
        Assert.AreEqual("Founderizer has no current answer from this server's vault, so this access cannot change here now.",
                        silentBroker.Reasons[0]);

        // Manager, file mode, and older hub offer no action and no waiting reason.
        foreach (var (role, vault, offered) in new[] { ("manager", "broker", true), ("worker", "file", true), ("worker", "broker", false) })
        {
            var ctrl = new VaultAccessControl(role, vault, offered, ready, false);
            Assert.IsNull(ctrl.Action);
            Assert.AreEqual(0, ctrl.Reasons.Count);
        }

        // BrokerCallers counts only in a current machine reading.
        static MachineStatus Machine(string securityJson, double reportedAt)
        {
            var json = $$"""{"agent":"studio","machine":"mac-studio","role":"worker","update":{},"runtime":{},"os":{},"reported_at":{{reportedAt}},"security":{{securityJson}}}""";
            return JsonSerializer.Deserialize(json, ReadsJson.Default.MachineStatus)!;
        }
        Assert.AreEqual(true, VaultAccessControl.BrokerCallers(Machine("""{"vault":{"mode":"broker","callers":true}}""", 1000), 1100));
        Assert.AreEqual(false, VaultAccessControl.BrokerCallers(Machine("""{"vault":{"mode":"broker","callers":false}}""", 1000), 1100));
        Assert.IsNull(VaultAccessControl.BrokerCallers(Machine("""{"vault":{"mode":"broker","callers":true}}""", 1000), 2000), "stale");
        Assert.IsNull(VaultAccessControl.BrokerCallers(Machine("""{"vault":{"mode":"broker"}}""", 1000), 1100), "older helper");

        // All vault missing codes map to distinct, plain sentences without underscores.
        var vaultCodes = new[]
        {
            "agent_without_key", "helper_without_broker_callers", "no_vault_store",
            "broker_status_unknown", "vault_store_mismatch", "broker_without_callers", "unknown_future_code",
        };
        var vaultWords = vaultCodes.Select(VaultAccessControl.Reason).ToArray();
        Assert.AreEqual(vaultCodes.Length, vaultWords.Distinct(StringComparer.Ordinal).Count());
        Assert.IsTrue(vaultWords.All(w => !w.Contains('_')));

        // LoginCreateControl rules.
        Assert.AreEqual("login_create", new string(LoginCreateControl.Feature.AsSpan()));
        var canSave = new LoginCreateControl("lead", true, true, null);
        Assert.AreEqual("Can save new logins.", canSave.Status);
        Assert.AreEqual(VaultAction.Revoke, canSave.Action);
        Assert.AreEqual(VaultAction.Grant, new LoginCreateControl("worker", false, true, ready).Action);
        var noCreates = new LoginCreateControl("worker", false, true,
            new VaultGrant(false, ["no_broker_access", "helper_without_login_create", "broker_status_unknown", "broker_without_creates", "other"]));
        Assert.IsNull(noCreates.Action);
        Assert.AreEqual("Cannot save new logins.", noCreates.Status);
        Assert.AreEqual("Set up this server's vault to save new logins.", noCreates.Reasons[3]);
        Assert.AreEqual("Founderizer cannot give this permission now.", noCreates.Reasons[4]);
        foreach (var hidden in new[]
                 {
                     new LoginCreateControl("manager", true, true, null),
                     new LoginCreateControl("worker", true, false, null),
                     new LoginCreateControl("worker", null, true, null),
                     new LoginCreateControl(null, true, true, null),
                 })
        {
            Assert.IsNull(hidden.Status);
            Assert.IsNull(hidden.Action);
            Assert.AreEqual(0, hidden.Reasons.Count);
        }
    }

    /// <summary>**RuntimeModels enforces freshness, runtime match, screen-model codex rule and effort fallback.**
    /// Bug: stale model list or a list from before a runtime switch used to offer models or validate settings, or
    /// switching models keeps an effort the new model does not offer.</summary>
    [TestMethod]
    public void RuntimeModels_checks_freshness_runtime_screen_support_and_effort_carryover()
    {
        static RuntimeModels Parse(string runtime, bool ok = true, bool otherNames = false)
        {
            var json = $$"""
                {"runtime":"{{runtime}}","ok":{{(ok ? "true" : "false")}},"read_at":1000,"source":"local","other_names":{{(otherNames ? "true" : "false")}},
                 "options":[{"model":"sample","display_name":"Sample","default":true,"efforts":["high","ultra"]},
                            {"model":"small","display_name":"Small","default":false,"efforts":["low"]}]}
                """;
            return JsonSerializer.Deserialize(json, AgentsJson.Default.RuntimeModels)!;
        }

        var codex = Parse("codex");
        Assert.IsTrue(codex.IsFor("codex"));
        Assert.IsFalse(codex.IsFor("claude"));
        Assert.IsFalse(codex.IsFor(null));
        Assert.IsFalse(Parse("codex", ok: false).IsFor("codex"));

        Assert.IsTrue(codex.Supports(new AgentSettingsInput(["shell"], "sample", "ultra"), 1100));
        Assert.IsTrue(codex.Supports(new AgentSettingsInput([], null, "high"), 1100));
        Assert.IsFalse(codex.Supports(new AgentSettingsInput([], "small", "high"), 1100));
        Assert.IsFalse(codex.Supports(new AgentSettingsInput([], "unknown", null), 1100));
        Assert.IsFalse(codex.Supports(new AgentSettingsInput([], "sample", null), 100_000), "stale list");
        Assert.IsTrue(codex.Supports(new AgentSettingsInput([]), 100_000), "clearing to defaults needs no fresh list");

        Assert.IsTrue(codex.SupportsScreen(new ScreenSettingsInput("sample", "high"), 1100));
        var claude = Parse("claude", otherNames: true);
        Assert.IsTrue(claude.Supports(new AgentSettingsInput([], "claude-full-name", "high"), 1100));
        Assert.IsFalse(claude.Supports(new AgentSettingsInput([], "another-provider", null), 1100));
        Assert.IsFalse(claude.SupportsScreen(new ScreenSettingsInput(null, null), 1100), "screen runtime is codex only");

        Assert.AreEqual("high", codex.Effort("high", "sample"));
        Assert.IsNull(codex.Effort("high", "small"));
        Assert.AreEqual("ultra", codex.Effort("ultra", null));
        Assert.IsNull(codex.Effort(null, "small"));
    }

    /// <summary>**ReportingTree computes the exact picture coordinates, Bezier controls, nested boxes, and unlinked
    /// fallback for demoted leads and cycles.** Bug: a cycle infinite-loops the layout, or a long lead name pushes
    /// lines past the next column, or box/node coordinates drift from the Mac's approved graph.</summary>
    [TestMethod]
    public void ReportingTree_computes_exact_geometry_nested_boxes_and_handles_cycles()
    {
        static ReportingLinePosition L(string agent, string role, string? boss) => new(agent, role, boss);
        static ReportingTree Tree(IReadOnlyList<ReportingLinePosition> lines) => new(lines, name => name.Length * 7.0);

        var team = new[]
        {
            L("manager", "manager", null), L("eng", "lead", "manager"), L("web", "worker", "eng"),
            L("mobile", "worker", "eng"), L("devops", "worker", "eng"), L("support", "worker", "manager"),
            L("marketing", "lead", "manager"), L("content", "worker", "marketing"), L("ads", "worker", "marketing"),
            L("research", "worker", "manager"),
        };

        var tree = Tree(team);
        Assert.AreEqual(680.0, tree.Width);
        Assert.AreEqual(406.0, tree.Height);
        Assert.AreEqual(new TreePoint(150.0, 223.0), tree.ManagerAt);
        Assert.AreEqual(new TreePoint(42.0, 223.0), tree.YouAt);
        double Y(string agent) => tree.Nodes.Single(n => n.Agent == agent).Y;
        CollectionAssert.AreEqual(new[] { 44.0, 90.0, 136.0 }, new[] { Y("web"), Y("mobile"), Y("devops") });
        Assert.AreEqual(90.0, Y("eng"));
        Assert.AreEqual(194.0, Y("support"));
        CollectionAssert.AreEqual(new[] { 252.0, 298.0 }, new[] { Y("content"), Y("ads") });
        Assert.AreEqual(275.0, Y("marketing"));
        Assert.AreEqual(356.0, Y("research"));
        CollectionAssert.AreEqual(
            new[] { new TreeRect(452.0, 24.0, 210.0, 132.0), new TreeRect(452.0, 232.0, 210.0, 86.0) },
            tree.Boxes.ToArray());

        Assert.AreEqual(10, tree.Lines.Count);
        Assert.AreEqual(new ReportingTree.Line(null, new(68.0, 223.0), new(124.0, 223.0)), tree.Lines[0]);
        var webLine = tree.Lines.Single(l => l.Agent == "web");
        Assert.AreEqual(new ReportingTree.Line("web", new(309.0, 90.0), new(448.0, 44.0)), webLine);
        var (c1, c2) = webLine.Controls;
        Assert.AreEqual(new TreePoint(384.5, 90.0), c1);
        Assert.AreEqual(new TreePoint(372.5, 44.0), c2);

        // Long lead label clamps at WordsMost (150) leaving >= 10 pts before next column.
        var longName = new string('e', 40);
        var longTeam = team.Select(x => x.Agent == "eng" ? L(longName, "lead", "manager")
            : x.ReportsTo == "eng" ? L(x.Agent, x.Role, longName) : x).ToList();
        var longWeb = Tree(longTeam).Lines.Single(l => l.Agent == "web");
        Assert.AreEqual(438.0, longWeb.From.X);
        Assert.IsTrue(longWeb.To.X - longWeb.From.X >= 10.0);

        // Demoted lead leaves its reports unlinked in column 1 below linked nodes.
        var demoted = team.Select(x => x.Agent == "eng" ? x with { Role = "worker" } : x).ToList();
        var demotedTree = Tree(demoted);
        Assert.AreEqual(1, demotedTree.Boxes.Count);
        foreach (var orphan in new[] { "web", "mobile", "devops" })
        {
            var node = demotedTree.Nodes.Single(n => n.Agent == orphan);
            Assert.AreEqual(1, node.Depth);
            Assert.IsFalse(node.Linked);
            Assert.IsFalse(demotedTree.Lines.Any(l => l.Agent == orphan));
        }

        // Cycle between leads terminates cleanly and places both unlinked with no boxes.
        var cycle = Tree([L("manager", "manager", null), L("a", "lead", "b"), L("b", "lead", "a"), L("c", "worker", "manager")]);
        CollectionAssert.AreEqual(new[] { "c", "a", "b" }, cycle.Nodes.Select(n => n.Agent).ToArray());
        CollectionAssert.AreEqual(new[] { true, false, false }, cycle.Nodes.Select(n => n.Linked).ToArray());
        Assert.AreEqual(0, cycle.Boxes.Count);

        // Lead under lead adds column 3 and nests its box inside the outer box.
        var deep = Tree([
            L("manager", "manager", null), L("eng", "lead", "manager"), L("web", "worker", "eng"),
            L("apps", "lead", "eng"), L("ios", "worker", "apps"), L("android", "worker", "apps"),
        ]);
        Assert.AreEqual(3, deep.Nodes.Single(n => n.Agent == "ios").Depth);
        Assert.AreEqual(ReportingTree.MarkX(3) + 218.0, deep.Width);
        Assert.AreEqual(2, deep.Boxes.Count);
        var outer = deep.Boxes.OrderByDescending(b => b.Width).First();
        var inner = deep.Boxes.OrderBy(b => b.Width).First();
        Assert.IsTrue(outer.Contains(inner));

        // Manager alone and team without manager.
        var alone = Tree([L("manager", "manager", null)]);
        Assert.AreEqual(0, alone.Nodes.Count);
        Assert.AreEqual(1, alone.Lines.Count);
        Assert.AreEqual(106.0, alone.Height);

        var headless = Tree([L("a", "worker", "b"), L("b", "worker", null)]);
        Assert.IsNull(headless.Manager);
        Assert.AreEqual(0, headless.Lines.Count);
        Assert.IsTrue(headless.Nodes.All(n => !n.Linked));
    }

    /// <summary>**Extended GET /ui/team fields decode leniently where the Mac uses <c>try?</c> and strictly on
    /// <c>ScreenSettingsInput</c>.** Bug: an unrecognized capability box or malformed <c>machines</c>/<c>default_models</c>
    /// breaks reading the whole team, or a half-formed <c>screen</c> object silently clears effort.</summary>
    [TestMethod]
    public void TeamReading_extended_fields_decode_leniently_and_ScreenSettingsInput_requires_both_keys()
    {
        var json = MakeTeamJson(Sha1, """
            [{"agent":"manager","role":"manager","reports_to":null,"boxes":{"on":["shell","web"],"offered":["shell","web","browser","warp"],"idle":["browser"],"stays_on":["shell"]}},
             {"agent":"worker","role":"worker","reports_to":"manager","model":"claude-example","effort":"high",
              "screen":{"model":"screen-example","effort":"low"},
              "reported_model":{"model":"claude-observed","effort":"high","at":1000},
              "reported_screen_model":{"model":"screen-observed","effort":null,"at":1100},
              "vault":"broker","vault_create":true,"expertise":["seo","ops"],"title":"Ops Lead","account":"plan-a",
              "boxes":"unexpected-string"}]
            """,
            extra: """
                ,"accounts":{"plan-a":{"provider":"anthropic","title":"Main","kind":123}},
                 "machines":{"hub":{"worker_user":"fleet","extra":1}},
                 "default_models":{"claude":{"model":"opus","effort":"high"}}
                """);
        var team = DecodeTeam(json);
        Assert.IsNull(team.Problem(Db));
        Assert.AreEqual(new AgentBoxes(["shell", "web"], ["shell", "web", "browser"], ["browser"], ["shell"]),
                        AgentBoxes.Of(team.LineOf("manager")));
        Assert.AreEqual(AgentBoxes.Default, AgentBoxes.Of(team.LineOf("worker")), "unreadable boxes falls back to the four");
        var worker = team.LineOf("worker")!;
        Assert.AreEqual("claude-example", worker.Model);
        Assert.AreEqual("screen-example", worker.Screen?.Model);
        Assert.AreEqual("claude-observed", worker.ReportedModel?.Model);
        Assert.AreEqual("screen-observed", worker.ReportedScreenModel?.Model);
        Assert.IsNull(worker.ReportedScreenModel?.Effort);
        Assert.AreEqual("broker", worker.Vault);
        Assert.AreEqual(true, worker.VaultCreate);
        Assert.AreEqual(new AgentIdentityInput("Ops Lead", ["seo", "ops"], "plan-a"), worker.Identity);
        Assert.AreEqual("fleet", team.Machines?["hub"].WorkerUser);
        Assert.AreEqual(new ModelDefault("opus", "high"), team.DefaultModelOf("claude"));
        Assert.AreEqual(new TeamAccount("anthropic", "Main", null, null, null, null), team.AccountOf("plan-a"));

        // Malformed machines/default_models never hide the team.
        var badMeta = DecodeTeam(MakeTeamJson(Sha1, """[{"agent":"manager","role":"manager","reports_to":null}]""",
            extra: ""","machines":"not-an-object","default_models":42"""));
        Assert.IsNull(badMeta.Machines);
        Assert.AreEqual(0, badMeta.DefaultModels!.Count);

        // ScreenSettingsInput strictly requires both model and effort keys.
        Assert.ThrowsExactly<JsonException>(() =>
            JsonSerializer.Deserialize("""{"model":"screen-example"}""", AgentsJson.Default.ScreenSettingsInput));

        // AgentSettingsInput.Changes omits screen when unchanged and keeps explicit nulls when clearing.
        var saved = new AgentSettingsInput(["shell", "screen"], "claude-example", "high", new ScreenSettingsInput("screen-example", "low"));
        var changedModel = saved with { Model = "claude-new" };
        Assert.IsTrue(changedModel.Differs(saved));
        Assert.IsNull(changedModel.Changes(saved).Screen);
        var clearedScreen = saved with { Screen = new ScreenSettingsInput(null, null) };
        var screenJson = JsonSerializer.Serialize(clearedScreen.Changes(saved), AgentsJson.Default.AgentSettingsInput);
        Assert.Contains("\"screen\":{\"model\":null,\"effort\":null}", screenJson);

        // AgentIdentityInput normalization trims title, lowercases/deduplicates tags, and validates against known accounts.
        var identity = new AgentIdentityInput("  Acme Support  ", [" SEO ", "ops", "seo", ""], "plan-a");
        Assert.AreEqual(new AgentIdentityInput("Acme Support", ["seo", "ops"], "plan-a"), identity.Normalized);
        Assert.IsTrue(identity.IsValid(new HashSet<string> { "plan-a" }));
        Assert.IsFalse(identity.IsValid(new HashSet<string> { "other" }));
        Assert.IsNull(new AgentIdentityInput("   ").Normalized.Title);
    }

    /// <summary>**Single-field helpers rebase once on 409 <c>team_changed</c>, while whole-form saves NEVER auto-rebase.**
    /// Bug: whole-form saves (<c>SaveLinesAsync</c>, <c>SaveSettingsAsync</c>, <c>SaveIdentityAsync</c>) blindly rebasing
    /// and silently dropping concurrent edits, OR single-field toggles failing on a benign concurrent commit, OR a forged
    /// receipt for another agent/field being accepted.</summary>
    [TestMethod]
    public async Task AgentsClient_rebases_single_fields_on_409_and_never_auto_rebases_whole_forms()
    {
        // 1. Single-field rebase succeeds for active, vault, vault_create and runtime.
        foreach (var (field, wireAfter, invoke) in new (string Field, string After, Func<AgentsClient, Task<OwnerAnswer<TeamSettingsReceipt>>> Call)[]
                 {
                     ("active", "true", c => c.SetActiveWithRebaseAsync("worker", true, Sha1)),
                     ("vault", "\"broker\"", c => c.SetVaultAccessWithRebaseAsync("worker", VaultAccess.Broker, Sha1)),
                     ("vault_create", "true", c => c.SetLoginCreateWithRebaseAsync("worker", true, Sha1)),
                     ("runtime", "\"claude\"", c => c.SwitchRuntimeWithRebaseAsync("worker", "claude", Sha1)),
                 })
        {
            var calls = new FakeAgentsCalls
            {
                OnGet = (_, _) => new(MakeTeamJson(Sha2, StandardLines())),
                OnPost = (_, _, _, i) =>
                {
                    if (i == 0) throw HubException.Refusal(409, null, "team.json changed", ManagerRename.TeamChanged);
                    var activation = field == "active" ? """{"check":5,"checked_at":1763700100}""" : "null";
                    return new($$"""{"ok":true,"request_id":"REQUEST","agent":"worker","revision":"{{Rev2}}","sha256":"{{Sha3}}","changed":[{"field":"{{field}}","before":null,"after":{{wireAfter}}}],"updates_requested":["worker"],"settings_pending":false,"activation":{{activation}}}""");
                },
            };
            var answer = await invoke(new AgentsClient(calls));
            Assert.IsNotNull(answer.Value, field);
            Assert.AreEqual(2, calls.Posts.Count, $"{field}: retried once with fresh SHA-256");
            Assert.Contains(Sha1, calls.Posts[0].Body);
            Assert.Contains(Sha2, calls.Posts[1].Body);
            Assert.AreNotEqual(calls.Posts[0].RequestId, calls.Posts[1].RequestId, "rebased send uses a new request id");
        }

        // 2. Non-team_changed 409 (e.g. open tasks) is NOT rebased by single-field helpers.
        var busyCalls = new FakeAgentsCalls
        {
            OnPost = (_, _, _, _) => throw HubException.Refusal(409, null, "Worker has open tasks."),
        };
        await Assert.ThrowsExactlyAsync<HubException>(() => new AgentsClient(busyCalls).SetActiveWithRebaseAsync("worker", false, Sha1));
        Assert.AreEqual(0, busyCalls.Gets.Count, "domain 409 must not trigger a re-read/rebase");

        // 3. Whole-form saves NEVER auto-rebase on 409 team_changed.
        var wholeCalls = new FakeAgentsCalls
        {
            OnPost = (_, _, _, _) => throw HubException.Refusal(409, null, "team.json changed", ManagerRename.TeamChanged),
        };
        var wholeClient = new AgentsClient(wholeCalls);
        var lines = new TeamLinesInput([new("manager", "manager", null), new("worker", "worker", "manager")]);
        await Assert.ThrowsExactlyAsync<HubException>(() => wholeClient.SaveLinesAsync(lines, Sha1));
        await Assert.ThrowsExactlyAsync<HubException>(() => wholeClient.SaveSettingsAsync("worker", new AgentSettingsInput(["shell"]), Sha1));
        await Assert.ThrowsExactlyAsync<HubException>(() => wholeClient.SaveIdentityAsync("worker", new AgentIdentityInput("Ops", ["ops"]), Sha1));
        Assert.AreEqual(0, wholeCalls.Gets.Count, "whole-form saves must never auto-rebase");
        Assert.AreEqual(3, wholeCalls.Posts.Count);

        // 4. SaveIdentity sends explicit nulls for cleared title/account, and rejects receipts changing unrelated fields.
        var idCalls = new FakeAgentsCalls
        {
            OnPost = (_, _, _, _) => new($$"""{"ok":true,"request_id":"REQUEST","agent":"worker","revision":"{{Rev2}}","sha256":"{{Sha2}}","changed":[{"field":"title","before":"Old","after":null},{"field":"expertise","before":[],"after":["seo"]}],"updates_requested":[],"settings_pending":false,"activation":null}"""),
        };
        var idRes = await new AgentsClient(idCalls).SaveIdentityAsync("worker", new AgentIdentityInput("   ", ["SEO"], ""), Sha1);
        Assert.IsNotNull(idRes.Value);
        Assert.Contains("\"title\":null", idCalls.Posts[0].Body);
        Assert.Contains("\"account\":null", idCalls.Posts[0].Body);
        Assert.Contains("\"expertise\":[\"seo\"]", idCalls.Posts[0].Body);

        // Forged receipt changing another field (e.g. vault) fails receipt match on settings save.
        var forgedCalls = new FakeAgentsCalls
        {
            OnPost = (_, _, _, _) => new($$"""{"ok":true,"request_id":"REQUEST","agent":"worker","revision":"{{Rev2}}","sha256":"{{Sha2}}","changed":[{"field":"vault","before":"none","after":"broker"}],"updates_requested":["worker"],"settings_pending":false,"activation":null}"""),
        };
        await Assert.ThrowsExactlyAsync<HubException>(() =>
            new AgentsClient(forgedCalls).SaveSettingsAsync("worker", new AgentSettingsInput(["shell"]), Sha1));
    }
}
