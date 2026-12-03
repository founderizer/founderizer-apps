using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Setup.Cloud;
using Founderizer.Setup.FirstRun;
using Founderizer.Setup.Install;
using Founderizer.Setup.Network;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Setup.Tests;

/// <summary>**Start again with no reading of this PC's own Tailscale** (the Mac's StartAgainTests, made stronger by
/// <c>a9205209e1</c> and <c>35369254d6</c>): no reading is not known, never "offline", so a server that may still run is
/// never forgotten and its machine never removed.</summary>
[TestClass]
public sealed class StartAgainTests
{
    private const string Hub = "http://100.64.0.20:8765/";
    private static readonly DateTimeOffset Zero = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);

    /// <summary>A build of this hub at Hetzner, <paramref name="at"/> seconds after the start, whose server has <paramref name="id"/>.</summary>
    private static BuildRecord Build(string name, string id, string use = "agent", double at = 0) =>
        BuildRecord.Begin("hetzner", use, Hub, name, "launch-0", Zero.AddSeconds(at)).Made(id, Zero.AddSeconds(at + 30));

    /// <summary>A device of the fleet's tag on the private network, made <paramref name="created"/> seconds after the start.</summary>
    private static FleetDevice Device(string id, string name, double created, bool connected = false, string address = "100.64.0.9") =>
        new(id, name, name, [address], [TailscaleApi.Tag], Zero.AddSeconds(created), true, false, connected);

    private static readonly BuildRecord First = Build("worker-1", "101", "hub"), Second = Build("worker-2", "102", at: 600);

    private static CloudExisting Listed(string id, string name) => new(id, name, null, "cx23", 4096, "ubuntu", "24.04", "Nuremberg", true, null, null);

    /// <summary>The calls of a run, as a list of what each did; the provider has no server of each id in <see cref="NotThere"/>
    /// (a 404), and <see cref="Online"/> is null for no reading of this PC's own Tailscale.</summary>
    private sealed class Calls : StartAgain.IWork
    {
        public readonly List<string> All = [];
        public IReadOnlyList<FleetDevice> Devices = [];
        public IReadOnlySet<string>? Online = new HashSet<string>();
        public IReadOnlySet<string> NotThere = new HashSet<string>();

        public Task<CloudDeletion> DeleteServerAsync(StartAgain.Server server, Action accepted, CancellationToken cancel)
        {
            All.Add($"server {server.Provider.Raw()} {server.ServerId}");
            if (NotThere.Contains(server.ServerId))
                return Task.FromResult(new CloudDeletion(false, new CloudException(CloudFailure.Refused, server.Provider, "not found")));
            accepted();
            return Task.FromResult(new CloudDeletion(true));
        }

        public Task DeleteFirewallsAsync(CloudProvider provider, string name, IReadOnlySet<string> deleted, CancellationToken cancel)
        {
            All.Add($"firewalls {name}");
            return Task.CompletedTask;
        }

        public Task DeleteKeyAsync(CloudProvider provider, CancellationToken cancel)
        {
            All.Add("key");
            return Task.CompletedTask;
        }

        public Task<IReadOnlyList<FleetDevice>> DevicesAsync(CancellationToken cancel)
        {
            All.Add("devices");
            return Task.FromResult(Devices);
        }

        public Task DeleteDeviceAsync(string id, CancellationToken cancel)
        {
            All.Add($"device {id}");
            return Task.CompletedTask;
        }

        public Task<(IReadOnlySet<string> Addresses, string? Name)> ThisPcAsync(CancellationToken cancel) =>
            Task.FromResult<(IReadOnlySet<string>, string?)>((new HashSet<string> { "100.64.0.1" }, "desk"));

        public Task<IReadOnlySet<string>?> OnlineAsync(CancellationToken cancel) => Task.FromResult(Online);
        public void NoteDeleted(CloudProvider provider, string id) { }
        public void ForgetDeleted(CloudProvider provider, string id) { }
        public bool DeletedBefore(CloudProvider provider, string id) => false;

        public Task ClearAppAsync(bool hubServerDeleted, CancellationToken cancel)
        {
            All.Add($"app hubServerDeleted={(hubServerDeleted ? "true" : "false")}");
            return Task.CompletedTask;
        }
    }

    /// <summary>Bug that this catches: no reading of this PC's own Tailscale (no answer, an empty one, words that are not
    /// its JSON, a status with no state or a state that is no text, a Tailscale that does not run) gives an empty set, which
    /// reads as "no machine online"; or a Tailscale that runs and sees no device gives no reading. So no reading is null,
    /// and a running Tailscale gives the addresses of its peers that are online, also none.</summary>
    [TestMethod]
    public void This_PCs_Tailscale_gives_the_addresses_online_or_no_reading()
    {
        const string status = """{"BackendState":"Running","Self":{"TailscaleIPs":["100.64.0.2"]},"Peer":{"a":{"Online":true,"TailscaleIPs":["100.64.0.9","fd7a:115c:a1e0::9"]},"b":{"Online":false,"TailscaleIPs":["100.64.0.11"]}}}""";
        CollectionAssert.AreEquivalent(new[] { "100.64.0.9", "fd7a:115c:a1e0::9" }, StartAgain.OnlineAddresses(status)!.ToList());
        foreach (var said in new[] { null, "", "no json", "[]", """{"BackendState":"Stopped","Peer":null}""", "{}", """{"BackendState":1}""",
                                     """{"Peer":{"a":{"Online":true,"TailscaleIPs":["100.64.0.9"]}}}""" })
            Assert.IsNull(StartAgain.OnlineAddresses(said), said ?? "null");
        var none = StartAgain.OnlineAddresses("""{"BackendState":"Running","Peer":null}""");
        Assert.IsNotNull(none, "a Tailscale that runs and sees no device is a reading");
        Assert.AreEqual(0, none.Count);
    }

    /// <summary>Bug that this catches: with no reading of this PC's own Tailscale, a server that the provider's list does
    /// not show, whose machine Tailscale's API says is not connected (the API lags), is gone, and the app forgets a server
    /// that still costs money. So with no reading such a server stays a row, and nothing is gone; with a reading, the list
    /// and the machines decide as before; and a device of another time is still not the build's.</summary>
    [TestMethod]
    public void With_no_reading_a_server_that_may_still_run_stays_a_row()
    {
        var devices = new[] { Device("n1", "worker-1", 60, connected: true), Device("n2", "worker-2", 660, address: "100.64.0.11") };
        StartAgain.Proven Proven(IReadOnlySet<string>? online) =>
            StartAgain.ProvenFor(Hub, [First, Second], new Dictionary<CloudProvider, IReadOnlyList<CloudExisting>> { [CloudProvider.Hetzner] = [] },
                                 build => StartAgain.IsAlive(build, devices, online));
        var one = Proven(new HashSet<string>());
        CollectionAssert.AreEqual(new[] { "101" }, one.Servers.Select(s => s.ServerId).ToList(), "worker-1's machine holds its connection");
        CollectionAssert.AreEqual(new[] { Second }, one.Gone.ToList());
        CollectionAssert.AreEqual(new[] { "101", "102" }, Proven(new HashSet<string> { "100.64.0.11" }).Servers.Select(s => s.ServerId).ToList(),
                                  "this PC's Tailscale shows worker-2's address online");
        var unread = Proven(null);
        CollectionAssert.AreEqual(new[] { "101", "102" }, unread.Servers.Select(s => s.ServerId).ToList(), "with no reading, worker-2 may still run");
        Assert.AreEqual(0, unread.Gone.Count);
        Assert.IsFalse(StartAgain.IsAlive(First, [Device("n9", "worker-1", 86_400, connected: true)], null),
                       "a machine of that name from another time says nothing, also with no reading");
    }

    /// <summary>Bug that this catches: with no reading of this PC's own Tailscale, the provider's 404 counts as done for a
    /// server whose machine the private network still has, so the run goes on, deletes the firewalls, removes the machines
    /// and forgets the hub of a server that still costs money. So with no reading the 404 is no deletion: the step fails
    /// with the server's name and nothing after it runs; with a reading that shows the machine off, the run goes on.</summary>
    [TestMethod]
    public async Task With_no_reading_a_404_is_no_deletion()
    {
        var proven = StartAgain.ProvenFor(Hub, [First, Second], new Dictionary<CloudProvider, IReadOnlyList<CloudExisting>>
        {
            [CloudProvider.Hetzner] = [Listed("101", "worker-1"), Listed("102", "worker-2")],
        });
        var plan = StartAgain.Plan.Of(Hub, proven, null);
        Assert.AreEqual(5, plan.Steps().Count);
        var off = new Calls
        {
            Devices = [Device("n1", "worker-1", 60), Device("n2", "worker-2", 660, address: "100.64.0.11")],
            NotThere = new HashSet<string> { "101", "102" },
        };
        var done = await StartAgain.RunAsync(plan.Steps(), plan.Builds, plan.Rivals, off);
        Assert.IsTrue(done.All(s => s.State == StartAgain.StepState.Done && !s.Deleted), "a reading shows both machines off: the 404s are done");
        var unread = new Calls { Devices = off.Devices, NotThere = off.NotThere, Online = null };
        var held = await StartAgain.RunAsync(plan.Steps(), plan.Builds, plan.Rivals, unread);
        CollectionAssert.AreEqual(new[] { StartAgain.StepState.Failed, StartAgain.StepState.Waiting, StartAgain.StepState.Waiting,
                                          StartAgain.StepState.Waiting, StartAgain.StepState.Waiting }, held.Select(s => s.State).ToList());
        Assert.AreEqual("worker-1 is not deleted", held[0].FailedTitle);
        // The provider's own words as one sentence, then that the server still costs money: the 404, and no other throw.
        Assert.AreEqual(StartAgain.Words.Sentence(new CloudException(CloudFailure.Refused, CloudProvider.Hetzner, "not found").Message) +
                        " " + StartAgain.Words.StillCosts, held[0].Says);
        CollectionAssert.AreEqual(new[] { "server hetzner 101", "devices" }, unread.All, "nothing after the step runs");
    }

    /// <summary>Bug that this catches: with no reading of this PC's own Tailscale, the machines' step takes a device that
    /// Tailscale's API says is not connected for one that is off, and removes a machine whose server still runs and still
    /// costs money. So with no reading the device stays, the step fails with its name and the words that the server still
    /// costs money, and no device and no part of the app goes; with a reading that shows it off, it goes.</summary>
    [TestMethod]
    public async Task With_no_reading_the_machines_step_removes_no_machine()
    {
        var gone = StartAgain.ProvenFor(Hub, [First, Second], new Dictionary<CloudProvider, IReadOnlyList<CloudExisting>> { [CloudProvider.Hetzner] = [] });
        var plan = StartAgain.Plan.Of(Hub, gone, null);
        CollectionAssert.AreEqual(new[] { "Remove both machines from Tailscale", "Clear what the app keeps of this fleet" },
                                  plan.Steps().Select(s => s.Title).ToList());
        var off = new Calls { Devices = [Device("n1", "worker-1", 60)] };
        var done = await StartAgain.RunAsync(plan.Steps(), plan.Builds, plan.Rivals, off);
        Assert.IsTrue(done.All(s => s.State == StartAgain.StepState.Done));
        CollectionAssert.AreEqual(new[] { "devices", "device n1", "app hubServerDeleted=false" }, off.All);
        var unread = new Calls { Devices = off.Devices, Online = null };
        var held = await StartAgain.RunAsync(plan.Steps(), plan.Builds, plan.Rivals, unread);
        CollectionAssert.AreEqual(new[] { StartAgain.StepState.Failed, StartAgain.StepState.Waiting }, held.Select(s => s.State).ToList());
        Assert.AreEqual(("worker-1 is not deleted", StartAgain.Words.StillCosts), (held[0].FailedTitle, held[0].Says));
        Assert.IsFalse(unread.All.Any(c => c.StartsWith("device ", StringComparison.Ordinal) || c.StartsWith("app", StringComparison.Ordinal)),
                       string.Join(", ", unread.All));
    }
}
