using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core.Members;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests.Members;

/// <summary>The time of a test, which only the test moves.</summary>
internal sealed class TestClock
{
    public DateTimeOffset Now { get; private set; } = new(2026, 12, 1, 12, 0, 0, TimeSpan.Zero);

    public void Pass(double seconds) => Now += TimeSpan.FromSeconds(seconds);
}

/// <summary>The group <c>join2</c> and the rest of app/vectors/agent-sharing-vectors.json, read in place.</summary>
internal static class SharingVectors
{
    public static JsonElement All => Vectors.Read("agent-sharing-vectors.json");

    public static JsonElement Join2 => All.GetProperty("join2");

    public static byte[] Hex(JsonElement group, string key) => Convert.FromHexString(group.GetProperty(key).GetString()!);

    public static string Text(JsonElement group, string key) => group.GetProperty(key).GetString()!;

    /// <summary>The message of <c>join2</c>'s list by its name.</summary>
    public static JsonElement Message(JsonElement group, string name) =>
        group.GetProperty("messages").EnumerateArray().First(entry => entry.GetProperty("name").GetString() == name);
}

/// <summary>**A stand-in of the platform's mailbox and of one company's hub**, in memory, for a test of the whole join:
/// the mailbox's three calls by their paths (with no hold of a wait), and the hub's side of section 5 (an offer for each
/// hello, <c>accept</c>, <c>list</c>, the check's let-in, <c>leave</c>, a member's ops) as teams_links.py and
/// teams_person_links.py answer them. Each answer is sealed as the hub seals it. Example names only.</summary>
internal sealed class StandInHub : ISharedLinksMailboxTransport
{
    /// <summary>A code of the company: its letters, its box, and what its offer says.</summary>
    public sealed class Code(string letters, string box)
    {
        public string Letters { get; } = letters;
        public string Box { get; } = box;
        public string? Role { get; init; } = "Sales";
        public string? Person { get; init; }
        public SharedLinkPurpose Purpose { get; init; } = SharedLinkPurpose.Join;
        /// <summary>The company's name in this code's offer and lists, in place of the stand-in's.</summary>
        public string? CompanyName { get; init; }
        /// <summary>No offer for a hello (a hub that is off, or a code whose offers a party holds back).</summary>
        public bool Silent { get; set; }
    }

    /// <summary>One device's ask, and its link after the let-in.</summary>
    public sealed class Ask
    {
        public required Code Code { get; init; }
        public required byte[] DeviceKey { get; init; }
        public required byte[] Commit { get; init; }
        public required byte[] OfferBytes { get; init; }
        public required byte[] Ts { get; init; }
        public required byte[] K { get; init; }
        public required SharedLinkKeys Keys { get; init; }
        public byte[]? RD { get; set; }
        public string? Name { get; set; }
        public string State { get; set; } = "offered";
        /// <summary>The <c>check_left</c> of the first active <c>list</c>, or null for none.</summary>
        public long? CheckLeft { get; set; }
        /// <summary>The hub drops the answer of each <c>accept</c> (a lost answer).</summary>
        public bool DropAccept { get; set; }
        public List<SharedLinkMessage> Requests { get; } = [];
        public List<(long N, string Who, string Text)> Chat { get; } = [];
        /// <summary>The first answer of each request id.</summary>
        public Dictionary<string, SharedLinkJson> Answered { get; } = new(StringComparer.Ordinal);

        /// <summary>The number that the owner types, once the device's <c>r_d</c> came in <c>accept</c>.</summary>
        public string Number => SharedLinkJoinDigits.Number(Ts, K, RD!);

        /// <summary>The 4 digits that the owner says.</summary>
        public string Check => SharedLinkJoinDigits.Check(Ts, K, RD!);

        public IEnumerable<string> Ops => Requests.Select(request => request.Text("op")!);
    }

    private readonly object gate = new();
    private readonly Dictionary<string, List<MailboxMessage>> boxes = new(StringComparer.Ordinal);
    private readonly Dictionary<string, Code> codes = new(StringComparer.Ordinal);

    public string From { get; set; } = "Sam Rivera";
    public string? CompanyName { get; set; } = "Example Labs";
    /// <summary>The company's logo, a PNG head of 64 by 64 pixels.</summary>
    public byte[] Png { get; } = Png64();
    public string LogoValue => Convert.ToHexStringLower(SHA256.HashData(Png))[..16];
    public List<Ask> Asks { get; } = [];
    /// <summary>Each call of the mailbox, as <c>find lookup</c>, <c>put box</c> or <c>wait</c>.</summary>
    public List<string> Calls { get; } = [];
    /// <summary>An answer of <c>find</c> in place of the list's, by lookup (a hold, an error).</summary>
    public Dictionary<string, MailboxAnswer> FindAnswers { get; } = new(StringComparer.Ordinal);
    /// <summary>The answer of an op that the stand-in does not run itself, as a JSON object with no id, or null for none.</summary>
    public Func<Ask, SharedLinkMessage, string?> Other { get; set; } = (_, _) => null;
    /// <summary>A call's own answer by its path (a hold, a call that hangs until the app's end), in place of the
    /// stand-in's; null lets the stand-in answer.</summary>
    public Func<string, CancellationToken, Task<MailboxAnswer>?>? Gate { get; set; }

    public Code AddCode(string letters, string? role = "Sales", string? person = null, SharedLinkPurpose purpose = SharedLinkPurpose.Join,
                        string? company = null, string? box = null)
    {
        var code = new Code(letters, box ?? Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(16)))
        {
            Role = role, Person = person, Purpose = purpose, CompanyName = company,
        };
        lock (gate) codes[SharedLinkJoinValues.Lookup(letters)] = code;
        return code;
    }

    /// <summary>The store of a test on this stand-in, with its own folder.</summary>
    public SharedLinksStore Store(string folder, ISecretBox box, TestClock clock) =>
        new(folder, box, SharedLinksMailboxClient.Loopback(this, "http://127.0.0.1:1/"), () => clock.Now);

    // ---------------------------------------------------------------- the owner's acts

    /// <summary>The owner typed the number and let the device in: the next <c>list</c> answers <c>active</c>.</summary>
    public void LetIn(Ask ask, long? checkLeft = null)
    {
        ask.State = "active";
        ask.CheckLeft = checkLeft;
    }

    /// <summary>An end that comes with <c>k_end</c>: <c>refused</c>, <c>again</c> or <c>ended</c>.</summary>
    public void End(Ask ask, string state)
    {
        ask.State = state;
        Put(ask.Keys.BoxDown, SharedLinkWire.Seal(ask.Keys.End, SharedLinkJson.Object([("state", SharedLinkJson.Text(state))]).Written), false);
    }

    /// <summary>An agent writes in the member's chat: a row, and its <c>news</c>.</summary>
    public void Write(Ask ask, string agent, string text)
    {
        var n = ask.Chat.Count + 1;
        ask.Chat.Add((n, "agent", text));
        Down(ask, SharedLinkJson.Object([("ev", SharedLinkJson.Text("news")), ("agent", SharedLinkJson.Text(agent)), ("n", SharedLinkJson.Number(n))]));
    }

    /// <summary>An event of the person's devices, down the link.</summary>
    public void Event(Ask ask, params (string Key, SharedLinkJson Value)[] fields) => Down(ask, SharedLinkJson.Object(fields));

    // ---------------------------------------------------------------- the mailbox

    public Task<MailboxAnswer> PostAsync(Uri address, byte[] body, int most, TimeSpan time, CancellationToken cancel)
    {
        if (Gate?.Invoke(address.AbsolutePath, cancel) is { } gated) return gated;
        var request = SharedLinkMessage.Parse(body)!;
        lock (gate)
        {
            switch (address.AbsolutePath)
            {
                case "/api/link/find":
                    var lookup = request.Text("lookup")!;
                    Calls.Add("find " + lookup);
                    if (FindAnswers.TryGetValue(lookup, out var held)) return Task.FromResult(held);
                    return Task.FromResult(codes.TryGetValue(lookup, out var code)
                        ? Json(200, SharedLinkJson.Object([("box", SharedLinkJson.Text(code.Box))]))
                        : Json(404, SharedLinkJson.Object([("error", SharedLinkJson.Text("unknown"))])));
                case "/api/link/put":
                    var box = request.Text("box")!;
                    Calls.Add("put " + box);
                    var n = Put(box, SharedLinkWire.Unbase64(request.Text("data")!)!, false);
                    Heard(box, boxes[box][^1].Data);
                    return Task.FromResult(Json(200, SharedLinkJson.Object([("start", SharedLinkJson.Text("s1")), ("n", SharedLinkJson.Number(n))])));
                default:
                    Calls.Add("wait");
                    var named = request.Object("boxes")!;
                    var messages = new List<SharedLinkJson>();
                    foreach (var (name, kept) in boxes)
                        foreach (var message in kept.Where(message => named.Whole(name) is { } after && message.N > after))
                            messages.Add(SharedLinkJson.Object([("box", SharedLinkJson.Text(name)), ("n", SharedLinkJson.Number(message.N)),
                                                                ("data", SharedLinkJson.Text(Convert.ToBase64String(message.Data))), ("own", SharedLinkJson.Flag(message.Own))]));
                    return Task.FromResult(Json(200, SharedLinkJson.Object([("start", SharedLinkJson.Text("s1")), ("messages", SharedLinkJson.List(messages))])));
            }
        }
    }

    private static MailboxAnswer Json(int status, SharedLinkJson body) => new(status, null, Encoding.UTF8.GetBytes(body.Written));

    private long Put(string box, byte[] data, bool own)
    {
        lock (gate)
        {
            if (!boxes.TryGetValue(box, out var kept)) boxes[box] = kept = [];
            var n = kept.Count + 1;
            kept.Add(new MailboxMessage(box, n, data, own));
            return n;
        }
    }

    // ---------------------------------------------------------------- the hub

    private void Heard(string box, byte[] data)
    {
        var ofBox = codes.Values.Where(one => one.Box == box).ToList();
        foreach (var code in ofBox) // the hub of each code of the box opens the hello that its key opens
            if (SharedLinkWire.Open(SharedLinkJoinValues.CodeKey(code.Letters), data) is { } hello && hello.Text("t") == "hello" && !code.Silent)
                Offer(code, SharedLinkWire.Unb64u(hello.Text("key")!)!, SharedLinkWire.Unb64u(hello.Text("commit")!)!);
        if (ofBox.Count > 0) return;
        if (Asks.FirstOrDefault(one => one.Keys.BoxUp == box) is not { } ask || SharedLinkWire.Open(ask.Keys.Up, data) is not { } request) return;
        ask.Requests.Add(request);
        // a repeat of a request gets the first answer of its id again, and acts no second time (spec 3.5)
        if (ask.Answered.TryGetValue(request.Text("id")!, out var first))
        {
            Down(ask, first);
            return;
        }
        if (Answer(ask, request) is { } answer)
        {
            ask.Answered[request.Text("id")!] = answer;
            Down(ask, answer);
        }
    }

    /// <summary>The hub's answer of one request, or null for none.</summary>
    private SharedLinkJson? Answer(Ask ask, SharedLinkMessage request)
    {
        var id = SharedLinkJson.Text(request.Text("id")!);
        switch (request.Text("op"))
        {
            case "list" when ask.State == "active":
                List<(string, SharedLinkJson)> fields = [("id", id), ("state", SharedLinkJson.Text("active")), ("db", SharedLinkJson.Text("g1")),
                    ("agents", SharedLinkJson.List([SharedLinkJson.Object([("agent", SharedLinkJson.Text("atlas")), ("name", SharedLinkJson.Text("Atlas")),
                        ("role", SharedLinkJson.Text("Customer Support")), ("newest", SharedLinkJson.Number(ask.Chat.Count))])])),
                    ("count", SharedLinkJson.Number(ask.Chat.Count(row => row.Who == "you"))), Company(ask.Code)];
                if (ask.CheckLeft is { } left) fields.Add(("check_left", SharedLinkJson.Number(left)));
                return SharedLinkJson.Object(fields);
            case "list":
                return SharedLinkJson.Object([("id", id), ("state", SharedLinkJson.Text("waiting")), Company(ask.Code)]);
            case "accept":
                ask.RD = SharedLinkWire.Unb64u(request.Text("value")!);
                ask.Name = request.Text("name");
                ask.State = "waiting";
                return ask.DropAccept ? null : SharedLinkJson.Object([("id", id), ("ok", SharedLinkJson.Flag(true)), ("state", SharedLinkJson.Text("waiting"))]);
            case "leave":
                ask.State = "ended";
                return SharedLinkJson.Object([("id", id), ("ok", SharedLinkJson.Flag(true)), ("state", SharedLinkJson.Text("ended"))]);
            case "logo":
                return SharedLinkJson.Object([("id", id), ("ok", SharedLinkJson.Flag(true)), ("png", SharedLinkJson.Text(Convert.ToBase64String(Png)))]);
            case "work":
                return SharedLinkJson.Object([("id", id), ("ok", SharedLinkJson.Flag(true)), ("jobs", SharedLinkJson.List([]))]);
            case "send":
                ask.Chat.Add((ask.Chat.Count + 1, "you", request.Text("text")!));
                return SharedLinkJson.Object([("id", id), ("ok", SharedLinkJson.Flag(true)), ("n", SharedLinkJson.Number(ask.Chat.Count))]);
            case "read":
                var after = request.Whole("after") ?? 0;
                var rows = ask.Chat.Where(row => row.N > after).Select(row => SharedLinkJson.Object([("n", SharedLinkJson.Number(row.N)),
                    ("who", SharedLinkJson.Text(row.Who)), ("text", SharedLinkJson.Text(row.Text)), ("at", SharedLinkJson.Number(1_764_590_400))]));
                return SharedLinkJson.Object([("id", id), ("ok", SharedLinkJson.Flag(true)), ("messages", SharedLinkJson.List(rows))]);
            default:
                return Other(ask, request) is { } other ? SharedLinkJson.Object([("id", id), .. JsonFields(other)]) : null;
        }
    }

    private (string, SharedLinkJson) Company(Code code) =>
        ("company", SharedLinkJson.Object([("name", (code.CompanyName ?? CompanyName) is { } name ? SharedLinkJson.Text(name) : SharedLinkJson.Null),
                                           ("logo", SharedLinkJson.Text(LogoValue)), ("logo128", SharedLinkJson.Null)]));

    /// <summary>The offer of section 5 for a hello, as teams_links.py writes it, put with the code's put secret (own).</summary>
    private void Offer(Code code, byte[] deviceKey, byte[] commit)
    {
        if (Asks.FirstOrDefault(one => one.Code == code && one.DeviceKey.AsSpan().SequenceEqual(deviceKey) && one.Commit.AsSpan().SequenceEqual(commit)) is { } kept)
        {
            Put(code.Box, SharedLinkWire.Seal(SharedLinkJoinValues.CodeKey(code.Letters), Encoding.UTF8.GetString(kept.OfferBytes)), true);
            return;
        }
        var hubPrivate = RandomNumberGenerator.GetBytes(32);
        var hubKey = SharedLinkWire.PublicKey(hubPrivate)!;
        var value = RandomNumberGenerator.GetBytes(32);
        var json = SharedLinkJson.Object([
            ("t", SharedLinkJson.Text("offer")), ("to", SharedLinkJson.Text(SharedLinkWire.B64u(deviceKey))), ("commit", SharedLinkJson.Text(SharedLinkWire.B64u(commit))),
            ("key", SharedLinkJson.Text(SharedLinkWire.B64u(hubKey))), ("value", SharedLinkJson.Text(SharedLinkWire.B64u(value))),
            ("for", SharedLinkJson.Text(code.Purpose == SharedLinkPurpose.Device ? "device" : "join")), ("from", SharedLinkJson.Text(From)),
            Company(code), ("role", code.Role is null ? SharedLinkJson.Null : SharedLinkJson.Text(code.Role)),
            ("person", code.Person is null ? SharedLinkJson.Null : SharedLinkJson.Text(code.Person)),
            ("agents", SharedLinkJson.List([SharedLinkJson.Object([("name", SharedLinkJson.Text("Atlas")), ("role", SharedLinkJson.Text("Customer Support")),
                                                                   ("label", SharedLinkJson.Text("Atlas (Customer Support)"))])])),
            ("fleet", SharedLinkJson.Text("0123456789abcdef")), ("signin", SharedLinkJson.Null), ("digits", SharedLinkJson.Number(10))]).Written;
        var bytes = Encoding.UTF8.GetBytes(json);
        var ts = SharedLinkJoinValues.Ts(SharedLinkJoinValues.Cs(code.Letters), deviceKey, commit, hubKey, value, SharedLinkJoinValues.OfferHash(bytes));
        var k = SharedLinkWire.LinkKey(ts, ts, SharedLinkWire.Shared(hubPrivate, deviceKey)!, deviceKey);
        Asks.Add(new Ask { Code = code, DeviceKey = deviceKey, Commit = commit, OfferBytes = bytes, Ts = ts, K = k, Keys = SharedLinkWire.LinkKeys(ts, k) });
        Put(code.Box, SharedLinkWire.Seal(SharedLinkJoinValues.CodeKey(code.Letters), json), true);
    }

    private void Down(Ask ask, SharedLinkJson message) => Put(ask.Keys.BoxDown, SharedLinkWire.Seal(ask.Keys.Down, message.Written), false);

    /// <summary>The fields of a JSON object, in their order, as values of the wire's writer.</summary>
    internal static IEnumerable<(string, SharedLinkJson)> JsonFields(string json)
    {
        using var document = JsonDocument.Parse(json);
        return document.RootElement.EnumerateObject().Select(field => (field.Name, Rewrite(field.Value))).ToList();
    }

    /// <summary>A JSON value written again by the wire's writer, in its own order.</summary>
    internal static SharedLinkJson Rewrite(JsonElement value) => value.ValueKind switch
    {
        JsonValueKind.Object => SharedLinkJson.Object(value.EnumerateObject().Select(field => (field.Name, Rewrite(field.Value))).ToList()),
        JsonValueKind.Array => SharedLinkJson.List(value.EnumerateArray().Select(Rewrite).ToList()),
        JsonValueKind.String => SharedLinkJson.Text(value.GetString()!),
        JsonValueKind.Number => SharedLinkJson.Number(value.GetInt64()),
        JsonValueKind.True => SharedLinkJson.Flag(true),
        JsonValueKind.False => SharedLinkJson.Flag(false),
        _ => SharedLinkJson.Null,
    };

    /// <summary>The head of a PNG of 64 by 64 pixels, which the logo's check reads (nothing decodes it).</summary>
    internal static byte[] Png64()
    {
        byte[] png = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, (byte)'I', (byte)'H', (byte)'D', (byte)'R', 0, 0, 0, 64, 0, 0, 0, 64,
                      8, 6, 0, 0, 0, 0, 0, 0, 0];
        return png;
    }
}

/// <summary>The steps of a store's client, with the test's clock.</summary>
internal static class Pump
{
    /// <summary><paramref name="times"/> passes of the client, each one second after the one before, each with its calls
    /// ended.</summary>
    public static async Task Run(SharedLinksStore store, TestClock clock, int times = 1, double gap = 1)
    {
        for (var i = 0; i < times; i++)
        {
            store.Step(clock.Now);
            await store.SettleAsync();
            clock.Pass(gap);
        }
        store.Step(clock.Now);
        await store.SettleAsync();
    }

    /// <summary>Passes until <paramref name="done"/> holds, at most <paramref name="most"/> of them.</summary>
    public static async Task Until(SharedLinksStore store, TestClock clock, Func<bool> done, int most = 60)
    {
        for (var i = 0; i < most && !done(); i++) await Run(store, clock);
        Assert.IsTrue(done(), "the store did not get there");
    }
}

/// <summary>A secret box that refuses the reads or the writes of the names that a test gives, as a locked or full store
/// does.</summary>
internal sealed class RefusingBox : ISecretBox
{
    private readonly MemorySecretBox inner = new();

    public Func<string, bool> RefuseRead { get; set; } = _ => false;
    public Func<string, bool> RefuseWrite { get; set; } = _ => false;

    public byte[]? Read(string name) => RefuseRead(name) ? throw new IOException("the box refused the read") : inner.Read(name);

    public void Write(string name, byte[] value)
    {
        if (RefuseWrite(name)) throw new IOException("the box refused the write");
        inner.Write(name, value);
    }

    public void Remove(string name) => inner.Remove(name);
}

/// <summary>A folder of a test, taken away at its end.</summary>
internal sealed class TestFolder : IDisposable
{
    public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "fz-members-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        if (Directory.Exists(Path)) Directory.Delete(Path, recursive: true);
    }
}
