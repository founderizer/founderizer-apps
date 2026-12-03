using System;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>**The code that carries its hub** (FleetCore's PairingCode, F7 B3 and B6): the PC reads the Mac's 13
/// characters as app/vectors/join-code.json holds them, sends their last 8 to the hub that they carry or that it found on
/// Tailscale, takes the hub that they carry only with its key, still reads an older Mac's 8, and never sends 8 while 13
/// are still coming. Example addresses only.</summary>
[TestClass]
public sealed class PairingCodeTests
{
    private static Uri? Hub(JsonElement value) => value.ValueKind == JsonValueKind.Null ? null : new Uri(value.GetString()!);

    /// <summary>Bug that this catches: the PC's reader differs from the Mac's coder on one case of the shared file (the
    /// alphabet, the address's 22 bits, the check bits, the hubs that the rule takes, the typed forms that it reads), so
    /// a code that the Mac shows is refused on a PC, or a typing fault goes to a wrong address. So every case of
    /// join-code.json gives here what it gives there, and of the 403 changes of one character in its first code, the
    /// same 364 are refused.</summary>
    [TestMethod]
    public void TheReaderReadsEveryCaseOfTheMacsCodes()
    {
        var vectors = Vectors.Read("join-code.json");
        Assert.AreEqual((PairingCode.Alphabet, PairingCode.Port, "100.64.0.0/10", "1011"),
                        (vectors.GetProperty("alphabet").GetString(), vectors.GetProperty("port").GetInt32(),
                         vectors.GetProperty("network").GetString(), vectors.GetProperty("polynomial").GetString()));
        var shown = vectors.GetProperty("shown").EnumerateArray().ToList();
        Assert.AreEqual(41, shown.Count);
        foreach (var c in shown)
        {
            var name = c.GetProperty("name").GetString();
            var text = c.GetProperty("shown").GetString()!;
            Assert.AreEqual(text, PairingCode.Shown(c.GetProperty("hub").GetString()!, c.GetProperty("code").GetString()!), name);
            var reading = PairingCode.Read(text);
            if (c.TryGetProperty("reads_as", out var readsAs) && readsAs.ValueKind != JsonValueKind.Null)
                Assert.AreEqual(new PairingCode.Reading(Hub(readsAs.GetProperty("hub")), readsAs.GetProperty("code").GetString()!), reading, name);
            else
                Assert.AreEqual(new PairingCode.Reading(null, c.GetProperty("code").GetString()!), reading, name + ": the 8 of another hub");
        }
        var read = vectors.GetProperty("read").EnumerateArray().ToList();
        Assert.AreEqual(7, read.Count);
        foreach (var c in read)
            Assert.AreEqual(new PairingCode.Reading(Hub(c.GetProperty("hub")), c.GetProperty("code").GetString()!),
                            PairingCode.Read(c.GetProperty("typed").GetString()!), c.GetProperty("name").GetString());
        var refused = vectors.GetProperty("refused").EnumerateArray().ToList();
        Assert.AreEqual(21, refused.Count);
        foreach (var c in refused)
            Assert.IsNull(PairingCode.Read(c.GetProperty("typed").GetString()!), c.GetProperty("name").GetString());
        var singles = vectors.GetProperty("single_changes");
        var plain = singles.GetProperty("of").GetString()!.Replace("-", "");
        var changes = Enumerable.Range(0, plain.Length).SelectMany(i => PairingCode.Alphabet.Where(c => c != plain[i])
            .Select(c => plain[..i] + c + plain[(i + 1)..])).ToList();
        Assert.AreEqual(singles.GetProperty("changes").GetInt32(), changes.Count);
        Assert.AreEqual(singles.GetProperty("refused").GetInt32(), changes.Count(text => PairingCode.Read(text) is null));
    }

    /// <summary>Bug that this catches: the field sends the first 8 letters of a code of 13 while he still types it, as
    /// an older Mac's code: the hub refuses it, counts a wrong code, and the code may not go again. So, typed one key at a
    /// time with hyphens or with none, a code of 13 goes once, when it is whole; an older Mac's code (XXXX-XXXX, or one
    /// run of 8 to a Tailscale hub that its first 5 do not carry) still goes at 8; one run of 8 waits while this PC knows
    /// no hub or a hub that the rule cannot compare (192.0.2.10, a name), or while its first 5 carry the known hub; a
    /// space that is no plain space (a no-break space, an ideographic space) parts the groups as it parts the letters;
    /// and the 13 that he typed on while an older Mac's 8 were on their way go after the hub's answer, once.</summary>
    [TestMethod]
    public void TheFieldNeverSendsEightWhileThirteenAreComing()
    {
        var hub = new Uri("http://100.84.1.20:8765/");
        var other = new Uri("http://192.0.2.10:8765/");
        var name = new Uri("http://hub.example.ts.net:8765/");
        string[] Sends(string typed, Uri? known)
        {
            var form = new EnrollForm();
            var sent = new System.Collections.Generic.List<string>();
            for (var i = 1; i <= typed.Length; i++)
            {
                var (next, send) = form.Typed(typed[..i], known);
                form = next;
                if (send) sent.Add(form.Sent!);
            }
            return sent.ToArray();
        }
        foreach (var known in new Uri?[] { hub, null, other, name })
        {
            CollectionAssert.AreEqual(new[] { "LACFBYD92MYTA" }, Sends("LACFB-YD92-MYTA", known), $"hyphens, {known}");
            CollectionAssert.AreEqual(new[] { "LACFBYD92MYTA" }, Sends("lacfb yd92 myta", known), $"spaces, {known}");
            CollectionAssert.AreEqual(new[] { "LACFBYD92MYTA" }, Sends("LACFBYD92MYTA", known), $"no hyphen, {known}");
            CollectionAssert.AreEqual(new[] { "LACFBYD92MYTA" }, Sends("  LA-CFBYD-92MYTA ", known), $"hyphens in other places, {known}");
            CollectionAssert.AreEqual(new[] { "YD92MYTA" }, Sends("YD92-MYTA", known), $"an older Mac's code, {known}");
            CollectionAssert.AreEqual(new[] { "YD92MYTA" }, Sends("YD92\u00A0MYTA", known), $"a no-break space, {known}");
            CollectionAssert.AreEqual(new[] { "YD92MYTA" }, Sends("YD92\u3000MYTA", known), $"an ideographic space, {known}");
        }
        CollectionAssert.AreEqual(new[] { "YD92MYTA" }, Sends("YD92MYTA", hub), "an older Mac's code with no hyphen");
        foreach (var known in new Uri?[] { null, other, name })
            Assert.AreEqual(0, Sends("YD92MYTA", known).Length, $"one run of 8 waits for 13 where its first 5 say nothing, {known}");
        var (field, goes) = new EnrollForm().Typed("LACF-BYD9", other);
        Assert.IsTrue(goes, "an older Mac's form goes at 8");
        (field, goes) = field.Typed("LACF-BYD92MYTA", other);
        Assert.IsFalse(goes, "one code at a time");
        (field, goes) = field.Answered("This code did not work. Make a new one on your Mac.", other);
        Assert.AreEqual((true, "LACFBYD92MYTA"), (goes, field.Sent), "the 13 that he typed on go after the answer");
        (field, goes) = field.Answered("Your hub did not answer. Check that its server is on.", other);
        Assert.IsFalse(goes, "a code goes once");
    }

    /// <summary>Bug that this catches: the hub that a code of 13 carries is not the one that the PC sends to, so its 8 go
    /// to the wrong hub, or a typing fault that the check bits do not see sends a code to a wrong address. So with no
    /// hub on the PC, the carried hub is taken; with its own Tailscale hub, a code must carry that hub; a hub that the
    /// rule cannot compare (a name, another address) takes the code; and 8 characters go to the known hub only. And an
    /// address with full-width digits, which .NET's \d takes and its number parse throws on, is no hub of the rule and
    /// no fault.</summary>
    [TestMethod]
    public void ACodeGoesToTheHubThatItCarriesOrThatThePcFound()
    {
        var carries = PairingCode.Read("LACFB-YD92-MYTA")!;
        var tailscale = new Uri("http://100.84.1.20:8765/");
        Assert.AreEqual((new Uri("http://100.84.1.20:8765"), true, (string?)null), PairingCode.Target(carries, null));
        Assert.AreEqual((tailscale, false, (string?)null), PairingCode.Target(carries, tailscale));
        Assert.AreEqual(((Uri?)null, false, PairingCode.OtherHubWords),
                        PairingCode.Target(carries, new Uri("http://100.84.4.148:8765/")), "a typing fault the check missed");
        var name = new Uri("http://hub.example.ts.net:8765/");
        Assert.AreEqual((name, false, (string?)null), PairingCode.Target(carries, name));
        var old = PairingCode.Read("YD92-MYTA")!;
        Assert.AreEqual((tailscale, false, (string?)null), PairingCode.Target(old, tailscale));
        Assert.AreEqual(((Uri?)null, false, PairingCode.NoHubWords), PairingCode.Target(old, null));
        Assert.IsNull(PairingCode.Place("http://\uFF11\uFF10\uFF10.84.1.20:8765"), "full-width digits");
        Assert.AreEqual("YD92-MYTA", PairingCode.Shown("http://100.84.1.\uFF12\uFF10:8765", "YD92-MYTA"), "full-width digits");
    }

    /// <summary>The carried hub's address, which the test's hub on this machine answers; any other address goes as it is.
    /// It counts the codes that go to the carried address, and gives them no answer while <see cref="Silent"/>.</summary>
    private sealed class CarriedHub(Uri carried, Uri local) : DelegatingHandler(HubClient.NewHandler(new HubClientOptions()))
    {
        public int Codes;
        public bool Silent;
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            var to = request.RequestUri!;
            if (to.Host == carried.Host && to.AbsolutePath.StartsWith("/ui/owner/enroll", StringComparison.Ordinal))
            {
                Interlocked.Increment(ref Codes);
                if (Silent) throw new HttpRequestException("connection refused");
            }
            if (to.Host == carried.Host && to.Port == carried.Port)
                request.RequestUri = new UriBuilder(to) { Host = local.Host, Port = local.Port }.Uri;
            return base.SendAsync(request, cancel);
        }
    }

    /// <summary>This PC's Tailscale as the test gives it: what each read gives (a status, null, or a throw), and how many
    /// reads came.</summary>
    private sealed class Tailscale(Func<string?> read) : ITailscaleStatus
    {
        public int Reads;
        public Task<string?> ReadAsync(CancellationToken cancel)
        {
            Interlocked.Increment(ref Reads);
            return Task.FromResult(read());
        }
    }

    /// <summary>The status of this PC's Tailscale: the state of its backend, this PC's own address, and its peers.</summary>
    private static string Status(string backend, string self, params string[] peers) =>
        "{\"BackendState\": \"" + backend + "\", \"Self\": {\"DNSName\": \"pc.tail1234.ts.net.\", \"TailscaleIPs\": [\"" + self + "\"]}, \"Peer\": {" +
        string.Join(", ", peers.Select((address, i) => $"\"p{i}\": {{\"DNSName\": \"peer-{i}.tail1234.ts.net.\", \"TailscaleIPs\": [\"{address}\"], \"Online\": true}}")) +
        "}}";

    /// <summary>A Tailscale that runs, with the carried hub (100.84.1.20) as one of its peers.</summary>
    private static Tailscale WithTheHub() => new(() => Status("Running", "100.64.0.1", "100.84.4.148", "100.84.1.20"));

    /// <summary>A store of the device key whose write fails, as a full disk or a refused file does.</summary>
    private sealed class KeysThatCannotBeWritten : IDeviceKeyStore
    {
        public bool Has => false;
        public string? Read() => null;
        public void Write(string key) => throw new IOException("There is no room for the key.");
        public void Remove() { }
    }

    /// <summary>Bug that this catches: a PC with no hub does not take the hub that a code of 13 carries, so it stays with
    /// no hub; or it takes that hub before the hub answered, so a code that the hub refused, or a typing fault that the
    /// check bits did not see, keeps a wrong hub on this PC. So the code goes to the hub that it carries; a refusal leaves
    /// this PC with no hub and no hub.json; and the key that came makes that hub this PC's, read with the key, also at the
    /// next start. (The carried hub is a peer of this PC's running Tailscale here, so the code goes.)</summary>
    [TestMethod]
    public async Task APcWithNoHubTakesTheHubThatItsCodeCarriesOnlyWithTheKey()
    {
        var folder = Directory.CreateTempSubdirectory("founderizer-pairing-").FullName;
        using var hub = new FakeHub();
        var carried = new Uri("http://100.84.1.20:8765/");
        var keys = new MemoryKeyStore();
        OwnerStore Launch() => new(new StoreSettings { Folder = folder, Keys = keys, Tailscale = WithTheHub() },
                                   new HubClient(new CarriedHub(carried, hub.Address)));
        try
        {
            await using (var store = Launch())
            {
                Assert.IsTrue(store.State.HasNoHub);
                hub.Gate = seen => seen.Target == "/ui/owner/enroll" ? LoopbackHub.Json(403, """{"error":"invalid or expired code"}""") : null;
                Assert.AreEqual("This code did not work. Make a new one on your Mac.", await store.EnrollAsync("LACFB-YD92-MYTA"));
                Assert.AreEqual(((Uri?)null, false), (store.State.Hub, File.Exists(Path.Combine(folder, "hub.json"))),
                                "a refused code leaves this PC with no hub");
                hub.Gate = null;
                Assert.IsNull(await store.EnrollAsync("LACFB-YD92-MYTA"));
                Assert.AreEqual((carried, KeyState.InHand, "device-key-1"), (store.State.Hub, store.State.Key, keys.Read()));
                Assert.AreEqual(2, hub.Server.Received.Count(r => r.Target == "/ui/owner/enroll"), "each code went to the hub that it carries");
                Assert.AreEqual("gen1", store.State.Fleet?.Db, "that hub is read with the key");
            }
            await using var again = Launch();
            Assert.AreEqual(carried, again.State.Hub, "the next start keeps that hub");
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    /// <summary>Bug that this catches: the answer of a join moves in although this PC's hub changed while the code waited,
    /// so the carried hub and a key that is not for his new hub replace the hub that he connected to; or a join whose
    /// search found the code's own hub meanwhile loses a good key; or a key that this PC cannot keep leaves it on the
    /// carried hub with no key. So, with the answer held: Connect to another hub keeps that hub, with no key and no key
    /// sent to it; Connect to the carried hub keeps the key; and a failed write of the key leaves this PC with no hub
    /// and no hub.json.</summary>
    [TestMethod]
    public async Task TheAnswerOfAJoinMovesInOnlyWhileThePcHasNoHubOrTheCarriedOne()
    {
        var carried = new Uri("http://100.84.1.20:8765/");
        const string Spent = "This PC could not keep its key. Make a new code.";
        async Task Join(IDeviceKeyStore keys, Func<OwnerStore, Task> meanwhile, Action<string?, StoreState, bool> check)
        {
            var folder = Directory.CreateTempSubdirectory("founderizer-pairing-").FullName;
            using var hub = new FakeHub();
            try
            {
                await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = keys, Tailscale = WithTheHub() },
                                                       new HubClient(new CarriedHub(carried, hub.Address)));
                hub.HoldEnroll = new ManualResetEventSlim(false);
                var joining = store.EnrollAsync("LACFB-YD92-MYTA");
                for (var i = 0; i < 200 && !hub.Server.Received.Any(r => r.Target == "/ui/owner/enroll"); i++) await Task.Delay(25);
                await meanwhile(store);
                hub.HoldEnroll.Set();
                check(await joining, store.State, File.Exists(Path.Combine(folder, "hub.json")));
            }
            finally
            {
                Directory.Delete(folder, recursive: true);
            }
        }
        using var other = new FakeHub();
        var first = new MemoryKeyStore();
        await Join(first, async store => Assert.IsNull(await store.ConnectAsync(other.Address.ToString())),
                   (words, state, _) => Assert.AreEqual((Spent, other.Address, (string?)null), (words, state.Hub, first.Read()),
                                                        "he went to another hub: it stays, with no key"));
        Assert.IsFalse(other.Server.Received.Any(r => r.Header("Authorization") is not null), "no key reached the other hub");
        var second = new MemoryKeyStore();
        await Join(second, async store => Assert.IsNull(await store.ConnectAsync(carried.ToString())),
                   (words, state, _) => Assert.AreEqual(((string?)null, carried, KeyState.InHand, "device-key-1"),
                                                        (words, state.Hub, state.Key, second.Read()),
                                                        "the search found the code's own hub meanwhile: the key stays"));
        await Join(new KeysThatCannotBeWritten(), _ => Task.CompletedTask,
                   (words, state, kept) => Assert.AreEqual((Spent, (Uri?)null, false), (words, state.Hub, kept),
                                                           "a key that this PC cannot keep: no hub"));
    }

    /// <summary>One join of a code of 13 on a PC with no hub, with this PC's Tailscale as <paramref name="tailscale"/>: the
    /// owner's words, whether a code reached the hub at the carried address, and whether this PC has a hub after it. The
    /// code carries 100.84.1.20, or the hub at <paramref name="carried"/>.</summary>
    private static async Task<(string? Words, bool Sent, bool Took)> JoinWith(ITailscaleStatus? tailscale, string carried = "http://100.84.1.20:8765/")
    {
        var folder = Directory.CreateTempSubdirectory("founderizer-pairing-").FullName;
        using var hub = new FakeHub();
        try
        {
            await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore(), Tailscale = tailscale },
                                                   new HubClient(new CarriedHub(new Uri(carried), hub.Address)));
            var words = await store.EnrollAsync(PairingCode.Shown(carried, "YD92-MYTA"));
            return (words, hub.Server.Received.Any(r => r.Target.StartsWith("/ui/owner/enroll", StringComparison.Ordinal)),
                    store.State.Hub is not null || File.Exists(Path.Combine(folder, "hub.json")));
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    /// <summary>Bug that this catches: a typing fault that the 3 check bits do not see (about one in ten) gives another
    /// address of 100.64.0.0/10, which is also the carriers' shared address space, and the open code goes over plain HTTP to
    /// whoever answers there, and this PC takes that answer for its hub. So a code of 13 goes only where this PC's own
    /// running Tailscale has a peer at the carried address, that very address: with this PC's own address there, or with
    /// peers whose addresses start the carried one or start with it, nothing is sent, this PC takes no hub, and the owner
    /// reads the words of a code that did not work; with the carried address among its peers, the code goes and this PC
    /// takes the hub.</summary>
    [TestMethod]
    public async Task A_code_of_13_goes_only_to_a_peer_of_this_PCs_running_Tailscale()
    {
        var elsewhere = new Tailscale(() => Status("Running", "100.84.1.20", "100.84.4.148", "100.84.1.2"));
        Assert.AreEqual(((string?)HubException.CodeDidNotWork, false, false), await JoinWith(elsewhere),
                        "this PC's own address, and a peer whose address starts the carried one");
        Assert.AreEqual(1, elsewhere.Reads, "this PC's Tailscale was read for the code");
        Assert.AreEqual(((string?)HubException.CodeDidNotWork, false, false),
                        await JoinWith(new Tailscale(() => Status("Running", "100.64.0.1", "100.84.1.20", "100.84.1.21")), "http://100.84.1.2:8765/"),
                        "peers whose addresses start with the carried one");
        Assert.AreEqual(((string?)null, true, true), await JoinWith(WithTheHub()), "a peer at the carried address");
    }

    /// <summary>Bug that this catches: a PC whose Tailscale gives no reading of a network that runs (none on this PC, a
    /// stopped one, a status with no state or a state that is no text, a read that failed or gave no status) sends the code
    /// all the same, so a typing fault reaches whoever answers at that address on the carriers' network; or the owner reads
    /// that his code did not work and makes new codes, which go nowhere either. No reading is no peer: nothing is sent,
    /// this PC takes no hub, and the owner reads that this PC is not on his network, with Try again for after he opens
    /// Tailscale.</summary>
    [TestMethod]
    public async Task With_no_reading_of_this_PCs_Tailscale_a_code_of_13_sends_nothing()
    {
        var lists = Status("Running", "100.64.0.1", "100.84.1.20");
        var cases = new (string Name, ITailscaleStatus? Tailscale)[]
        {
            ("no Tailscale on this PC", null),
            ("a read that gave nothing", new Tailscale(() => null)),
            ("a read that failed", new Tailscale(() => throw new IOException("tailscale.exe did not answer"))),
            ("a stopped Tailscale that still lists the hub", new Tailscale(() => Status("Stopped", "100.64.0.1", "100.84.1.20"))),
            ("a status with no state", new Tailscale(() => lists.Replace("\"BackendState\": \"Running\", ", ""))),
            ("a state that is no text", new Tailscale(() => lists.Replace("\"Running\"", "1"))),
            ("a reading that is no status", new Tailscale(() => "not json")),
        };
        foreach (var (name, tailscale) in cases)
            Assert.AreEqual(((string?)PairingCode.NotOnNetworkWords, false, false), await JoinWith(tailscale), name);
        Assert.IsFalse(EnrollForm.RefusedCode(PairingCode.NotOnNetworkWords), "the code can go again: Try again stays");
    }

    /// <summary>Bug that this catches: a hub that this PC knows at a Tailscale address (found by the search, kept in
    /// hub.json after a lost key, typed in Settings) gets a code of 13 with no check, so after Tailscale stopped, or on
    /// another network, the open code goes over plain HTTP to whoever answers at that address; or the check uses a reading
    /// of an earlier time (the search's), not one of now; or a code of 8 is held too, which no hub with a name or an older
    /// Mac's code can pass; or a code of 8 that reached no answer at a known hub says to paste it again, so the owner never
    /// looks at his server. So a code of 13 for the known hub goes only while this PC's Tailscale, read again for it, runs
    /// and has a peer at that address; a code of 8 goes as before and keeps the words of a hub that did not answer.</summary>
    [TestMethod]
    public async Task A_known_hub_at_a_Tailscale_address_gets_a_code_of_13_only_while_it_is_a_peer_now()
    {
        var folder = Directory.CreateTempSubdirectory("founderizer-pairing-").FullName;
        using var hub = new FakeHub();
        var carried = new Uri("http://100.84.1.20:8765/");
        var status = Status("Running", "100.64.0.1", "100.84.1.20");
        var tailscale = new Tailscale(() => status);
        var handler = new CarriedHub(carried, hub.Address);
        try
        {
            await using var store = new OwnerStore(new StoreSettings
            {
                Folder = folder, Keys = new MemoryKeyStore(), Tailscale = tailscale,
                AnswersHealth = (address, _) => Task.FromResult(address.Host == carried.Host),
            }, new HubClient(handler));
            Assert.AreEqual(carried, await store.FindHubAsync(), "the search of a running Tailscale found the hub");
            status = Status("Stopped", "100.64.0.1", "100.84.1.20");
            Assert.AreEqual(PairingCode.NotOnNetworkWords, await store.EnrollAsync("LACFB-YD92-MYTA"), "Tailscale stopped after the search");
            Assert.AreEqual(2, tailscale.Reads, "the code read this PC's Tailscale again");
            status = Status("Running", "100.84.1.20", "100.84.4.148", "100.84.1.2");
            Assert.AreEqual(HubException.CodeDidNotWork, await store.EnrollAsync("LACFB-YD92-MYTA"), "no peer at the known hub's address");
            Assert.AreEqual(0, handler.Codes, "no code of 13 went to the known hub");
            status = Status("Stopped", "100.64.0.1", "100.84.1.20");
            handler.Silent = true;
            Assert.AreEqual("Your hub did not answer. Check that its server is on.", await store.EnrollAsync("YD92-MYTA"),
                            "a code of 8 goes to the known hub as before, which gave no answer");
            Assert.AreEqual(1, handler.Codes, "the code of 8 went");
            handler.Silent = false;
            status = Status("Running", "100.64.0.1", "100.84.1.20");
            Assert.IsNull(await store.EnrollAsync("LACFB-YD92-MYTA"), "a peer at the known hub's address: the code of 13 goes");
            Assert.AreEqual((2, carried, KeyState.InHand), (handler.Codes, store.State.Hub, store.State.Key));
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    /// <summary>Bug that this catches: a character that is no letter of the alphabet reads as one of its letters, so the
    /// PC and the Mac read one text as two codes, or as a code and none: .NET's upper case of the long s "ſ" is S, and
    /// Swift's of "ß" is SS. Only a to z become capitals; each other character outside the alphabet makes the text no code.</summary>
    [TestMethod]
    public void A_code_takes_only_a_to_z_as_its_capitals()
    {
        Assert.AreEqual("ABCDEFGS", PairingCode.Letters("abcd-efgs"), "small letters of the alphabet are its letters");
        Assert.IsNull(PairingCode.Letters("ABCD-EFG\u017F"), "the long s is no S");
        Assert.IsNull(PairingCode.Read("ABCD-EFG\u017F"));
        Assert.IsNull(PairingCode.Letters("ABCD-EF\u00DF"), "ß is no SS");
        Assert.IsNull(PairingCode.Read("ABCD-EF\u00DF"));
        Assert.IsNull(PairingCode.Letters("\u0131BCD-EFGH"), "the dotless i is no letter of the alphabet");
        Assert.IsNull(PairingCode.Letters("ABCD-E\uFB01GH"), "a ligature is no two letters");
        Assert.IsNull(PairingCode.Letters("ABCD-EFG\u212A"), "the Kelvin sign is no K");
        Assert.IsNull(PairingCode.Letters("A\u0301BCD-EFGH"), "a combining mark is no part of a letter");
        Assert.IsNull(HubClient.NormalizedCode("ABCD-EFG\u017F"), "the code that goes to the hub has the same letters");
    }

    /// <summary>The carried hub's address answers nothing (a machine of the network with no hub on it).</summary>
    private sealed class NoAnswerAt(Uri carried) : DelegatingHandler(HubClient.NewHandler(new HubClientOptions()))
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel) =>
            request.RequestUri!.Host == carried.Host ? throw new HttpRequestException("connection refused") : base.SendAsync(request, cancel);
    }

    /// <summary>Bug that this catches: a code of 13 with a typing fault that names another machine of this PC's network gets
    /// the words of a hub that is down ("check that its server is on"), so the owner looks at his server and never at the
    /// code. A code of 13 that reaches no answer at its peer says that the code did not reach the hub, to enter it again;
    /// and this PC takes no hub.</summary>
    [TestMethod]
    public async Task A_code_of_13_that_reaches_no_answer_says_to_enter_the_code_again()
    {
        var folder = Directory.CreateTempSubdirectory("founderizer-pairing-").FullName;
        try
        {
            var carried = new Uri("http://100.84.1.20:8765/");
            await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore(), Tailscale = WithTheHub() },
                                                   new HubClient(new NoAnswerAt(carried)));
            Assert.AreEqual(PairingCode.NotReachedWords, await store.EnrollAsync("LACFB-YD92-MYTA"));
            Assert.AreEqual(((Uri?)null, false), (store.State.Hub, File.Exists(Path.Combine(folder, "hub.json"))));
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    /// <summary>Bug that this catches: the hub gets the 13 characters, which it does not take, or none. So the store sends
    /// a code of 13 for its own hub as the hub's 8, once (the hub here is on 127.0.0.1, which the rule cannot compare).</summary>
    [TestMethod]
    public async Task TheHubGetsTheLastEightCharacters()
    {
        var folder = Directory.CreateTempSubdirectory("founderizer-pairing-").FullName;
        using var hub = new FakeHub();
        try
        {
            await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore() });
            await store.ConnectAsync(hub.Address.ToString());
            Assert.IsNull(await store.EnrollAsync("LACFB-YD92-MYTA"));
            var enroll = hub.Server.Received.Single(r => r.Target.StartsWith("/ui/owner/enroll", StringComparison.Ordinal));
            Assert.AreEqual("YD92MYTA", JsonDocument.Parse(enroll.Body).RootElement.GetProperty("code").GetString());
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }
}
