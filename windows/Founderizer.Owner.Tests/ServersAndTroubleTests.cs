using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Servers;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>Break-first tests for <see cref="ServerRules"/>, <see cref="ServerLoad"/>, <see cref="MachineConnection"/>,
/// <see cref="ServerStanding"/>, <see cref="VerifyChecklist"/>, <see cref="FleetTrouble"/> and
/// <see cref="TroublePrompt"/>.</summary>
[TestClass]
public sealed class ServersAndTroubleTests
{
    private static readonly ScreenContext UtcInvariant = new(TimeZoneInfo.Utc, CultureInfo.InvariantCulture);

    private static MachineStatus DecodeMachine(string json) =>
        JsonSerializer.Deserialize(json, ReadsJson.Default.MachineStatus)!;

    private static ServerEntry MakeServer(
        string name = "worker-3",
        string? kind = "linux",
        IReadOnlyList<string>? agents = null,
        bool joined = true,
        bool hub = false,
        bool available = true,
        IReadOnlyList<string>? why = null,
        double? reportedAt = 1000,
        bool stale = false,
        bool? current = true,
        ReadingSecurity? security = null,
        ServerJob? job = null,
        IReadOnlyList<string>? modelProviders = null) =>
        new(
            Name: name,
            Hub: hub,
            Joined: joined,
            Agents: agents ?? [],
            Available: available,
            Why: why ?? [],
            Kind: kind,
            Address: "100.64.0.10",
            User: "fleet",
            Reading: reportedAt is { } at
                ? new ServerReading("server", new ReadingSystem("Ubuntu 24.04", "6.8"),
                    new Dictionary<string, ReadingRuntime>(), at, stale, "abc", current, security, "fleet")
                : null,
            Job: job,
            ModelProviders: modelProviders);

    private static MachineStatus MakeMachine(
        string agent,
        string? machine = null,
        string role = "worker",
        string updateState = "current",
        string? updateDetail = null,
        double? reportedAt = 1000,
        bool? signedIn = true,
        string? runtimeName = "Codex",
        bool? rebootRequired = null,
        bool? releaseRefused = null,
        MachineCheck? check = null,
        string osJson = """{"name":"Ubuntu 24.04","kernel":"6.8"}""")
    {
        var securityJson = rebootRequired is { } r
            ? $"{{\"reboot_required\":{(r ? "true" : "false")}}}"
            : "{}";
        using var secDoc = JsonDocument.Parse(securityJson);
        using var osDoc = JsonDocument.Parse(osJson);
        return new MachineStatus(
            Agent: agent,
            Machine: machine ?? agent,
            Role: role,
            Update: new MachineUpdate(updateState, updateDetail),
            Security: secDoc.RootElement.Clone(),
            Runtime: new MachineRuntime(runtimeName, "1.0", signedIn),
            Os: osDoc.RootElement.Clone(),
            ReportedAt: reportedAt,
            Check: check,
            ReleaseRefused: releaseRefused);
    }

    // ------------------------------------------------------------ Servers, Load, Access, Hardening, Security

    /// <summary>Bug: lenient load/access/hardening fields fail the server list, CPU exceeds 100%, 89.9% fails IsHigh,
    /// or LoadWords drifts from Swift rounding.</summary>
    [TestMethod]
    public void ServerLoad_ServerAccess_HubHardening_and_LoadWords_decode_leniently_and_format_accurately()
    {
        var list = JsonSerializer.Deserialize("""
            {"db":"db","time":1000,"servers":[
              {"name":"worker-2","kind":"linux","address":"100.64.0.2","hub":true,"joined":false,"agents":[],"available":false,"why":["hub_machine"],
               "install_ended":"100.64.0.2","model_providers":["google","own"],
               "load":{"cpu_percent":250,"memory_used":1000000000,"memory_total":4000000000,"disk_used":12745678848,"disk_total":80290492416,"at":1000},
               "hardening":{"ssh_keys_only":true,"npm_rule":true,"memory_guard":true,"restart_guard":false,"at":995,"claimed_at":500},
               "access":{"ssh":{"user":"root","port":22}}},
              {"name":"broken","kind":"linux","hub":false,"joined":true,"agents":[],"available":true,"why":[],
               "load":"not an object","access":{"ssh":null}},
              {"name":"old","kind":null,"hub":false,"joined":true,"agents":[],"available":true,"why":[]}
            ]}
            """, ReadsJson.Default.ServerList)!;

        var first = list.Servers[0];
        Assert.AreEqual("100.64.0.2", first.InstallEnded);
        Assert.IsTrue(first.TakesModelAccounts);

        var load = first.ReadLoad()!;
        Assert.AreEqual(100.0, load.Cpu);
        Assert.AreEqual(25.0, load.Memory);
        Assert.IsTrue(load.IsCurrent(1000));
        Assert.IsFalse(load.IsCurrent(1700));
        Assert.AreEqual("16%", LoadWords.Percent(load.Disk!.Value));
        Assert.IsTrue(ServerLoad.IsHigh(89.9));
        Assert.IsFalse(ServerLoad.IsHigh(89.4));
        Assert.AreEqual("11.9 of 74.8 GB used", LoadWords.Used(12_745_678_848, 80_290_492_416, CultureInfo.InvariantCulture));
        Assert.AreEqual("640 MB", LoadWords.Memory(640 * 1024.0 * 1024.0, CultureInfo.InvariantCulture));
        Assert.AreEqual("1.0 GB", LoadWords.Memory(1024 * 1024.0 * 1024.0, CultureInfo.InvariantCulture));

        var hardening = first.ReadHardening()!;
        Assert.AreEqual(true, hardening.SshKeysOnly);
        Assert.AreEqual(true, hardening.MemoryGuard);
        Assert.AreEqual(false, hardening.RestartGuard);
        Assert.IsTrue(hardening.IsCurrent(1000));

        var access = first.ReadAccess()!;
        Assert.IsTrue(access.IsRead);
        Assert.AreEqual("root", access.Ssh!.User);
        Assert.AreEqual(22, access.Ssh.Port);

        // Broken load yields all-null ServerLoad (not null); {"ssh": null} yields IsRead=true with null Ssh.
        var broken = list.Servers[1];
        Assert.AreEqual(new ServerLoad(null, null, null, null, null, null), broken.ReadLoad());
        var noSsh = broken.ReadAccess()!;
        Assert.IsTrue(noSsh.IsRead);
        Assert.IsNull(noSsh.Ssh);

        // Missing kind falls back to machine OS name in ReportsLinux.
        var old = list.Servers[2];
        Assert.IsNull(old.ReadLoad());
        Assert.IsTrue(old.ReportsLinux([MakeMachine("a", machine: "old", osJson: """{"name":"Ubuntu 24.04"}""")]));
        Assert.IsFalse(old.ReportsLinux([MakeMachine("a", machine: "old", osJson: """{"name":"macOS 15.6"}""")]));
        Assert.IsFalse(old.ReportsLinux([]));
    }

    /// <summary>Bug: Mac firewall off or unattended_upgrades off is flagged as a fault (regression of 37333d02ee), or
    /// Linux stalled security updates (&gt; 3 days old) report as Automatic instead of Stalled.</summary>
    [TestMethod]
    public void SecurityParts_treats_Mac_firewall_off_as_no_fault_and_flags_Linux_stalled_updates()
    {
        const double day = 86_400;
        const double now = 10 * day;

        var mac = MakeServer("mac-studio", kind: "mac");
        var macParts = mac.SecurityParts(new ReadingSecurity(UnattendedUpgrades: false, Firewall: "inactive", Tailscale: true), now);
        Assert.AreEqual(1, macParts.Count);
        Assert.AreEqual("Private network", macParts[0].Name);
        Assert.AreEqual(true, macParts[0].On);

        var linux = MakeServer("worker-3", kind: "linux");
        var linuxParts = linux.SecurityParts(
            new ReadingSecurity(UnattendedUpgrades: true, Firewall: "inactive", Tailscale: true, UpgradedAt: now - 4 * day),
            now);
        Assert.AreEqual(3, linuxParts.Count);
        Assert.AreEqual(false, linuxParts[1].On);
        Assert.AreEqual(false, linuxParts[2].On);
        Assert.AreEqual(ServerRules.Stalled, linuxParts[2].Words);
        Assert.AreEqual("Firewall off, Security updates stalled", ServerRules.OffWords(linuxParts));
    }

    /// <summary>Bug: ServerRules.Reason misses manager_alone (e3dba17d9c), ServerRules.Mark draws a mark for Connected,
    /// ServerRules.Renames guesses on ambiguous addresses, or Offered exposes Macs/occupied servers to restricted models.</summary>
    [TestMethod]
    public void Servers_helpers_cover_reasons_states_marks_renames_names_offered_and_card_layout()
    {
        Assert.AreEqual("The fleet manager runs there, and it runs alone.", ServerRules.Reason("manager_alone"));
        Assert.AreEqual("It takes another agent once Founderizer there is updated.", ServerRules.Reason("has_agent"));
        Assert.AreEqual("It cannot take an agent now.", ServerRules.Reason("future_code"));

        Assert.IsNull(ServerRules.Mark((ServerRules.Connected, false)));
        Assert.AreEqual(ServerMark.Update, ServerRules.Mark((ServerRules.UpdateAvailable, false)));
        Assert.AreEqual(ServerMark.Attention, ServerRules.Mark(("Sign-in needed", true)));
        Assert.AreEqual(ServerMark.Working, ServerRules.Mark(("Installing Scout…", false)));
        Assert.AreEqual(ServerMark.Unknown, ServerRules.Mark((ServerRules.LastReading, false)));

        Assert.AreEqual("server-4", ServerRules.SuggestedName(["server-2", "server-3"]));
        Assert.IsNull(ServerRules.NameProblem("server-2", []));
        Assert.AreEqual("A server has this name.", ServerRules.NameProblem("vps", ["vps"]));
        Assert.IsNotNull(ServerRules.NameProblem("Big Box", []));

        Assert.IsNull(ServerRules.AgentNameProblem("kai", ["leo"]));
        Assert.AreEqual("An agent with this name exists.", ServerRules.AgentNameProblem("leo", ["leo"]));
        Assert.IsNotNull(ServerRules.AgentNameProblem("owner", []));
        Assert.AreEqual("Select a server.", ServerRules.AgentProblem("kai", null, []));
        Assert.AreEqual(ServerRules.Reason("manager_alone"),
            ServerRules.AgentProblem("kai", MakeServer(available: false, why: ["manager_alone"]), []));

        // Offered filters by model account support and alone constraint.
        var old = MakeServer("old", agents: ["leo"]);
        var shared = MakeServer("shared", agents: ["leo"], modelProviders: ["google", "own"]);
        var empty = MakeServer("empty", modelProviders: ["google", "own"]);
        var mini = MakeServer("mini", kind: "mac", modelProviders: ["google"]);
        ServerEntry[] open = [old, shared, empty, mini];
        CollectionAssert.AreEqual(new[] { "old", "shared", "empty", "mini" }, ServerRules.Offered(open, onAccount: false, alone: false).Select(s => s.Name).ToArray());
        CollectionAssert.AreEqual(new[] { "shared", "empty" }, ServerRules.Offered(open, onAccount: true, alone: false).Select(s => s.Name).ToArray());
        CollectionAssert.AreEqual(new[] { "empty" }, ServerRules.Offered(open, onAccount: true, alone: true).Select(s => s.Name).ToArray());

        // Renames tracks unambiguous IP moves and refuses ambiguous ones.
        var moves = ServerRules.Renames(
            new Dictionary<string, string> { ["hub"] = "100.64.0.1", ["vps"] = "100.64.0.2", ["a"] = "100.64.0.9", ["b"] = "100.64.0.9" },
            new Dictionary<string, string> { ["worker-1"] = "100.64.0.1", ["worker-2"] = "100.64.0.2", ["c"] = "100.64.0.9" });
        Assert.AreEqual(2, moves.Count);
        Assert.AreEqual("worker-1", moves["hub"]);
        Assert.AreEqual("worker-2", moves["vps"]);

        // Age uses singular for 1 of a unit.
        Assert.AreEqual("1 second ago", ServerRules.Age(999, 1000));
        Assert.AreEqual("10 seconds ago", ServerRules.Age(990, 1000));
        Assert.AreEqual("1 minute ago", ServerRules.Age(900, 1000));
        Assert.AreEqual("2 hours ago", ServerRules.Age(0, 7200));

        // ServerCardLayout orders candidates widest-first and omits the second wide option when already narrow.
        var parts = new ServerCardParts(Percent: 30, Label: 28, Figures: 156, AccountLeast: 74);
        Assert.AreEqual(68.0, parts.BeforeRole);
        Assert.AreEqual(34.0, parts.RoleToAccount);
        Assert.AreEqual(34.0, parts.End);
        Assert.AreEqual(188.0, parts.Cells(2, parts.WideCell));
        Assert.AreEqual(0.0, parts.Cells(0, parts.WideCell));
        Assert.AreEqual(116.0, parts.CompactCell(meters: true));
        Assert.AreEqual(64.0, parts.CompactCell(meters: false));
        var wideCandidates = ServerCardLayout.Candidates(140, 170, parts);
        Assert.AreEqual(4, wideCandidates.Count);
        Assert.AreEqual(new ServerCardLayout(ServerCardMode.Wide, 96, 156, true), wideCandidates[1]);
        Assert.AreEqual(3, ServerCardLayout.Candidates(40, 90, parts).Count);
    }

    /// <summary>Bug: install/prepare/remove jobs produce wrong words or include a Linux user step on a Mac.</summary>
    [TestMethod]
    public void JobWords_InstallLine_Steps_and_ProviderWords_cover_all_job_kinds()
    {
        var install = new ServerJob(1, "install", "running", 1, 2, Agent: "scout", Runtime: "codex", Step: "user");
        Assert.AreEqual("The OS user of Scout on the server.", ServerRules.JobWords(install));
        CollectionAssert.AreEqual(new[] { "user", "runtime", "checkout", "service", "sign_in" }, ServerRules.Steps(install).Select(s => s.Id).ToArray());
        CollectionAssert.AreEqual(new[] { "runtime", "checkout", "service", "sign_in" }, ServerRules.Steps(install, onMac: true).Select(s => s.Id).ToArray());

        var remove = new ServerJob(2, "remove", "queued", 1, 2, Agent: "scout");
        Assert.AreEqual("The server starts to remove Scout in a few seconds.", ServerRules.JobWords(remove));
        Assert.AreEqual("The files of Scout.", ServerRules.RemovalWords(new ServerJob(2, "remove", "running", 1, 2, Step: "files"), "Scout"));
        CollectionAssert.AreEqual(new[] { "service", "files", "user" }, ServerRules.Steps(remove).Select(s => s.Id).ToArray());
        CollectionAssert.AreEqual(new[] { "service", "files" }, ServerRules.Steps(remove, onMac: true).Select(s => s.Id).ToArray());

        var prepare = new ServerJob(3, "prepare", "running", 1, 2, Agent: "scout", Runtime: "codex", Step: "runtime");
        CollectionAssert.AreEqual(new[] { "runtime", "sign_in" }, ServerRules.Steps(prepare).Select(s => s.Id).ToArray());

        using var signInNone = JsonDocument.Parse("\"none\"");
        var accountInstall = new ServerJob(4, "install", "running", 1, 2, Agent: "iris", SignIn: signInNone.RootElement.Clone());
        Assert.IsTrue(accountInstall.HasNoSignIn);
        CollectionAssert.AreEqual(new[] { "user", "checkout", "runtime", "service" }, ServerRules.Steps(accountInstall).Select(s => s.Id).ToArray());
        CollectionAssert.AreEqual(new[] { "checkout", "runtime", "service" }, ServerRules.Steps(accountInstall, onMac: true).Select(s => s.Id).ToArray());

        // ServerRules.State covers install/remove/prepare jobs and UpdateAvailable.
        Assert.AreEqual(("Sign-in needed", true),
            ServerRules.State(MakeServer(agents: ["scout"], job: install with { State = "needs_owner" }), [], 1000, fresh: true));
        Assert.AreEqual(("Installing Scout…", false),
            ServerRules.State(MakeServer(agents: ["scout"], job: install), [], 1000, fresh: true));
        Assert.AreEqual(("Install of Scout failed", true),
            ServerRules.State(MakeServer(agents: ["scout"], job: install with { State = "failed" }), [], 1000, fresh: true));
        Assert.AreEqual(("Removing Scout…", false),
            ServerRules.State(MakeServer(job: remove with { State = "running" }), [], 1000, fresh: true));
        Assert.AreEqual(("Removal of Scout failed", true),
            ServerRules.State(MakeServer(job: remove with { State = "failed" }), [], 1000, fresh: true));
        Assert.AreEqual(("Preparing Codex for Scout…", false),
            ServerRules.State(MakeServer(agents: ["scout"], job: prepare), [], 1000, fresh: true));
        Assert.AreEqual(("Sign-in needed", true),
            ServerRules.State(MakeServer(agents: ["scout"], job: prepare with { State = "needs_owner" }), [], 1000, fresh: true));
        Assert.AreEqual((ServerRules.Connected, false),
            ServerRules.State(MakeServer(agents: ["scout"], job: prepare with { State = "failed" }), [], 1000, fresh: true));
        Assert.AreEqual((ServerRules.UpdateAvailable, false),
            ServerRules.State(MakeServer(current: false), [], 1000, fresh: true));
        Assert.AreEqual((ServerRules.LastReading, false),
            ServerRules.State(MakeServer(job: install), [], 1000, fresh: false));

        Assert.AreEqual("Gemini did not install: box could not reach the internet. Try again when it can.",
            ServerRules.InstallLine("install_offline", new Dictionary<string, string> { ["provider"] = "Gemini", ["server"] = "box" }));
        Assert.IsNull(ServerRules.InstallLine("unknown_code", new Dictionary<string, string>()));

        Assert.AreEqual("Not installed", ServerRules.ProviderWords(null));
        Assert.AreEqual(MarkState.Bad, ServerRules.ProviderMark(null));
        Assert.AreEqual("2.1 · Signed in", ServerRules.ProviderWords(new ReadingRuntime("2.1", true)));
        Assert.AreEqual(MarkState.Good, ServerRules.ProviderMark(new ReadingRuntime("2.1", true)));
        Assert.AreEqual(MarkState.Unknown, ServerRules.ProviderMark(new ReadingRuntime("2.1", null)));
    }

    /// <summary>Bug: extended MachineStatus wire fields (access, needs, models, screen_models, settings, use, security, os)
    /// fail deserialization, lose vault/desktop facts, or disagree on IsBehind/UpdatesThroughHub/RefusedRelease.</summary>
    [TestMethod]
    public void MachineStatus_extended_fields_and_helpers_decode_and_preserve_all_facts()
    {
        var machine = DecodeMachine("""
            {"agent":"scout","machine":"box","role":"lead","address":"100.64.0.20","revision":"abc",
             "update":{"state":"behind"},"reported_at":1000,"stale":false,"release_refused":true,
             "security":{"unattended_upgrades":true,"pending_security":2,"reboot_required":false,"firewall":"active","tailscale":true,
                         "vault":{"mode":"broker","isolated":true,"callers":true,"creates":false},
                         "desktop":{"locked":false,"chrome":true,"extension":true,"browser":true,"chatgpt":true,"chatgpt_app":true}},
             "runtime":{"name":"claude","version":"2.1","signed_in":true},
             "os":{"name":"Ubuntu 24.04","kernel":"6.8"},
             "access":{"ssh":{"user":"fleet","port":2222,"available":true},"screen_sharing":{"available":false}},
             "needs":{"browser":true,"chatgpt":false},
             "models":{"runtime":"claude","ok":true},
             "screen_models":{"runtime":"codex","ok":true},
             "settings":{"can":["shell"]},
             "use":{"cpu_percent":140,"memory":671088640}}
            """);

        Assert.IsTrue(machine.IsBehind);
        Assert.IsTrue(machine.RefusedRelease);
        Assert.IsFalse(machine.UpdatesThroughHub(leads: false));
        Assert.IsTrue(machine.UpdatesThroughHub(leads: true));

        var sec = machine.ReadSecurity();
        Assert.AreEqual("active", sec.Firewall);
        Assert.AreEqual(2L, sec.PendingSecurity);
        Assert.AreEqual(true, sec.Vault!.Callers);
        Assert.AreEqual(false, sec.Vault.Creates);
        Assert.AreEqual(true, sec.Desktop!.ChatGptApp);
        Assert.AreEqual(true, machine.BrokerCallers(1010));
        Assert.AreEqual(false, machine.BrokerCreates(1010));
        Assert.IsNull(machine.BrokerCallers(2000), "stale reading must report unknown broker state");

        var os = machine.ReadOs();
        Assert.AreEqual("Ubuntu 24.04", os.Name);
        Assert.AreEqual("6.8", os.Kernel);

        var access = machine.ReadAccess()!;
        Assert.AreEqual("fleet", access.Ssh!.User);
        Assert.AreEqual(2222, access.Ssh.Port);
        Assert.AreEqual(false, access.ScreenSharing!.Available);

        var needs = machine.ReadNeeds()!;
        Assert.IsTrue(needs.Browser);
        Assert.IsFalse(needs.ChatGpt);
        Assert.IsNotNull(machine.Models);
        Assert.IsNotNull(machine.ScreenModels);
        Assert.IsNotNull(machine.Settings);

        var use = machine.ReadUse()!;
        Assert.AreEqual(100.0, use.Cpu);
        Assert.AreEqual(671088640.0, use.Memory);

        // VerifyChecklist parses verify JSON embedded inside noisy SSH output and rejects ok-with-fix.
        var output = "Starting verify...\n[{\"check\":\"disk\",\"state\":\"ok\",\"says\":\"40 GB free.\"},{\"check\":\"services\",\"state\":\"fail\",\"says\":\"stopped\",\"fix\":\"restart\"}]\nNOT READY: services\n";
        Assert.IsTrue(VerifyChecklist.HoldsList(output));
        var parsed = VerifyChecklist.Read(output, readAt: 1000)!;
        Assert.AreEqual(2, parsed.Checks.Count);
        Assert.AreEqual("services", parsed.Checks[0].Check, "canonical order puts services before disk");
        Assert.AreEqual("NOT READY: services", parsed.Line);
        Assert.IsNull(VerifyChecklist.Read("[{\"check\":\"disk\",\"state\":\"ok\",\"says\":\"ok\",\"fix\":\"forbidden\"}]"));
        Assert.IsNull(VerifyChecklist.Read("[{\"check\":\"disk\",\"state\":\"ok\",\"says\":\"ok\"}, null]"), "null array element must return null, never throw NRE");
        Assert.ThrowsExactly<HubException>(() => VerifyChecklist.Decode("[null]"u8));
    }

    // ------------------------------------------------------------ MachineConnection & ServerStanding

    /// <summary>Bug: an unjoined hub server reports Not answering while the hub itself answers, or an unrelated warning
    /// replaces the connection detail, or a remembered verify checklist from a prior launch reaches the page face.</summary>
    [TestMethod]
    public void MachineConnection_and_ServerStanding_enforce_hub_rules_and_session_only_checklists()
    {
        var unjoinedHub = MakeServer("worker-2", hub: true, joined: false, agents: [], reportedAt: null);
        Assert.AreEqual(new MachineConnection.Connected(1000), MachineConnection.Of(unjoinedHub, [], 1000, fresh: true));
        Assert.AreEqual((ServerRules.Connected, false), ServerRules.State(unjoinedHub, [], 1000, fresh: true));
        Assert.AreEqual(new MachineConnection.Unknown(), MachineConnection.Of(unjoinedHub, [], 1000, fresh: false));

        var joinedHubNoReading = MakeServer("worker-2", hub: true, joined: true, agents: [], reportedAt: null);
        Assert.AreEqual(new MachineConnection.NotConnected(null), MachineConnection.Of(joinedHubNoReading, [], 1000, fresh: true));

        // Silent helper uses helper_offline/machine_stale warning detail, ignoring unrelated warnings like disk_low.
        var hub = MakeServer("hub", hub: true, joined: false, agents: ["manager"],
            security: new ReadingSecurity(PendingSecurity: 3, RebootRequired: true));
        var offline = new[] { new HealthHelper("manager", Offline: true, LastSeen: 900) };
        var unrelated = MachineConnection.Of(hub, offline, 1000, fresh: true, [new HealthWarning("disk_low", "Disk low", Agent: "manager")]);
        Assert.AreEqual("The hub has heard nothing from hub.", unrelated.Says("hub", 1000, UtcInvariant));
        var relevant = MachineConnection.Of(hub, offline, 1000, fresh: true, [new HealthWarning("helper_offline", "Manager silent.", Agent: "manager")]);
        Assert.AreEqual("Manager silent.", relevant.Says("hub", 1000, UtcInvariant));

        // Remembered checklist (lookedNow=false) stays off the face; lookedNow=true puts failing checks on the face.
        var broken = new VerifyChecklist([new VerifyCheck("clock", "fail", "the clock is 4 minutes out", "sudo timedatectl set-ntp true")]);
        Assert.IsNull(ServerStanding.Found(broken, lookedNow: false));
        Assert.AreEqual(broken, ServerStanding.Found(broken, lookedNow: true));

        var connected = new MachineConnection.Connected(1000);
        var remembered = ServerStanding.Of(hub, connected, 1000, checklist: broken, lookedNow: false, context: UtcInvariant);
        Assert.AreEqual("Connected", remembered.Words);
        Assert.IsTrue(remembered.Settled);
        Assert.IsFalse(remembered.Attention);
        Assert.IsTrue(remembered.NeedsRestart);
        Assert.AreEqual("checkmark.circle.fill", remembered.Symbol);

        // Reading older than restartedAt suppresses NeedsRestart.
        Assert.IsFalse(ServerStanding.Of(hub, connected, 1000, restartedAt: 1200, context: UtcInvariant).NeedsRestart);

        var looked = ServerStanding.Of(hub, connected, 1000, checklist: broken, lookedNow: true, context: UtcInvariant);
        Assert.IsTrue(looked.Attention);
        Assert.IsFalse(looked.Settled);
        Assert.AreEqual("the clock is 4 minutes out", looked.Says);
        Assert.AreEqual("sudo timedatectl set-ntp true", looked.Fix);
        Assert.AreEqual("exclamationmark.triangle.fill", looked.Symbol);

        Assert.AreEqual("1 security update is installed and waiting for a restart.", ServerStanding.RestartSays(1));
        Assert.AreEqual("3 security updates are installed and waiting for a restart.", ServerStanding.RestartSays(3));
        Assert.AreEqual("Its system installed security updates that take effect after a restart.", ServerStanding.RestartSays(null));
        Assert.AreEqual("Founderizer on it is behind for Manager.", ServerStanding.UpdateSays(["manager"]));
        Assert.AreEqual("Founderizer on it is behind for 2 agents.", ServerStanding.UpdateSays(["manager", "scout"]));

        // BehindHelpers returns only Linux helpers that the hub cannot update itself.
        var readings = new[]
        {
            MakeMachine("manager", "hub", role: "manager", updateState: "behind"),
            MakeMachine("scout", "hub", role: "lead", updateState: "behind"),
            MakeMachine("runner", "hub", role: "worker", updateState: "behind"),
        };
        var serverWithThree = MakeServer("hub", kind: "linux", agents: ["manager", "scout", "runner"]);
        CollectionAssert.AreEqual(new[] { "scout" }, serverWithThree.BehindHelpers(readings, leads: false).Select(r => r.Agent).ToArray());
        Assert.AreEqual(0, serverWithThree.BehindHelpers(readings, leads: true).Count);
        Assert.AreEqual(0, serverWithThree.BehindHelpers(readings, leads: false, updatedAt: 1200).Count);
    }

    // ------------------------------------------------------------ FleetTrouble & TroublePrompt

    /// <summary>Bug: Windows app still says "this Mac" instead of "this PC", shows section for a clear fleet, fails to
    /// gather identical machine troubles, includes refused releases as failed updates, or flags Mac firewall off.</summary>
    [TestMethod]
    public void FleetTrouble_uses_this_PC_wording_gathers_identical_troubles_and_respects_all_rules()
    {
        var unreachable = FleetTrouble.Read(
            connectionError: "The hub is unavailable.",
            storageError: "Access denied.",
            isFresh: false,
            hasState: true,
            health: null,
            machines: [],
            servers: [],
            checklists: new Dictionary<string, VerifyChecklist>(),
            time: 1000,
            connectStop: (new ConnectStop("Tailscale failed."), ConnectTurn.On),
            context: UtcInvariant);

        Assert.AreEqual("hub/unreachable", unreachable.Findings[0].Id);
        Assert.IsTrue(unreachable.Findings[0].Fix!.Contains("this PC", StringComparison.Ordinal));
        Assert.IsFalse(unreachable.Findings[0].Fix!.Contains("this Mac", StringComparison.Ordinal));
        Assert.AreEqual("app/storage", unreachable.Findings[1].Id);
        Assert.AreEqual("This PC could not write", unreachable.Findings[1].Title);
        Assert.AreEqual("hub/connect", unreachable.Findings[2].Id);
        Assert.AreEqual("Connected apps did not turn on", unreachable.Findings[2].Title);

        var stale = FleetTrouble.Read(null, null, isFresh: false, hasState: true, null, [], [], new Dictionary<string, VerifyChecklist>(), 1000, context: UtcInvariant);
        Assert.AreEqual("hub/stale", stale.Findings[0].Id);
        Assert.AreEqual("This PC has a reading of your fleet, but not a current one.", stale.Findings[0].Says);

        // Identical machine troubles gather into one row; refused releases produce no failed-update row.
        var gathered = FleetTrouble.Read(
            null, null, isFresh: true, hasState: true, null,
            machines:
            [
                MakeMachine("vps", rebootRequired: true),
                MakeMachine("studio", rebootRequired: true),
                MakeMachine("box", updateState: "failed", updateDetail: "Release refused", releaseRefused: true),
            ],
            servers:
            [
                MakeServer("mac-studio", kind: "mac", security: new ReadingSecurity(Firewall: "inactive", UnattendedUpgrades: false, Tailscale: true)),
            ],
            checklists: new Dictionary<string, VerifyChecklist>(),
            time: 1000,
            context: UtcInvariant);

        Assert.AreEqual(1, gathered.Findings.Count);
        Assert.AreEqual("machines/reboot", gathered.Findings[0].Id);
        Assert.AreEqual("2 servers wait for a restart", gathered.Findings[0].Title);
        Assert.AreEqual("vps, studio. Their systems installed updates that need a restart.", gathered.Findings[0].Says);
        Assert.IsTrue(gathered.Findings[0].OwnerOnly);
        Assert.IsFalse(gathered.Findings[0].TakesAnAgent);

        // Section visibility & Ago/Since formatting.
        Assert.IsFalse(FleetTrouble.SectionShows(new FleetTrouble([], checksRead: 3), reading: true, slow: true));
        Assert.IsTrue(FleetTrouble.SectionShows(stale, reading: false, slow: false));
        Assert.IsTrue(FleetTrouble.SectionShows(null, reading: true, slow: true));
        Assert.IsFalse(FleetTrouble.SectionShows(null, reading: true, slow: false));
        Assert.AreEqual("just now", FleetTrouble.Ago(-1));
        Assert.AreEqual("less than a minute ago", FleetTrouble.Ago(30));
        Assert.AreEqual("1 minute ago", FleetTrouble.Ago(60));
        Assert.AreEqual("1 hour ago", FleetTrouble.Ago(3600));
        Assert.AreEqual("1 day ago", FleetTrouble.Ago(90_000));

        var today = FleetTrouble.Since(1_800_000_000, 1_800_000_600, UtcInvariant);
        var before = FleetTrouble.Since(1_800_000_000, 1_800_000_000 + 3 * 86_400, UtcInvariant);
        Assert.IsFalse(today.Contains(','));
        Assert.IsTrue(before.Contains(','));
        Assert.IsTrue(before.EndsWith(today, StringComparison.Ordinal));
    }

    /// <summary>Bug: TroublePrompt drops safety refusals, exposes a separate command in UI text, fails to name the server
    /// separately from its agents, or lets an earlier-launch verify failure enter Report a problem.</summary>
    [TestMethod]
    public void FleetTrouble_checklists_and_TroublePrompt_enforce_lookedNow_and_all_refusals()
    {
        var stopped = new VerifyChecklist([
            new VerifyCheck("services", "fail", "Studio is not running.", "Start it again on this server.", "systemctl --user restart fleet-studio"),
            new VerifyCheck("team", "fail", "The team file breaks a rule.", "Fix the team file."),
        ]);
        var machine = MakeMachine("studio", machine: "mac-studio");
        var previous = FleetTrouble.Checklists([machine], [], _ => (stopped, false));
        Assert.AreEqual(0, previous.Count);

        var current = FleetTrouble.Checklists([machine], [], _ => (stopped, true));
        var found = FleetTrouble.Read(null, null, isFresh: true, hasState: true, null, [machine], [], current, 1000, context: UtcInvariant);
        Assert.AreEqual(2, found.ChecksRead);
        Assert.AreEqual(0, found.Unchecked.Count);

        var services = found.Findings.Single(f => f.Id == "mac-studio/services");
        var team = found.Findings.Single(f => f.Id == "mac-studio/team");
        Assert.IsTrue(services.TakesAnAgent);
        Assert.IsFalse(team.TakesAnAgent);
        Assert.IsFalse(found.ReportLine.Contains("systemctl", StringComparison.Ordinal));

        var prompt = TroublePrompt.Text(services, fleet: "0123456789abcdef", revision: "1f43dab42994");
        Assert.IsTrue(prompt.Contains("Server: mac-studio\nAgent: Studio\nCheck: mac-studio/services\n", StringComparison.Ordinal));
        Assert.IsTrue(prompt.Contains("The command Founderizer gives: systemctl --user restart fleet-studio", StringComparison.Ordinal));
        Assert.IsTrue(prompt.Contains("Fleet: 0123456789abcdef", StringComparison.Ordinal));
        Assert.IsTrue(prompt.Contains("Revision: 1f43dab42994", StringComparison.Ordinal));
        foreach (var refusal in TroublePrompt.Refusals)
            Assert.IsTrue(prompt.Contains(refusal, StringComparison.Ordinal), "missing refusal: " + refusal);
    }

    /// <summary>Bug: FleetTrouble drops leaving filters, misses empty-server silence/reboots, signed-out or failed-check
    /// rows, duplicates firewall faults already reported by verify, or exceeds MaxFindings / ReportLine bounds.</summary>
    [TestMethod]
    public void FleetTrouble_covers_leaving_agentless_servers_machine_states_security_dedup_and_report_bounds()
    {
        var health = new FleetHealth(
            Db: "db-1",
            Ok: false,
            Time: 1000,
            Hub: new HealthHub(new HealthIntegrity()),
            Helpers: [],
            Warnings:
            [
                new HealthWarning("hub_fault", "3 times since 14:53."),
                new HealthWarning("timers_stalled", "Since 14:53, nothing is restarted."),
            ]);
        var filtered = FleetTrouble.Read(
            null, null, isFresh: true, hasState: true, health,
            machines:
            [
                MakeMachine("vps", signedIn: false, runtimeName: "Codex",
                    check: new MachineCheck(7, "offline", 900, 950, "helper did not answer")),
            ],
            servers:
            [
                MakeServer("quiet-box", reportedAt: 100, stale: true),
                MakeServer("never-box", reportedAt: null),
                MakeServer("reboot-box", security: new ReadingSecurity(RebootRequired: true, Firewall: "inactive", UnattendedUpgrades: false, Tailscale: true)),
            ],
            checklists: new Dictionary<string, VerifyChecklist>
            {
                ["reboot-box"] = new([new VerifyCheck("firewall", "fail", "The firewall is off.", "Turn it on.")]),
            },
            time: 1000,
            leaving: new HashSet<string>(StringComparer.Ordinal) { "hub_fault" },
            context: UtcInvariant);

        var ids = filtered.Findings.Select(f => f.Id).ToList();
        Assert.IsFalse(ids.Contains("hub/hub_fault"), "leaving kind must be suppressed");
        Assert.IsTrue(ids.Contains("hub/timers_stalled"));
        Assert.IsTrue(ids.Contains("quiet-box/silent"));
        Assert.AreEqual("It has never answered.", filtered.Findings.Single(f => f.Id == "never-box/silent").Says);

        var signedOut = filtered.Findings.Single(f => f.Id == "vps/signed_in");
        Assert.IsTrue(signedOut.OwnerOnly);
        Assert.IsFalse(signedOut.TakesAnAgent);
        var failedCheck = filtered.Findings.Single(f => f.Id == "vps/check");
        Assert.AreEqual("helper did not answer", failedCheck.Says);
        Assert.IsNull(failedCheck.Fix);
        var rebootBox = filtered.Findings.Single(f => f.Id == "reboot-box/reboot");
        Assert.IsTrue(rebootBox.OwnerOnly);
        Assert.AreEqual(0, rebootBox.Agents.Count);

        // Failed verify firewall check deduplicates Firewall from SecurityParts while keeping Security updates off.
        var secFinding = filtered.Findings.Single(f => f.Id == "reboot-box/security");
        Assert.AreEqual("Security updates off · reboot-box", secFinding.Title);

        // MaxFindings cap (12) and ReportLine 90-char per-item / 420-char total truncation with "+N more".
        var manyChecks = Enumerable.Range(0, 20)
            .Select(i => new VerifyCheck($"check{i}", "fail", new string('x', 200), "Put it right."))
            .ToList();
        var capped = FleetTrouble.Read(
            null, null, isFresh: true, hasState: true, null,
            [MakeMachine("vps")], [],
            new Dictionary<string, VerifyChecklist> { ["vps"] = new(manyChecks) },
            1000, context: UtcInvariant);
        Assert.AreEqual(FleetTrouble.MaxFindings, capped.Findings.Count);
        Assert.IsTrue(capped.ReportLine.Contains("vps/check0", StringComparison.Ordinal));
        Assert.IsFalse(capped.ReportLine.Contains(new string('x', 91), StringComparison.Ordinal), "each item summary is capped at 90 chars");
        Assert.IsTrue(capped.ReportLine.EndsWith("; +8 more", StringComparison.Ordinal), "420-char cap keeps 4 of 12 items and appends +8 more");
        Assert.IsTrue(capped.ReportLine.Length <= 435, "report line stays within 420 chars plus the +N more suffix");
    }
}
