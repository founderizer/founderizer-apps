using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Owner.Reads;
using Founderizer.Remote;
using Founderizer.Setup.Cloud;
using Founderizer.Setup.FirstRun;
using Founderizer.Setup.Install;
using Founderizer.Setup.Network;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Setup.Tests;

/// <summary>**Cloud reuse choices, per-hub persistence (<see cref="MadeServers"/>, <see cref="InstallEnds"/>),
/// <see cref="EarlierServerLines"/>, and <see cref="CloudStep"/> project switch / stale-listing / "Use this server"
/// guards** (Wave C piece L8c).</summary>
[TestClass]
public sealed class CloudChoiceTests
{
    private static readonly Uri HubA = new("http://100.64.0.9:8765/");
    private static readonly Uri HubB = new("http://100.64.1.9:8765/");

    private static CloudExisting Server(
        string id = "1", string name = "box-1", string? ipv4 = "203.0.113.10", string type = "cx23",
        int? memoryMb = 4096, string? system = "ubuntu", string? version = "24.04", string? place = "Nuremberg, Germany",
        bool running = true, string? project = null, string? madeFor = null) =>
        new(id, name, ipv4, type, memoryMb, system, version, place, running, project, madeFor);

    private static ServerEntry Entry(
        string name, bool hub = false, bool joined = true, IReadOnlyList<string>? agents = null,
        bool available = true, IReadOnlyList<string>? why = null, string? address = "100.64.0.20") =>
        new(name, hub, joined, agents ?? [], available, why ?? [], "linux", address);

    private static string TempFolder() => Directory.CreateTempSubdirectory("founderizer-choice-").FullName;

    private static void DeleteFolder(string path)
    {
        try { if (Directory.Exists(path)) Directory.Delete(path, recursive: true); }
        catch (IOException) { }
    }

    /// <summary>**Every unfit reason on an account's server** (power, IPv4, memory floor, OS support, fleet membership).
    /// Bug: an off, IPv4-less, 1 GB or Fedora server stays selectable and wastes an SSH check, or a 1800 MB 2 GB plan is
    /// wrongly rejected as too small.</summary>
    [TestMethod]
    public void Unfit_checks_fleet_membership_power_ipv4_memory_and_os_support()
    {
        var fleet = new HashSet<string>(StringComparer.Ordinal) { "worker-2" };

        Assert.AreEqual("In your fleet", Server(name: "WORKER-2").Unfit(InstallJob.Join, fleet));
        Assert.AreEqual("Off", Server(running: false).Unfit(InstallJob.Join, fleet));
        Assert.AreEqual("No IPv4 address", Server(ipv4: null).Unfit(InstallJob.Join, fleet));
        Assert.AreEqual("No IPv4 address", Server(ipv4: "").Unfit(InstallJob.Join, fleet));
        Assert.AreEqual("1 GB: too small", Server(memoryMb: 1024).Unfit(InstallJob.Join, fleet));
        Assert.AreEqual("1.5 GB: too small", Server(memoryMb: 1536).Unfit(InstallJob.Hub, fleet));
        Assert.IsNull(Server(memoryMb: 1800).Unfit(InstallJob.Join, fleet), "2 GB plan reports ~1800-1900 MB");
        Assert.IsNull(Server(memoryMb: null).Unfit(InstallJob.Join, fleet), "missing provider metadata is checked over SSH");
        Assert.AreEqual("Fedora 40: not supported", Server(system: "fedora", version: "40").Unfit(InstallJob.Join, fleet));
        Assert.AreEqual("Ubuntu 20.04: not supported", Server(system: "ubuntu", version: "20.04").Unfit(InstallJob.Hub, fleet));
        Assert.IsNull(Server(system: "ubuntu", version: "24.04").Unfit(InstallJob.Join, fleet));
        Assert.IsNull(Server(system: "debian", version: "12").Unfit(InstallJob.Hub, fleet));
        Assert.IsNull(Server(system: null, version: null).Unfit(InstallJob.Join, fleet));
    }

    /// <summary>**A Founderizer-labeled server not matched by name in the hub's list** says "In your fleet", "Not in this
    /// fleet", or "Used by Founderizer" only as far as <see cref="FleetKnown"/> proves it. Bug: a hub VPS or a server
    /// with a Tailscale numeric suffix ("worker-3-1") or an offline leftover device is called "Not in this fleet", telling
    /// the owner it is safe to delete.</summary>
    [TestMethod]
    public void Unfit_for_founderizer_labeled_server_distinguishes_in_fleet_not_in_fleet_and_used_by_founderizer()
    {
        var hubServer = Server(name: "worker-1", madeFor: "hub");
        var agentServer = Server(name: "worker-3", madeFor: "agent");
        var fleet = new HashSet<string>(StringComparer.Ordinal) { "hub", "worker-2" };

        Assert.AreEqual("Used by Founderizer", hubServer.Unfit(InstallJob.Join, fleet, known: null));
        Assert.AreEqual("Used by Founderizer", agentServer.Unfit(InstallJob.Join, fleet, known: null));
        Assert.AreEqual("Used by Founderizer", Server(name: "", madeFor: "agent").Unfit(InstallJob.Join, fleet,
            FleetKnown.Of([Entry("hub", hub: true, address: "100.64.0.9")], "100.64.0.9",
                          [new PcNetwork.Device("hub", "100.64.0.9", true, "worker-1")])));

        var devices = new PcNetwork.Device[]
        {
            new("hub", "100.64.0.9", true, "worker-1"),            // carries hubServer by Host
            new("worker-3", "100.64.0.31", true, "worker-3"),      // online outside this fleet
            new("worker-4", "100.64.0.40", false, "worker-4"),     // offline leftover
            new("worker-5", "100.64.0.41", true, "worker-5"),      // online, but hub-labeled
        };
        var known = FleetKnown.Of([Entry("hub", hub: true, address: "100.64.0.9")], "100.64.0.9", devices);
        Assert.IsNotNull(known);

        Assert.AreEqual("In your fleet", hubServer.Unfit(InstallJob.Join, fleet, known), "matched hub VPS by HostName");
        Assert.AreEqual("Not in this fleet", agentServer.Unfit(InstallJob.Join, fleet, known), "online non-fleet agent server");
        Assert.AreEqual("Used by Founderizer", Server(name: "worker-4", madeFor: "agent").Unfit(InstallJob.Join, fleet, known), "offline device proves nothing");
        Assert.AreEqual("Used by Founderizer", Server(name: "worker-5", madeFor: "hub").Unfit(InstallJob.Join, fleet, known), "hub VPS never called Not in this fleet");

        var fleetWithNumericSuffix = new HashSet<string>(StringComparer.Ordinal) { "hub", "worker-3-1" };
        Assert.AreEqual("Used by Founderizer", agentServer.Unfit(InstallJob.Join, fleetWithNumericSuffix, known), "Tailscale numeric suffix stays protected");

        var fleetWithWordSuffix = new HashSet<string>(StringComparer.Ordinal) { "hub", "worker-3-old" };
        Assert.AreEqual("Not in this fleet", agentServer.Unfit(InstallJob.Join, fleetWithWordSuffix, known), "non-numeric suffix is not a Tailscale collision");
    }

    /// <summary>**<see cref="FleetKnown.Of"/> exists only when the live network reading holds an address of this fleet.**
    /// Bug: a reading of another tailnet or a stopped Tailscale produces a FleetKnown that labels another fleet's servers
    /// wrongly.</summary>
    [TestMethod]
    public void FleetKnown_requires_live_reading_holding_at_least_one_fleet_or_hub_address()
    {
        var server = Entry("worker-2", address: "100.64.0.10");
        var unrelated = new[] { new PcNetwork.Device("other", "100.64.0.99", true, "other") };
        var matchingServer = new[] { new PcNetwork.Device("worker-2", "100.64.0.10", true, "worker-2") };
        var matchingHub = new[] { new PcNetwork.Device("hub", "100.64.0.9", true, "hub") };

        Assert.IsNull(FleetKnown.Of([server], "100.64.0.9", null), "non-live reading gives null");
        Assert.IsNull(FleetKnown.Of([server], "100.64.0.9", unrelated), "unrelated tailnet gives null");
        var fromServer = FleetKnown.Of([server], null, matchingServer);
        Assert.IsNotNull(fromServer);
        CollectionAssert.Contains(fromServer.Addresses.ToList(), "100.64.0.10");
        var fromHub = FleetKnown.Of([], "100.64.0.9", matchingHub);
        Assert.IsNotNull(fromHub);
        CollectionAssert.Contains(fromHub.Addresses.ToList(), "100.64.0.9");
        Assert.AreEqual(fromHub, FleetKnown.Of([], "100.64.0.9", matchingHub));
    }

    /// <summary>**<see cref="CloudExisting.Reuse"/> across every fleet state**: unfinished install, finished free server
    /// (place vs standalone), joined with <c>no_reading</c>, PC-made pre-join server, and every refusal. Bug: an unfinished
    /// server stays grey and forces paying for a second VPS, or a hub/busy/occupied/foreign-fleet server gets overwritten.</summary>
    [TestMethod]
    public void Reuse_for_agent_servers_covers_unfinished_install_place_no_reading_pc_made_and_refusals()
    {
        var devices = new PcNetwork.Device[]
        {
            new("worker-2", "100.64.0.10", true, "worker-2"),
            new("worker-3", "100.64.0.11", true, "worker-3"),
            new("worker-4", "100.64.0.12", true, "worker-4"),
            new("worker-5", "100.64.0.13", false, "worker-5"),
        };
        var servers = new[]
        {
            Entry("hub", hub: true, available: true, address: "100.64.0.9"),
            Entry("worker-2", available: true, address: "100.64.0.10"),
            Entry("worker-busy", available: true, why: ["busy"], address: "100.64.0.20"),
            Entry("worker-used", agents: ["iris"], available: true, address: "100.64.0.31"),
            Entry("worker-noread", joined: true, available: false, why: ["no_reading"], address: "100.64.0.32"),
            Entry("worker-noaddr", available: true, address: null),
        };
        var empty = new HashSet<string>(StringComparer.Ordinal);
        var finished = new HashSet<string>(StringComparer.Ordinal) { "worker-2" };
        var made = new HashSet<string>(StringComparer.Ordinal) { "worker-3", "worker-4", "worker-5" };

        // Free server whose install never finished -> Install again.
        Assert.AreEqual(new CloudReuse.Install("100.64.0.10"),
            Server(name: "worker-2", madeFor: "agent").Reuse(InstallJob.Join, servers, devices, empty, empty, placing: false));

        // Free server whose install finished -> Place when placing, null when standalone.
        Assert.AreEqual(new CloudReuse.Place("worker-2"),
            Server(name: "worker-2", madeFor: "agent").Reuse(InstallJob.Join, servers, devices, finished, empty, placing: true));
        Assert.IsNull(
            Server(name: "worker-2", madeFor: "agent").Reuse(InstallJob.Join, servers, devices, finished, empty, placing: false));

        // Joined with no_reading -> Install again.
        Assert.AreEqual(new CloudReuse.Install("100.64.0.32"),
            Server(name: "worker-noread", madeFor: "agent").Reuse(InstallJob.Join, servers, devices, finished, empty, placing: false));

        // PC-made server not yet listed by hub, online on Tailscale -> Install at device address.
        Assert.AreEqual(new CloudReuse.Install("100.64.0.11"),
            Server(name: "worker-3", madeFor: "agent").Reuse(InstallJob.Join, servers, devices, empty, made, placing: false));

        // Refusals: hub job, stopped server, null servers, hub row, busy, occupied, not PC-made, hub-labeled, offline, duplicate address.
        Assert.IsNull(Server(name: "worker-2").Reuse(InstallJob.Hub, servers, devices, empty, made, placing: true));
        Assert.IsNull(Server(name: "worker-2", running: false).Reuse(InstallJob.Join, servers, devices, empty, made, placing: true));
        Assert.IsNull(Server(name: "worker-2").Reuse(InstallJob.Join, null, devices, empty, made, placing: true));
        Assert.IsNull(Server(name: "hub").Reuse(InstallJob.Join, servers, devices, empty, made, placing: true));
        Assert.IsNull(Server(name: "worker-busy").Reuse(InstallJob.Join, servers, devices, empty, made, placing: true));
        Assert.IsNull(Server(name: "worker-used").Reuse(InstallJob.Join, servers, devices, empty, made, placing: true));
        Assert.IsNull(Server(name: "worker-noaddr").Reuse(InstallJob.Join, servers, [], empty, empty, placing: true));
        Assert.IsNull(Server(name: "worker-3", madeFor: "agent").Reuse(InstallJob.Join, servers, devices, empty, empty, placing: false), "provider label alone never proves fleet");
        Assert.IsNull(Server(name: "worker-4", madeFor: "hub").Reuse(InstallJob.Join, servers, devices, empty, made, placing: false), "hub VPS never reused as agent server");
        Assert.IsNull(Server(name: "worker-5", madeFor: "agent").Reuse(InstallJob.Join, servers, devices, empty, made, placing: false), "offline PC-made server cannot be reached");
        Assert.IsNull(Server(name: "worker-3", madeFor: "agent").Reuse(
            InstallJob.Join, [Entry("other", address: "100.64.0.11")], devices, empty, made, placing: false), "address already listed by hub");
    }

    /// <summary>**<see cref="CloudExisting.HubAgain"/> recovers a stopped first-run hub build** only when proven by this
    /// PC's own build record and live device. Bug: a hub build that stopped before finishing stays grey, or a rival build
    /// with the same name or an excluded hub address gets reinstalled over the wrong machine.</summary>
    [TestMethod]
    public void HubAgain_proves_earlier_hub_build_by_id_joined_address_or_unique_on_network_carrier()
    {
        var at = new DateTimeOffset(2026, 12, 1, 10, 0, 0, TimeSpan.Zero);
        var joined = BuildRecord.Begin("hetzner", "hub", null, "worker-1", "l1", at)
            .Made("42", at.AddSeconds(20))
            .Joined(at.AddSeconds(40), "http://100.64.0.9:8765/");
        var devices = new[] { new PcNetwork.Device("worker-1", "100.64.0.9", true, "worker-1") };

        Assert.AreEqual(new CloudReuse.Install("100.64.0.9"),
            Server(id: "42", name: "worker-1", madeFor: "hub").HubAgain(CloudProvider.Hetzner, [joined], devices));
        Assert.IsNull(
            Server(id: "42", name: "worker-1", madeFor: "hub").HubAgain(CloudProvider.Hetzner, [joined], devices,
                except: new HashSet<string>(StringComparer.Ordinal) { "100.64.0.9" }), "excluded hub address");
        Assert.IsNull(
            Server(id: "42", name: "worker-1", running: false).HubAgain(CloudProvider.Hetzner, [joined], devices), "stopped server");
        Assert.IsNull(
            Server(id: "../bad", name: "worker-1").HubAgain(CloudProvider.Hetzner, [joined], devices), "invalid provider id");
        Assert.IsNull(
            Server(id: "42", name: "worker-1").HubAgain(CloudProvider.DigitalOcean, [joined], devices), "wrong provider");

        // Unjoined build with OnNetwork == true and unique carrier works, but rival build or OnNetwork == false refuses.
        var unjoined = BuildRecord.Begin("hetzner", "hub", null, "worker-7", "l1", at)
            .Made("77", at.AddSeconds(20))
            .End(at.AddMinutes(5), onNetwork: true);
        var hostCarrier = new[] { new PcNetwork.Device("worker-7-1", "100.64.1.4", true, "worker-7") };
        Assert.AreEqual(new CloudReuse.Install("100.64.1.4"),
            Server(id: "77", name: "worker-7", madeFor: "hub").HubAgain(CloudProvider.Hetzner, [unjoined], hostCarrier));

        var rival = BuildRecord.Begin("hetzner", "agent", HubA.AbsoluteUri, "worker-7", "l1", at.AddMinutes(10));
        Assert.IsNull(
            Server(id: "77", name: "worker-7", madeFor: "hub").HubAgain(CloudProvider.Hetzner, [unjoined, rival], hostCarrier),
            "rival build of same name prevents unjoined reuse");

        var notOnNet = BuildRecord.Begin("hetzner", "hub", null, "worker-7", "l1", at)
            .Made("77", at.AddSeconds(20))
            .End(at.AddMinutes(5), onNetwork: false);
        Assert.IsNull(
            Server(id: "77", name: "worker-7", madeFor: "hub").HubAgain(CloudProvider.Hetzner, [notOnNet], hostCarrier),
            "build never seen on network cannot be proven");
    }

    /// <summary>**<see cref="MadeServers"/> persists per hub atomically, tracks sweep marks without losing kept ids, and
    /// refuses to clobber unread, corrupt, oversized, directory, or symlink files.** Bug: restarting the app forgets servers
    /// this PC made before they joined, or a corrupt/oversized/symlinked store gets silently overwritten.</summary>
    [TestMethod]
    public void MadeServers_persists_per_hub_atomically_tracks_sweeps_and_guards_corrupt_oversized_and_non_regular_files()
    {
        var folder = TempFolder();
        try
        {
            var store1 = new MadeServers(folder);
            store1.Note("Worker-2", HubA);
            Assert.AreEqual("", store1.Kept(HubA)["worker-2"], "pre-create note keeps empty id");
            store1.Note("Worker-2", "srv-202", HubA);
            store1.Note("worker-3", "srv-303", HubB);

            // Reload from disk in a fresh instance with differently cased/formatted hub URI.
            var store2 = new MadeServers(folder);
            var hubACased = new Uri("HTTP://100.64.0.9:8765");
            var keptA = store2.Kept(hubACased);
            Assert.AreEqual(1, keptA.Count);
            Assert.AreEqual("srv-202", keptA["worker-2"]);
            Assert.AreEqual("srv-303", store2.Kept(HubB)["worker-3"]);

            // Holds & HubsOwn.
            Assert.IsTrue(MadeServers.Holds(Server(id: "srv-202", name: "WORKER-2"), keptA));
            Assert.IsFalse(MadeServers.Holds(Server(id: "srv-999", name: "worker-2"), keptA), "mismatched provider id");
            var at = new DateTimeOffset(2026, 12, 1, 10, 0, 0, TimeSpan.Zero);
            var hubBuild = BuildRecord.Begin("hetzner", "hub", HubA.AbsoluteUri, "worker-1", "l1", at).Made("hub-1", at);
            var agentBuild = BuildRecord.Begin("hetzner", "agent", HubA.AbsoluteUri, "worker-2", "l1", at).Made("srv-202", at);
            var hubsOwn = MadeServers.HubsOwn(HubA, [hubBuild, agentBuild]);
            CollectionAssert.AreEquivalent(new[] { "hub-1" }, hubsOwn.ToList());

            // Sweep hides from Unswept while preserving Kept; new id clears sweep mark.
            store2.Sweep(new Dictionary<string, string> { ["worker-2"] = "srv-202" }, HubA);
            Assert.AreEqual(0, store2.Unswept(HubA).Count);
            Assert.AreEqual("srv-202", store2.Kept(HubA)["worker-2"]);
            store2.Note("worker-2", "srv-202", HubA);
            Assert.AreEqual(0, store2.Unswept(HubA).Count, "same id keeps sweep mark");
            store2.Note("worker-2", "srv-203", HubA);
            Assert.AreEqual("srv-203", store2.Unswept(HubA)["worker-2"], "new id clears old sweep mark");

            // Forget removes only HubA.
            store2.Forget(HubA);
            Assert.AreEqual(0, store2.Kept(HubA).Count);
            Assert.AreEqual("srv-303", store2.Kept(HubB)["worker-3"]);

            // Read fault must NOT clobber existing data on disk and logs once.
            var logs = new List<string>();
            var faulty = new MadeServers(folder, logs.Add, _ => throw new IOException("locked by scan"));
            faulty.Note("worker-9", "srv-9", HubB);
            faulty.Note("worker-10", "srv-10", HubB);
            Assert.AreEqual(1, logs.Count, "one log line per fault streak");
            Assert.AreEqual("srv-303", new MadeServers(folder).Kept(HubB)["worker-3"], "unread file stays untouched");

            // Corrupt JSON, literal null, null hub map, null entry value, and empty truncated file must NOT be clobbered.
            foreach (var bad in new[]
                     {
                         "{not valid json",
                         "null",
                         "{\"kept\":{\"http://100.64.0.9:8765/\":null}}",
                         "{\"kept\":{\"http://100.64.0.9:8765/\":{\"worker-1\":null}}}",
                         "",
                     })
            {
                var sub = TempFolder();
                try
                {
                    var badLogs = new List<string>();
                    var store = new MadeServers(sub, badLogs.Add);
                    File.WriteAllText(store.Path, bad);
                    Assert.AreEqual(0, store.Kept(HubA).Count);
                    store.Note("worker-8", "srv-8", HubA);
                    Assert.AreEqual(bad, File.ReadAllText(store.Path), "corrupt file must not be clobbered");
                    Assert.AreEqual(1, badLogs.Count, "logged once per corrupt streak");
                }
                finally { DeleteFolder(sub); }
            }

            // Pre-read oversized file (> LargestFile on disk) and post-read oversized bytes must log and NOT clobber.
            var bigDir = TempFolder();
            try
            {
                var bigLogs = new List<string>();
                var bigStore = new MadeServers(bigDir, bigLogs.Add);
                var oversized = new byte[ChoiceStoreFiles.LargestFile + 10];
                Array.Fill(oversized, (byte)' ');
                File.WriteAllBytes(bigStore.Path, oversized);
                Assert.AreEqual(0, bigStore.Kept(HubA).Count);
                bigStore.Note("worker-8", "srv-8", HubA);
                Assert.AreEqual(oversized.Length, new FileInfo(bigStore.Path).Length, "oversized file must not be clobbered");
                Assert.IsTrue(bigLogs.Any(l => l.Contains("too large", StringComparison.Ordinal)));

                var growLogs = new List<string>();
                File.WriteAllText(bigStore.Path, "{}");
                var growing = new MadeServers(bigDir, growLogs.Add, _ => new byte[ChoiceStoreFiles.LargestFile + 1]);
                growing.Note("worker-8", "srv-8", HubA);
                Assert.AreEqual("{}", File.ReadAllText(bigStore.Path), "post-read oversized bytes must not clobber");
                Assert.IsTrue(growLogs.Any(l => l.Contains("too large", StringComparison.Ordinal)));
            }
            finally { DeleteFolder(bigDir); }

            // Directory, live symlink, and dangling symlink at store path must log "no regular file" and never clobber.
            var dirCase = TempFolder();
            try
            {
                var dirLogs = new List<string>();
                var dirStore = new MadeServers(dirCase, dirLogs.Add);
                Directory.CreateDirectory(dirStore.Path);
                Assert.AreEqual(0, dirStore.Kept(HubA).Count);
                dirStore.Note("worker-8", "srv-8", HubA);
                Assert.IsTrue(Directory.Exists(dirStore.Path), "directory must not be replaced");
                Assert.IsTrue(dirLogs.Any(l => l.Contains("no regular file", StringComparison.Ordinal)));
            }
            finally { DeleteFolder(dirCase); }

            if (!OperatingSystem.IsWindows())
            {
                var symCase = TempFolder();
                try
                {
                    var symLogs = new List<string>();
                    var symStore = new MadeServers(symCase, symLogs.Add);
                    var realTarget = Path.Combine(symCase, "target.json");
                    File.WriteAllText(realTarget, "{}");
                    File.CreateSymbolicLink(symStore.Path, realTarget);
                    Assert.AreEqual(0, symStore.Kept(HubA).Count);
                    symStore.Note("worker-8", "srv-8", HubA);
                    Assert.AreEqual("{}", File.ReadAllText(realTarget), "live symlink target must not be touched");
                    Assert.IsNotNull(new FileInfo(symStore.Path).LinkTarget, "live symlink must not be replaced");
                    Assert.IsTrue(symLogs.Any(l => l.Contains("no regular file", StringComparison.Ordinal)));

                    // Dangling symlink (target deleted).
                    File.Delete(realTarget);
                    var dangleLogs = new List<string>();
                    var dangleStore = new MadeServers(symCase, dangleLogs.Add);
                    Assert.AreEqual(0, dangleStore.Kept(HubA).Count);
                    dangleStore.Note("worker-8", "srv-8", HubA);
                    Assert.IsNotNull(new FileInfo(dangleStore.Path).LinkTarget, "dangling symlink must not be clobbered");
                    Assert.IsTrue(dangleLogs.Any(l => l.Contains("no regular file", StringComparison.Ordinal)));
                }
                finally { DeleteFolder(symCase); }
            }
        }
        finally { DeleteFolder(folder); }
    }

    /// <summary>**<see cref="InstallEnds"/> persists per hub, validates finished servers by their current address, and
    /// guards corrupt, oversized, directory, and symlink files.** Bug: a replaced server reusing the name of a removed
    /// server at a new Tailscale IP is treated as already finished, or a corrupt/symlinked file gets overwritten.</summary>
    [TestMethod]
    public void InstallEnds_persists_per_hub_rejects_stale_address_accepts_hub_mark_and_guards_damaged_files()
    {
        var folder = TempFolder();
        try
        {
            var ends = new InstallEnds(folder);
            ends.Note("Worker-2", "100.64.0.10", HubA);
            ends.Note("worker-3", "100.64.0.11", HubB);

            var reloaded = new InstallEnds(folder);
            var endedA = reloaded.Ended(HubA);
            Assert.AreEqual("100.64.0.10", endedA["worker-2"]);

            var servers = new[]
            {
                Entry("worker-2", address: "100.64.0.10"),      // matches PC note
                Entry("worker-4", address: "100.64.0.12"),      // matches hub mark from another client
                Entry("worker-5", address: "100.64.0.13"),      // hub mark has stale address
            };
            var finished = InstallEnds.Finished(servers, endedA, s => s.Name switch
            {
                "worker-4" => "100.64.0.12",
                "worker-5" => "100.64.0.99",
                _ => null,
            });
            CollectionAssert.AreEquivalent(new[] { "worker-2", "worker-4" }, finished.ToList());

            // Same name at a new address after replacement is NOT finished.
            var replaced = InstallEnds.Finished([Entry("worker-2", address: "100.64.1.6")], endedA);
            Assert.AreEqual(0, replaced.Count, "replaced server at new address must re-run install");

            reloaded.Forget(HubA);
            Assert.AreEqual(0, new InstallEnds(folder).Ended(HubA).Count);
            Assert.AreEqual("100.64.0.11", new InstallEnds(folder).Ended(HubB)["worker-3"]);

            // Corrupt JSON, null maps/values, oversized file, directory, and dangling symlink must not be clobbered.
            foreach (var bad in new[]
                     {
                         "{corrupt",
                         "null",
                         "{\"ended\":{\"http://100.64.0.9:8765/\":null}}",
                         "{\"ended\":{\"http://100.64.0.9:8765/\":{\"worker-2\":null}}}",
                     })
            {
                var sub = TempFolder();
                try
                {
                    var logs = new List<string>();
                    var store = new InstallEnds(sub, logs.Add);
                    File.WriteAllText(store.Path, bad);
                    Assert.AreEqual(0, store.Ended(HubA).Count);
                    store.Note("worker-2", "100.64.0.10", HubA);
                    Assert.AreEqual(bad, File.ReadAllText(store.Path), "corrupt InstallEnds must not be clobbered");
                    Assert.AreEqual(1, logs.Count);
                }
                finally { DeleteFolder(sub); }
            }

            var bigDir = TempFolder();
            try
            {
                var logs = new List<string>();
                var store = new InstallEnds(bigDir, logs.Add);
                File.WriteAllBytes(store.Path, Encoding.UTF8.GetBytes(new string(' ', ChoiceStoreFiles.LargestFile + 1)));
                store.Note("worker-2", "100.64.0.10", HubA);
                Assert.AreEqual(ChoiceStoreFiles.LargestFile + 1, new FileInfo(store.Path).Length);
                Assert.IsTrue(logs.Any(l => l.Contains("too large", StringComparison.Ordinal)));

                var growLogs = new List<string>();
                File.WriteAllText(store.Path, "{}");
                var growing = new InstallEnds(bigDir, growLogs.Add, _ => new byte[ChoiceStoreFiles.LargestFile + 1]);
                growing.Note("worker-2", "100.64.0.10", HubA);
                Assert.AreEqual("{}", File.ReadAllText(store.Path));
                Assert.IsTrue(growLogs.Any(l => l.Contains("too large", StringComparison.Ordinal)));
            }
            finally { DeleteFolder(bigDir); }

            var dirCase = TempFolder();
            try
            {
                var logs = new List<string>();
                var store = new InstallEnds(dirCase, logs.Add);
                Directory.CreateDirectory(store.Path);
                store.Note("worker-2", "100.64.0.10", HubA);
                Assert.IsTrue(Directory.Exists(store.Path));
                Assert.IsTrue(logs.Any(l => l.Contains("no regular file", StringComparison.Ordinal)));
            }
            finally { DeleteFolder(dirCase); }

            if (!OperatingSystem.IsWindows())
            {
                var symCase = TempFolder();
                try
                {
                    var logs = new List<string>();
                    var store = new InstallEnds(symCase, logs.Add);
                    File.CreateSymbolicLink(store.Path, Path.Combine(symCase, "missing.json"));
                    store.Note("worker-2", "100.64.0.10", HubA);
                    Assert.IsNotNull(new FileInfo(store.Path).LinkTarget);
                    Assert.IsTrue(logs.Any(l => l.Contains("no regular file", StringComparison.Ordinal)));
                }
                finally { DeleteFolder(symCase); }
            }
        }
        finally { DeleteFolder(folder); }
    }

    /// <summary>**<see cref="EarlierServerLines"/> warns once before paying for a second hub VPS and clears stale lines
    /// once an earlier server becomes reusable.** Bug: the press either rents a second server without warning or refuses
    /// even after the owner saw the line and pressed again.</summary>
    [TestMethod]
    public void EarlierServerLines_holds_first_untaken_line_and_tracks_stale_lines()
    {
        var lines = new EarlierServerLines([("worker-1 already exists.", true), ("worker-2 already exists.", false), ("worker-3 already exists.", false)]);
        Assert.AreEqual("worker-2 already exists.", lines.Now);
        Assert.IsTrue(lines.Has("worker-1 already exists."));
        Assert.IsFalse(lines.Has("unrelated warning"));
        Assert.AreEqual("worker-2 already exists.", lines.Says(null), "first press warns instead of creating");
        Assert.AreEqual("worker-2 already exists.", lines.Says("worker-1 already exists."), "different line warns with current");
        Assert.IsNull(lines.Says("worker-2 already exists."), "second press over same line proceeds");
        Assert.IsTrue(lines.Stale("worker-1 already exists."), "line of now-taken server is stale");
        Assert.IsFalse(lines.Stale("worker-2 already exists."), "current line stays");
        Assert.IsFalse(lines.Stale("unrelated warning"));

        var allTaken = new EarlierServerLines([("worker-1 already exists.", true)]);
        Assert.IsNull(allTaken.Now);
        Assert.IsNull(allTaken.Says(null));
        Assert.IsTrue(allTaken.Stale("worker-1 already exists."));
    }

    /// <summary>**<see cref="CloudStep.AskAnotherProject"/> scopes <c>AnotherProject</c> to the active provider, preserves
    /// it until a new token passes validation, bumps <c>Listing</c>, cancels a retry wait, and refuses while an active read
    /// runs.** Bug: pressing "Servers in another project?" either re-opens the old Hetzner project immediately, breaks
    /// <c>Holds</c> for unrelated providers, clears <c>AnotherProject</c> on a rejected token, or is ignored during a retry
    /// wait.</summary>
    [TestMethod]
    public async Task CloudStep_AskAnotherProject_resets_choice_bumps_listing_cancels_retry_wait_and_refuses_while_busy()
    {
        var folder = TempFolder();
        try
        {
            var status = new StandInStatus();
            var hetzner = new StandInCloud(CloudProvider.Hetzner, status) { IsHeld = true };
            var digitalOcean = new StandInCloud(CloudProvider.DigitalOcean, status) { IsHeld = true };
            hetzner.Existing.Add(Server(id: "11", name: "proj-a-1"));
            var net = new StandInNet();
            var records = new SetupRecords(folder, "l1");
            var pauseStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var pauseGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var step = new CloudStep(new CloudDeps(
                p => p == CloudProvider.DigitalOcean ? digitalOcean : hetzner,
                net, _ => Task.FromResult<string?>(status.Json()),
                () => AppSshKey.Make().PublicLine, records.Builds, () => DateTimeOffset.UtcNow,
                async (_, cancel) => { pauseStarted.TrySetResult(); await pauseGate.Task.WaitAsync(cancel); }));

            await step.OpenAsync(CloudProvider.Hetzner, CloudServerUse.Agent);
            var before = step.Now;
            Assert.AreEqual(CloudStep.Stage.Choosing, before.Stage);
            Assert.IsTrue(step.Holds(CloudProvider.Hetzner));
            Assert.IsFalse(before.AnotherProject);

            Assert.IsTrue(step.AskAnotherProject());
            var asked = step.Now;
            Assert.AreEqual(CloudStep.Stage.Token, asked.Stage);
            Assert.IsTrue(asked.AnotherProject);
            Assert.IsFalse(asked.TokenTaken);
            Assert.IsNull(asked.Offer);
            Assert.AreEqual(0, asked.Existing.Count);
            Assert.AreEqual(before.Listing + 1, asked.Listing);
            Assert.IsFalse(step.Holds(CloudProvider.Hetzner), "old held token must not auto-reopen old project");
            Assert.IsTrue(step.Holds(CloudProvider.DigitalOcean), "AnotherProject is scoped to Hetzner only");

            // Sending the new project's token clears AnotherProject and loads the new project's servers.
            hetzner.Existing.Clear();
            hetzner.Existing.Add(Server(id: "22", name: "proj-b-1"));
            await step.SendTokenAsync(CloudProvider.Hetzner, "new-project-token-1234567890", CloudServerUse.Agent);
            Assert.AreEqual(CloudStep.Stage.Choosing, step.Now.Stage);
            Assert.IsFalse(step.Now.AnotherProject);
            Assert.IsTrue(step.Now.TokenTaken);
            Assert.AreEqual("proj-b-1", step.Now.Existing.Single().Name);
            Assert.AreEqual(asked.Listing + 1, step.Now.Listing);

            // While an active read is in flight, AskAnotherProject refuses.
            var holdOffer = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            hetzner.Offering = _ => holdOffer.Task;
            var reading = step.OpenAsync(CloudProvider.Hetzner, CloudServerUse.Agent);
            Assert.IsFalse(step.AskAnotherProject(), "must not interrupt an active read");
            holdOffer.SetResult();
            await reading;

            // While ReadAsync is waiting in ReadsAgain pause, AskAnotherProject takes over and cancels the wait.
            hetzner.Offering = _ => Task.FromException(new CloudException(CloudFailure.Unreachable, CloudProvider.Hetzner));
            var retrying = step.OpenAsync(CloudProvider.Hetzner, CloudServerUse.Agent);
            await pauseStarted.Task.WaitAsync(SetupRig.HangWait);
            Assert.IsTrue(step.AskAnotherProject(), "must take over during ReadsAgain pause");
            await retrying.WaitAsync(SetupRig.HangWait);
            Assert.AreEqual(CloudStep.Stage.Token, step.Now.Stage);
            Assert.IsTrue(step.Now.AnotherProject);
        }
        finally { DeleteFolder(folder); }
    }

    /// <summary>**<c>CloudStep.MakeNew</c> with <c>expectedListing</c> refuses a stale press after switching projects or
    /// reloading the server list, and a throwing <c>Changed</c> handler never wedges <c>Busy</c>.** Bug: a press that waited
    /// for the hub creates a server in a different project, or a subscriber throw permanently locks <c>CloudStep.Busy</c>.</summary>
    [TestMethod]
    public async Task CloudStep_MakeNew_refuses_stale_listing_and_changed_choice_and_does_not_wedge_on_throwing_Changed()
    {
        var folder = TempFolder();
        try
        {
            var status = new StandInStatus();
            var cloud = new StandInCloud(CloudProvider.Hetzner, status) { IsHeld = true };
            var records = new SetupRecords(folder, "l1");
            var step = new CloudStep(new CloudDeps(
                _ => cloud, new StandInNet(), _ => Task.FromResult<string?>(status.Json()),
                () => AppSshKey.Make().PublicLine, records.Builds, () => DateTimeOffset.UtcNow,
                (_, cancel) => Task.Delay(1, cancel)));

            await step.OpenAsync(CloudProvider.Hetzner, CloudServerUse.Agent);
            var staleListing = step.Now.Listing;
            var offer = step.Now.Offer!;

            Assert.IsTrue(step.AskAnotherProject());
            await step.OpenAsync(CloudProvider.Hetzner, CloudServerUse.Agent);
            Assert.IsTrue(step.Now.Listing > staleListing);

            Assert.IsFalse(step.MakeNew(HubA.AbsoluteUri, null, _ => Task.CompletedTask,
                expectedListing: staleListing, expectedProvider: CloudProvider.Hetzner, expectedOffer: offer),
                "stale listing must never create a server");
            Assert.IsFalse(step.MakeNew(HubA.AbsoluteUri, null, _ => Task.CompletedTask,
                expectedListing: step.Now.Listing, expectedProvider: CloudProvider.DigitalOcean, expectedOffer: offer),
                "mismatched provider must never create a server");
            var otherOffer = offer with { Type = "cx43" };
            Assert.IsFalse(step.MakeNew(HubA.AbsoluteUri, null, _ => Task.CompletedTask,
                expectedListing: step.Now.Listing, expectedProvider: CloudProvider.Hetzner, expectedOffer: otherOffer),
                "mismatched offer must never create a server");
            Assert.AreEqual(0, cloud.Orders.Count, "no provider create call for stale press");

            // A throwing Changed handler during Begin must roll back Busy and Stage cleanly.
            var throwOnce = true;
            step.Changed += () => { if (throwOnce) { throwOnce = false; throw new InvalidOperationException("ui boom"); } };
            try
            {
                step.MakeNew(HubA.AbsoluteUri, null, _ => Task.CompletedTask, expectedListing: step.Now.Listing);
                Assert.Fail("expected Changed exception");
            }
            catch (InvalidOperationException) { }
            Assert.IsFalse(step.Busy, "CloudStep must not wedge Busy after throwing Changed");
            Assert.AreEqual(CloudStep.Stage.Choosing, step.Now.Stage, "previous Choosing stage restored");

            var done = new TaskCompletionSource<InstallTarget>(TaskCreationOptions.RunContinuationsAsynchronously);
            Assert.IsTrue(step.MakeNew(HubA.AbsoluteUri, null, t => { done.TrySetResult(t); return Task.CompletedTask; },
                expectedListing: step.Now.Listing, expectedProvider: CloudProvider.Hetzner, expectedOffer: step.Now.Offer));
            var target = await done.Task.WaitAsync(SetupRig.HangWait);
            Assert.AreEqual("100.64.0.9", target.Host);
            Assert.AreEqual(1, cloud.Orders.Count);
        }
        finally { DeleteFolder(folder); }
    }

    /// <summary>**<see cref="CloudStep.UseChosen"/> resolves Place, InstallDirect, and CheckVps atomically and refuses
    /// unfit, stale-listing, mismatched-serverId, or empty-target selections without clearing the list.** Bug: switching
    /// <c>Chosen</c> on the same <c>Listing</c> pairs Server A's reuse with Server B's id/name, or an unfit server starts a
    /// check.</summary>
    [TestMethod]
    public async Task CloudStep_UseChosen_dispatches_place_direct_install_and_vps_check_and_refuses_unfit_or_mismatched_server()
    {
        var folder = TempFolder();
        try
        {
            var status = new StandInStatus();
            var cloud = new StandInCloud(CloudProvider.Hetzner, status) { IsHeld = true };
            var ready = Server(id: "10", name: "worker-2", ipv4: "203.0.113.10", madeFor: "agent");
            var plain = Server(id: "20", name: "custom-vps", ipv4: "203.0.113.20");
            var stopped = Server(id: "30", name: "off-vps", ipv4: "203.0.113.30", running: false);
            cloud.Existing.AddRange([ready, plain, stopped]);

            var records = new SetupRecords(folder, "l1");
            var step = new CloudStep(new CloudDeps(
                _ => cloud, new StandInNet(), _ => Task.FromResult<string?>(status.Json()),
                () => AppSshKey.Make().PublicLine, records.Builds, () => DateTimeOffset.UtcNow,
                (_, cancel) => Task.Delay(1, cancel)));
            var fleet = new HashSet<string>(StringComparer.Ordinal) { "worker-2" };
            var made = new HashSet<string>(StringComparer.Ordinal) { "worker-2" };

            // 1. Place refused when placing == false, empty server, stale listing, or mismatched expectedServerId.
            await step.OpenAsync(CloudProvider.Hetzner, CloudServerUse.Agent);
            var listing1 = step.Now.Listing;
            step.ChooseExisting("10");
            Assert.IsNull(step.UseChosen(InstallJob.Join, fleet, new CloudReuse.Place("worker-2"), made, placing: false));
            Assert.IsNull(step.UseChosen(InstallJob.Join, fleet, new CloudReuse.Place(""), made, placing: true, expectedListing: listing1, expectedServerId: "10"), "empty place target refused");
            Assert.IsNull(step.UseChosen(InstallJob.Join, fleet, new CloudReuse.Install("  "), made, placing: true, expectedListing: listing1, expectedServerId: "10"), "empty install address refused");
            Assert.IsNull(step.UseChosen(InstallJob.Join, fleet, new CloudReuse.Place("worker-2"), made, placing: true, expectedListing: listing1, expectedServerId: "20"), "mismatched expectedServerId refused on same listing");
            Assert.AreEqual(CloudStep.Stage.Choosing, step.Now.Stage, "refusals leave choice intact");
            Assert.IsNull(step.UseChosen(InstallJob.Join, fleet, new CloudReuse.Place("worker-2"), made, placing: true, expectedListing: listing1 - 1, expectedServerId: "10"), "stale listing refused");
            var place = step.UseChosen(InstallJob.Join, fleet, new CloudReuse.Place("worker-2"), made, placing: true, expectedListing: listing1, expectedServerId: "10");
            Assert.AreEqual(new CloudStep.UseAction.Place("worker-2"), place);
            Assert.AreEqual(CloudStep.Stage.Token, step.Now.Stage);
            Assert.AreEqual(listing1 + 1, step.Now.Listing);

            // 2. CloudReuse.Install: direct root install when PC-made; CheckVps at private address when not PC-made.
            await step.OpenAsync(CloudProvider.Hetzner, CloudServerUse.Agent);
            step.ChooseExisting("10");
            var direct = step.UseChosen(InstallJob.Join, fleet, new CloudReuse.Install("100.64.0.10"), made, expectedServerId: "10");
            Assert.AreEqual(new CloudStep.UseAction.InstallDirect(CloudProvider.Hetzner, "10", "worker-2", new InstallTarget("100.64.0.10")), direct);

            await step.OpenAsync(CloudProvider.Hetzner, CloudServerUse.Agent);
            step.ChooseExisting("10");
            var viaVps = step.UseChosen(InstallJob.Join, fleet, new CloudReuse.Install("100.64.0.10"), made: new HashSet<string>(StringComparer.Ordinal), expectedServerId: "10");
            Assert.AreEqual(new CloudStep.UseAction.CheckVps(CloudProvider.Hetzner, "10", "worker-2", "100.64.0.10"), viaVps);

            // 3. Non-Founderizer fit server -> CheckVps at public IPv4; unfit server -> null (list kept).
            await step.OpenAsync(CloudProvider.Hetzner, CloudServerUse.Agent);
            step.ChooseExisting("30");
            Assert.IsNull(step.UseChosen(InstallJob.Join, fleet, reuse: null, expectedServerId: "30"), "off server is unfit");
            Assert.AreEqual(CloudStep.Stage.Choosing, step.Now.Stage);

            step.ChooseExisting("20");
            var plainCheck = step.UseChosen(InstallJob.Join, fleet, reuse: null, expectedServerId: "20");
            Assert.AreEqual(new CloudStep.UseAction.CheckVps(CloudProvider.Hetzner, "20", "custom-vps", "203.0.113.20"), plainCheck);
        }
        finally { DeleteFolder(folder); }
    }
}
