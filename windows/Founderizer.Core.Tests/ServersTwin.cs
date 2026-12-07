using System;
using System.IO;
using System.Threading.Tasks;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Servers;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>The decode twin of the Servers &amp; System status reads (piece L8a): GET /ui/health, GET /ui/capacity, and
/// the extended fields of GET /ui/servers and GET /ui/machines of the scratch hub of <c>app_decode.py</c>, read as the
/// owner's computer with their checks. Runs only when <c>FLEET_E2E_HUB</c> is set; otherwise inconclusive.</summary>
[TestClass]
[TestCategory("OwnerDecode")]
public sealed class ServersTwin
{
    private static readonly string? HubText = Environment.GetEnvironmentVariable("FLEET_E2E_HUB");
    private static Uri Hub => new(HubText!.TrimEnd('/') + "/");
    private static string Database => Environment.GetEnvironmentVariable("FLEET_E2E_DB") ?? "";

    /// <summary>GET /ui/health, GET /ui/capacity, and the extended server/machine fields decode and pass validation
    /// against the real scratch hub before any PC screen reads them.</summary>
    [TestMethod]
    public async Task health_capacity_and_extended_servers_and_machines_decode_as_the_owners_computer()
    {
        if (HubText is null) Assert.Inconclusive("FLEET_E2E_HUB is not set: the twin runs from app_decode.py --windows");
        var key = Environment.GetEnvironmentVariable("FLEET_E2E_OWNER_KEY");
        if (string.IsNullOrEmpty(key)) Assert.Fail("FLEET_E2E_OWNER_KEY is not set: app_decode.py gives the owner run's key");
        var box = new MemorySecretBox();
        OwnerPcKey.Promote(box, Hub, key);
        var folder = Directory.CreateTempSubdirectory("founderizer-servers-twin-").FullName;
        try
        {
            await using var store = new OwnerStore(new StoreSettings
            {
                Folder = folder,
                Keys = new MemoryKeyStore(),
                Box = box,
                ClientLabel = "Founderizer for Windows (servers decode twin)",
            });
            await store.ConnectOwnerAsync(Hub);
            if (store.State.ReadError is { } e) Assert.Fail($"{e.Read ?? e.Kind.ToString()}: {e.Message} {e.HubWords}");

            var serverCalls = ServersClient.On(store);
            var health = (await ServersClient.HealthAsync(serverCalls)).Value;
            var capacity = (await ServersClient.CapacityAsync(serverCalls)).Value;
            Assert.IsNotNull(health, "the scratch hub serves GET /ui/health");
            Assert.IsNotNull(capacity, "the scratch hub serves GET /ui/capacity");
            Assert.AreEqual(Database, health!.Db);
            Assert.IsTrue(double.IsFinite(health.Time) && health.Time > 0);
            Assert.AreEqual(Database, capacity!.Db);
            Assert.IsTrue(double.IsFinite(capacity.Time) && capacity.StaleAfter > 0);
            Assert.IsTrue(capacity.Agents.Count > 0, "the scratch hub capacity report lists agents");

            var readCalls = OwnerReads.Of(store);
            var servers = (await OwnerReads.ServersAsync(readCalls)).Value!;
            var machines = (await OwnerReads.MachinesAsync(readCalls)).Value!;
            Assert.AreEqual(Database, servers.Db);
            Assert.AreEqual(Database, machines.Db);
            Assert.IsTrue(servers.Servers.Count > 0, "the scratch hub has servers");
            Assert.IsTrue(machines.Machines.Count > 0, "the scratch hub has machines");
            foreach (var server in servers.Servers)
            {
                _ = server.ReadLoad();
                Assert.IsTrue(server.ReadAccess() is { IsRead: true }, $"server {server.Name} access should decode");
                _ = server.ReadHardening();
                _ = server.ReportsLinux(machines.Machines);
                _ = server.TakesModelAccounts;
                _ = server.InstallEnded;
            }
            foreach (var machine in machines.Machines)
            {
                _ = machine.ReadSecurity();
                _ = machine.ReadOs();
                _ = machine.ReadAccess();
                Assert.IsNotNull(machine.ReadNeeds(), $"machine {machine.Agent} needs should decode");
                _ = machine.ReadUse();
                _ = machine.IsBehind;
                _ = machine.RefusedRelease;
            }
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }
}
