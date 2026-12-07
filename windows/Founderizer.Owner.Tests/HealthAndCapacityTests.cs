using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Servers;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>Break-first tests for <see cref="FleetHealth"/>, <see cref="CapacityReport"/>, <see cref="CapacityFeed"/>,
/// <see cref="ManagerSession"/> and <see cref="ServersClient"/>.</summary>
[TestClass]
public sealed class HealthAndCapacityTests
{
    private const string Db = "db-1";
    private static readonly string Sha = new('a', 64);
    private static readonly string Rev = new('b', 40);
    private static readonly ScreenContext UtcInvariant = new(TimeZoneInfo.Utc, CultureInfo.InvariantCulture);

    private sealed class FakeServersCalls(Func<string, string> answer, bool generationChanged = false) : IServersCalls
    {
        public List<string> Gets { get; } = [];
        public List<(string Route, string Body, Guid? RequestId)> Posts { get; } = [];
        public string? Database => Db;

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type, int limit, CancellationToken cancel)
            where T : class
        {
            Gets.Add(route);
            if (generationChanged) return Task.FromResult(OwnerAnswer<T>.GenerationChanged);
            return Task.FromResult(new OwnerAnswer<T>(JsonSerializer.Deserialize(answer(route), type)));
        }

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
            string route,
            TBody body,
            JsonTypeInfo<TBody> bodyType,
            JsonTypeInfo<TAnswer> answerType,
            Guid? requestId,
            CancellationToken cancel)
            where TAnswer : class
        {
            Posts.Add((route, JsonSerializer.Serialize(body, bodyType), requestId));
            if (generationChanged) return Task.FromResult(OwnerAnswer<TAnswer>.GenerationChanged);
            var raw = answer(route).Replace("REQUEST", requestId!.Value.ToString("D"), StringComparison.Ordinal);
            return Task.FromResult(new OwnerAnswer<TAnswer>(JsonSerializer.Deserialize(raw, answerType)));
        }
    }

    private static FleetHealth DecodeHealth(string json) =>
        JsonSerializer.Deserialize(json, ServersJson.Default.FleetHealth)!;

    private static CapacityReport DecodeCapacity(string json) =>
        JsonSerializer.Deserialize(json, ServersJson.Default.CapacityReport)!;

    // ------------------------------------------------------------ FleetHealth

    /// <summary>Bug: missing storage/integrity measurements turn into 0, or a reading from another generation / with
    /// contradictory ok+warnings / duplicate helpers / negative bytes / invalid backup digest passes validation.</summary>
    [TestMethod]
    public void Health_validates_generation_bounds_and_preserves_missing_measures_as_null()
    {
        var minimal = DecodeHealth("""{"db":"db-1","ok":true,"time":100,"hub":{"integrity":{}},"helpers":[],"warnings":[]}""");
        Assert.IsNull(minimal.Problem(Db));
        Assert.IsNull(minimal.Hub.DiskFreeBytes);
        Assert.IsNull(minimal.Hub.DbBytes);
        Assert.IsNull(minimal.Hub.Integrity.Result);
        Assert.IsFalse(minimal.TakesCopies);
        Assert.IsNotNull(minimal.Problem("db-2"), "another generation must be refused");

        // Non-finite or non-positive time must fail validation.
        Assert.IsNotNull((minimal with { Time = 0 }).Problem(Db));
        Assert.IsNotNull((minimal with { Time = double.NaN }).Problem(Db));
        Assert.IsNotNull((minimal with { Time = double.PositiveInfinity }).Problem(Db));

        // Contradictory ok=true with warnings, duplicate helpers, negative bytes, and short backup digest must fail.
        var warning = new HealthWarning("disk_low", "Low disk");
        Assert.IsNotNull((minimal with { Warnings = [warning] }).Problem(Db));
        var helper = new HealthHelper("vps", Offline: false);
        Assert.IsNotNull((minimal with { Helpers = [helper, helper] }).Problem(Db));
        Assert.IsNotNull((minimal with { Hub = minimal.Hub with { DbBytes = -1 } }).Problem(Db));
        Assert.IsNotNull((minimal with { Hub = minimal.Hub with { DiskFreeBytes = -1 } }).Problem(Db));
        Assert.IsNotNull((minimal with { Hub = minimal.Hub with { DiskTotalBytes = -1 } }).Problem(Db));
        var badBackup = new HealthBackup(90, 4096, "aa01", 10);
        Assert.IsNotNull((minimal with { Ok = false, Backup = badBackup }).Problem(Db));
        var goodBackup = new HealthBackup(90, 4096, Sha, 10);
        Assert.IsNull((minimal with { Ok = false, BackupsEnabled = true, Backup = goodBackup }).Problem(Db));
        Assert.IsTrue((minimal with { BackupsEnabled = true }).TakesCopies);
    }

    /// <summary>Bug: a kept health reading survives across a hub generation change, fails to round-trip warnings/helpers,
    /// or a stale reading (&gt;= 45 s old) keeps speaking for server helpers.</summary>
    [TestMethod]
    public void Kept_health_reading_round_trips_only_for_its_generation_and_helpers_expire_at_45s()
    {
        var original = DecodeHealth("""
            {"db":"db-1","ok":false,"time":1000,"backups_enabled":true,
             "hub":{"db_bytes":100,"disk_free_bytes":2048,"disk_total_bytes":4096,"machine":"worker-2","integrity":{"result":"ok","at":999}},
             "helpers":[{"agent":"mini","last_seen":990,"offline":true}],
             "warnings":[{"kind":"helper_offline","detail":"Silent since 23:06.","fix":"Check it.","agent":"mini"},
                         {"kind":"backup_missing","detail":"None saved yet."}]}
            """);
        var bytes = original.ToJsonBytes();
        var kept = FleetHealth.Kept(bytes, Db);
        Assert.IsNotNull(kept);
        Assert.AreEqual(2, kept!.Warnings.Count);
        Assert.AreEqual("mini", kept.Helpers[0].Agent);
        Assert.IsTrue(kept.TakesCopies);
        Assert.AreEqual("worker-2", kept.Hub.Machine);

        Assert.IsNull(FleetHealth.Kept(bytes, "db-other"));
        Assert.IsNull(FleetHealth.Kept("not json"u8, Db));

        // Null array elements inside helpers or warnings must fail validation cleanly instead of throwing NRE.
        var nullHelperJson = """{"db":"db-1","ok":true,"time":1000,"hub":{"integrity":{}},"helpers":[null],"warnings":[]}""";
        var nullWarningJson = """{"db":"db-1","ok":false,"time":1000,"hub":{"integrity":{}},"helpers":[],"warnings":[null]}""";
        Assert.IsNotNull(DecodeHealth(nullHelperJson).Problem(Db));
        Assert.IsNotNull(DecodeHealth(nullWarningJson).Problem(Db));
        Assert.IsNull(FleetHealth.Kept(System.Text.Encoding.UTF8.GetBytes(nullHelperJson), Db));
        Assert.IsNull(FleetHealth.Kept(System.Text.Encoding.UTF8.GetBytes(nullWarningJson), Db));

        Assert.AreEqual(1, original.CurrentHelpers(1044).Count);
        Assert.AreEqual(0, original.CurrentHelpers(1045).Count);
    }

    /// <summary>Bug: storage sizes drop trailing zeros or round free space and needed space to the same value near a
    /// boundary ("It needs 1.1 GB, and 1.1 GB is free").</summary>
    [TestMethod]
    public void StorageWords_keeps_one_decimal_and_honors_directional_rounding()
    {
        var inv = CultureInfo.InvariantCulture;
        Assert.AreEqual("0 B", FleetHealth.StorageWords(-5, culture: inv));
        Assert.AreEqual("512 B", FleetHealth.StorageWords(512, culture: inv));
        Assert.AreEqual("830 KB", FleetHealth.StorageWords(830 * 1024, culture: inv));
        Assert.AreEqual("829.8 GB", FleetHealth.StorageWords(891_000_000_000, culture: inv));
        Assert.AreEqual("829.8 GB", FleetHealth.StorageWords(890_975_000_000, culture: inv));
        Assert.AreEqual("1.0 GB", FleetHealth.StorageWords(1024L * 1024 * 1024, culture: inv));

        const long gib = 1L << 30;
        var bound = (long)(1.13 * gib);
        Assert.AreEqual("1.2 GB", FleetHealth.StorageWords(bound, StorageRounding.Up, inv));
        Assert.AreEqual("1.1 GB", FleetHealth.StorageWords(bound - (1 << 20), StorageRounding.Down, inv));
    }

    /// <summary>Bug: warnings lose their action, merge unrelated manager warnings into one block, duplicate the stale
    /// sentence next to helper_offline, put machine_refused into Update fleet, or keep the obsolete "Start it again."
    /// instruction on manager_down.</summary>
    [TestMethod]
    public void Health_blocks_group_updates_and_server_warnings_with_exact_actions_and_titles()
    {
        Assert.AreEqual("health", new string(FleetHealth.Feature.AsSpan()));
        Assert.AreEqual(new HealthWarningAction.SaveCopy(), new HealthWarning("backup_missing", "x").Act());
        Assert.AreEqual(new HealthWarningAction.SaveCopy(), new HealthWarning("backup_old", "x").Act());
        Assert.AreEqual(new HealthWarningAction.Update("vps"), new HealthWarning("machine_behind", "x", Agent: "vps").Act());
        Assert.AreEqual(new HealthWarningAction.TellUs(), new HealthWarning("machine_refused", "x", Agent: "vps").Act());
        Assert.AreEqual(new HealthWarningAction.TellUs(), new HealthWarning("manager_down", "x", Agent: "manager").Act());
        Assert.AreEqual(new HealthWarningAction.OpenAgent("manager"), new HealthWarning("manager_limited", "x", Agent: "manager").Act());
        Assert.AreEqual(new HealthWarningAction.OpenAgent("manager"), new HealthWarning("allowance_pace", "x", Agent: "nova").Act(manager: "manager"));
        Assert.AreEqual(new HealthWarningAction.OpenMachine("manager"), new HealthWarning("allowance_spent", "x", Agent: "manager").Act(manager: "manager"));
        Assert.AreEqual(new HealthWarningAction.OpenMachine("nova"), new HealthWarning("allowance_pace", "x", Agent: "nova").Act());
        Assert.AreEqual("Update Vps", new HealthWarning("machine_behind", "x", Agent: "vps").Act().Label());
        Assert.AreEqual("Updating 3 of 11…", HealthWarningAction.UpdatingWords(3, 11));
        Assert.AreEqual("Updating…", HealthWarningAction.UpdatingWords(1, 1));
        Assert.AreEqual("The trust in Mini's vault ends soon", new HealthWarning("vault_pin_ends", "x", Agent: "mini").Title());
        Assert.AreEqual("The trust in a server's vault has ended", new HealthWarning("vault_pin_ended", "x").Title());
        Assert.AreEqual("Something New", new HealthWarning("something_new", "x").Title());

        // Server warnings merge and drop redundant machine_stale next to helper_offline; machine_refused stays separate.
        var blocks = FleetHealth.Blocks(
        [
            new HealthWarning("helper_offline", "Silent since 23:06.", "Open Mini.", "mini"),
            new HealthWarning("machine_stale", "No status for ten minutes.", "Open Mini.", "mini"),
            new HealthWarning("machine_refused", "mini keeps release 2026.11.676.", null, "mini"),
            new HealthWarning("machine_behind", "Old.", null, "manager"),
            new HealthWarning("machine_failed", "Failed.", null, "leo"),
            new HealthWarning("machine_behind", "Old.", null, "web-lead"),
            new HealthWarning("manager_down", "The manager session is not running. Start it again.", "Start the session of Manager again.", "manager"),
            new HealthWarning("hub_fault", "3 times since 14:53."),
        ], manager: "manager", reportsOff: true);

        CollectionAssert.AreEqual(
            new[]
            {
                "Mini is not answering",
                "A release did not start",
                "3 agents run an older version",
                "Manager's session is not running",
                "The hub hit an error",
            },
            blocks.Select(b => b.Title).ToArray());

        Assert.AreEqual("Silent since 23:06.", blocks[0].Detail);
        CollectionAssert.AreEqual(new[] { "Open Mini." }, blocks[0].Fixes.ToArray());
        Assert.AreEqual(new HealthWarningAction.TellUs(), blocks[1].Acts[0]);
        Assert.AreEqual("Manager, Leo (its update failed), Web-Lead.", blocks[2].Detail);
        CollectionAssert.AreEqual(new[] { "manager", "leo", "web-lead" }, blocks[2].Updates.ToArray());
        Assert.AreEqual(new HealthWarningAction.UpdateFleet(["manager", "leo", "web-lead"]), blocks[2].Acts[0]);
        Assert.AreEqual("The manager session is not running.", blocks[3].Detail);
        Assert.AreEqual(0, blocks[3].Fixes.Count);
        Assert.AreEqual(2, blocks[4].Acts.Count);
        Assert.AreEqual(new HealthWarningAction.TellUs(), blocks[4].Acts[0]);
        Assert.AreEqual(new HealthWarningAction.OpenReports(), blocks[4].Acts[1]);

        var singleUpdate = FleetHealth.UpdateBlock([new HealthWarning("machine_behind", "x", Agent: "otto")]);
        Assert.AreEqual("Otto runs an older version", singleUpdate.Title);
    }

    // ------------------------------------------------------------ CapacityReport & CapacityFeed

    private const string SampleCapacityJson = """
        {
          "db": "db-1",
          "time": 1791700000.0,
          "stale_after": 900,
          "accounts": [
            {
              "group": "openai:aaaaaaaa", "provider": "openai", "label": "codex-main", "labels": ["codex-main"],
              "routes": [{"agent": "vps", "route": "primary"}],
              "plan": "pro", "read_at": 1791699940.0, "stale": false, "error": null,
              "windows": [{"label": "codex / 7 days", "used_percent": 1, "remaining_percent": 99, "resets_at": 1792100000.0, "window_minutes": 10080}],
              "samples": [{"agent": "vps", "route": "primary", "read_at": 1791699940.0, "stale": false, "error": null}],
              "mismatch": null, "state": "available", "reason": null, "until": null, "retry_at": null
            },
            {
              "group": "openai:bbbbbbbb", "provider": "openai", "label": "codex-team", "labels": ["codex-team"],
              "routes": [{"agent": "studio", "route": "screen"}, {"agent": "worker4", "route": "primary"}],
              "plan": "pro", "read_at": 1791699940.0, "stale": false, "error": null,
              "windows": [{"label": "codex / 7 days", "used_percent": 40, "remaining_percent": 60, "resets_at": 1791707200.0, "window_minutes": 10080}],
              "samples": [], "mismatch": null, "state": "limited",
              "reason": "A session reached its usage limit.", "until": 1791706000.0, "retry_at": null,
              "emails": ["studio@example.test", "team@example.test", "not-an-email"]
            },
            {
              "group": "unknown:ads:primary", "provider": null, "label": null, "labels": [],
              "routes": [{"agent": "ads", "route": "primary"}],
              "plan": null, "read_at": null, "stale": null, "error": null,
              "windows": [], "samples": [], "mismatch": null, "state": "limited",
              "reason": "Hold without reset.", "until": null, "retry_at": 1791703500.0
            }
          ],
          "agents": [
            {
              "agent": "vps", "role": "worker", "active": true, "hold": null, "workload": {"open": 0, "tasks": []},
              "routes": [{"route": "primary", "runtime": "codex", "group": "openai:aaaaaaaa", "read_at": 1791699940.0, "stale": false, "state": "available", "account_email": "bad email", "account_email_read_at": 1791699940.0}]
            },
            {
              "agent": "studio", "role": "worker", "active": true,
              "hold": {"reason": "Limit hit", "until": 1791706000.0, "retry_at": null, "task": 1, "route": "screen"},
              "workload": {"open": 1, "tasks": [1]},
              "routes": [
                {"route": "primary", "runtime": "claude", "group": null, "read_at": null, "stale": false, "state": "available"},
                {"route": "screen", "runtime": "codex", "group": "openai:bbbbbbbb", "read_at": 1791699940.0, "stale": false, "state": "limited", "until": 1791706000.0, "account_email": "studio@example.test", "account_email_read_at": 1791698000.0}
              ]
            },
            {
              "agent": "worker4", "role": "worker", "active": true, "hold": null, "workload": {"open": 0, "tasks": []},
              "routes": [{"route": "primary", "runtime": "codex", "group": "openai:bbbbbbbb", "read_at": 1791699940.0, "stale": false, "state": "limited", "until": 1791706000.0, "account_email": "team@example.test", "account_email_read_at": 1791699940.0}]
            },
            {
              "agent": "ads", "role": "worker", "active": true,
              "hold": {"reason": "Limit hit", "until": null, "retry_at": 1791703500.0, "task": null, "route": "primary"},
              "routes": [{"route": "primary", "runtime": "codex", "group": "unknown:ads:primary", "read_at": null, "stale": false, "state": "in_setup"}]
            }
          ]
        }
        """;

    /// <summary>Bug: capacity validation accepts broken contracts, treats retry_at estimate as a known reset, ignores
    /// stale_after/reset expiration, or lets one route's fresh email make another route's stale email look current.</summary>
    [TestMethod]
    public void CapacityReport_and_CapacityFeed_enforce_allowance_aging_route_availability_and_email_freshness()
    {
        const double t = 1791700000.0;
        var report = DecodeCapacity(SampleCapacityJson);
        Assert.IsNull(report.Problem(Db));
        Assert.IsNotNull(report.Problem("db-2"));

        // Validation catches unknown account with provider, dangling route group, and non-finite time.
        var badProvider = report with
        {
            Accounts = report.Accounts.Select(a => a.Group == "unknown:ads:primary" ? a with { Provider = "openai" } : a).ToList(),
        };
        Assert.IsNotNull(badProvider.Problem(Db));
        var missingGroup = report with { Accounts = report.Accounts.Where(a => a.Group != "openai:aaaaaaaa").ToList() };
        Assert.IsNotNull(missingGroup.Problem(Db));
        Assert.IsNotNull((report with { Time = double.NaN }).Problem(Db));
        Assert.IsNotNull((report with { StaleAfter = 0 }).Problem(Db));

        // Null array elements in any CapacityReport array must be rejected cleanly without NullReferenceException.
        foreach (var badJson in new[]
        {
            """{"db":"db-1","time":1,"stale_after":900,"accounts":[null],"agents":[]}""",
            """{"db":"db-1","time":1,"stale_after":900,"accounts":[],"agents":[null]}""",
            """{"db":"db-1","time":1,"stale_after":900,"accounts":[{"group":"openai:a","labels":[null],"routes":[],"windows":[],"samples":[],"state":"available"}],"agents":[]}""",
            """{"db":"db-1","time":1,"stale_after":900,"accounts":[{"group":"openai:a","labels":[],"routes":[null],"windows":[],"samples":[],"state":"available"}],"agents":[]}""",
            """{"db":"db-1","time":1,"stale_after":900,"accounts":[{"group":"openai:a","labels":[],"routes":[],"windows":[null],"samples":[],"state":"available"}],"agents":[]}""",
            """{"db":"db-1","time":1,"stale_after":900,"accounts":[{"group":"openai:a","labels":[],"routes":[],"windows":[],"samples":[null],"state":"available"}],"agents":[]}""",
            """{"db":"db-1","time":1,"stale_after":900,"accounts":[],"agents":[{"agent":"vps","routes":[null]}]}""",
        })
        {
            Assert.IsNotNull(DecodeCapacity(badJson).Problem(Db), badJson);
        }

        // 64-bit window_minutes and workload.open decode without 32-bit overflow.
        var big64 = DecodeCapacity("""
            {"db":"db-1","time":1,"stale_after":900,
             "accounts":[{"group":"openai:big","labels":[],"routes":[],"windows":[{"label":"w","window_minutes":5000000000}],"samples":[],"state":"available"}],
             "agents":[{"agent":"vps","routes":[],"workload":{"open":5000000000,"tasks":[5000000001]}}]}
            """);
        Assert.IsNull(big64.Problem(Db));
        Assert.AreEqual(5_000_000_000L, big64.Accounts[0].Windows[0].WindowMinutes);
        Assert.AreEqual(5_000_000_000L, big64.Agents[0].Workload!.Open);

        var available = report.Account("openai:aaaaaaaa")!;
        var shared = report.Account("openai:bbbbbbbb")!;
        var holdOnly = report.Account("unknown:ads:primary")!;

        Assert.AreEqual(new AllowanceState.Available(), available.Allowance(t, 900));
        Assert.AreEqual(new AllowanceState.AwaitingReading(), available.Allowance(t + 1000, 900));
        Assert.AreEqual(new AllowanceState.AwaitingReading(), (available with { Stale = true }).Allowance(t, 900));
        Assert.AreEqual(new AllowanceState.AwaitingReading(), (available with { Error = "boom" }).Allowance(t, 900));
        Assert.AreEqual(new AllowanceState.AwaitingReading(), available.Allowance(1792100000.0, 900));

        Assert.AreEqual(new AllowanceState.UsedUp(1791706000.0), shared.Allowance(t, 900));
        Assert.AreEqual(new AllowanceState.AwaitingReading(), shared.Allowance(1791706001.0, 900));
        Assert.AreEqual(new AllowanceState.UsedUp(null), holdOnly.Allowance(t + 5000, 900), "retry_at is an estimate, never a known reset");

        // Full window without a reset or retry_at ages at stale_after.
        var noReset = shared with { Until = null, RetryAt = null };
        Assert.AreEqual(new AllowanceState.UsedUp(null), noReset.Allowance(1791699940.0 + 900, 900));
        Assert.AreEqual(new AllowanceState.AwaitingReading(), noReset.Allowance(1791699940.0 + 900.5, 900));

        // Feed freshness, route availability, and per-route email staleness.
        var feed = new CapacityFeed();
        feed.Failed("The hub did not answer.");
        Assert.IsNull(feed.Report);
        Assert.AreEqual("The hub did not answer.", feed.Error);

        feed.Received(report);
        Assert.IsNull(feed.Error);
        Assert.IsTrue(feed.IsCurrent(t + 30, fresh: true));
        Assert.IsFalse(feed.IsCurrent(t + 91, fresh: true));
        Assert.IsFalse(feed.IsCurrent(t + 30, fresh: false));

        var studioPrimary = report.Agents.Single(a => a.Agent == "studio").Routes.Single(r => r.Route == "primary");
        var studioScreen = report.Agents.Single(a => a.Agent == "studio").Routes.Single(r => r.Route == "screen");
        var worker4Primary = report.Agents.Single(a => a.Agent == "worker4").Routes.Single(r => r.Route == "primary");
        var adsPrimary = report.Agents.Single(a => a.Agent == "ads").Routes.Single(r => r.Route == "primary");
        var vpsPrimary = report.Agents.Single(a => a.Agent == "vps").Routes.Single(r => r.Route == "primary");

        Assert.AreEqual(new RouteAvailability.LocalModel(), feed.Availability(studioPrimary, t, fresh: true));
        Assert.AreEqual(new RouteAvailability.Account(new AllowanceState.UsedUp(1791706000.0)), feed.Availability(studioScreen, t, fresh: true));
        Assert.AreEqual(new RouteAvailability.Agent("in_setup"), feed.Availability(adsPrimary, t, fresh: true));

        // Malformed emails are dropped; studio's stale email does not ride on worker4's fresh reading.
        Assert.IsNull(vpsPrimary.AccountEmail);
        CollectionAssert.AreEqual(new[] { "studio@example.test", "team@example.test" }, shared.Emails.ToArray());
        Assert.IsNull(feed.Email(studioScreen, t, fresh: true));
        Assert.AreEqual("team@example.test", feed.Email(worker4Primary, t, fresh: true));
        CollectionAssert.AreEqual(new[] { "team@example.test" }, feed.Emails(shared, t, fresh: true).ToArray());

        // A later failed fetch keeps the report as history, marks it non-current, and never leaks internal diagnostics.
        feed.Failed(HubException.Refusal(409, null, "The fleet is busy."));
        Assert.AreEqual("The fleet is busy.", feed.Error);
        var authRefusal = HubException.Refusal(401, "revoked", "internal token info");
        feed.Failed(authRefusal);
        Assert.AreEqual(authRefusal.Message, feed.Error);
        var invalidResp = HubException.InvalidResponse("GET /ui/capacity", "internal parser detail");
        feed.Failed(invalidResp);
        Assert.AreEqual(invalidResp.Message, feed.Error);
        Assert.IsFalse(feed.Error!.Contains("internal parser detail", StringComparison.Ordinal));
        feed.Failed(new InvalidOperationException("raw CLR diagnostic"));
        Assert.AreEqual("Capacity could not be read.", feed.Error);
        Assert.IsNotNull(feed.Report);
        Assert.AreEqual(new AllowanceState.AwaitingReading(), feed.Allowance(shared, t + 10, fresh: true));
    }

    // ------------------------------------------------------------ ManagerSession

    /// <summary>Bug: down-session banner reports silent-server warnings instead of only not_running, leaves "Start it
    /// again." in text, shows signed_out over the manager's setup, or invents a timestamp when since is absent.</summary>
    [TestMethod]
    public void ManagerSession_rules_match_down_cause_band_words_and_report_text()
    {
        Assert.AreEqual("manager_start", new string(ManagerSession.Feature.AsSpan()));
        Assert.IsTrue(ManagerSession.Reports("down", "not_running"));
        Assert.IsFalse(ManagerSession.Reports("down", "server_silent"));
        Assert.IsFalse(ManagerSession.Reports("down", null));
        Assert.IsFalse(ManagerSession.Reports("limited", "not_running"));

        Assert.AreEqual("The manager session is not running.", ManagerSession.BandWords("The manager session is not running. Start it again."));
        Assert.AreEqual("The manager session is not running.", ManagerSession.BandWords("The manager session is not running."));

        Assert.IsFalse(ManagerSession.BandShows("signed_out", overItsSetup: true));
        Assert.IsTrue(ManagerSession.BandShows("signed_out", overItsSetup: false));
        Assert.IsTrue(ManagerSession.BandShows("down", overItsSetup: true));
        Assert.IsTrue(ManagerSession.BandShows(null, overItsSetup: true));

        const double since = 1_794_829_515.0;
        var today = FleetTrouble.Since(since, since + 600, UtcInvariant);
        var before = FleetTrouble.Since(since, since + 86_400, UtcInvariant);
        Assert.AreEqual($"The manager session is not running, since {today}.", ManagerSession.ReportText(since, since + 600, UtcInvariant));
        Assert.AreEqual($"The manager session is not running, since {before}.", ManagerSession.ReportText(since, since + 86_400, UtcInvariant));
        Assert.AreEqual("The manager session is not running.", ManagerSession.ReportText(null, since, UtcInvariant));
        Assert.AreEqual("The manager session is not running.", ManagerSession.ReportText(0, since, UtcInvariant));
    }

    // ------------------------------------------------------------ ServersClient routes

    /// <summary>Bug: routes hit the wrong URL or send malformed bodies, fail to reject invalid inputs before touching the
    /// network, or accept receipts belonging to another request/server/agent/step.</summary>
    [TestMethod]
    public async Task ServersClient_validates_inputs_before_network_and_checks_every_receipt()
    {
        var calls = new FakeServersCalls(route => route switch
        {
            "ui/health" => """{"db":"db-1","ok":true,"time":1763700100,"hub":{"integrity":{}},"helpers":[],"warnings":[]}""",
            "ui/capacity" => SampleCapacityJson,
            "ui/servers/worker-2/remove" => """{"ok":true,"request_id":"REQUEST","server":"worker-2","removed":true,"revision":"r","sha256":"s"}""",
            "ui/servers/shape" => """{"ok":true,"request_id":"REQUEST","step":"each","hub_shared":false,"root_step":false,"revision":"r","sha256":"s"}""",
            "ui/machines/iris/update" => $$"""{"ok":true,"request_id":"REQUEST","agent":"iris","state":"requested","desired_revision":"{{Rev}}"}""",
            "ui/machines/ada/update" => $$"""{"ok":true,"request_id":"REQUEST","agent":"ada","state":"current","desired_revision":"{{Rev}}"}""",
            "ui/machines/juno/manager" => """{"ok":true,"request_id":"REQUEST","agent":"juno","state":"requested"}""",
            _ => throw new InvalidOperationException("unexpected route " + route),
        });

        var health = (await ServersClient.HealthAsync(calls)).Value!;
        Assert.AreEqual(Db, health.Db);
        var capacity = (await ServersClient.CapacityAsync(calls)).Value!;
        Assert.AreEqual(Db, capacity.Db);
        CollectionAssert.AreEqual(new[] { "ui/health", "ui/capacity" }, calls.Gets);

        // Generation mismatch and null array entries rejected on GET.
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.HealthAsync(calls, "db-other"));
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.CapacityAsync(calls, "db-other"));
        var nullElementCalls = new FakeServersCalls(route => route switch
        {
            "ui/health" => """{"db":"db-1","ok":true,"time":100,"hub":{"integrity":{}},"helpers":[null],"warnings":[]}""",
            "ui/capacity" => """{"db":"db-1","time":100,"stale_after":900,"accounts":[null],"agents":[]}""",
            _ => "{}",
        });
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.HealthAsync(nullElementCalls));
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.CapacityAsync(nullElementCalls));

        // Invalid and null inputs rejected BEFORE any network call (never NullReferenceException).
        var postsBefore = calls.Posts.Count;
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.RemoveServerAsync(calls, null!, Sha));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.RemoveServerAsync(calls, "bad server", Sha));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.RemoveServerAsync(calls, "worker-2", null!));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.RemoveServerAsync(calls, "worker-2", "not-a-sha"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.KeepShapeAsync(calls, null!, "one"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.KeepShapeAsync(calls, Sha, null!));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.KeepShapeAsync(calls, Sha, "many"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.KeepShapeAsync(calls, "short", "one"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.UpdateMachineAsync(calls, null!));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.UpdateMachineAsync(calls, "../evil"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.StartManagerAsync(calls, null!));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => ServersClient.StartManagerAsync(calls, "Juno"));
        Assert.AreEqual(postsBefore, calls.Posts.Count, "validation failures must never reach the network");

        // Valid POSTs send exact routes and JSON bodies and decode receipts.
        var removed = (await ServersClient.RemoveServerAsync(calls, "worker-2", Sha)).Value!;
        Assert.IsTrue(removed.Removed);
        Assert.AreEqual(("ui/servers/worker-2/remove", $"{{\"base_sha256\":\"{Sha}\"}}"), (calls.Posts[0].Route, calls.Posts[0].Body));

        var shape = (await ServersClient.KeepShapeAsync(calls, Sha, "each")).Value!;
        Assert.AreEqual("each", shape.Step);
        Assert.IsFalse(shape.HubShared);
        Assert.AreEqual(("ui/servers/shape", $"{{\"base_sha256\":\"{Sha}\",\"step\":\"each\"}}"), (calls.Posts[1].Route, calls.Posts[1].Body));

        var updated = (await ServersClient.UpdateMachineAsync(calls, "iris")).Value!;
        Assert.AreEqual("requested", updated.State);
        Assert.AreEqual(Rev, updated.DesiredRevision);
        Assert.AreEqual(("ui/machines/iris/update", """{"agent":"iris","note":""}"""), (calls.Posts[2].Route, calls.Posts[2].Body));

        var alreadyCurrent = (await ServersClient.UpdateMachineAsync(calls, "ada")).Value!;
        Assert.AreEqual("current", alreadyCurrent.State);

        var started = (await ServersClient.StartManagerAsync(calls, "juno")).Value!;
        Assert.AreEqual("requested", started.State);
        Assert.AreEqual(("ui/machines/juno/manager", """{"agent":"juno","note":""}"""), (calls.Posts[4].Route, calls.Posts[4].Body));

        // Mismatched or invalid receipts (including bad update state and missing/malformed desired_revision) are refused.
        var wrongReceipts = new FakeServersCalls(route => route switch
        {
            "ui/servers/worker-2/remove" => """{"ok":true,"request_id":"REQUEST","server":"worker-3","removed":true}""",
            "ui/servers/shape" => """{"ok":true,"request_id":"REQUEST","step":"two","hub_shared":false,"revision":"r","sha256":"s"}""",
            "ui/machines/iris/update" => $$"""{"ok":true,"request_id":"REQUEST","agent":"other","state":"requested","desired_revision":"{{Rev}}"}""",
            "ui/machines/badstate/update" => $$"""{"ok":true,"request_id":"REQUEST","agent":"badstate","state":"failed","desired_revision":"{{Rev}}"}""",
            "ui/machines/norev/update" => """{"ok":true,"request_id":"REQUEST","agent":"norev","state":"requested"}""",
            "ui/machines/badrev/update" => """{"ok":true,"request_id":"REQUEST","agent":"badrev","state":"requested","desired_revision":"abc"}""",
            "ui/machines/juno/manager" => """{"ok":true,"request_id":"REQUEST","agent":"juno","state":"failed"}""",
            _ => "{}",
        });
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.RemoveServerAsync(wrongReceipts, "worker-2", Sha));
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.KeepShapeAsync(wrongReceipts, Sha, "one"));
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.UpdateMachineAsync(wrongReceipts, "iris"));
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.UpdateMachineAsync(wrongReceipts, "badstate"));
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.UpdateMachineAsync(wrongReceipts, "norev"));
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.UpdateMachineAsync(wrongReceipts, "badrev"));
        await Assert.ThrowsExactlyAsync<HubException>(() => ServersClient.StartManagerAsync(wrongReceipts, "juno"));

        // GenerationChanged passes through without throwing.
        var changed = new FakeServersCalls(_ => "{}", generationChanged: true);
        Assert.IsNull((await ServersClient.HealthAsync(changed)).Value);
        Assert.IsNull((await ServersClient.KeepShapeAsync(changed, Sha, "one")).Value);
    }
}
