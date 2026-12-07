using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Remote;
using Founderizer.Setup.Agents;
using Founderizer.Setup.Cloud;
using Founderizer.Setup.FirstRun;
using Founderizer.Setup.Install;
using Founderizer.Setup.Network;
using Founderizer.Setup.RootJobs;
using Founderizer.Setup.Servers;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Setup.Tests;

/// <summary>**<see cref="AddServerModel"/> across Provider flow (create new, "Use this server", Hetzner "Servers in
/// another project?", pre-build hub reachability gate, stale listing guard) and Other VPS flow (<see cref="ServerCheck"/>,
/// <see cref="PasswordOnce"/>, <see cref="RemoteLogin.KeyOnce"/>, <see cref="InstallPlan.Join"/>)** (Wave C piece L8c).</summary>
[TestClass]
public sealed class AddServerTests
{
    private static readonly Uri Hub = new("http://100.64.0.9:8765/");
    private const double NowSeconds = 1_763_700_100;
    private const double JoinExpires = NowSeconds + 3600;

    private static CloudExisting CloudRow(
        string id, string name, string? ipv4 = "203.0.113.10", string type = "cx23",
        int? memoryMb = 4096, string? system = "ubuntu", string? version = "24.04",
        bool running = true, string? madeFor = null) =>
        new(id, name, ipv4, type, memoryMb, system, version, "Nuremberg, Germany", running, null, madeFor);

    private static ServerEntry HubEntry(
        string name, bool hub = false, bool joined = true, IReadOnlyList<string>? agents = null,
        bool available = true, IReadOnlyList<string>? why = null, string? address = "100.64.0.20") =>
        new(name, hub, joined, agents ?? [], available, why ?? [], "linux", address);

    /// <summary>Generates an in-memory RSA-2048 PKCS#8 PEM private key (unencrypted or PBES2 encrypted) accepted by
    /// <see cref="OwnerKeyFile.Check"/> without spawning any external process.</summary>
    private static byte[] PemKey(string? passphrase = null)
    {
        using var rsa = RSA.Create(2048);
        var pem = passphrase is null
            ? rsa.ExportPkcs8PrivateKeyPem()
            : rsa.ExportEncryptedPkcs8PrivateKeyPem(
                passphrase,
                new PbeParameters(PbeEncryptionAlgorithm.Aes256Cbc, HashAlgorithmName.SHA256, 1000));
        return Encoding.UTF8.GetBytes(pem);
    }

    private sealed class AddServerCalls : OwnerReads.ICalls
    {
        public string? Database { get; set; } = "db-1";
        public string JoinLine { get; set; } = "curl -fsS http://100.64.0.9:8765/join | FLEET_JOIN=7KMQ2PRJ4TVW sh";
        public List<ServerEntry> Servers { get; set; } = [HubEntry("hub", hub: true, available: false, address: "100.64.0.9")];
        public JoinState? Join { get; set; }
        public Func<CancellationToken, Task<OwnerAnswer<ServerList>>>? OnServers { get; set; }
        public int ServerReads;
        public int JoinPosts;

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type, int limit,
                                                CancellationToken cancel) where T : class
        {
            if (route == "ui/servers" && typeof(T) == typeof(ServerList))
            {
                Interlocked.Increment(ref ServerReads);
                if (OnServers is { } custom)
                    return CastAsync<ServerList, T>(custom(cancel));
                var list = new ServerList(Database!, NowSeconds, Servers.ToList(), Join: Join);
                return Task.FromResult(new OwnerAnswer<T>((T)(object)list));
            }
            throw new InvalidOperationException("unexpected route " + route);
        }

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body,
            System.Text.Json.Serialization.Metadata.JsonTypeInfo<TBody> bodyType,
            System.Text.Json.Serialization.Metadata.JsonTypeInfo<TAnswer> answerType, Guid? requestId,
            CancellationToken cancel) where TAnswer : class
        {
            if (route == "ui/servers/join" && typeof(TAnswer) == typeof(JoinCode))
            {
                Interlocked.Increment(ref JoinPosts);
                var code = new JoinCode(true, requestId!.Value.ToString("D"), "", "linux", JoinExpires, "7KMQ2PRJ4TVW", JoinLine);
                return Task.FromResult(new OwnerAnswer<TAnswer>((TAnswer)(object)code));
            }
            throw new InvalidOperationException("unexpected post " + route);
        }

        private static async Task<OwnerAnswer<TOut>> CastAsync<TIn, TOut>(Task<OwnerAnswer<TIn>> task)
            where TIn : class where TOut : class
        {
            var answer = await task.ConfigureAwait(false);
            return new OwnerAnswer<TOut>(answer.Value is null ? null : (TOut)(object)answer.Value);
        }
    }

    private sealed class ProjectCloud(CloudProvider provider, StandInStatus status) : ICloud
    {
        public CloudProvider Provider { get; } = provider;
        public bool IsHeld => HeldToken is not null;
        public string? HeldToken { get; set; } = provider == CloudProvider.Hetzner ? "token-project-a-1234567890" : null;
        public Func<string, bool>? AcceptsToken { get; set; }
        public Dictionary<string, List<CloudExisting>> ByToken { get; } = new(StringComparer.Ordinal);
        public List<CloudExisting> DefaultExisting { get; } = [];
        public List<CloudOffer> Offers { get; } =
        [
            new(provider, "cx23", "nbg1", 2, 4, 40, 5.99m, "EUR"),
            new(provider, "cx33", "nbg1", 4, 8, 80, 9.49m, "EUR"),
        ];
        public List<CloudOrder> Orders { get; } = [];
        private int next = 100;

        public Task CheckTokenAsync(string pasted, CancellationToken cancel = default)
        {
            if (AcceptsToken is not null && !AcceptsToken(pasted))
                throw new CloudException(CloudFailure.TokenNotAccepted, Provider);
            HeldToken = pasted;
            return Task.CompletedTask;
        }

        public Task<IReadOnlyList<CloudOffer>> OffersAsync(CloudServerUse use, IReadOnlySet<string>? except = null, CancellationToken cancel = default) =>
            Task.FromResult<IReadOnlyList<CloudOffer>>(Offers.ToList());

        public Task<IReadOnlyList<CloudExisting>> ServersAsync(CancellationToken cancel = default)
        {
            if (HeldToken is not null && ByToken.TryGetValue(HeldToken, out var list))
                return Task.FromResult<IReadOnlyList<CloudExisting>>(list.ToList());
            return Task.FromResult<IReadOnlyList<CloudExisting>>(DefaultExisting.ToList());
        }

        public Task<CloudServer> MakeAsync(CloudOrder order, CancellationToken cancel = default)
        {
            lock (Orders) Orders.Add(order);
            var id = Interlocked.Increment(ref next).ToString(System.Globalization.CultureInfo.InvariantCulture);
            status.Join(order.Name);
            return Task.FromResult(new CloudServer(Provider, id, order.Name, "203.0.113." + id[^2..],
                                                   order.Offer?.Type ?? "cx23", "nbg1", order.Offer?.MonthlyPrice ?? 5.99m, "EUR", "fw-" + id));
        }

        public Task<CloudDeletion> DeleteAsync(string id, Action? accepted = null, CancellationToken cancel = default) =>
            Task.FromResult(new CloudDeletion(true));
        public Task<IReadOnlyList<CloudFirewall>> FirewallsAsync(string serverName, CancellationToken cancel = default) =>
            Task.FromResult<IReadOnlyList<CloudFirewall>>([]);
        public Task DeleteFirewallsAsync(string serverName, IReadOnlySet<string> deleted, CancellationToken cancel = default) => Task.CompletedTask;
        public Task DeleteFirewallAsync(string id, CancellationToken cancel = default) => Task.CompletedTask;
        public Task DeleteKeyAsync(string publicKey, CancellationToken cancel = default) => Task.CompletedTask;
    }

    private sealed class AddServerRig : IDisposable
    {
        public string Folder { get; } = Directory.CreateTempSubdirectory("founderizer-addserver-").FullName;
        public MemorySecretBox Box { get; } = new();
        public StandInNet Net { get; } = new();
        public StandInStatus Status { get; } = new();
        public Dictionary<CloudProvider, ProjectCloud> Clouds { get; } = [];
        public StandInRemote Remote { get; }
        public SetupRecords Records { get; }
        public MadeServers Made { get; }
        public InstallEnds Ends { get; }
        public AddServerCalls Calls { get; } = new();
        public MemoryChoices Choices { get; } = new();
        public bool SameHub { get; set; } = true;
        public bool Fresh { get; set; } = true;
        public Func<CancellationToken, Task>? Refresh { get; set; }
        public List<string> Placed { get; } = [];
        public List<string> NotedJoined { get; } = [];
        public AddServerModel Model { get; }

        public AddServerRig(
            Func<RemoteCall, RemoteResult?>? remoteFirst = null,
            bool placing = false,
            Func<string, CancellationToken, Task<bool>>? placeServer = null,
            Func<CancellationToken, Task>? refresh = null)
        {
            // Seed hub at 100.64.0.9 so subsequent workers join at 100.64.0.10, .11, .12, .13 (all example addresses, zero hub collision).
            Status.Join("hub");
            foreach (var p in CloudProviders.All) Clouds[p] = new ProjectCloud(p, Status);
            Remote = SetupRig.Answering(remoteFirst);
            Remote.HoldsAppKey = () => Box.Read(AppSshKey.BoxName) is not null;
            Records = new SetupRecords(Folder, "launch-1");
            Made = new MadeServers(Folder);
            Ends = new InstallEnds(Folder);
            Refresh = refresh;
            Model = new AddServerModel(new AddServerSettings
            {
                Hub = Hub,
                Calls = Calls,
                Box = Box,
                Remote = Remote,
                Records = Records,
                Tailscale = Net,
                Cloud = p => Clouds[p],
                Status = _ => Task.FromResult<string?>(Status.Json()),
                Choices = Choices,
                MadeServers = Made,
                InstallEnds = Ends,
                SameHub = () => SameHub,
                Fresh = () => Fresh,
                Refresh = c => Refresh?.Invoke(c) ?? Task.CompletedTask,
                PlaceServer = placing
                    ? (placeServer ?? ((name, _) => { lock (Placed) Placed.Add(name); return Task.FromResult(true); }))
                    : null,
                PlacingAgent = placing ? "Juno" : null,
                NoteJoined = name => { lock (NotedJoined) NotedJoined.Add(name); },
                Now = () => DateTimeOffset.FromUnixTimeSeconds((long)NowSeconds),
                Pause = (_, cancel) => Task.Delay(1, cancel),
                JoinClock = new StandInClock(),
                HandOverReads = 5,
                HandOverEvery = TimeSpan.FromMilliseconds(1),
                VpsWaitEvery = TimeSpan.FromMilliseconds(1),
            });
        }

        public async Task<AddServerView> UntilAsync(Func<AddServerView, bool> ready, string what)
        {
            var limit = DateTimeOffset.UtcNow + SetupRig.HangWait;
            while (DateTimeOffset.UtcNow < limit)
            {
                var snap = Model.Now;
                if (ready(snap)) return snap;
                await Task.Delay(10);
            }
            Assert.Fail($"timed out waiting for {what}; phase={Model.Now.Phase}, cloud={Model.Now.Cloud.Stage}, vps={Model.Now.Vps.Phase}, installFailure={Model.Now.Install.Failure}");
            return Model.Now;
        }

        public void Dispose()
        {
            Model.Dispose();
            try { if (Directory.Exists(Folder)) Directory.Delete(Folder, recursive: true); }
            catch (IOException) { }
        }
    }

    /// <summary>**Provider create new server flow end to end**: verifies the hub before paying, records
    /// <see cref="MadeServers"/>, builds and joins the server, records <see cref="InstallEnds"/> and
    /// <see cref="KeptConnections"/>, reports ready progress, and returns cleanly on Back. Bug: a newly added
    /// server is never recorded in MadeServers/InstallEnds/KeptConnections, or standalone Add server never leaves
    /// Joining.</summary>
    [TestMethod]
    public async Task Provider_create_new_server_checks_hub_first_persists_made_install_ends_and_connections_and_completes()
    {
        using var rig = new AddServerRig();
        rig.Calls.Join = new JoinState("", "linux", NowSeconds, JoinExpires, "joined", "worker-1");
        rig.Calls.Servers.Add(HubEntry("worker-1", address: "100.64.0.10"));

        rig.Model.ChooseProvider(CloudProvider.Hetzner);
        var choosing = await rig.UntilAsync(v => v.Phase == AddServerPhase.Provider && v.Cloud.Offer is not null && v.Servers is not null, "provider offer and fleet");
        Assert.AreEqual("Make the server", choosing.PressLabel);
        Assert.IsTrue(choosing.CanPressChoice);
        var readsBefore = rig.Calls.ServerReads;

        Assert.IsTrue(await rig.Model.MakeServerAsync());
        Assert.IsTrue(rig.Calls.ServerReads > readsBefore, "pre-build hub check ran");

        var installed = await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "standalone join finished");
        Assert.AreEqual(1, rig.Clouds[CloudProvider.Hetzner].Orders.Count, "exactly one server created");
        Assert.IsTrue(installed.Installed);
        Assert.AreEqual("worker-1", installed.InstalledServer);
        Assert.AreEqual(FleetBuildRow.Ready, installed.Progress(DateTimeOffset.UtcNow));
        Assert.IsTrue(rig.Made.Kept(Hub).TryGetValue("worker-1", out var madeId) && madeId.Length > 0, "provider id persisted in MadeServers");
        Assert.AreEqual("100.64.0.10", rig.Ends.Ended(Hub)["worker-1"], "InstallEnds recorded");
        Assert.AreEqual("100.64.0.10", rig.Records.Connections.Target("worker-1", Hub)?.Host, "KeptConnections recorded");
        CollectionAssert.Contains(rig.NotedJoined, "worker-1");
        Assert.IsTrue(rig.Model.Back());
        Assert.AreEqual(AddServerPhase.Providers, rig.Model.Now.Phase);
    }

    /// <summary>**Pre-build hub reachability gate prevents paying for a VPS when the hub cannot answer or refuses,
    /// retries once after a 409 conflict when Refresh succeeds, and catches HubException(409) + cancelled Refresh cleanly.**
    /// Bug: Add server rents a paid VPS when the hub is unreachable or lets an unhandled Refresh exception escape.</summary>
    [TestMethod]
    public async Task Pre_build_hub_check_refuses_to_pay_for_cloud_server_when_hub_is_unreachable_or_refuses()
    {
        using var rig = new AddServerRig();
        rig.Model.ChooseProvider(CloudProvider.Hetzner);
        await rig.UntilAsync(v => v.Cloud.Offer is not null && v.Servers is not null, "offer and initial fleet loaded");

        // 1. Hub unreachable -> refuses with HubWords.DidNotAnswer, zero cloud calls.
        rig.Calls.OnServers = _ => throw HubException.NoAnswer();
        Assert.IsFalse(await rig.Model.MakeServerAsync());
        Assert.AreEqual(0, rig.Clouds[CloudProvider.Hetzner].Orders.Count);
        Assert.AreEqual(HubWords.DidNotAnswer, rig.Model.Now.Cloud.Failure);
        Assert.IsFalse(rig.Model.Now.AsksHub);

        // 2. Hub 403 refusal -> refuses with NotServed words, zero cloud calls.
        rig.Calls.OnServers = _ => throw HubException.Refusal(403, null, "forbidden", "forbidden");
        Assert.IsFalse(await rig.Model.MakeServerAsync());
        Assert.AreEqual(0, rig.Clouds[CloudProvider.Hetzner].Orders.Count);
        StringAssert.Contains(rig.Model.Now.Cloud.Failure, "does not serve its pages to this PC");

        // 3. HubException(409) + cancelled Refresh -> returns false cleanly with zero unhandled exception and zero orders.
        using (var cancelRefresh = new CancellationTokenSource())
        {
            rig.Refresh = c => { cancelRefresh.Cancel(); c.ThrowIfCancellationRequested(); return Task.CompletedTask; };
            rig.Calls.OnServers = _ => throw HubException.Refusal(409, null, "stale generation", "conflict");
            Assert.IsFalse(await rig.Model.MakeServerAsync(cancelRefresh.Token));
            Assert.AreEqual(0, rig.Clouds[CloudProvider.Hetzner].Orders.Count);
            Assert.IsFalse(rig.Model.Now.AsksHub);
        }

        // 4. Hub 409 generation conflict with Refresh succeeding on retry -> creates server on second try.
        var refreshed = 0;
        var tries = 0;
        rig.Refresh = _ => { refreshed++; rig.Calls.Database = "db-2"; return Task.CompletedTask; };
        rig.Calls.OnServers = _ =>
        {
            tries++;
            if (tries == 1) return Task.FromResult(new OwnerAnswer<ServerList>(null));
            return Task.FromResult(new OwnerAnswer<ServerList>(new ServerList("db-2", NowSeconds, rig.Calls.Servers.ToList())));
        };
        Assert.IsTrue(await rig.Model.MakeServerAsync());
        Assert.AreEqual(1, refreshed, "Refresh ran once on 409 conflict");
        Assert.AreEqual(2, tries, "retried ServersAsync after Refresh");
        await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "join done");
        Assert.AreEqual(1, rig.Clouds[CloudProvider.Hetzner].Orders.Count);

        // 5. Hub 409 without Refresh -> aborts silently with zero cloud calls.
        using var noRefresh = new AddServerRig();
        noRefresh.Model.Dispose();
        using var noRefreshModel = new AddServerModel(new AddServerSettings
        {
            Hub = Hub,
            Calls = noRefresh.Calls,
            Box = noRefresh.Box,
            Remote = noRefresh.Remote,
            Records = noRefresh.Records,
            Tailscale = noRefresh.Net,
            Cloud = p => noRefresh.Clouds[p],
            Status = _ => Task.FromResult<string?>(noRefresh.Status.Json()),
            Fresh = () => false,
            Pause = (_, cancel) => Task.Delay(1, cancel),
            JoinClock = new StandInClock(),
        });
        noRefresh.Calls.OnServers = _ => Task.FromResult(new OwnerAnswer<ServerList>(null));
        noRefreshModel.ChooseProvider(CloudProvider.Hetzner);
        var limit = DateTimeOffset.UtcNow + SetupRig.HangWait;
        while (noRefreshModel.Now.Cloud.Offer is null && DateTimeOffset.UtcNow < limit) await Task.Delay(10);
        Assert.IsFalse(await noRefreshModel.MakeServerAsync());
        Assert.AreEqual(0, noRefresh.Clouds[CloudProvider.Hetzner].Orders.Count);
        Assert.IsNull(noRefreshModel.Now.Cloud.Failure);
    }

    /// <summary>**Cancelling, changing offer, or moving to another hub while waiting on the pre-build hub check never
    /// creates a cloud server.** Bug: a slow hub answer fires a stale <c>MakeNew</c> after the owner cancelled or changed
    /// choices.</summary>
    [TestMethod]
    public async Task Stale_listing_or_choice_change_or_cancel_during_hub_check_never_creates_cloud_server()
    {
        using var rig = new AddServerRig();
        rig.Model.ChooseProvider(CloudProvider.Hetzner);
        await rig.UntilAsync(v => v.Cloud.Offer is not null && v.Servers is not null, "offer and fleet loaded");

        // Case A: cancel while waiting on hub.
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var gate = new TaskCompletionSource<OwnerAnswer<ServerList>>(TaskCreationOptions.RunContinuationsAsynchronously);
        rig.Calls.OnServers = async cancel => { entered.TrySetResult(); return await gate.Task.WaitAsync(cancel); };
        using var cts = new CancellationTokenSource();
        var pending = rig.Model.MakeServerAsync(cts.Token);
        await entered.Task.WaitAsync(SetupRig.HangWait);
        Assert.AreEqual(AddServerPhase.AsksHub, rig.Model.Now.Phase);
        Assert.IsFalse(rig.Model.Back(), "Back disabled while asking hub");
        cts.Cancel();
        Assert.IsFalse(await pending);
        Assert.AreEqual(0, rig.Clouds[CloudProvider.Hetzner].Orders.Count);

        // Case B: offer changed while waiting on hub.
        var entered2 = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var gate2 = new TaskCompletionSource<OwnerAnswer<ServerList>>(TaskCreationOptions.RunContinuationsAsynchronously);
        rig.Calls.OnServers = async cancel => { entered2.TrySetResult(); return await gate2.Task.WaitAsync(cancel); };
        var pending2 = rig.Model.MakeServerAsync();
        await entered2.Task.WaitAsync(SetupRig.HangWait);
        rig.Model.ChooseOffer(rig.Clouds[CloudProvider.Hetzner].Offers[1]);
        gate2.SetResult(new OwnerAnswer<ServerList>(new ServerList("db-1", NowSeconds, rig.Calls.Servers.ToList())));
        Assert.IsFalse(await pending2, "changed offer must abort create");
        Assert.AreEqual(0, rig.Clouds[CloudProvider.Hetzner].Orders.Count);

        // Case C: hub switched (SameHub == false) before answer returns.
        var entered3 = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var gate3 = new TaskCompletionSource<OwnerAnswer<ServerList>>(TaskCreationOptions.RunContinuationsAsynchronously);
        rig.Calls.OnServers = async cancel => { entered3.TrySetResult(); return await gate3.Task.WaitAsync(cancel); };
        var pending3 = rig.Model.MakeServerAsync();
        await entered3.Task.WaitAsync(SetupRig.HangWait);
        rig.SameHub = false;
        gate3.SetResult(new OwnerAnswer<ServerList>(new ServerList("db-1", NowSeconds, rig.Calls.Servers.ToList())));
        Assert.IsFalse(await pending3, "moved hub must abort create");
        Assert.AreEqual(0, rig.Clouds[CloudProvider.Hetzner].Orders.Count);
    }

    /// <summary>**Hetzner "Servers in another project?" switches tokens cleanly, refuses non-Hetzner providers, keeps
    /// <c>AnotherProject</c> and the old token intact on a bad paste, and replaces on a valid paste.** Bug: pasting a wrong
    /// token wipes the working project's token or clears <c>AnotherProject</c> prematurely.</summary>
    [TestMethod]
    public async Task Hetzner_another_project_replaces_held_token_and_preserves_old_token_on_invalid_paste()
    {
        using var rig = new AddServerRig();
        var hetzner = rig.Clouds[CloudProvider.Hetzner];
        hetzner.ByToken["token-project-a-1234567890"] = [CloudRow("1", "proj-a-server")];
        hetzner.ByToken["token-project-b-0987654321"] = [CloudRow("2", "proj-b-server")];
        hetzner.AcceptsToken = t => t == "token-project-b-0987654321";

        // DigitalOcean cannot switch projects.
        var doCloud = rig.Clouds[CloudProvider.DigitalOcean];
        doCloud.HeldToken = "do-token-12345678901234567890";
        rig.Model.ChooseProvider(CloudProvider.DigitalOcean);
        await rig.UntilAsync(v => v.Provider == CloudProvider.DigitalOcean && v.Cloud.Offer is not null, "DO open");
        Assert.IsFalse(rig.Model.Now.CanAskAnotherProject);
        Assert.IsFalse(rig.Model.AskAnotherProject());

        // Hetzner opens Project A.
        rig.Model.ChooseProvider(CloudProvider.Hetzner);
        var projA = await rig.UntilAsync(v => v.Provider == CloudProvider.Hetzner && v.ExistingRows.Count == 1, "Project A");
        Assert.AreEqual("proj-a-server", projA.ExistingRows[0].Server.Name);
        Assert.IsTrue(projA.CanAskAnotherProject);
        Assert.IsTrue(rig.Model.HoldsProviderToken(CloudProvider.Hetzner));

        // Ask another project -> hides Hetzner held token (not DO's), bumps listing.
        Assert.IsTrue(rig.Model.AskAnotherProject());
        Assert.IsTrue(rig.Model.Now.Cloud.AnotherProject);
        Assert.IsFalse(rig.Model.HoldsProviderToken(CloudProvider.Hetzner));
        Assert.IsTrue(rig.Model.HoldsProviderToken(CloudProvider.DigitalOcean), "AnotherProject is Hetzner-only");
        Assert.IsTrue(rig.Model.Now.Cloud.Listing > projA.Cloud.Listing);

        // Invalid token -> stops on Token, preserves Project A's held token AND keeps AnotherProject true.
        await rig.Model.SendTokenAsync("bad-token-000000000000000000");
        Assert.AreEqual(CloudStep.Stage.Token, rig.Model.Now.Cloud.Stage);
        Assert.AreEqual(CloudStep.Stage.Token, rig.Model.Now.Cloud.Stopped);
        Assert.IsTrue(rig.Model.Now.Cloud.AnotherProject, "AnotherProject stays set until a new token passes");
        Assert.AreEqual("token-project-a-1234567890", hetzner.HeldToken, "old token preserved on invalid paste");

        // Valid Project B token -> replaces token, clears AnotherProject, and loads Project B's servers.
        await rig.Model.SendTokenAsync("token-project-b-0987654321");
        Assert.AreEqual("token-project-b-0987654321", hetzner.HeldToken);
        Assert.AreEqual(CloudStep.Stage.Choosing, rig.Model.Now.Cloud.Stage);
        Assert.IsFalse(rig.Model.Now.Cloud.AnotherProject);
        Assert.AreEqual("proj-b-server", rig.Model.Now.ExistingRows.Single().Server.Name);
    }

    /// <summary>**"Use this server" in placing mode automatically refreshes and auto-suggests a ready free server on
    /// entering Choosing, places it with zero SSH/cloud calls, and intercepts a late-arriving hub list before paying for a
    /// second VPS.** Bug: an agent setup with an already-installed free server pays for a duplicate VPS instead of reusing it.</summary>
    [TestMethod]
    public async Task Use_this_server_places_ready_free_server_in_placing_mode_and_auto_suggests_before_paying()
    {
        using var rig = new AddServerRig(placing: true);
        rig.Status.Join("worker-2");
        var worker2Addr = rig.Status.AddressOf("worker-2");
        rig.Calls.Servers.Add(HubEntry("worker-2", available: true, address: worker2Addr));
        rig.Ends.Note("worker-2", worker2Addr, Hub);
        rig.Clouds[CloudProvider.Hetzner].DefaultExisting.Add(CloudRow("10", "worker-2", madeFor: "agent"));

        // Case 1: entering Choosing automatically refreshes fleet & auto-suggests worker-2 without manual RefreshFleetAsync.
        rig.Model.ChooseProvider(CloudProvider.Hetzner);
        var suggested = await rig.UntilAsync(v => v.Cloud.Chosen == "10" && v.ChosenRow?.Reuse is not null, "auto-suggested reusable server");
        Assert.AreEqual("Use this server", suggested.PressLabel);
        Assert.AreEqual(new CloudReuse.Place("worker-2"), suggested.ChosenRow?.Reuse);
        Assert.AreEqual("CX23 · 4 GB · Ubuntu 24.04 · In your fleet", suggested.ChosenRow?.Detail, "Swift parity detail joins Summary and Unfit");

        Assert.IsTrue(await rig.Model.UseExistingAsync());
        CollectionAssert.AreEqual(new[] { "worker-2" }, rig.Placed);
        Assert.AreEqual(0, rig.Remote.Tries, "placing a ready free server needs zero SSH calls");
        Assert.AreEqual(0, rig.Clouds[CloudProvider.Hetzner].Orders.Count, "zero cloud servers created");

        // Case 2: late-list guard — initial fleet reading was stale (Fresh == false), so Servers is null on Choosing;
        // pressing MakeServerAsync fetches Servers live, sees reusable worker-2, selects it, and makes zero cloud orders.
        using var lateRig = new AddServerRig(placing: true) { Fresh = false };
        lateRig.Status.Join("worker-2");
        var addr2 = lateRig.Status.AddressOf("worker-2");
        lateRig.Calls.Servers.Add(HubEntry("worker-2", available: true, address: addr2));
        lateRig.Ends.Note("worker-2", addr2, Hub);
        lateRig.Clouds[CloudProvider.Hetzner].DefaultExisting.Add(CloudRow("10", "worker-2", madeFor: "agent"));
        lateRig.Model.ChooseProvider(CloudProvider.Hetzner);
        await lateRig.UntilAsync(v => v.Cloud.Existing.Count == 1 && v.Devices.Count >= 2, "existing listed with devices but no hub list");
        Assert.IsNull(lateRig.Model.Now.Servers);
        Assert.IsNull(lateRig.Model.Now.Cloud.Chosen, "no hub list yet, so New server stands chosen");

        Assert.IsFalse(await lateRig.Model.MakeServerAsync(), "must stop before paying once hub list reveals reusable server");
        Assert.AreEqual("10", lateRig.Model.Now.Cloud.Chosen, "reusable server selected for owner review");
        Assert.AreEqual(0, lateRig.Clouds[CloudProvider.Hetzner].Orders.Count, "no duplicate server paid for");
    }

    /// <summary>**"Use this server" routes PC-made unfinished servers to direct root join, non-PC-made reuse servers to
    /// Other VPS at their private address, fit non-Founderizer servers to Other VPS at IPv4, refuses unfit servers, and
    /// formats row details matching Swift.** Bug: a PC-made server behind a closed firewall gets checked at its blocked
    /// public IPv4, or an unfit server starts a check anyway.</summary>
    [TestMethod]
    public async Task Use_this_server_joins_pc_made_server_directly_and_routes_other_servers_through_vps_check()
    {
        using var rig = new AddServerRig();
        rig.Status.Join("worker-3");
        var worker3Ip = rig.Status.AddressOf("worker-3");
        Assert.AreEqual("100.64.0.10", worker3Ip);
        rig.Made.Note("worker-3", "30", Hub);

        rig.Calls.Servers.Add(HubEntry("worker-4", joined: true, available: false, why: ["no_reading"], address: "100.64.0.40"));

        var pcMade = CloudRow("30", "worker-3", ipv4: "203.0.113.30", madeFor: "agent");
        var otherMade = CloudRow("40", "worker-4", ipv4: "203.0.113.40", madeFor: "agent");
        var plain = CloudRow("50", "my-ubuntu", ipv4: "203.0.113.50");
        var off = CloudRow("60", "stopped-box", ipv4: "203.0.113.60", running: false);
        rig.Clouds[CloudProvider.Hetzner].DefaultExisting.AddRange([pcMade, otherMade, plain, off]);

        // Path A: PC-made unfinished server -> direct root join at private Tailscale IP (no Other VPS check screen).
        rig.Model.ChooseProvider(CloudProvider.Hetzner);
        await rig.UntilAsync(v => v.ExistingRows.Count == 4 && v.Servers is not null && v.Devices.Count >= 2, "rows and fleet loaded");
        var offRow = rig.Model.Now.ExistingRows.Single(r => r.Server.Id == "60");
        Assert.IsFalse(offRow.Usable, "off server is unfit");
        Assert.AreEqual("CX23 · 4 GB · Ubuntu 24.04 · Off", offRow.Detail);
        Assert.AreEqual("CX23 · 4 GB · Ubuntu 24.04", rig.Model.Now.ExistingRows.Single(r => r.Server.Id == "50").Detail);

        rig.Model.ChooseExisting("60");
        Assert.IsFalse(rig.Model.Now.CanPressChoice);
        Assert.IsFalse(await rig.Model.UseExistingAsync(), "unfit server refused");

        rig.Model.ChooseExisting("30");
        Assert.AreEqual(new CloudReuse.Install(worker3Ip), rig.Model.Now.ChosenRow?.Reuse);
        Assert.IsTrue(await rig.Model.UseExistingAsync());
        var doneDirect = await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "direct reuse join done");
        Assert.AreEqual("worker-3", doneDirect.InstalledServer);
        Assert.IsTrue(rig.Remote.Calls.All(c => c.Target.Host == worker3Ip), "direct install used private Tailscale IP, never public IPv4");
        Assert.AreEqual(worker3Ip, rig.Ends.Ended(Hub)["worker-3"]);

        // Path B: non-PC-made fleet server with no_reading -> Other VPS check at private address 100.64.0.40.
        rig.Model.Back();
        rig.Model.ChooseProvider(CloudProvider.Hetzner);
        await rig.UntilAsync(v => v.ExistingRows.Count == 4, "rows loaded for Path B");
        rig.Model.ChooseExisting("40");
        Assert.AreEqual(new CloudReuse.Install("100.64.0.40"), rig.Model.Now.ChosenRow?.Reuse);
        Assert.IsTrue(await rig.Model.UseExistingAsync());
        Assert.AreEqual(AddServerPhase.Vps, rig.Model.Now.Phase);
        Assert.AreEqual("100.64.0.40", rig.Model.Now.Vps.Address);
        Assert.AreEqual(VpsPhase.Ready, rig.Model.Now.Vps.Phase);

        // Path C: non-Founderizer fit server -> Other VPS check at public IPv4 203.0.113.50 -> InstallVps joins.
        rig.Model.Back();
        rig.Model.ChooseProvider(CloudProvider.Hetzner);
        await rig.UntilAsync(v => v.ExistingRows.Count == 4, "rows loaded for Path C");
        rig.Model.ChooseExisting("50");
        Assert.IsNull(rig.Model.Now.ChosenRow?.Reuse);
        Assert.IsTrue(rig.Model.Now.ChosenRow?.Usable);
        Assert.IsTrue(await rig.Model.UseExistingAsync());
        Assert.AreEqual(AddServerPhase.Vps, rig.Model.Now.Phase);
        Assert.AreEqual("203.0.113.50", rig.Model.Now.Vps.Address);
        Assert.AreEqual(VpsPhase.Ready, rig.Model.Now.Vps.Phase);
        Assert.IsTrue(rig.Model.InstallVps());
        await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "plain VPS join done");
    }

    /// <summary>**Other VPS checks use <c>firstRun: false</c> wording on <see cref="RemoteFailure.HostKeyChanged"/>,
    /// handle SSH password + sudo password via <see cref="PasswordOnce"/>, and clear secrets after join.** Bug: a changed
    /// host key in Add server wrongly tells the owner to "start again" (first-run wording), or the sudo password stays in
    /// memory after join.</summary>
    [TestMethod]
    public async Task Other_vps_flow_uses_non_first_run_host_key_wording_and_handles_password_once_with_sudo_and_secret_clearing()
    {
        var hostKeyChanged = true;
        var hasAppKey = false;
        using var rig = new AddServerRig(call =>
        {
            if (hostKeyChanged)
                return StandInRemote.Failed(RemoteFailure.HostKeyChanged);
            if (call.Login is RemoteLogin.PasswordOnce)
            {
                hasAppKey = true;
                return StandInRemote.Said($"{PasswordOnce.KeyAdded}\n{PasswordOnce.SudoMark}password");
            }
            if (!hasAppKey)
                return StandInRemote.Failed(RemoteFailure.LoginRefused) with { LoginWays = ["password"] };
            if (call.Program == "/bin/sh -s")
                return StandInRemote.Said(Printed.Ready("user=ubuntu", "uid=1000", "sudo=password"));
            return null;
        });

        rig.Model.ChooseOtherVps();
        Assert.AreEqual(AddServerPhase.Vps, rig.Model.Now.Phase);

        // Invalid address stops without opening SSH.
        await rig.Model.CheckVpsAsync("bad host name!!");
        Assert.AreEqual(VpsPhase.Stopped, rig.Model.Now.Vps.Phase);
        Assert.AreEqual(0, rig.Remote.Tries);

        // HostKeyChanged uses firstRun: false wording ("remove it and add it again", never "start again").
        await rig.Model.CheckVpsAsync("ubuntu@203.0.113.60:2222");
        Assert.AreEqual(VpsPhase.Stopped, rig.Model.Now.Vps.Phase);
        Assert.AreEqual(ServerCheck.HostKeyChanged("203.0.113.60", firstRun: false), rig.Model.Now.Vps.Why);
        Assert.IsFalse(rig.Model.Now.Vps.Why!.Contains("start again", StringComparison.OrdinalIgnoreCase));

        // Now server refuses app key with password method -> Password page.
        hostKeyChanged = false;
        await rig.Model.VpsAgainAsync();
        Assert.AreEqual(VpsPhase.Password, rig.Model.Now.Vps.Phase);
        Assert.AreEqual(ServerCheck.PasswordNeed.Ssh, rig.Model.Now.Vps.Need);
        Assert.AreEqual(2222, rig.Model.Now.Vps.Target?.Port);

        var pw = "example-sudo-pw".ToCharArray();
        await rig.Model.GivePasswordAsync(pw);
        Assert.AreEqual(VpsPhase.Ready, rig.Model.Now.Vps.Phase);
        Assert.IsTrue(rig.Model.Now.Vps.HoldsSudo);
        Assert.IsTrue(rig.Model.HoldsSudoPassword);

        rig.Calls.Join = new JoinState("", "linux", NowSeconds, JoinExpires, "joined", "worker-vps");
        Assert.IsTrue(rig.Model.InstallVps());
        var done = await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "Other VPS joined");
        Assert.AreEqual("worker-vps", done.InstalledServer);
        Assert.IsFalse(rig.Model.HoldsSudoPassword);
        Assert.IsTrue(pw.All(c => c == '\0'), "sudo password array cleared when join finished");
        var kept = rig.Records.Connections.Target("worker-vps", Hub);
        Assert.IsNotNull(kept);
        Assert.AreEqual(("ubuntu", 2222), (kept.User, kept.Port));
    }

    /// <summary>**Other VPS with keys-only server and encrypted owner SSH key + sudo**: validates key locally, rejects bad
    /// files and wrong passphrases without touching SSH, asks sudo once with the key held, installs app key, joins, and
    /// cryptographically clears key, passphrase and sudo buffers. Bug: owner key or passphrase leaks in memory after use.</summary>
    [TestMethod]
    public async Task Other_vps_flow_handles_keys_only_encrypted_owner_key_wrong_passphrase_sudo_and_clears_all_secrets()
    {
        var server = new KeyServer("ubuntu", (_, input) =>
        {
            if (input is null || input.Length == 0)
                return StandInRemote.Said($"{PasswordOnce.SudoMark}refused");
            return null;
        });
        using var rig = new AddServerRig(call =>
        {
            if (call.Login is RemoteLogin.KeyOnce && call.Input is { Length: > 0 })
            {
                server.HasAppKey = true;
                return StandInRemote.Said($"{PasswordOnce.KeyAdded}\n{PasswordOnce.SudoMark}password");
            }
            return server.Answer(call, call.Input);
        });

        rig.Model.ChooseOtherVps();
        await rig.Model.CheckVpsAsync("ubuntu@203.0.113.70");
        Assert.AreEqual(VpsPhase.Stopped, rig.Model.Now.Vps.Phase);
        Assert.IsTrue(rig.Model.Now.Vps.KeysOnly);
        Assert.IsTrue(rig.Model.Now.Vps.TakesKey);

        // Non-key file rejected locally and zeroed.
        var junk = Encoding.UTF8.GetBytes("not a private key");
        await rig.Model.ChooseKeyAsync(junk, "notes.txt");
        Assert.AreEqual(SetupScreens.NotAKey, rig.Model.Now.Vps.KeyWarning);
        Assert.IsTrue(junk.All(b => b == 0), "rejected file bytes zeroed");
        Assert.IsFalse(rig.Model.HoldsOwnerKey);

        // Encrypted RSA PKCS#8 key -> asks for passphrase.
        var keyBytes = PemKey("secret-pass-42");
        await rig.Model.ChooseKeyAsync(keyBytes, "id_rsa");
        Assert.AreEqual("id_rsa", rig.Model.Now.Vps.KeyName);
        Assert.IsTrue(rig.Model.Now.Vps.KeyAsksPassphrase);
        Assert.IsTrue(rig.Model.HoldsOwnerKey);
        var callsBeforePassphrase = rig.Remote.Tries;

        // Wrong passphrase -> zeroed, no SSH call made.
        var wrong = "wrong-pass".ToCharArray();
        await rig.Model.GiveKeyPassphraseAsync(wrong);
        Assert.AreEqual(SetupScreens.WrongPassphrase, rig.Model.Now.Vps.KeyWarning);
        Assert.AreEqual(callsBeforePassphrase, rig.Remote.Tries, "wrong passphrase never touches server");
        Assert.IsTrue(wrong.All(c => c == '\0'));

        // Right passphrase -> server asks for sudo password once, keeping owner key only for that call.
        var right = "secret-pass-42".ToCharArray();
        await rig.Model.GiveKeyPassphraseAsync(right);
        Assert.AreEqual(VpsPhase.Password, rig.Model.Now.Vps.Phase);
        Assert.AreEqual(ServerCheck.PasswordNeed.Sudo, rig.Model.Now.Vps.Need);
        Assert.IsTrue(rig.Model.HoldsOwnerKey, "owner key stays held for the sudo retry call");

        // Supply sudo password -> KeyOnce call adds app key, zeros owner key & passphrase, re-checks to Ready.
        var sudoPw = "ubuntu-sudo-pw".ToCharArray();
        await rig.Model.GivePasswordAsync(sudoPw);
        Assert.AreEqual(VpsPhase.Ready, rig.Model.Now.Vps.Phase);
        Assert.IsFalse(rig.Model.HoldsOwnerKey, "owner key & passphrase cleared after adding app key");
        Assert.IsTrue(keyBytes.All(b => b == 0), "key bytes cryptographically zeroed");
        Assert.IsTrue(right.All(c => c == '\0'), "passphrase chars cleared");
        Assert.IsTrue(rig.Model.HoldsSudoPassword);

        Assert.IsTrue(rig.Model.InstallVps());
        await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "keys-only VPS joined");
        Assert.IsTrue(sudoPw.All(c => c == '\0'), "sudo password cleared after join");
    }

    /// <summary>**Other VPS busy server waits and retries automatically until cloud-init finishes.** Bug: a freshly booted
    /// VPS still running cloud-init stops permanently instead of waiting and becoming Ready.</summary>
    [TestMethod]
    public async Task Other_vps_busy_server_waits_and_retries_until_ready()
    {
        var checks = 0;
        var sawWaiting = false;
        using var rig = new AddServerRig(call =>
        {
            if (call.Program != "/bin/sh -s") return null;
            checks++;
            return checks == 1
                ? StandInRemote.Said(Printed.Ready("cloud_init=running"))
                : StandInRemote.Said(Printed.Ready("cloud_init=done"));
        });
        rig.Model.Changed += () => { if (rig.Model.Now.Vps.Phase == VpsPhase.Waiting) sawWaiting = true; };

        rig.Model.ChooseOtherVps();
        await rig.Model.CheckVpsAsync("203.0.113.80");

        Assert.AreEqual(2, checks);
        Assert.IsTrue(sawWaiting, "passed through Waiting phase");
        Assert.AreEqual(VpsPhase.Ready, rig.Model.Now.Vps.Phase);
    }

    /// <summary>**Missing or ended Tailscale fleet key asks for the key and resumes either the provider choice or a
    /// stopped join automatically, while Back invalidates an in-flight <c>SendKeyAsync</c>.** Bug: a direct Join on a PC
    /// with no app SSH key yet fails before SSH, an ended key never retries after pasting a new one, or an abandoned
    /// SendKeyAsync overwrites Providers after Back.</summary>
    [TestMethod]
    public async Task Tailscale_fleet_key_missing_or_ended_asks_for_key_then_resumes_provider_or_join()
    {
        using var rig = new AddServerRig();
        rig.Net.IsHeld = false;

        // 1. Missing key on ChooseProvider -> Key phase -> SendKeyAsync opens Hetzner choice automatically.
        rig.Model.ChooseProvider(CloudProvider.Hetzner);
        Assert.AreEqual(AddServerPhase.Key, rig.Model.Now.Phase);
        await rig.Model.SendKeyAsync("tskey-api-example-access-token");
        await rig.UntilAsync(v => v.Phase == AddServerPhase.Provider && v.Cloud.Offer is not null, "provider opened after key");

        // 2. Direct Join (even with an empty Box — JoinAsync ensures AppSshKey) stopped by ended key -> SendKeyAsync retries join.
        rig.Net.Refuses = _ => new FleetKeyException(FleetKeyFailure.FleetKeyEnded);
        Assert.IsTrue(rig.Model.Join(new InstallTarget("203.0.113.81"), "worker-8"));
        var stopped = await rig.UntilAsync(v => v.Phase == AddServerPhase.JoinStopped, "join stopped for ended key");
        Assert.IsTrue(stopped.Install.NeedsNetworkKey);
        Assert.IsTrue(stopped.AsksKey);

        rig.Net.Refuses = null;
        await rig.Model.SendKeyAsync("tskey-api-example-new-token");
        await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "join resumed and succeeded after new key");

        // 3. Abandoned SendKeyAsync after Back must not write Key.Failure/AsksKey back onto Providers.
        using var abandoned = new AddServerRig();
        var keyGate = new TaskCompletionSource<FleetKeySetup>(TaskCreationOptions.RunContinuationsAsynchronously);
        var slowNet = new BlockingNet(keyGate);
        abandoned.Model.Dispose();
        using var model = new AddServerModel(new AddServerSettings
        {
            Hub = Hub,
            Calls = abandoned.Calls,
            Box = abandoned.Box,
            Remote = abandoned.Remote,
            Records = abandoned.Records,
            Tailscale = slowNet,
            Cloud = p => abandoned.Clouds[p],
            Status = _ => Task.FromResult<string?>(abandoned.Status.Json()),
            Pause = (_, cancel) => Task.Delay(1, cancel),
            JoinClock = new StandInClock(),
        });
        model.ChooseProvider(CloudProvider.Hetzner);
        Assert.AreEqual(AddServerPhase.Key, model.Now.Phase);
        var sendTask = model.SendKeyAsync("tskey-api-example-slow");
        Assert.IsTrue(model.Now.Key.Busy);
        Assert.IsTrue(model.Back());
        Assert.AreEqual(AddServerPhase.Providers, model.Now.Phase);
        keyGate.SetException(new FleetKeyException(FleetKeyFailure.TokenNotAccepted));
        await sendTask;
        Assert.AreEqual(AddServerPhase.Providers, model.Now.Phase);
        Assert.IsFalse(model.Now.AsksKey);
        Assert.IsNull(model.Now.Key.Failure, "abandoned SendKeyAsync must not write onto navigated-away view");
    }

    private sealed class BlockingNet(TaskCompletionSource<FleetKeySetup> gate) : IFleetNet
    {
        public bool IsHeld => false;
        public Task<FleetKeySetup> MakeFleetClientAsync(string accessToken, CancellationToken cancel = default) => gate.Task.WaitAsync(cancel);
        public Task<string> AuthKeyAsync(string hostname, int lifeSeconds, CancellationToken cancel = default) => Task.FromResult(StandInNet.AuthKey);
        public Task<JoinedDevice?> JoinedAsync(string hostname, DateTimeOffset since, CancellationToken cancel = default) => Task.FromResult<JoinedDevice?>(null);
        public Task<IReadOnlyList<FleetDevice>> DevicesAsync(CancellationToken cancel = default) => Task.FromResult<IReadOnlyList<FleetDevice>>([]);
        public Task DeleteDeviceAsync(string id, CancellationToken cancel = default) => Task.CompletedTask;
    }

    /// <summary>**Join retries transient failures automatically (including requesting a fresh code on expired code, then
    /// reusing it on a later package retry) and exposes JoinAgain/Back on persistent failure.**
    /// Bug: a retryable installer stop aborts the join, <c>freshCode</c> stays stuck <c>true</c> across retries, or a direct
    /// Join fails when the app SSH key has not been created yet.</summary>
    [TestMethod]
    public async Task Join_retries_transient_failure_automatically_and_exposes_JoinAgain_and_Back_on_persistent_failure()
    {
        // Part 1: attempt 1 stops with JoinCodeExpired (FreshCode: true), attempt 2 stops with Packages (FreshCode: false),
        // attempt 3 succeeds (with empty Box proving AppPublicLine runs in JoinAsync, and JoinPosts == 2 proving freshCode resets).
        var joinCalls = 0;
        using (var rig = new AddServerRig(call =>
        {
            if (call.Program.Contains("FLEET_JOIN=", StringComparison.Ordinal))
            {
                var attempt = Interlocked.Increment(ref joinCalls);
                if (attempt == 1) return StandInRemote.Said("Founderizer join stopped: The join code expired.\n", status: 1);
                if (attempt == 2) return StandInRemote.Said("Founderizer join stopped: package lists could not be updated.\n", status: 1);
            }
            return null;
        }))
        {
            Assert.IsNull(rig.Box.Read(AppSshKey.BoxName), "box starts with no app SSH key");
            Assert.IsTrue(rig.Model.Join(new InstallTarget("100.64.0.31"), "worker-5"));
            await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "transient join recovered");
            Assert.AreEqual(3, joinCalls, "retried automatically twice");
            Assert.AreEqual(2, rig.Calls.JoinPosts, "fresh code requested once on expired code, then reused on packages retry");
            Assert.IsTrue(rig.Records.Installs.All().Any(r => r.Tries == 3 && r.Outcome == InstallOutcome.Done));
        }

        // Part 2: persistent failure stops; JoinAgain recovers once server answers; Back works from JoinStopped.
        var fail = true;
        using (var rig = new AddServerRig(call =>
            fail && call.Program.Contains("FLEET_JOIN=", StringComparison.Ordinal)
                ? StandInRemote.Failed(RemoteFailure.NoAnswer)
                : null))
        {
            Assert.IsTrue(rig.Model.Join(new InstallTarget("100.64.0.32"), "worker-6"));
            var stopped = await rig.UntilAsync(v => v.Phase == AddServerPhase.JoinStopped, "persistent failure stopped");
            Assert.IsNotNull(stopped.Install.Failure);

            fail = false;
            Assert.IsTrue(rig.Model.JoinAgain());
            await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "JoinAgain succeeded");
        }
    }

    /// <summary>**Placing-mode join waits for the hub to offer the free server before handing over, and
    /// <see cref="AddServerModel.Dispose"/> during in-flight work cancels cleanly with zero post-disposal events or leaked
    /// secrets.** Bug: hand-over fires before the hub lists the server free, or Dispose during MakeServerAsync / Join /
    /// ChooseKeyAsync leaks secrets or fires Changed into a torn-down UI.</summary>
    [TestMethod]
    public async Task Placing_mode_join_hands_over_when_hub_offers_free_server_and_Dispose_cancels_in_flight_work_cleanly()
    {
        var serverReads = 0;
        using (var rig = new AddServerRig(placing: true))
        {
            rig.Calls.OnServers = _ =>
            {
                var n = Interlocked.Increment(ref serverReads);
                var list = new List<ServerEntry> { HubEntry("hub", hub: true, available: false, address: "100.64.0.9") };
                if (n >= 2) list.Add(HubEntry("worker-9", available: true, address: "100.64.0.41"));
                var join = new JoinState("", "linux", NowSeconds, JoinExpires, "joined", "worker-9");
                return Task.FromResult(new OwnerAnswer<ServerList>(new ServerList("db-1", NowSeconds, list, Join: join)));
            };

            Assert.IsTrue(rig.Model.Join(new InstallTarget("100.64.0.41"), name: null, builtByProvider: true));
            await rig.UntilAsync(v => v.Phase == AddServerPhase.Providers && rig.Placed.Count == 1, "placing hand-over completed");
            CollectionAssert.AreEqual(new[] { "worker-9" }, rig.Placed);
            Assert.IsTrue(serverReads >= 2, "waited until hub listed server free");
            Assert.AreEqual("100.64.0.41", rig.Ends.Ended(Hub)["worker-9"]);
            Assert.AreEqual("100.64.0.41", rig.Records.Connections.Target("worker-9", Hub)?.Host);
        }

        // Dispose during in-flight MakeServerAsync: 0 post-disposal Changed events and 0 cloud orders.
        var hubEntered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var hubGate = new TaskCompletionSource<OwnerAnswer<ServerList>>(TaskCreationOptions.RunContinuationsAsynchronously);
        var makeEventsAfterDispose = 0;
        var makeDisposed = false;
        var rigMake = new AddServerRig { Fresh = false };
        rigMake.Model.Changed += () => { if (makeDisposed) Interlocked.Increment(ref makeEventsAfterDispose); };
        rigMake.Model.ChooseProvider(CloudProvider.Hetzner);
        await rigMake.UntilAsync(v => v.Cloud.Offer is not null, "offer loaded");
        rigMake.Calls.OnServers = async cancel => { hubEntered.TrySetResult(); return await hubGate.Task.WaitAsync(cancel); };
        var makeTask = rigMake.Model.MakeServerAsync();
        await hubEntered.Task.WaitAsync(SetupRig.HangWait);
        makeDisposed = true;
        rigMake.Dispose();
        Assert.IsFalse(await makeTask);
        Assert.AreEqual(0, rigMake.Clouds[CloudProvider.Hetzner].Orders.Count);
        Assert.AreEqual(0, makeEventsAfterDispose, "zero Changed events after Dispose during MakeServerAsync");

        // Dispose during held key / CheckVpsAsync: 0 post-disposal Changed events, key zeroed, subsequent ops refused.
        var keyBytes = PemKey("dispose-pass");
        var eventsAfterDispose = 0;
        var disposed = false;
        var rig2 = new AddServerRig(call => new KeyServer().Answer(call, call.Input));
        rig2.Model.Changed += () => { if (disposed) Interlocked.Increment(ref eventsAfterDispose); };
        rig2.Model.ChooseOtherVps();
        await rig2.Model.CheckVpsAsync("203.0.113.90");
        await rig2.Model.ChooseKeyAsync(keyBytes, "id_rsa");
        Assert.IsTrue(rig2.Model.HoldsOwnerKey);

        disposed = true;
        rig2.Dispose();
        Assert.IsFalse(rig2.Model.HoldsOwnerKey);
        Assert.IsTrue(keyBytes.All(b => b == 0), "key bytes zeroed on Dispose");
        Assert.AreEqual(0, eventsAfterDispose, "no Changed fired during or after Dispose");
        Assert.IsFalse(await rig2.Model.MakeServerAsync());
        Assert.IsFalse(rig2.Model.Join(new InstallTarget("100.64.0.99")));

        // ChooseKeyAsync called after Dispose must immediately zero file and store nothing.
        var postDisposeKey = PemKey();
        await rig2.Model.ChooseKeyAsync(postDisposeKey, "late_id");
        Assert.IsFalse(rig2.Model.HoldsOwnerKey);
        Assert.IsTrue(postDisposeKey.All(b => b == 0), "post-Dispose key bytes zeroed immediately");
    }

    /// <summary>**A throwing <c>Changed</c> handler never wedges <c>AsksHub</c>, <c>HandsOver</c>, <c>Key.Busy</c>, or
    /// <c>joins</c>, and still clears <c>sudo</c> buffers.** Bug: a UI subscriber exception permanently locks <c>Runs</c>
    /// or leaks the sudo password array.</summary>
    [TestMethod]
    public async Task Throwing_Changed_handler_does_not_wedge_AsksHub_HandsOver_KeyBusy_or_Join_and_wipes_sudo()
    {
        // 1. AsksHub does not wedge on throwing Changed.
        using (var rig = new AddServerRig { Fresh = false })
        {
            rig.Model.ChooseProvider(CloudProvider.Hetzner);
            await rig.UntilAsync(v => v.Cloud.Offer is not null, "offer loaded");
            var boom = true;
            rig.Model.Changed += () => { if (boom) { boom = false; throw new InvalidOperationException("ui boom"); } };
            try { await rig.Model.MakeServerAsync(); Assert.Fail("expected exception"); }
            catch (InvalidOperationException) { }
            Assert.IsFalse(rig.Model.Now.AsksHub, "AsksHub must not wedge");
            Assert.IsFalse(rig.Model.Now.Runs);
        }

        // 2. HandsOver does not wedge on throwing Changed during Place.
        using (var rig = new AddServerRig(placing: true))
        {
            rig.Status.Join("worker-2");
            var addr = rig.Status.AddressOf("worker-2");
            rig.Calls.Servers.Add(HubEntry("worker-2", available: true, address: addr));
            rig.Ends.Note("worker-2", addr, Hub);
            rig.Clouds[CloudProvider.Hetzner].DefaultExisting.Add(CloudRow("10", "worker-2", madeFor: "agent"));
            rig.Model.ChooseProvider(CloudProvider.Hetzner);
            await rig.UntilAsync(v => v.Cloud.Chosen == "10" && v.ChosenRow?.Reuse is CloudReuse.Place, "ready to place");
            var throwOnHandsOver = true;
            rig.Model.Changed += () =>
            {
                if (throwOnHandsOver && rig.Model.Now.HandsOver)
                {
                    throwOnHandsOver = false;
                    throw new InvalidOperationException("place ui boom");
                }
            };
            try { await rig.Model.UseExistingAsync(); Assert.Fail("expected exception"); }
            catch (InvalidOperationException) { }
            Assert.IsFalse(rig.Model.Now.HandsOver, "HandsOver must not wedge");
            Assert.IsFalse(rig.Model.Now.Runs);
        }

        // 3. Key.Busy does not wedge on throwing Changed.
        using (var rig = new AddServerRig())
        {
            rig.Net.IsHeld = false;
            rig.Model.ChooseProvider(CloudProvider.Hetzner);
            var boom = true;
            rig.Model.Changed += () => { if (boom) { boom = false; throw new InvalidOperationException("key ui boom"); } };
            try { await rig.Model.SendKeyAsync("tskey-api-example-boom"); Assert.Fail("expected exception"); }
            catch (InvalidOperationException) { }
            Assert.IsFalse(rig.Model.Now.Key.Busy, "Key.Busy must not wedge");
        }

        // 4. Join does not wedge joins/Install.Running on throwing Changed and still wipes sudo.
        using (var rig = new AddServerRig())
        {
            var boom = true;
            rig.Model.Changed += () => { if (boom) { boom = false; throw new InvalidOperationException("join ui boom"); } };
            var sudo = "sudo-secret-pw".ToCharArray();
            try { rig.Model.Join(new InstallTarget("100.64.0.10"), "worker-1", sudo); Assert.Fail("expected exception"); }
            catch (InvalidOperationException) { }
            Assert.IsTrue(sudo.All(c => c == '\0'), "sudo cleared even when Changed throws");
            Assert.IsFalse(rig.Model.Now.Install.Running, "Install.Running rolled back");
            // Prove joins was rolled back by starting a real join right after.
            Assert.IsTrue(rig.Model.Join(new InstallTarget("100.64.0.10"), "worker-1"));
            await rig.UntilAsync(v => v.Phase == AddServerPhase.Installed, "subsequent join succeeded");
        }
    }
}
