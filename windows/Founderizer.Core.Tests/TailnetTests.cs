using System;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>What a PC reads off its own Tailscale (the Mac's FleetOnTailscaleTests, with the same status): the devices,
/// the addresses to ask, the hub that answers, and the store that finds its hub with no address typed. No request leaves
/// this Mac: the one device that answers is the fake hub on 127.0.0.1.</summary>
[TestClass]
public sealed class TailnetTests
{
    internal const string Status = """
        {"BackendState": "Running",
         "Self": {"DNSName": "sams-macbook.tail1234.ts.net.", "TailscaleIPs": ["100.101.100.180", "fd7a:115c:a1e0::1"]},
         "Peer": {
           "a": {"DNSName": "worker-1.tail1234.ts.net.", "TailscaleIPs": ["100.96.100.130"], "Online": false},
           "b": {"DNSName": "worker-2.tail1234.ts.net.", "TailscaleIPs": ["fd7a:115c:a1e0::2", "100.96.10.20"], "Online": true},
           "c": {"DNSName": "iphone.tail1234.ts.net.", "TailscaleIPs": ["100.101.100.90"], "Online": true},
           "d": {"DNSName": "", "TailscaleIPs": ["100.64.0.9"], "Online": true}
         }}
        """;

    private static readonly Uri Worker2 = new("http://100.96.10.20:8765/");

    [TestMethod]
    public void TheDevicesAreReadByTheirNameInTailscale()
    {
        var devices = Tailnet.Devices(Status);
        CollectionAssert.AreEqual(new[] { "iphone", "worker-1", "worker-2" }, devices.Select(d => d.Name).ToArray());
        Assert.AreEqual("100.96.10.20", devices.Single(d => d.Name == "worker-2").Address);
        Assert.AreEqual("sams-macbook", Tailnet.OwnName(Status));
        Assert.AreEqual(0, Tailnet.Devices("not json").Count);
        Assert.AreEqual(0, Tailnet.Devices("[]").Count);
    }

    [TestMethod]
    public void OnlineDevicesAreAskedFirst()
    {
        var asked = Tailnet.Candidates(Status).Select(u => u.ToString()).ToList();
        Assert.AreEqual(3, asked.Count);
        Assert.AreEqual("http://100.96.100.130:8765/", asked.Last());
    }

    [TestMethod]
    public void OnlyATailscaleAddressIsAsked()
    {
        foreach (var yes in new[] { "100.64.0.0", "100.127.255.255", "100.96.10.20" }) Assert.IsTrue(Tailnet.IsPrivateAddress(yes), yes);
        foreach (var no in new[] { "192.0.2.1", "198.51.100.7", "10.0.0.1", "127.0.0.1", "100.64.1", "100.64.0.256",
                                   "100.64.0.1.5", "fd7a:115c:a1e0::2", "+100.64.0.1", "" })
            Assert.IsFalse(Tailnet.IsPrivateAddress(no), no);
    }

    [TestMethod]
    public async Task TheHubThatAnswersFirstIsFoundAndNoAnswerFindsNone()
    {
        Assert.AreEqual(Worker2, await Tailnet.FindAsync(Status, (u, _) => Task.FromResult(u.Host == "100.96.10.20")));
        Assert.IsNull(await Tailnet.FindAsync(Status, (_, _) => Task.FromResult(false)));
        Assert.IsNull(await Tailnet.FindAsync("{}", (_, _) => Task.FromResult(true)), "a PC on no network finds none");
        Assert.IsNull(await Tailnet.FindAsync(null, (_, _) => Task.FromResult(true)));
        // Every device is asked at once, and the first answer wins, not the first device asked; a failure is no answer.
        var found = await Tailnet.FindAsync(Status, async (u, cancel) =>
        {
            if (u.Host == "100.101.100.90") throw new InvalidOperationException("no answer");
            await Task.Delay(u.Host == "100.96.10.20" ? 400 : 20, cancel);
            return true;
        });
        Assert.AreEqual("100.96.100.130", found!.Host);
    }

    // ---------------------------------------------------------------- the store

    /// <summary>The PC's own client, whose requests to worker-2 reach the fake hub; every other address has no route, so
    /// nothing leaves this Mac.</summary>
    private sealed class OneDeviceAnswers(Uri hub) : DelegatingHandler(HubClient.NewHandler(new HubClientOptions()))
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            var to = request.RequestUri!;
            if (to.Host != Worker2.Host || to.Port != Worker2.Port) throw new HttpRequestException("no route in the test");
            request.RequestUri = new UriBuilder(to) { Host = hub.Host, Port = hub.Port }.Uri;
            return base.SendAsync(request, cancel);
        }
    }

    private sealed class FixedStatus(string? json) : ITailscaleStatus
    {
        public int Reads;
        public Task<string?> ReadAsync(CancellationToken cancel)
        {
            Interlocked.Increment(ref Reads);
            return Task.FromResult(json);
        }
    }

    private string folder = "";
    private FakeHub hub = null!;

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-tailnet-").FullName;
        hub = new FakeHub();
    }

    [TestCleanup]
    public void Remove()
    {
        hub.Dispose();
        Directory.Delete(folder, recursive: true);
    }

    private OwnerStore Store(string? status) => new(new StoreSettings
    {
        Folder = folder, Keys = new MemoryKeyStore("device-key-1"), Tailscale = new FixedStatus(status),
    }, new HubClient(new OneDeviceAnswers(hub.Address)));

    [TestMethod]
    public async Task APcWithNoHubFindsItOnItsTailscaleReadsItAndKeepsIt()
    {
        await using (var store = Store(Status))
        {
            Assert.IsTrue(store.State.HasNoHub);
            Assert.AreEqual(Worker2, await store.FindHubAsync());
            Assert.AreEqual((Worker2, HubSearch.Found), (store.State.Hub, store.State.Search));
            Assert.AreEqual("gen1", store.State.Fleet!.Db, "the hub that it found is read at once");
            Assert.IsTrue(hub.Server.Received.Any(r => r.Target == "/health"));
            Assert.IsNull(await store.FindHubAsync(), "a PC with a hub looks for none");
        }
        await using var again = Store(null);
        Assert.AreEqual((Worker2, HubSearch.None), (again.State.Hub, again.State.Search), "the next start keeps the hub");
        Assert.IsNull(await again.ConnectAsync(hub.Address.ToString()));
        Assert.AreEqual(HubSearch.None, again.State.Search, "an address that he types is his");
    }

    /// <summary>**A new install that found its hub by itself opens on Add this PC with no line of a fault** (the clean
    /// install of build 102, 3 December 2026): the hub refuses a PC that sends no key, with "device_key_required" for an
    /// address that an older install enrolled and "device_not_enrolled" for another, and Add this PC is the step for
    /// both. The bug: the yellow line "The hub wants this PC's key and the PC sent none. Add this PC again with a new
    /// code." over the first page of a new install. Another page keeps its line to Settings, with no "again". Each other
    /// refusal keeps its line on Add this PC, with no action there (the bug: a rule of "no key" that takes in every
    /// refusal, or every "device_" one). A PC that HAD a key keeps the hub's words, also after a new start: the reading
    /// that its key read stays.</summary>
    [TestMethod]
    public async Task ANewInstallThatFoundItsHubOpensOnAddThisPcWithNoLineOfARefusal()
    {
        const string Again = "The hub wants this PC's key and the PC sent none. Add this PC again with a new code.";
        const string NotEnrolled = "This PC is not enrolled. On your Mac press New code, then add this PC in Settings.";
        var now = DateTimeOffset.UtcNow;
        // A new install (no store, no key) that finds the hub, which refuses each read that has no key with this auth.
        async Task<StoreState> NewInstall(string auth)
        {
            hub.Gate = seen => seen.Target != "/health" && seen.Header("Authorization") is null
                ? LoopbackHub.Json(403, "{\"error\":\"no key\",\"auth\":\"" + auth + "\"}") : null;
            var place = Directory.CreateDirectory(Path.Combine(folder, auth)).FullName;
            await using var store = new OwnerStore(new StoreSettings
            {
                Folder = place, Keys = new MemoryKeyStore(), Tailscale = new FixedStatus(Status),
            }, new HubClient(new OneDeviceAnswers(hub.Address)));
            Assert.AreEqual(Worker2, await store.FindHubAsync());
            var s = store.State;
            Assert.AreEqual((auth, KeyState.None, HubRole.Device), (s.AuthProblem, s.Key, s.Role));
            Assert.AreEqual(PageKind.AddThisPc, Screens.FirstPage(s).Kind);
            return s;
        }
        foreach (var auth in new[] { "device_key_required", "device_not_enrolled" })
        {
            var s = await NewInstall(auth);
            Assert.IsNull(Screens.Line(s, now, Page.AddThisPc), auth);
            Assert.IsNull(Screens.Line(s, now, Page.Settings), auth);
            Assert.AreEqual(new ConnectionLine(NotEnrolled, ActionIsSettings: true), Screens.Line(s, now, Page.Tasks), auth);
        }
        foreach (var (auth, words) in new[]
                 {
                     ("key_not_expected", "This address is the owner's own Mac, which needs no key. Forget this PC's key in Settings."),
                     ("device_not_allowed", "The PC may not use that part of the hub. That setup work stays in the Mac app."),
                 })
        {
            var s = await NewInstall(auth);
            Assert.AreEqual(new ConnectionLine(words, ActionIsSettings: true) { ShowsAction = false },
                            Screens.Line(s, now, Page.AddThisPc), auth);
        }

        // A PC that had a key: it read the hub with it, then lost it (Forget the key here, a key file gone at a new start).
        hub.Gate = seen => seen.Target != "/health" && seen.Header("Authorization") is null
            ? LoopbackHub.Json(403, """{"error":"no key","auth":"device_key_required"}""") : null;
        var had = Directory.CreateDirectory(Path.Combine(folder, "had")).FullName;
        var keys = new MemoryKeyStore("device-key-1");
        OwnerStore Had() => new(new StoreSettings { Folder = had, Keys = keys, Tailscale = new FixedStatus(Status) },
                                new HubClient(new OneDeviceAnswers(hub.Address)));
        await using (var store = Had())
        {
            Assert.AreEqual(Worker2, await store.FindHubAsync());
            Assert.AreEqual("gen1", store.State.Fleet?.Db);
            Assert.IsNull(store.ForgetKey());
            await store.RefreshAsync();
            Assert.AreEqual(("device_key_required", KeyState.None), (store.State.AuthProblem, store.State.Key));
            Assert.AreEqual(new ConnectionLine(Again, ActionIsSettings: true) { ShowsAction = false },
                            Screens.Line(store.State, now, Page.Settings));
            Assert.AreEqual(Again, Screens.Line(store.State, now, Page.AddThisPc)?.Words);
            Assert.AreEqual(Again, Screens.Line(store.State, now, Page.Tasks)?.Words);
        }
        await using var again = Had();
        await again.RefreshAsync();
        Assert.AreEqual(("device_key_required", "gen1"), (again.State.AuthProblem, again.State.Fleet?.Db));
        Assert.AreNotEqual(PageKind.AddThisPc, Screens.FirstPage(again.State).Kind);
        Assert.AreEqual(Again, Screens.Line(again.State, now, Page.Settings)?.Words);
    }

    [TestMethod]
    public async Task APcOnNoNetworkOrWithNoHubOnItKeepsItsPageWithNoHub()
    {
        var cases = new (string? Status, HubSearch Search)[]
        {
            (null, HubSearch.NoNetwork),
            ("""{"BackendState": "Stopped", "Peer": {"b": {"DNSName": "worker-2.tail1234.ts.net.", "TailscaleIPs": ["100.96.10.20"], "Online": true}}}""", HubSearch.NoNetwork),
            ("""{"BackendState": "Running", "Peer": {"a": {"DNSName": "worker-1.tail1234.ts.net.", "TailscaleIPs": ["100.96.100.130"], "Online": true}}}""", HubSearch.NoHub),
            // A status with no state, or a state that is no text, is no running Tailscale's, also when it lists the hub.
            ("""{"Peer": {"b": {"DNSName": "worker-2.tail1234.ts.net.", "TailscaleIPs": ["100.96.10.20"], "Online": true}}}""", HubSearch.NoNetwork),
            ("""{"BackendState": 1, "Peer": {"b": {"DNSName": "worker-2.tail1234.ts.net.", "TailscaleIPs": ["100.96.10.20"], "Online": true}}}""", HubSearch.NoNetwork),
            ("{}", HubSearch.NoNetwork),
            ("""{"BackendState": "Running"}""", HubSearch.NoHub),
        };
        foreach (var (status, search) in cases)
        {
            await using var store = Store(status);
            Assert.IsNull(await store.FindHubAsync());
            var s = store.State;
            Assert.AreEqual(search, s.Search, status);
            Assert.IsTrue(s.HasNoHub);
            Assert.AreEqual(PageKind.AddThisPc, Screens.FirstPage(s).Kind);
            // A window with the welcome page of the first run (windows-app-plan-v2.md, 5.1) opens there, and on Add
            // this PC while its search looks, so that a hub that it finds opens Add this PC.
            Assert.AreEqual(PageKind.Welcome, Screens.FirstPage(s with { HasWelcome = true }).Kind);
            Assert.AreEqual(PageKind.AddThisPc, Screens.FirstPage(s with { HasWelcome = true, Search = HubSearch.Looking }).Kind);
            Assert.IsNull(s.UnavailableWords(DateTimeOffset.UtcNow), "a PC with no hub has no line about one");
        }
        Assert.IsFalse(File.Exists(Path.Combine(folder, "hub.json")));
    }

    /// <summary>**A hub that "Start again" left alive is passed over by the search until the owner connects to it** (the
    /// Mac's <c>StartAgain.LeftHubs</c>): Start again leaves a PC that was never given a hub, and the hub that it left
    /// still serves this PC, also after a new start of the app. A connect that the owner asks for takes it out of that
    /// list. The bug: the search, which runs every five seconds while the PC has no hub, finds that hub again at once and
    /// takes the app back to the fleet that the owner just left, so the first run never shows.</summary>
    [TestMethod]
    public async Task AHubThatStartAgainLeftAliveIsPassedOverUntilTheOwnerConnectsToIt()
    {
        var box = new MemorySecretBox();
        OwnerPcKey.Promote(box, Worker2, OwnerPcKey.Make());
        var settings = new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1"), Box = box, Tailscale = new FixedStatus(Status) };
        await using (var store = new OwnerStore(settings, new HubClient(new OneDeviceAnswers(hub.Address))))
        {
            await store.ConnectOwnerAsync(Worker2);
            store.ForgetOwnedHub(Worker2, hubServerDeleted: false);
            Assert.IsTrue(store.State.HasNoHub);
            Assert.IsNull(await store.FindHubAsync(), "the hub that Start again left is passed over");
            Assert.AreEqual(HubSearch.NoHub, store.State.Search);
        }
        await using var again = new OwnerStore(settings, new HubClient(new OneDeviceAnswers(hub.Address)));
        Assert.IsNull(await again.FindHubAsync(), "also at the next start of the app");
        Assert.IsNull(await again.ConnectAsync(Worker2.ToString()), "the owner connects to it himself");
        Assert.IsFalse(again.PassesOver(Worker2), "his connect takes it out of the list");
        // Start again that deletes its server leaves no hub to pass over: the search finds the hub at that address again.
        again.ForgetOwnedHub(Worker2, hubServerDeleted: true);
        Assert.AreEqual(Worker2, await again.FindHubAsync());
    }

    [TestMethod]
    public async Task InFrontAPcWithNoHubLooksForItByItself()
    {
        await using var store = Store(Status);
        store.SetFront(true);
        for (var i = 0; i < 100 && store.State.Fleet is null; i++) await Task.Delay(50);
        Assert.AreEqual(Worker2, store.State.Hub);
        Assert.AreEqual("gen1", store.State.Fleet?.Db);
        store.SetFront(false);
    }
}
