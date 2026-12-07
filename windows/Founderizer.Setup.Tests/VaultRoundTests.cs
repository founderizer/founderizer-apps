using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;
using Founderizer.Remote;
using Founderizer.Setup.Install;
using Founderizer.Setup.RootJobs;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Setup.Tests;

/// <summary>**The central vault's round on the owner's PC** (piece U4b-1, the Mac's <c>CentralVaultModel</c>): with no
/// press, the round installs the vault, gives it its recovery key and pins each server, over stand-ins of the hub, of SSH and
/// of the owner key's store, with the programs and the printed answers of <c>app/vectors/remote-vault.json</c>.</summary>
[TestClass]
public sealed class VaultRoundTests
{
    private const string Fleet = "0123456789abcdef";
    private const string Db = "db-1";
    private const double Start = 1_800_000_000;
    private static readonly Uri HubUri = new("http://100.64.0.2:8765/");
    private static readonly JsonElement Remote = Vectors.Read("remote-vault.json");
    /// <summary>The install's answer of the vectors, and the vault key that it prints.</summary>
    private static readonly string InstallOutput = Remote.GetProperty("installed")[0].Text("output")!;
    private static readonly string VaultKey = Remote.GetProperty("installed")[0].GetProperty("answer").Text("recipient")!;
    /// <summary>The second valid key of the vectors' broker reads.</summary>
    private const string ServerKey = "age1pyysjzgfpyysjzgfpyysjzgfpyysjzgfpyysjzgfpyysjzgfpyyscxl7ka";
    /// <summary>This PC's Tailscale of the vectors: hub at 100.64.0.2, app-1 at 100.64.0.7 (Linux), studio at 100.64.0.9 (macOS).</summary>
    private static readonly string Status = Remote.GetProperty("tailnet").Text("status")!;
    private const string ReleaseKeys = "8Gc80zgZcWqA7nX3+lChW09v2cOSi0lfjf4OzFiY2Ao=\n";

    private string folder = "";
    private readonly List<string> lines = [];

    [TestInitialize]
    public void Make() => folder = Directory.CreateTempSubdirectory("vault-round-").FullName;

    [TestCleanup]
    public void Remove() => Directory.Delete(folder, recursive: true);

    // ------------------------------------------------------------ the rig

    /// <summary>**A hub that keeps a central vault's state**: what it reads for GET /ui/vault, and what each signed POST
    /// changes there, as the hub and the vault would.</summary>
    private sealed class FakeHub : IVaultCalls
    {
        public Uri? Hub { get; set; } = HubUri;
        public string? Database { get; set; } = Db;
        public bool WritesNow => true;
        public IReadOnlyList<string> Features { get; set; } = ["central_vault", "signed_grants", "pool_default", "servers"];
        public IReadOnlyList<OwnerNeed> Needs => [];
        public IReadOnlyList<string> Holders => [];
        public double Clock { get; set; } = Start;
        public DateTimeOffset Now => DateTimeOffset.FromUnixTimeMilliseconds((long)(Clock * 1000));

        /// <summary>False: GET /ui/vault answers 404. Fails: it answers 500. Raw: the reading's text as given.</summary>
        public bool Serves { get; set; } = true;
        public bool Fails { get; set; }
        public string? Raw { get; set; }
        public string? ReadDb { get; set; }
        public string? Central { get; set; }
        public string? Recovery { get; set; }
        public string? Program { get; set; }
        public string? Source { get; set; }
        /// <summary>How many reads of the vault after an install the hub needs to read the program that it runs now.</summary>
        public int SourceLag { get; set; }
        public string? NextSource { get; set; }
        public string HubUser { get; set; } = "root";
        /// <summary>Each machine's reported key and pin, in the hub's order.</summary>
        public List<(string Machine, string? Broker, string? Pinned)> Machines { get; } = [];
        public List<(string Login, bool In)> Due { get; } = [];
        /// <summary>GET /ui/servers: name, kind, address; the hub's own row is "hub".</summary>
        public List<(string Name, string Kind, string Address)> Servers { get; } = [("hub", "linux", "100.64.0.2")];
        public List<(string Route, string Body)> Posts { get; } = [];
        public Func<string, Exception?> Refuse { get; set; } = _ => null;
        public int VaultReads { get; private set; }

        public Task<OwnerAnswer<JsonDocument>> GetAsync(string route, IReadOnlyList<(string Name, string Value)>? query, int limit, CancellationToken cancel)
        {
            string text;
            switch (route)
            {
                case "ui/vault":
                    VaultReads++;
                    if (Fails) throw HubException.Refusal(500, null, "the hub failed");
                    if (!Serves) throw HubException.Refusal(404, null, "no such thing");
                    text = Raw ?? Reading();
                    break;
                case "ui/state":
                    text = new JsonObject { ["db"] = Database, ["time"] = Clock }.ToJsonString();
                    break;
                case "ui/servers":
                    text = new JsonObject
                    {
                        ["db"] = Database, ["time"] = Clock,
                        ["servers"] = new JsonArray(Servers.Select(s => (JsonNode)new JsonObject
                        {
                            ["name"] = s.Name, ["hub"] = s.Name == "hub", ["joined"] = true, ["agents"] = new JsonArray(), ["available"] = false,
                            ["why"] = new JsonArray(), ["kind"] = s.Kind, ["address"] = s.Address,
                        }).ToArray()),
                    }.ToJsonString();
                    break;
                default:
                    throw HubException.Refusal(404, null, "no such route");
            }
            return Task.FromResult(new OwnerAnswer<JsonDocument>(JsonDocument.Parse(text)));
        }

        private string Reading()
        {
            if (NextSource is not null && --SourceLag <= 0) (Source, NextSource) = (NextSource, null);
            var machines = new JsonArray(Machines.Select(m =>
            {
                var row = new JsonObject
                {
                    ["machine"] = m.Machine, ["carrier"] = "helper", ["broker_recipient"] = m.Broker, ["pinned"] = m.Pinned,
                    ["matches"] = m.Pinned is not null && m.Pinned == m.Broker, ["missing"] = new JsonArray(),
                };
                if (m.Pinned is not null) row["kept_pin_at"] = (long)Clock;
                return (JsonNode)row;
            }).ToArray());
            return new JsonObject
            {
                ["db"] = ReadDb ?? Database, ["fleet"] = Fleet, ["read_at"] = Clock, ["machines"] = machines,
                ["central"] = Central is null ? null : new JsonObject
                {
                    ["ok"] = true, ["recipient"] = Central, ["fleet"] = Fleet, ["recovery"] = Recovery, ["source"] = Source, ["pins"] = new JsonObject(),
                },
                ["program"] = Program,
                ["hub"] = new JsonObject { ["machine"] = "hub", ["address"] = "100.64.0.2", ["ssh"] = new JsonObject { ["user"] = HubUser, ["port"] = 22 } },
                ["standing"] = new JsonObject
                {
                    ["due"] = new JsonArray(Due.Select(d => (JsonNode)new JsonObject { ["login"] = d.Login, ["in"] = d.In }).ToArray()),
                },
            }.ToJsonString();
        }

        public Task<OwnerAnswer<JsonDocument>> PostAsync<TBody>(string route, TBody body, JsonTypeInfo<TBody> type, Guid requestId, CancellationToken cancel)
        {
            var text = JsonSerializer.Serialize(body, type);
            Posts.Add((route, text));
            if (Refuse(route) is { } refused) throw refused;
            using (var sent = JsonDocument.Parse(text))
            {
                if (sent.RootElement.TryGetProperty("statement", out var statement))
                {
                    using var said = JsonDocument.Parse(statement.GetString()!);
                    var kind = said.RootElement.GetProperty("kind").GetString();
                    if (route == "ui/vault/recovery" && kind == "recovery") Recovery = said.RootElement.GetProperty("recipient").GetString();
                    if (route == "ui/vault/pin" && kind == "pin")
                    {
                        var machine = said.RootElement.GetProperty("machine").GetString()!;
                        var at = Machines.FindIndex(m => m.Machine == machine);
                        Machines[at] = (machine, Machines[at].Broker, said.RootElement.GetProperty("recipient").GetString());
                    }
                }
            }
            return Task.FromResult(new OwnerAnswer<JsonDocument>(JsonDocument.Parse(new JsonObject { ["ok"] = true, ["request_id"] = requestId.ToString("D") }.ToJsonString())));
        }

        public Task RefreshAsync() => Task.CompletedTask;
    }

    /// <summary>**The owner key's store**: what it says for the fleet, how many keys it made, and each handle that it gave,
    /// which the round must dispose.</summary>
    private sealed class Keys : IOwnerKeyStore
    {
        public OwnerKeyFound Found { get; set; } = OwnerKeyFound.Held;
        public bool Throws { get; set; }
        public int Made { get; private set; }
        /// <summary>Each ask for a new key, also one that the store refuses.</summary>
        public int Asked { get; private set; }
        public SoftwareOwnerKey Key { get; } = SoftwareOwnerKey.Create();
        public List<Handle> Given { get; } = [];

        public OwnerKeyLook Look(string fleet)
        {
            if (Throws) throw new IOException("the box did not open");
            if (Found != OwnerKeyFound.Held) return new OwnerKeyLook(Found, Code: -2146893802);
            var handle = new Handle(Key);
            Given.Add(handle);
            return new OwnerKeyLook(OwnerKeyFound.Held, handle);
        }

        public IOwnerKey Make(string fleet)
        {
            Asked++;
            if (Found != OwnerKeyFound.None) throw new InvalidOperationException("the box holds a value");
            Made++;
            Found = OwnerKeyFound.Held;
            var handle = new Handle(Key);
            Given.Add(handle);
            return handle;
        }
    }

    private sealed class Handle(SoftwareOwnerKey key) : IOwnerKey, IDisposable
    {
        public bool Disposed { get; private set; }
        public string PublicKey => key.PublicKey;
        public string Sign(string statement) => Disposed ? throw new ObjectDisposedException("key") : key.Sign(statement);
        public void Dispose() => Disposed = true;
    }

    /// <summary>A server for each program of the vectors: the install prints its answer (and the hub then reads the vault),
    /// a broker read prints the key of the host that it reached, a Mac's read the Mac's.</summary>
    private StandInRemote Servers(FakeHub hub, Dictionary<string, string>? keys = null, Func<RemoteCall, RemoteResult?>? first = null) =>
        new((call, _) =>
        {
            if (first?.Invoke(call) is { } given) return given;
            if (call.Program.Contains("central-vault", StringComparison.Ordinal))
            {
                hub.Central ??= VaultKey;
                if (hub.SourceLag > 0) hub.NextSource = hub.Program;
                else hub.Source = hub.Program;
                return StandInRemote.Said(InstallOutput);
            }
            if (call.Program == VaultPins.ReadBrokerKey || call.Program == VaultPins.ReadMacVaultKey)
                return keys?.GetValueOrDefault(call.Target.Host) is { } key ? StandInRemote.Said("# public key: " + key + "\n") : StandInRemote.Failed(RemoteFailure.NoAnswer);
            return StandInRemote.Said("ok");
        });

    /// <summary>The fleet's records: the hub's server and app-1 as root at port 22, and studio (a Mac) as its user.</summary>
    private static ServerRecords Records(Func<ServerEntry, InstallTarget?> kept, string hubUser = "root") =>
        new(() => Task.FromResult<IReadOnlyList<MachineAccess>?>(
                [new MachineAccess("hub", "100.64.0.2", hubUser, 22), new MachineAccess("app-1", "100.64.0.7", "root", 22),
                 new MachineAccess("studio", "100.64.0.9", "admin", 22)]),
            () => Task.FromResult<OwnServer?>(null), kept);

    private VaultRoundContext Context(FakeHub hub, IRemote remote, Func<ServerEntry, InstallTarget?>? kept = null, string? status = null,
                                      string db = Db, string hubUser = "root")
    {
        kept ??= _ => null;
        return new(HubUri, db, hub, Records(kept, hubUser), kept, remote, status ?? Status, () => hub.Clock, lines.Add);
    }

    private VaultRound NewStart(Keys keys, MemorySecretBox? box = null) =>
        new(keys, box ?? new MemorySecretBox(), ReleaseKeys, folder, (_, _) => Task.CompletedTask);

    private string Pinned() => new CentralVaultPinsFile(Path.Combine(folder, VaultRound.PinsFile)).Recipient(HubUri, Fleet) ?? "";

    private static List<string> Programs(StandInRemote remote) => remote.Calls.Select(c => c.Program).ToList();

    // ------------------------------------------------------------ the steps

    /// <summary>**Proof B's first step, with no press**: one round installs the central vault on the hub's server (the
    /// owner key made in the store, because the store held none), pins the key that the install printed, gives the vault
    /// the key of a recovery code kept in this PC's box, and pins app-1's vault key, which it read as root at the address
    /// that this PC's Tailscale names app-1. The next round does nothing. Bugs: a round that stops after its first step
    /// (the PC then needs minutes of rounds), a step that is never taken (no recovery key: no backup opens), a pin that is
    /// not the printed key, and a key that the round keeps open after its end.</summary>
    [TestMethod]
    public async Task With_no_press_one_round_installs_the_vault_gives_it_its_recovery_key_and_pins_each_server()
    {
        var hub = new FakeHub { Program = new string('a', 64) };
        hub.Machines.Add(("app-1", ServerKey, null));
        hub.Servers.Add(("app-1", "linux", "100.64.0.7"));
        var keys = new Keys { Found = OwnerKeyFound.None };
        var box = new MemorySecretBox();
        var remote = Servers(hub, new() { ["100.64.0.7"] = ServerKey });
        var round = NewStart(keys, box);

        var result = await round.RunAsync(Context(hub, remote), CancellationToken.None);

        Assert.IsTrue(result.Served == true);
        Assert.AreEqual(1, keys.Made, "the store held no key, so the round made one");
        CollectionAssert.AreEqual(new[] { VaultInstall.Program(keys.Key.PublicKey, keepOwner: true, ReleaseKeys), VaultPins.ReadBrokerKey },
                                  Programs(remote), string.Join("\n", lines));
        Assert.AreEqual("100.64.0.2", remote.Calls[0].Target.Host, "the install runs on the hub's own server");
        Assert.AreEqual("root", remote.Calls[0].Target.User);
        Assert.AreEqual(HostKeyRule.Known, remote.Calls[0].HostKey);
        Assert.AreEqual("100.64.0.7", remote.Calls[1].Target.Host);
        Assert.AreEqual(VaultKey, Pinned(), "the pin is the key that the install printed");
        var code = RecoveryKeeping.Code(box, Fleet)!;
        CollectionAssert.AreEqual(new[] { "ui/vault/recovery", "ui/vault/pin" }, hub.Posts.Select(p => p.Route).ToList());
        StringAssert.Contains(hub.Posts[0].Body, code.Recipient);
        Assert.AreEqual(code.Recipient, hub.Recovery);
        Assert.AreEqual(ServerKey, hub.Machines.Single().Pinned);
        Assert.AreEqual(VaultStep.Nothing, round.Plan.Step);
        Assert.IsTrue(keys.Given.All(h => h.Disposed), "each key that the round opened is disposed at its end");

        await round.RunAsync(Context(hub, remote), CancellationToken.None);
        Assert.AreEqual(2, remote.Calls.Count, "a round with nothing to do opens no SSH session");
        Assert.AreEqual(2, hub.Posts.Count);
    }

    /// <summary>**An owner key is made only where the store says that none is there, never after a read that failed** (the
    /// Mac's <c>OwnerKeychain.lookup</c>, 09edee16b). A store that cannot give its key now (NotNow), or a look that throws,
    /// stops the install with its words and counts a try, and nothing is made or run; a key of another PC waits for the
    /// owner's Set up, with no try; only "none" makes one, once. The bug: a passing fault of the TPM or the box that made a
    /// new key over the old one, a new identity for the hub whose pins the servers' vaults refuse.</summary>
    [TestMethod]
    public async Task An_owner_key_is_made_only_where_the_store_says_none_and_never_after_a_read_that_failed()
    {
        foreach (var (found, throws) in new[] { (OwnerKeyFound.NotNow, false), (OwnerKeyFound.Held, true) })
        {
            var hub = new FakeHub();
            var keys = new Keys { Found = found, Throws = throws };
            var remote = Servers(hub);
            var round = NewStart(keys);
            await round.RunAsync(Context(hub, remote), CancellationToken.None);
            Assert.AreEqual(0, keys.Asked, $"{found}, a look that throws: {throws}: no new key is asked for");
            Assert.AreEqual(0, remote.Calls.Count, "no install runs without the key");
            Assert.AreEqual(1, round.InstallTries?.Failures ?? 0, "the stop counts a try");
            StringAssert.StartsWith(round.InstallTries!.Reason, "This PC's key store did not give the owner key now");
            Assert.AreEqual("", Pinned());
        }

        var other = new FakeHub();
        var otherKeys = new Keys { Found = OwnerKeyFound.OtherPc };
        var otherRemote = Servers(other);
        var waits = NewStart(otherKeys);
        await waits.RunAsync(Context(other, otherRemote), CancellationToken.None);
        Assert.AreEqual(VaultStep.TakeOver, waits.Plan.Step, "a key of another PC waits for the owner's Set up");
        Assert.AreEqual(0, otherKeys.Asked);
        Assert.AreEqual(0, otherRemote.Calls.Count);
        Assert.IsNull(waits.InstallTries, "no try is counted");

        var none = new FakeHub();
        var noneKeys = new Keys { Found = OwnerKeyFound.None };
        var made = NewStart(noneKeys);
        await made.RunAsync(Context(none, Servers(none)), CancellationToken.None);
        await made.RunAsync(Context(none, Servers(none)), CancellationToken.None);
        Assert.AreEqual(1, noneKeys.Made, "one key, once");
    }

    /// <summary>**The Mac server pin's guard comes before the read and the signature, and its record takes the key before the
    /// pin leaves the PC** (the Mac's <c>MacVaultPin</c>, VAULT.md limit 10). A Mac server is read as its agents' user, with
    /// no sudo; once its key is in this PC's record, a hub that binds another key for it gets no SSH session and no pin, and
    /// a hub that refuses a pin still leaves the key in the record. A Linux server is not in the record. Bugs: the guard
    /// after the read (an agent's program answers for the vault and the owner signs its key), and a record written after
    /// the pin (a hub that refuses the first pin keeps the guard off).</summary>
    [TestMethod]
    public async Task The_Mac_servers_guard_comes_before_the_read_and_its_record_takes_the_key_before_the_pin()
    {
        var hub = new FakeHub { Central = VaultKey, Recovery = ServerKey };
        hub.Machines.Add(("studio", ServerKey, null));
        hub.Machines.Add(("app-1", ServerKey, null));
        hub.Servers.Add(("studio", "mac", "100.64.0.9"));
        hub.Servers.Add(("app-1", "linux", "100.64.0.7"));
        hub.Refuse = route => route == "ui/vault/pin" && hub.Posts.Count(p => p.Route == route) == 1
            ? HubException.Refusal(403, null, "the hub refused the pin") : null;
        new CentralVaultPinsFile(Path.Combine(folder, VaultRound.PinsFile)).Pin(VaultKey, HubUri, Fleet, setUp: true);
        var remote = Servers(hub, new() { ["100.64.0.9"] = ServerKey, ["100.64.0.7"] = ServerKey });
        var round = NewStart(new Keys());
        var record = new MacVaultPinsFile(Path.Combine(folder, MacVaultPinsFile.FileName));

        await round.RunAsync(Context(hub, remote), CancellationToken.None);
        var mac = remote.Calls.First(c => c.Target.Host == "100.64.0.9");
        Assert.AreEqual(VaultPins.ReadMacVaultKey, mac.Program, "a Mac's vault is asked as its user, with no sudo");
        Assert.AreEqual("admin", mac.Target.User);
        Assert.AreEqual(ServerKey, record.Record(HubUri, Fleet, "studio"), "the record took the key, though the hub refused that pin");
        Assert.AreEqual(1, round.ServerTries.GetValueOrDefault("studio")?.Failures ?? 0, "the refused pin counts a try");
        Assert.IsNull(record.Record(HubUri, Fleet, "app-1"), "a Linux server is not in the record");
        Assert.AreEqual(ServerKey, hub.Machines.Single(m => m.Machine == "app-1").Pinned);

        // The hub binds another key for the Mac server: no SSH session to it, no pin, a try with the words of another key.
        hub.Machines[0] = ("studio", VaultKey, null);
        var before = remote.Calls.Count;
        var posts = hub.Posts.Count;
        hub.Clock += VaultTries.Wait;
        await round.RunAsync(Context(hub, remote), CancellationToken.None);
        Assert.AreEqual(before, remote.Calls.Count, "the guard stops the step before any SSH session");
        Assert.AreEqual(posts, hub.Posts.Count(p => p.Route != "ui/vault/grant"));
        Assert.AreEqual(VaultPins.OtherVaultKey("studio"), round.ServerTries["studio"].Reason);
        Assert.AreEqual(ServerKey, record.Record(HubUri, Fleet, "studio"));
    }

    /// <summary>**A step that fails waits ten minutes, at most six times in a row, and then waits for the owner** (the Mac's
    /// <c>VaultTries</c>): an install that reaches no server runs once in a round, not again five minutes later, again at ten,
    /// and never after the sixth, when the plan gives its Retry row with the step's words. The bug: a round that runs a
    /// failing install every minute for ever (a root session each minute on a server that refuses it).</summary>
    [TestMethod]
    public async Task A_step_that_fails_waits_ten_minutes_and_gives_up_after_six()
    {
        var hub = new FakeHub();
        var remote = Servers(hub, first: call => call.Program.Contains("central-vault", StringComparison.Ordinal) ? StandInRemote.Failed(RemoteFailure.NoAnswer) : null);
        var round = NewStart(new Keys());
        await round.RunAsync(Context(hub, remote), CancellationToken.None);
        Assert.AreEqual(1, remote.Calls.Count);
        Assert.AreEqual("Founderizer could not read the install's answer on hub.", round.InstallTries!.Reason);
        hub.Clock += VaultTries.Wait / 2;
        await round.RunAsync(Context(hub, remote), CancellationToken.None);
        Assert.AreEqual(1, remote.Calls.Count, "not again before ten minutes");
        for (var run = 2; run <= VaultTries.Most + 2; run++)
        {
            hub.Clock += VaultTries.Wait;
            await round.RunAsync(Context(hub, remote), CancellationToken.None);
        }
        Assert.AreEqual(VaultTries.Most, remote.Calls.Count, "six tries in a row, then none");
        Assert.AreEqual(new VaultNeed.Retry(VaultStep.Install, "Founderizer could not read the install's answer on hub."), round.Plan.Vault);
    }

    /// <summary>**A new generation of the hub starts the steps' tries again, but each server keeps its tries** (the Mac's
    /// package 4): the recovery key that failed goes again at once on the new generation, while app-1, whose read failed,
    /// waits its ten minutes; and a generation that changes in the middle of a round ends it with no try counted. Bugs: a
    /// hub that changes its generation at each reading and gets an SSH session each minute, and a round that goes on with
    /// the calls of another generation, or counts their refusal as a failure of the step.</summary>
    [TestMethod]
    public async Task A_new_generation_starts_the_steps_tries_again_but_each_server_keeps_its_own()
    {
        var hub = new FakeHub { Central = VaultKey };
        hub.Machines.Add(("app-1", ServerKey, null));
        hub.Servers.Add(("app-1", "linux", "100.64.0.7"));
        hub.Refuse = route => route == "ui/vault/recovery" && hub.Database == Db ? HubException.Refusal(503, null, "the vault is busy") : null;
        new CentralVaultPinsFile(Path.Combine(folder, VaultRound.PinsFile)).Pin(VaultKey, HubUri, Fleet, setUp: true);
        var remote = Servers(hub);              // app-1 does not answer
        var round = NewStart(new Keys());
        await round.RunAsync(Context(hub, remote), CancellationToken.None);
        Assert.AreEqual(1, round.RecoveryTries?.Failures ?? 0);
        Assert.AreEqual(1, round.ServerTries["app-1"].Failures);
        Assert.AreEqual(1, remote.Calls.Count);

        hub.Database = "db-2";
        hub.Clock += 60;
        await round.RunAsync(Context(hub, remote, db: "db-2"), CancellationToken.None);
        Assert.AreEqual(2, hub.Posts.Count(p => p.Route == "ui/vault/recovery"), "the recovery key goes again at once");
        Assert.IsNull(round.RecoveryTries);
        Assert.AreEqual(1, remote.Calls.Count, "app-1 waits its ten minutes across the new generation");
        hub.Clock += VaultTries.Wait;
        await round.RunAsync(Context(hub, remote, db: "db-2"), CancellationToken.None);
        Assert.AreEqual(2, remote.Calls.Count);

        // A generation that changes while the install runs: the round ends, and the install counts no try.
        var moving = new FakeHub();
        var movingRemote = Servers(moving, first: call =>
        {
            if (!call.Program.Contains("central-vault", StringComparison.Ordinal)) return null;
            moving.Database = "db-3";
            return StandInRemote.Failed(RemoteFailure.Dropped);
        });
        var cut = NewStart(new Keys());
        await cut.RunAsync(Context(moving, movingRemote), CancellationToken.None);
        Assert.AreEqual(1, movingRemote.Calls.Count);
        Assert.IsNull(cut.InstallTries, "a refusal of another generation is no failure of the step");
    }

    /// <summary>**A read that fails, or that is not a reading of this generation's vault, decides nothing** (the Mac's
    /// <c>read</c>: "a failed read keeps the last reading and decides nothing"), and neither does a vault that does not
    /// answer (the reading of <c>vault-seal.json</c>, "a vault that does not answer"): no SSH session, no signed statement.
    /// A 404 is an answer, a hub with no vault, whose next round comes later. Bugs: a 500 or a reading of an older
    /// generation read as "no vault", which runs the install on a hub whose vault is there.</summary>
    [TestMethod]
    public async Task A_read_that_failed_or_of_another_generation_or_of_a_vault_that_does_not_answer_decides_nothing()
    {
        var silent = Vectors.Read("vault-seal.json").GetProperty("vault").GetProperty("readings").EnumerateArray()
                            .Single(r => r.Text("name") == "a vault that does not answer").Text("json")!;
        var cases = new (string Name, Action<FakeHub> Set)[]
        {
            ("a read that fails", h => h.Fails = true),
            ("a reading of another generation", h => h.ReadDb = "db-0"),
            ("a vault that does not answer", h => h.Raw = silent),
        };
        foreach (var (name, set) in cases)
        {
            var hub = new FakeHub();
            set(hub);
            var remote = Servers(hub);
            var round = NewStart(new Keys { Found = OwnerKeyFound.None });
            var result = await round.RunAsync(Context(hub, remote), CancellationToken.None);
            Assert.AreEqual(0, remote.Calls.Count, name);
            Assert.AreEqual(0, hub.Posts.Count, name);
            Assert.AreEqual(VaultStep.Nothing, round.Plan.Step, name);
            Assert.IsNull(round.InstallTries, name);
        }
        // A pins file that does not read (here a folder at its place): no step, and its line of the log names the fault's
        // type and code, never the file's path, which names the Windows user.
        var blocked = new FakeHub { Central = VaultKey };
        Directory.CreateDirectory(Path.Combine(folder, VaultRound.PinsFile));
        var untouched = Servers(blocked);
        lines.Clear();
        await NewStart(new Keys()).RunAsync(Context(blocked, untouched), CancellationToken.None);
        Assert.AreEqual(0, untouched.Calls.Count);
        Assert.AreEqual(0, blocked.Posts.Count);
        var said = lines.Single(l => l.StartsWith("the central vault's pins do not read: ", StringComparison.Ordinal));
        Assert.IsFalse(said.Contains(VaultRound.PinsFile, StringComparison.OrdinalIgnoreCase) || said.Contains(folder, StringComparison.OrdinalIgnoreCase), said);

        var none = new FakeHub { Serves = false };
        Assert.IsTrue((await NewStart(new Keys()).RunAsync(Context(none, Servers(none)), CancellationToken.None)).Served == false,
                       "a hub with no vault: its next round comes in five minutes");
    }

    /// <summary>**The install pins only a key that it printed on the hub's own node, and never moves a pin that this PC
    /// holds** (the Mac's <c>hubMachineStop</c> and <c>CentralVaultPins.refusal</c>): with this PC's Tailscale silent no SSH
    /// session opens; an install that prints another fleet pins nothing; and a printed key that is not the pin of this PC
    /// leaves the pin as it was. Bugs: a hub's record that sends the install to another server, whose root then prints the
    /// key that becomes the pin; and an update that moves the pin to a vault that a broken-in hub put there.</summary>
    [TestMethod]
    public async Task The_install_pins_only_on_the_hubs_own_node_and_never_moves_a_pin_that_this_PC_holds()
    {
        var hub = new FakeHub();
        var remote = Servers(hub);
        var round = NewStart(new Keys());
        await round.RunAsync(Context(hub, remote, status: "{}"), CancellationToken.None);
        Assert.AreEqual(0, remote.Calls.Count, "no install where this PC's Tailscale does not name the hub's node");
        Assert.AreEqual("This PC's Tailscale does not say that 100.64.0.2 is hub. Founderizer pinned nothing.", round.InstallTries!.Reason);

        var otherFleet = new FakeHub();
        var printed = InstallOutput.Replace(Fleet, "fedcba9876543210", StringComparison.Ordinal);
        var otherRemote = Servers(otherFleet, first: call => call.Program.Contains("central-vault", StringComparison.Ordinal) ? StandInRemote.Said(printed) : null);
        var another = NewStart(new Keys());
        await another.RunAsync(Context(otherFleet, otherRemote), CancellationToken.None);
        Assert.AreEqual("The vault on hub belongs to the fleet fedcba9876543210, and the hub is 0123456789abcdef. Founderizer pinned nothing.",
                        another.InstallTries!.Reason);
        Assert.AreEqual("", Pinned());

        var held = new FakeHub();
        var pins = new CentralVaultPinsFile(Path.Combine(folder, VaultRound.PinsFile));
        pins.Pin(ServerKey, HubUri, Fleet, setUp: true);
        var kept = NewStart(new Keys());
        await kept.RunAsync(Context(held, Servers(held)), CancellationToken.None);
        Assert.AreEqual(VaultPlan.OtherKey, kept.InstallTries!.Reason);
        Assert.AreEqual(ServerKey, Pinned(), "the pin stays");
    }

    /// <summary>**The pool statements that the hub's default owes go only when the plan has no step** (the Mac's
    /// <c>poolRound</c>): a round whose vault is set up signs them with the owner key; a round that waits for the owner's Set
    /// up (the vault names another key than this PC's pin) signs none, also with the owner key held. The bug: a pool statement signed with a key that the vault
    /// does not hold, or for a vault that this PC has not pinned.</summary>
    [TestMethod]
    public async Task The_pool_statements_go_only_when_the_plan_has_no_step()
    {
        const string login = "bws://00000005-0000-4000-8000-000000000005";
        var hub = new FakeHub { Central = VaultKey, Recovery = ServerKey };
        hub.Due.Add((login, true));
        new CentralVaultPinsFile(Path.Combine(folder, VaultRound.PinsFile)).Pin(VaultKey, HubUri, Fleet, setUp: true);
        await NewStart(new Keys()).RunAsync(Context(hub, Servers(hub)), CancellationToken.None);
        var grant = hub.Posts.Single(p => p.Route == "ui/vault/grant");
        StringAssert.Contains(grant.Body, "default_pool");
        StringAssert.Contains(grant.Body, login);

        // The vault names another key than this PC's pin: the plan waits for the owner's Set up, with the owner key held.
        new CentralVaultPinsFile(Path.Combine(folder, VaultRound.PinsFile)).Pin(ServerKey, HubUri, Fleet, setUp: true);
        var waits = new FakeHub { Central = VaultKey, Recovery = ServerKey };
        waits.Due.Add((login, true));
        var round = NewStart(new Keys());
        await round.RunAsync(Context(waits, Servers(waits)), CancellationToken.None);
        Assert.AreEqual(VaultStep.TakeOver, round.Plan.Step);
        Assert.AreEqual(0, waits.Posts.Count, "no statement while the vault waits for the owner's Set up");

        // CLI-01: VaultPlan.Of returns VaultStep.Nothing when central is null (with no hub route) or central.ok is
        // false; PoolsAsync must still refuse to sign even when VaultKey is pinned on disk.
        new CentralVaultPinsFile(Path.Combine(folder, VaultRound.PinsFile)).Pin(VaultKey, HubUri, Fleet, setUp: true);
        var noCentral = new FakeHub
        {
            Raw = $$"""{"db":"{{Db}}","fleet":"{{Fleet}}","read_at":{{Start}},"machines":[],"standing":{"due":[{"login":"{{login}}","in":true}]} }""",
        };
        noCentral.Servers.Clear();
        var rNoCentral = NewStart(new Keys());
        await rNoCentral.RunAsync(Context(noCentral, Servers(noCentral)), CancellationToken.None);
        Assert.AreEqual(1, noCentral.VaultReads, "no install attempt when hub route is absent");
        Assert.AreEqual(VaultStep.Nothing, rNoCentral.Plan.Step);
        Assert.AreEqual(0, noCentral.Posts.Count, "no pool statements when central is null");

        var notOk = new FakeHub
        {
            Raw = $$"""{"db":"{{Db}}","fleet":"{{Fleet}}","read_at":{{Start}},"machines":[],"central":{"ok":false,"recipient":"{{VaultKey}}"},"standing":{"due":[{"login":"{{login}}","in":true}]} }""",
        };
        var rNotOk = NewStart(new Keys());
        await rNotOk.RunAsync(Context(notOk, Servers(notOk)), CancellationToken.None);
        Assert.AreEqual(VaultStep.Nothing, rNotOk.Plan.Step);
        Assert.AreEqual(0, notOk.Posts.Count, "no pool statements when central.ok is false even with matching pin");
    }

    /// <summary>**The update, when the vault runs another program than the hub's release, is done only once the hub reads
    /// the vault with the release's program, and its tries are for that one program** (the Mac's <c>updateOwn</c>): one
    /// install with <c>--keep-owner</c>, the pin as it was, and a failure's tries that the next release's program does not
    /// keep. Bugs: an update called done while the hub still reads the old program (one root install each pass of each
    /// round), and a failed update of one release that holds the next one back for ten minutes or for good.</summary>
    [TestMethod]
    public async Task The_update_is_done_when_the_hub_reads_the_new_program_and_its_tries_are_for_that_program()
    {
        var hub = new FakeHub { Central = VaultKey, Recovery = ServerKey, Source = new string('a', 64), Program = new string('b', 64), SourceLag = 3 };
        new CentralVaultPinsFile(Path.Combine(folder, VaultRound.PinsFile)).Pin(VaultKey, HubUri, Fleet, setUp: true);
        var keys = new Keys();
        var remote = Servers(hub);
        var round = NewStart(keys);
        await round.RunAsync(Context(hub, remote), CancellationToken.None);
        CollectionAssert.AreEqual(new[] { VaultInstall.Program(keys.Key.PublicKey, keepOwner: true, ReleaseKeys) }, Programs(remote),
                                  string.Join("\n", lines));
        Assert.AreEqual(new string('b', 64), hub.Source);
        Assert.IsNull(round.UpdateTries);
        Assert.AreEqual(VaultKey, Pinned(), "the update moves no pin");

        // The next release's program: its install fails, and the release after it starts its tries again at once.
        var failing = Servers(hub, first: call => call.Program.Contains("central-vault", StringComparison.Ordinal) ? StandInRemote.Failed(RemoteFailure.NoAnswer) : null);
        hub.Program = new string('c', 64);
        hub.Clock += 60;
        await round.RunAsync(Context(hub, failing), CancellationToken.None);
        Assert.AreEqual(1, failing.Calls.Count);
        Assert.AreEqual(1, round.UpdateTries?.Failures ?? 0);
        hub.Program = new string('d', 64);
        hub.Clock += 60;
        await round.RunAsync(Context(hub, failing), CancellationToken.None);
        Assert.AreEqual(2, failing.Calls.Count, "a new release's program is tried at once");
    }

    /// <summary>**An install that finds the vault held by another owner key leaves it as it is, and waits for the owner's
    /// Set up** (the Mac's <c>.otherOwner</c>, the vectors' answer <c>{"ok": false, "owner": "other"}</c>): one root install,
    /// then no other. The bug: an answer that counts no try and plans the install again, so each round runs up to five root
    /// installs a minute on the hub's server.</summary>
    [TestMethod]
    public async Task An_install_that_finds_another_owner_key_waits_for_the_owners_set_up()
    {
        var other = Remote.GetProperty("installed").EnumerateArray().First(e => e.GetProperty("answer") is { ValueKind: JsonValueKind.Object } a &&
                                                                               a.Text("kind") == "other_owner").Text("output")!;
        var hub = new FakeHub();
        var remote = Servers(hub, first: call => call.Program.Contains("central-vault", StringComparison.Ordinal) ? StandInRemote.Said(other) : null);
        var round = NewStart(new Keys());
        await round.RunAsync(Context(hub, remote), CancellationToken.None);
        Assert.AreEqual(1, remote.Calls.Count, string.Join("\n", lines));
        Assert.AreEqual(new VaultNeed.SetUp(VaultPlan.OtherOwner), round.Plan.Vault);
        Assert.AreEqual(VaultStep.TakeOver, round.Plan.Step);
        hub.Clock += VaultTries.Wait;
        await round.RunAsync(Context(hub, remote), CancellationToken.None);
        Assert.AreEqual(1, remote.Calls.Count, "no other install");
        Assert.AreEqual("", Pinned());
    }

    // ------------------------------------------------------------ the kept connections

    /// <summary>**An anti-virus scan or another program that holds the kept connections' file for a moment loses no
    /// connection**: the install's write waits for it (a few tries, a short wait apart) and keeps its connection, and the
    /// file keeps what it held. The bug: the hub's install ends while a scan holds the file, and the PC-only fleet loses its
    /// only root connection to the hub's server for good, with no word.</summary>
    [TestMethod]
    public async Task A_scan_that_holds_the_kept_file_for_a_moment_loses_no_connection()
    {
        var said = new List<string>();
        var kept = new KeptConnections(folder, said.Add);
        kept.Remember(new InstallTarget("100.64.0.7", "root"), "app-1", HubUri);
        var hold = new FileStream(kept.Path, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
        var release = Task.Run(async () => { await Task.Delay(300); await hold.DisposeAsync(); });
        kept.Remember(new InstallTarget(HubUri.Host, "root"), KeptConnections.HubMark, HubUri);
        await release;
        var after = new KeptConnections(folder);
        Assert.IsNotNull(after.Target(KeptConnections.HubMark, HubUri), "the hub's install was kept once the scan let the file go");
        Assert.IsNotNull(after.Target("app-1", HubUri), "and the file kept what it held");
        Assert.AreEqual(0, said.Count, string.Join("\n", said));
    }

    /// <summary>**The vault's install runs to its end whatever the round's cancel** (the Mac's vault model never cancels its
    /// SSH runs; the server's CENTRAL_LOCK keeps two runs apart). The bug: another hub, another generation, the role, the
    /// round's hour or the app's end cuts <c>hubsetup.py central-vault</c> in the middle on the hub's server.</summary>
    [TestMethod]
    public async Task The_vaults_install_runs_to_its_end_whatever_the_rounds_cancel()
    {
        var hub = new FakeHub();
        var seen = new List<(string Program, bool Cancelable)>();
        using var stop = new CancellationTokenSource();
        await NewStart(new Keys()).RunAsync(Context(hub, new Tokens(Servers(hub), seen)), stop.Token);
        var install = seen.Where(c => c.Program.Contains("central-vault", StringComparison.Ordinal)).ToList();
        Assert.AreEqual(1, install.Count, "the install ran");
        Assert.IsFalse(install[0].Cancelable, "no cancel of the round reaches the install's SSH call");
    }

    /// <summary>**A round that moved while its install ran pins nothing and counts no try** (another hub, generation or role
    /// meanwhile). The bug: the key that the install printed is pinned for a place that the store no longer shows, or a try
    /// counts for it.</summary>
    [TestMethod]
    public async Task A_round_that_moved_during_the_install_pins_nothing_and_counts_no_try()
    {
        var hub = new FakeHub();
        using var stop = new CancellationTokenSource();
        var remote = Servers(hub, first: call =>
        {
            if (call.Program.Contains("central-vault", StringComparison.Ordinal)) stop.Cancel();
            return null;
        });
        var round = NewStart(new Keys());
        await round.RunAsync(Context(hub, remote), stop.Token);
        Assert.AreEqual(1, remote.Calls.Count(c => c.Program.Contains("central-vault", StringComparison.Ordinal)), "the install ran to its end");
        Assert.AreEqual("", Pinned(), "no pin for a place that the store no longer shows");
        Assert.IsNull(round.InstallTries, "and no try");
    }

    /// <summary>A server that keeps, for each call, its program and whether its token can be cancelled.</summary>
    private sealed class Tokens(IRemote inner, List<(string Program, bool Cancelable)> seen) : IRemote
    {
        public Task<RemoteResult> RunAsync(RemoteCall call, Action<string>? line, CancellationToken cancel)
        {
            lock (seen) seen.Add((call.Program, cancel.CanBeCanceled));
            return inner.RunAsync(call, line, cancel);
        }

        public ValueTask DisposeAsync() => inner.DisposeAsync();
    }

    /// <summary>**The vault's round gives the renames of the list that it reads to the kept connections** (the Mac's
    /// <c>FleetStore.followRenames</c> at each read of the list). The bug: a server renamed in Tailscale has no root route in
    /// the vault's steps until another round reads the list.</summary>
    [TestMethod]
    public async Task The_vaults_round_gives_the_lists_renames_to_the_kept_connections()
    {
        var hub = new FakeHub();
        var seen = new List<Uri>();
        var context = Context(hub, Servers(hub)) with { FollowRenames = (at, _) => { lock (seen) seen.Add(at); } };
        await NewStart(new Keys()).RunAsync(context, CancellationToken.None);
        CollectionAssert.AreEqual(new[] { HubUri }, seen, "once, at the round's read of the list");
    }

    /// <summary>**A kept install survives a restart, and the vault's install then runs** (KeptConnections, the Mac's
    /// <c>InstallTargets</c>): the hub records its own server as its user <c>fleet</c>, which is no connection of a root job,
    /// so with no kept connection the install waits with the words of no connection, opens no SSH session and counts no try
    /// in the first hour of that streak (a new fleet whose hub's install still runs does not spend its six tries), and then
    /// counts, as the Mac's (a PC that never gets a route comes to its six tries and its Retry); with the
    /// connection that the hub's install kept (under the hub's mark, read by a new object as after a restart), the install
    /// runs as root on the hub's server, and the mark moves to the server's name. The bug: a fleet whose owner has only a PC
    /// gets no central vault (proof B's first step); and an older connection of the hub's server's name (a reinstall at
    /// the same address, now as root at port 22) that the root jobs use six times before they stop.</summary>
    [TestMethod]
    public async Task A_kept_install_survives_a_restart_and_the_vaults_install_then_runs()
    {
        var hub = new FakeHub { HubUser = "fleet" };
        var remote = Servers(hub);
        var bare = NewStart(new Keys());
        // More rounds than the install has tries: with no connection to the hub's server yet (the first run keeps it only
        // when the hub's install, which runs on after the claim, ends), the install waits and counts no try.
        for (var look = 0; look < 7; look++)
            await bare.RunAsync(Context(hub, remote, hubUser: "fleet"), CancellationToken.None);
        Assert.AreEqual(0, remote.Calls.Count);
        Assert.IsNull(bare.InstallTries, "no connection yet: no try counts, so a new fleet keeps its six tries for its install");
        Assert.AreEqual(1, lines.Count(l => l == "the central vault's install waits for a connection to the hub's server: " + VaultPins.NoConnection("hub")),
                        "one line for the streak, not one at each round");
        // An hour on, a PC that never gets a route counts its tries, as the Mac's, so its six tries and their Retry come.
        hub.Clock += VaultRound.NoRouteGrace + 1;
        await bare.RunAsync(Context(hub, remote, hubUser: "fleet"), CancellationToken.None);
        Assert.AreEqual(VaultPins.NoConnection("hub"), bare.InstallTries?.Reason, "after the hour, the try counts");

        // An older install of the hub's server, kept under its name (another user and port), and then the hub's newest one.
        new KeptConnections(folder).Remember(new InstallTarget("100.64.0.2", "admin", 2222, BecomeRoot: true), "hub", HubUri);
        new KeptConnections(folder).Remember(new InstallTarget("100.64.0.2", "root", 22), KeptConnections.HubMark, HubUri);
        var restarted = new KeptConnections(folder);
        var round = NewStart(new Keys());
        await round.RunAsync(Context(hub, remote, kept: e => restarted.Of(e, HubUri), hubUser: "fleet"), CancellationToken.None);
        Assert.AreEqual(1, remote.Calls.Count, string.Join("\n", lines));
        Assert.AreEqual(("100.64.0.2", "root", 22), (remote.Calls[0].Target.Host, remote.Calls[0].Target.User, remote.Calls[0].Target.Port),
                        "the hub's newest install, not the older connection of its name");
        Assert.AreEqual(VaultKey, Pinned());
        Assert.IsNotNull(new KeptConnections(folder).Target("hub", HubUri), "the hub's mark moved to its server's name");
        Assert.IsNull(new KeptConnections(folder).Target(KeptConnections.HubMark, HubUri));
    }

    /// <summary>**A kept connection is never another hub's, never a broken file's, and a renamed server keeps its own**: the
    /// file keys each connection by the hub's address and the server's name; a file that does not parse gives none and is
    /// replaced; a server renamed in Tailscale (same address, new name) takes its connection, but not where two gone names
    /// had that address; the hub's own install binds only at the hub's address or the row's; Start again forgets each
    /// connection of its hub; and a file that does not read now keeps what it holds. It holds no secret: only a host, a
    /// user, a port and the host of the owner's port. Bugs: a connection of hub A used on hub B (whose server at that address
    /// is another), a garbage file read as a connection, a rename that loses the hub's root connection, the hub's word that
    /// gives the hub's install to another server, an old hub's connection that a new hub at that address uses, and a scan
    /// that holds the file at a join, after which the hub's install is lost for good with no word.</summary>
    [TestMethod]
    public void A_kept_connection_is_never_another_hubs_or_a_broken_files_and_a_renamed_server_keeps_its_own()
    {
        var other = new Uri("http://100.64.0.99:8765/");
        var kept = new KeptConnections(folder);
        kept.Remember(new InstallTarget("100.64.0.7", "admin", 2222, BecomeRoot: true) { PortGivenFor = "100.64.0.7" }, "app-1", HubUri);
        Assert.AreEqual(new InstallTarget("100.64.0.7", "admin", 2222, BecomeRoot: true) { PortGivenFor = "100.64.0.7" }, kept.Target("app-1", HubUri));
        Assert.IsNull(kept.Target("app-1", other), "another hub's entry is never used");
        var row = new ServerEntry("app-1", false, true, [], false, [], "linux", "100.64.0.7");
        Assert.IsNull(kept.Of(row, other));
        Assert.IsNull(kept.Of(row with { Name = "hub", Hub = true }, HubUri), "no hub's mark: no connection for the hub's row");
        var text = File.ReadAllText(kept.Path);
        using (var file = JsonDocument.Parse(text))
            CollectionAssert.AreEquivalent(new[] { "host", "user", "port", "port_given_for" },
                                           file.RootElement.EnumerateObject().Single().Value.EnumerateObject().Select(p => p.Name).ToList());

        kept.FollowRenames(HubUri, [row with { Name = "web-1" }]);
        Assert.IsNull(kept.Target("app-1", HubUri));
        Assert.IsNotNull(kept.Target("web-1", HubUri), "the renamed server keeps its connection");
        kept.Remember(new InstallTarget("100.64.0.7", "root"), "old-1", HubUri);
        kept.FollowRenames(HubUri, [row with { Name = "new-1" }]);
        Assert.IsNotNull(kept.Target("web-1", HubUri), "two gone names of one address: nothing moves");
        Assert.IsNull(kept.Target("new-1", HubUri));

        // The installer's own addresses (Installer.cs: it claims the hub at http://{Reached.Host}:{port}/, so the hub's
        // install is kept at the host of the hub's address): the hub's install at 100.64.0.2, and the manager's server,
        // which the first run joined and kept by its name, at 100.64.0.7.
        kept.Remember(new InstallTarget(HubUri.Host, "root"), KeptConnections.HubMark, HubUri);
        kept.Remember(new InstallTarget("100.64.0.7", "admin", 2222, BecomeRoot: true), "app-1", HubUri);
        // A fault of the hub that calls the manager's server its own, at its own address or with no address: the hub's
        // install binds to nothing there, and both connections stay as they were.
        var marked = new ServerEntry("app-1", true, true, [], false, [], "linux", "100.64.0.7");
        Assert.AreEqual("100.64.0.7", kept.Of(marked, HubUri)?.Host, "app-1 keeps its own connection");
        Assert.AreEqual("100.64.0.7", kept.Of(marked with { Address = null }, HubUri)?.Host, "also from a row with no address");
        Assert.AreEqual("100.64.0.7", kept.Of(marked with { Address = HubUri.Host }, HubUri)?.Host,
                        "also from a row at the install's own address: the install never takes another server's connection");
        Assert.AreEqual(HubUri.Host, kept.Target(KeptConnections.HubMark, HubUri)?.Host, "the hub's install stays the hub's");
        Assert.AreEqual(("admin", 2222), (kept.Target("app-1", HubUri)?.User, kept.Target("app-1", HubUri)?.Port));
        // The hub's own row at the install's address takes it, also in place of that server's older connection.
        kept.Remember(new InstallTarget(HubUri.Host, "admin", 2222, BecomeRoot: true), "hub", HubUri);
        var hubRow = new ServerEntry("hub", true, true, [], false, [], "linux", HubUri.Host);
        Assert.AreEqual(("root", 22), (kept.Of(hubRow, HubUri)?.User, kept.Of(hubRow, HubUri)?.Port));
        Assert.IsNull(kept.Target(KeptConnections.HubMark, HubUri), "the mark moved to the hub's row");
        // A row with no address takes the hub's install only where its name holds no connection.
        kept.Remember(new InstallTarget(HubUri.Host, "root"), KeptConnections.HubMark, HubUri);
        var fresh = new ServerEntry("hub-2", true, true, [], false, [], "linux", null);
        Assert.AreEqual(HubUri.Host, kept.Of(fresh, HubUri)?.Host);

        // Start again forgets each connection of its hub, the hub's mark too, and none of another hub.
        kept.Remember(new InstallTarget("100.64.0.2", "root"), KeptConnections.HubMark, HubUri);
        kept.Remember(new InstallTarget("100.64.0.7", "root"), "app-1", other);
        kept.Forget(HubUri);
        Assert.IsNull(kept.Target("web-1", HubUri));
        Assert.IsNull(kept.Target(KeptConnections.HubMark, HubUri));
        Assert.IsNull(kept.Target("hub", HubUri));
        Assert.IsNotNull(kept.Target("app-1", other), "another hub's connection stays");

        // A read that fails now (a scan that holds the file) writes nothing over the file, and says it once, with no path.
        var said = new List<string>();
        var fails = true;
        var held = new KeptConnections(folder, said.Add, path => fails ? throw new IOException("held: " + path) : File.ReadAllBytes(path));
        held.Remember(new InstallTarget("100.64.0.12", "root"), "app-2", HubUri);
        held.Remember(new InstallTarget("100.64.0.12", "root"), "app-2", HubUri);
        Assert.IsNull(held.Target("app-2", HubUri));
        fails = false;
        Assert.IsNotNull(held.Target("app-1", other), "the file kept what it held");
        Assert.IsNull(held.Target("app-2", HubUri), "nothing was written while the file did not read");
        Assert.AreEqual(1, said.Count, string.Join("\n", said));
        Assert.IsFalse(said[0].Contains(folder, StringComparison.OrdinalIgnoreCase), said[0]);

        File.WriteAllText(kept.Path, "{\"" + HubUri.AbsoluteUri + "|web-1\": [1, 2]");
        Assert.IsNull(new KeptConnections(folder).Target("web-1", HubUri), "a file that does not read gives no connection");
        new KeptConnections(folder).Remember(new InstallTarget("100.64.0.7", "root"), "web-2", HubUri);
        Assert.IsNotNull(new KeptConnections(folder).Target("web-2", HubUri), "a file that does not parse is replaced");
        File.WriteAllText(kept.Path, "{\"" + HubUri.AbsoluteUri + "|web-1\": {\"host\": \"100.64.0.7; rm -rf /\", \"user\": \"root\", \"port\": 22}}");
        Assert.IsNull(new KeptConnections(folder).Target("web-1", HubUri), "an entry that is no connection gives none");
    }
}
