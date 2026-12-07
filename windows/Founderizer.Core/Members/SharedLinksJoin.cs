using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Founderizer.Core.Members;

/// <summary>**The values of a join with a code** (a-join-wire.md section 3, and section 5's three messages of the code's
/// box; the Mac's <c>SharedLinkJoinValues</c>): the code's own values, the device's <c>commit</c>, its <c>hello</c>, and its
/// reading of the hub's <c>offer</c> or <c>full</c>; after the take, <c>ts</c> and <c>K</c>. The vectors' group
/// <c>join2</c> pins each of them.</summary>
public static class SharedLinkJoinValues
{
    /// <summary>The kinds of a device in <c>hello</c>.</summary>
    public static readonly IReadOnlySet<string> Kinds = new HashSet<string>(["mac", "iphone", "pc", "android"], StringComparer.Ordinal);

    /// <summary><c>cs = SHA-256(T2 ‖ "code" ‖ code)</c>, of the code's 8 upper-case ASCII letters.</summary>
    public static byte[] Cs(string code) => SHA256.HashData(Join("code", Encoding.ASCII.GetBytes(code)));

    /// <summary><c>lookup</c>: the 16 bytes of <c>HKDF(salt=cs, ikm=code, info=T2 ‖ "lookup")</c> in lower-case hex: the
    /// platform finds the code's box by it, and the device keeps the state of the code by it.</summary>
    public static string Lookup(string code) => SharedLinkWire.Hex(SharedLinkWire.Hkdf(Cs(code), Encoding.ASCII.GetBytes(code), Join("lookup"), 16));

    /// <summary><c>k_code</c>: <c>HKDF(salt=cs, ikm=code, info=T2 ‖ "code key", 32)</c>, which seals the messages of the
    /// code's box. It hides nothing from a holder of the code; it keeps one form for each message.</summary>
    public static byte[] CodeKey(string code) => SharedLinkWire.Hkdf(Cs(code), Encoding.ASCII.GetBytes(code), Join("code key"), 32);

    /// <summary><c>commit = SHA-256(T2 ‖ "commit" ‖ device_key ‖ r_d)</c>: the device shows <c>r_d</c> only in
    /// <c>accept</c>, after it took its one offer.</summary>
    public static byte[] Commit(byte[] deviceKey, byte[] rD) => SHA256.HashData(Join("commit", deviceKey, rD));

    /// <summary>The <c>hello</c> of a device: its key, its <c>commit</c> and its kind (no name).</summary>
    public static string HelloJson(byte[] deviceKey, byte[] commit, string kind) =>
        SharedLinkJson.Object([("t", SharedLinkJson.Text("hello")), ("key", SharedLinkJson.Text(SharedLinkWire.B64u(deviceKey))),
                               ("commit", SharedLinkJson.Text(SharedLinkWire.B64u(commit))), ("kind", SharedLinkJson.Text(kind))]).Written;

    /// <summary>The <c>hello</c> as it goes into the code's box: sealed with <c>k_code</c>, with a new nonce each time.</summary>
    public static byte[] Hello(string code, byte[] deviceKey, byte[] commit, string kind) =>
        SharedLinkWire.Seal(CodeKey(code), HelloJson(deviceKey, commit, kind));

    /// <summary><c>oh</c>: the SHA-256 of the offer's plain bytes as they opened, with the pad's spaces taken off their end.</summary>
    public static byte[] OfferHash(byte[] bytes)
    {
        var end = bytes.Length;
        while (end > 0 && bytes[end - 1] == 0x20) end--;
        return SHA256.HashData(bytes.AsSpan(0, end));
    }

    /// <summary><c>ts = SHA-256(T2 ‖ "ask" ‖ cs ‖ device_key ‖ commit ‖ hub_key ‖ r_h ‖ oh)</c>: the salt of each later key
    /// of the link.</summary>
    public static byte[] Ts(byte[] cs, byte[] deviceKey, byte[] commit, byte[] hubKey, byte[] value, byte[] offerHash) =>
        SHA256.HashData(Join("ask", cs, deviceKey, commit, hubKey, value, offerHash));

    /// <summary><c>K = link_key(secret=ts, inv=ts, dh, device_key)</c>, with <c>dh</c> the X25519 of the device's private
    /// key and the hub's key of this ask; null for a key that gives no <c>dh</c> (a key of small order).</summary>
    public static byte[]? LinkKey(byte[] ts, byte[] devicePrivate, byte[] deviceKey, byte[] hubKey)
    {
        if (SharedLinkWire.Shared(devicePrivate, hubKey) is not { } dh) return null;
        try
        {
            return SharedLinkWire.LinkKey(ts, ts, dh, deviceKey);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(dh);
        }
    }

    /// <summary>**What the device reads in the code's box** (section 5, step 2): a message that has <c>own</c> (the hub's
    /// put, with the code's put secret), that <c>k_code</c> opens, and that names this device's key in <c>to</c>. An offer
    /// must also keep each rule of <see cref="SharedLinkOffer.Parse"/>; a <c>full</c> says <c>busy</c> or <c>ended</c>.
    /// Each other message is nothing (null).</summary>
    public static SharedLinkCodeRead? Read(byte[] data, bool own, byte[] codeKey, byte[] deviceKey, byte[] commit)
    {
        if (!own || SharedLinkWire.OpenBytes(codeKey, data) is not { } plain) return null;
        try
        {
            if (SharedLinkMessage.Parse(plain) is not { } message) return null;
            switch (message.Text("t"))
            {
                case "offer":
                    return SharedLinkOffer.Parse(plain, deviceKey, commit) is { } offer ? new SharedLinkCodeRead.Offered(offer) : null;
                case "full" when message.Text("to") == SharedLinkWire.B64u(deviceKey):
                    return message.Text("why") switch
                    {
                        "busy" => new SharedLinkCodeRead.Full(true),
                        "ended" => new SharedLinkCodeRead.Full(false),
                        _ => null,
                    };
                default:
                    return null;
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plain); // the offer keeps its own copy of its bytes
        }
    }

    private static byte[] Join(string word, params byte[][] after)
    {
        var bytes = new List<byte>(SharedLinkJoinDigits.Label.ToArray());
        bytes.AddRange(Encoding.ASCII.GetBytes(word));
        foreach (var part in after) bytes.AddRange(part);
        return [.. bytes];
    }
}

/// <summary>What the device read in the code's box: the hub's offer, or a <c>full</c> (<c>busy</c>, or <c>ended</c>).</summary>
public abstract record SharedLinkCodeRead
{
    public sealed record Offered(SharedLinkOffer Offer) : SharedLinkCodeRead;

    public sealed record Full(bool Busy) : SharedLinkCodeRead;
}

/// <summary>Which line of the code page an end of a code shows (a-join-wire.md section 10's table).</summary>
public enum SharedLinkCodeLineKind
{
    /// <summary>"This code does not work now. Check it, or ask for a new one."</summary>
    NotNow,
    /// <summary>"<c>from</c> did not let this PC in.": the pair stays, and a press sends nothing for 8 days.</summary>
    Refused,
    /// <summary>"Ask again. Tell the person who invited you the new number.": three wrong numbers.</summary>
    Again,
}

/// <summary>The line of the code page after an end of a code: which sentence, and the owner's name for
/// <see cref="SharedLinkCodeLineKind.Refused"/>. Never its words, which <see cref="SharedLinkWords"/> has.</summary>
public sealed record SharedLinkCodeLine(SharedLinkCodeLineKind Kind, string? From = null)
{
    public static readonly SharedLinkCodeLine NotNow = new(SharedLinkCodeLineKind.NotNow);
    public static readonly SharedLinkCodeLine Again = new(SharedLinkCodeLineKind.Again);
}

/// <summary>Where a code stands, for its pages.</summary>
public enum SharedLinkCodeStage
{
    /// <summary><c>find</c> and the <c>hello</c>s go, or wait for their time: the code page waits, with no line.</summary>
    Finding,
    /// <summary>The device took an offer, and the store holds its link: the link's phase says which page shows.</summary>
    Link,
    /// <summary>The code page's orange line, with the code in its field.</summary>
    Line,
    /// <summary>The try ended with no line of the code page; the next press starts again.</summary>
    Ended,
}

/// <summary>Where a code stands: its stage, its link, and its line.</summary>
public sealed record SharedLinkCodeState(SharedLinkCodeStage Stage, Guid? Link = null, SharedLinkCodeLine? Line = null);

/// <summary>**One try of a code, by its link** (the Mac's <c>SharedLinkJoinRecords.Try</c>): "Join pressed" with the value
/// and the name of <c>accept</c>, so that a start with no answer sends <c>accept</c> again with the same two; the cause of
/// an end that the device decided itself after <c>accept</c>; and whether its code waits to show once on the code page.
/// Its text names neither the value (<c>r_d</c>) nor the code.</summary>
internal sealed class SharedLinkJoinTry(Guid link)
{
    public Guid Link { get; set; } = link;
    public bool Pressed { get; set; }
    /// <summary><c>accept</c>'s <c>value</c>: the b64u of <c>r_d</c>.</summary>
    public string? Value { get; set; }
    public string? Name { get; set; }
    public SharedLinkCause? Cause { get; set; }
    /// <summary>The link ended on this device while its code waits for the code page.</summary>
    public bool Gone { get; set; }
    /// <summary>The code page has not shown the code since the try ended (true until an end by a wrong value or the show).</summary>
    public bool CodeKept { get; set; } = true;

    /// <summary>The code page waits to show this try's code once, after an end by time.</summary>
    public bool Waits => Cause == SharedLinkCause.Time && CodeKept;

    public void Unpress()
    {
        Pressed = false;
        Value = null;
        Name = null;
    }

    public override string ToString() =>
        $"SharedLinkJoinTry(link: {Link:D}, pressed: {Pressed}, value: {(Value is null ? "none" : "kept")}, cause: {Cause?.ToString() ?? "none"}, gone: {Gone})";
}

/// <summary>The step of a code's state.</summary>
internal enum SharedLinkJoinStep
{
    /// <summary><c>find</c> and the <c>hello</c>s go: no offer yet.</summary>
    Finding,
    /// <summary>The device took an offer for its pair: <see cref="SharedLinkJoinCode.Link"/> is the store's link of it.</summary>
    Linked,
    /// <summary>The try ended; the next press starts a new one, but after refused and after the third number.</summary>
    Ended,
}

/// <summary>**The state of one code on this device, by its lookup** (a-join-wire.md section 10): kept whole in the secret
/// box's item <c>member-join/&lt;lookup&gt;</c>, from the first press on, until 8 days after the first <c>find</c> that
/// found the code once no link of it runs. Its text names no <c>d</c>, no <c>r_d</c>, no offer and no code.</summary>
internal sealed class SharedLinkJoinCode(string lookup, string code)
{
    public string Lookup { get; } = lookup;
    public string Code { get; } = code;
    public SharedLinkJoinStep Step { get; set; }
    /// <summary>The device's X25519 private key <c>d</c> and its <c>r_d</c>: one pair takes one offer at most.</summary>
    public byte[]? D { get; set; }
    public byte[]? RD { get; set; }
    /// <summary>The code's box, as <c>find</c> gave it last.</summary>
    public string? Box { get; set; }
    /// <summary>The offer's bytes as they opened, once the device took it: no second offer for this pair.</summary>
    public byte[]? Offer { get; set; }
    public Guid? Link { get; set; }
    /// <summary>The first <c>find</c> of this lookup that FOUND the code (a box, never a <c>404</c>): the count of numbers
    /// and a refused state with its pair live 8 days from it, and no less (D183, B9 10.31).</summary>
    public DateTimeOffset? FirstFind { get; set; }
    /// <summary>The first <c>find</c> of this try (a press): a try with no offer ends 23 hours after it.</summary>
    public DateTimeOffset TryFind { get; set; }
    /// <summary>When the try ended: a state that no <c>find</c> found keeps its line 23 hours from then.</summary>
    public DateTimeOffset? EndedAt { get; set; }
    /// <summary>The links of this lookup whose number the device showed (the hub answered their <c>accept</c>).</summary>
    public List<Guid> Numbered { get; set; } = [];
    public int Hellos { get; set; }
    public DateTimeOffset? LastHello { get; set; }
    /// <summary>No <c>find</c> before this time (a Retry-After, or a <c>find</c> with no answer).</summary>
    public DateTimeOffset? FindAfter { get; set; }
    /// <summary>A Retry-After of more than 60 seconds: the code page shows the line of a code that does not work now.</summary>
    public bool HeldLong { get; set; }
    public SharedLinkCodeLine? Line { get; set; }
    public List<SharedLinkJoinTry> Tries { get; set; } = [];

    /// <summary>The end of a state that ended: 8 days after the first <c>find</c> that found the code; a state that no
    /// <c>find</c> found (a <c>404</c>, or no answer for 23 hours) holds no count and no pair, and goes 23 hours after its
    /// end, so its line stays on the code page, and a press starts a new try.</summary>
    public DateTimeOffset KeptUntil => FirstFind is { } first ? first + SharedLinkJoins.CountLife : (EndedAt ?? TryFind) + SharedLinkJoins.TryLife;

    public bool Refused => Line?.Kind == SharedLinkCodeLineKind.Refused;

    /// <summary>The time of this try's next <c>hello</c>: at once for the first, then after its gap.</summary>
    public DateTimeOffset HelloAt =>
        LastHello is { } last && Hellos > 0 ? last + SharedLinkJoins.HelloGaps[Math.Min(Hellos, SharedLinkJoins.HellosMost) - 1] : DateTimeOffset.MinValue;

    /// <summary>The try ends: its line, and its pair goes (a new press makes a new one), but after refused. After the
    /// third number, the line of three wrong numbers is the line of a code that does not work now.</summary>
    public void End(SharedLinkCodeLine? line, DateTimeOffset now, bool keepPair = false)
    {
        Step = SharedLinkJoinStep.Ended;
        EndedAt = now;
        Line = line?.Kind == SharedLinkCodeLineKind.Again && Numbered.Count >= SharedLinkJoins.NumbersMost ? SharedLinkCodeLine.NotNow : line;
        if (!keepPair) DropPair();
    }

    /// <summary>The pair and the offer go, their bytes zeroed: no other place holds these arrays.</summary>
    public void DropPair()
    {
        foreach (var bytes in new[] { D, RD, Offer }) if (bytes is not null) CryptographicOperations.ZeroMemory(bytes);
        D = null;
        RD = null;
        Offer = null;
    }

    /// <summary>The store took the link away whole: the try ends with no line. A refused try keeps its end and its pair.</summary>
    public void LinkGone(DateTimeOffset now)
    {
        if (Step == SharedLinkJoinStep.Linked) End(null, now);
    }

    /// <summary>A new try at a press: a new pair, no box until its <c>find</c>, and the pace and the 23 hours from now on
    /// (from <paramref name="tryFind"/> for the try that a start of the app renews). A hold of <c>find</c> that passed
    /// shows no line any more.</summary>
    public void NewTry(byte[] d, byte[] rD, DateTimeOffset now, DateTimeOffset? tryFind = null)
    {
        DropPair();
        Step = SharedLinkJoinStep.Finding;
        D = d;
        RD = rD;
        Link = null;
        Box = null;
        TryFind = tryFind ?? now;
        EndedAt = null;
        Hellos = 0;
        LastHello = null;
        Line = null;
        if (FindAfter is not { } after || after <= now)
        {
            FindAfter = null;
            HeldLong = false;
        }
    }

    /// <summary>A hold of the next <c>find</c> until <paramref name="until"/>, with the line of a code that does not work
    /// now for a long one. A shorter hold changes nothing: the longer one stands, with its line.</summary>
    public void Hold(DateTimeOffset until, bool held)
    {
        if (FindAfter is { } was && was > until) return;
        FindAfter = until;
        HeldLong = held;
    }

    public override string ToString() =>
        $"SharedLinkJoinCode(lookup: {Lookup}, step: {Step}, pair: {(D is null ? "none" : "kept")}, offer: {(Offer is null ? "none" : "kept")}, " +
        $"link: {Link?.ToString("D") ?? "none"}, numbers: {Numbered.Count}, hellos: {Hellos}, line: {Line?.Kind.ToString() ?? "none"})";
}

/// <summary>What the store holds of a link, for the join half: nothing, a link whose secret cannot be read now, or the
/// link (a copy).</summary>
internal readonly record struct SharedLinkHeld(SharedLinkHeldKind Kind, SharedLink? Link = null);

/// <summary>The kinds of <see cref="SharedLinkHeld"/>.</summary>
internal enum SharedLinkHeldKind
{
    Missing,
    Unread,
    Link,
}

/// <summary>**The store's calls that the join half makes** (<see cref="SharedLinksStore"/> has them). Each is called with
/// no lock of the join half held.</summary>
internal interface ISharedLinkJoinHost
{
    SharedLinkHeld Held(Guid id);
    Guid? Adopt(SharedLinkJoin join, DateTimeOffset now, Guid id);
    string? AskWaiting(Guid id, IReadOnlyList<(string Key, SharedLinkJson Value)> fields, DateTimeOffset now);
    SharedLinkCheck? Confirm(Guid id, string typed, DateTimeOffset now);
    void Leave(Guid id, DateTimeOffset now);
    void Remove(Guid id);
    void WakeUp();
}

/// <summary>The answer of one <c>find</c>: the box, null for a <c>404</c>, or the call's failure.</summary>
internal readonly record struct SharedLinkFound(string? Box, SharedLinksMailboxFailure? Failure = null);

/// <summary>**The join half** (a-join-wire.md sections 5, 10 and 10b; the Mac's <c>SharedLinkJoinCalls</c> and
/// <c>SharedLinkJoinRecords</c>): for each code that the person typed, <c>find</c>, the six <c>hello</c>s in the code's
/// box, and the take of the first offer for this device's pair; then the store adopts the link, and its engine is the one
/// writer and reader of the ask's own boxes (10b, point 1). The store's client makes the calls at their times; nothing
/// here calls the network.
///
/// **What is kept, by lookup, in the secret box** (<c>member-join/&lt;lookup&gt;</c>, and the list of lookups in
/// <c>member-join/lookups</c>): the pair <c>d</c> and <c>r_d</c>, the code, its box, the offer's bytes, the step, the
/// time of the first <c>find</c> that found the code and of the try's, the count of numbers, the pace, a find's hold,
/// the line of the code page, and the tries ("Join pressed" with <c>accept</c>'s value and name; the cause of an end).
/// No file on disk holds any of them.
///
/// **D183**: after <c>refused</c> the state keeps its pair and its line through a start of the app and the removal of
/// the link's row, and a press sends nothing (no <c>find</c>, no <c>hello</c>, no new pair); the refused state and the
/// count of at most 3 numbers end 8 days after the first <c>find</c> that FOUND the code, never from a <c>404</c>.</summary>
public sealed class SharedLinkJoins
{
    /// <summary>Gaps after each <c>hello</c> before the next one: the six go at 0, 5, 15, 35, 75 and 135 seconds, and the
    /// try ends 60 seconds after the sixth with no offer.</summary>
    public static readonly IReadOnlyList<TimeSpan> HelloGaps =
        [TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(20), TimeSpan.FromSeconds(40), TimeSpan.FromSeconds(60), TimeSpan.FromSeconds(60)];
    public const int HellosMost = 6;
    /// <summary>A try with no offer ends this long after its first <c>find</c>.</summary>
    public static readonly TimeSpan TryLife = TimeSpan.FromHours(23);
    /// <summary>The refused state and the count of numbers live this long after the first <c>find</c> that found the code.</summary>
    public static readonly TimeSpan CountLife = TimeSpan.FromDays(8);
    /// <summary>Numbers that the device shows for one code at most.</summary>
    public const int NumbersMost = 3;
    /// <summary>A Retry-After of <c>find</c> up to this many seconds is a wait; a longer one shows the line of a code that
    /// does not work now while it lasts.</summary>
    public const int FindWaitMost = 60;
    /// <summary>Codes that the box keeps at most: a new one takes the place of the oldest that ended.</summary>
    internal const int CodesMost = 32;
    /// <summary>Between two adopts of a kept offer whose link the store does not hold.</summary>
    internal static readonly TimeSpan AdoptEvery = TimeSpan.FromSeconds(60);
    /// <summary>The name of the box's item that lists the lookups.</summary>
    internal const string IndexName = "member-join/lookups";

    private readonly ISecretBox box;
    private readonly ISharedLinkJoinHost host;
    private readonly string kind;
    private readonly Func<byte[]> newKey;
    private readonly object gate = new();
    // the book: the kept states, read at the first use; null while the box could not give them
    private Dictionary<string, SharedLinkJoinCode>? codes;
    private readonly HashSet<string> unreadable = new(StringComparer.Ordinal);
    private readonly Dictionary<string, byte[]> written = new(StringComparer.Ordinal);
    private HashSet<string> writtenIndex = new(StringComparer.Ordinal);
    // the states whose item the box may hold in another form than `written` (a write of a change that did not all go)
    private readonly HashSet<string> dirty = new(StringComparer.Ordinal);
    // in memory only, each read and written under the lock: the start of this run, the calls in flight and their faults
    private bool started;
    private readonly HashSet<string> finding = new(StringComparer.Ordinal), found = new(StringComparer.Ordinal);
    private readonly Dictionary<string, int> failures = new(StringComparer.Ordinal);
    private readonly Dictionary<string, DateTimeOffset> boxHeld = new(StringComparer.Ordinal);
    private readonly Dictionary<Guid, DateTimeOffset> adoptTried = [];

    internal SharedLinkJoins(ISecretBox box, ISharedLinkJoinHost host, string kind, Func<byte[]>? newKey = null)
    {
        if (!SharedLinkJoinValues.Kinds.Contains(kind)) throw new ArgumentException("a device's kind is one of the four words", nameof(kind));
        this.box = box;
        this.host = host;
        this.kind = kind;
        this.newKey = newKey ?? (() => RandomNumberGenerator.GetBytes(32));
    }

    /// <summary>After each change of a code's state: a page reads <see cref="State"/> again.</summary>
    public event Action? Changed;

    // ---------------------------------------------------------------- what the pages do

    /// <summary>**A whole code that the person typed or pasted** (<see cref="SharedLinkTyped.Code"/> gave it): a new try
    /// starts, or the one that goes on goes on. Nothing goes after refused (no new pair) and after the third number, in
    /// the lookup's 8 days. Null for a text that is no whole code, and while the box cannot give the kept states.</summary>
    public SharedLinkCodeState? Start(string code, DateTimeOffset now)
    {
        if (SharedLinkTyped.Code(code).Value != code) return null;
        var lookup = SharedLinkJoinValues.Lookup(code);
        var (d, rD) = (newKey(), newKey());
        var paired = false;
        var done = Change(codes =>
        {
            if (unreadable.Contains(lookup)) return false;
            if (codes.TryGetValue(lookup, out var one))
            {
                if (one.Step != SharedLinkJoinStep.Ended || now < one.KeptUntil)
                {
                    if (one.Step == SharedLinkJoinStep.Ended && !one.Refused)
                    {
                        if (one.Numbered.Count >= NumbersMost)
                        {
                            one.Line = SharedLinkCodeLine.NotNow;
                        }
                        else
                        {
                            one.NewTry(d, rD, now);
                            paired = true;
                        }
                    }
                    return true;
                }
                one.DropPair();
                codes.Remove(lookup); // the count's 8 days passed: a new state, below
            }
            if (codes.Count >= CodesMost)
            {
                // only a state that holds nothing that the device must keep: never a refused one, or one with its 3 numbers
                var oldest = codes.Values.Where(one => one.Step == SharedLinkJoinStep.Ended && !one.Refused && one.Numbered.Count < NumbersMost)
                                         .OrderBy(one => one.TryFind).FirstOrDefault();
                if (oldest is null) return false;
                codes.Remove(oldest.Lookup);
            }
            codes[lookup] = new SharedLinkJoinCode(lookup, code) { D = d, RD = rD, TryFind = now };
            paired = true;
            return true;
        });
        if (!paired)
        {
            CryptographicOperations.ZeroMemory(d);
            CryptographicOperations.ZeroMemory(rD);
        }
        if (done?.Value != true) return null;
        host.WakeUp();
        return State(code);
    }

    /// <summary>**Where the code stands**, for its pages; null for a code that this device holds no state of.</summary>
    public SharedLinkCodeState? State(string code)
    {
        var lookup = SharedLinkJoinValues.Lookup(code);
        lock (gate)
        {
            if (!Load() || !codes!.TryGetValue(lookup, out var one)) return null;
            return one.Step switch
            {
                SharedLinkJoinStep.Finding => one.HeldLong ? new(SharedLinkCodeStage.Line, Line: SharedLinkCodeLine.NotNow) : new(SharedLinkCodeStage.Finding),
                SharedLinkJoinStep.Linked => one.Link is { } link ? new(SharedLinkCodeStage.Link, link) : new(SharedLinkCodeStage.Finding),
                _ => one.Line is { } line ? new(SharedLinkCodeStage.Line, Line: line) : new(SharedLinkCodeStage.Ended),
            };
        }
    }

    /// <summary>**Join** on the join page (or section 9's page that names whose devices): "Join pressed" with
    /// <c>accept</c>'s value (the b64u of the try's <c>r_d</c>) and name is kept first, then <c>accept</c> goes through the
    /// engine. The name goes only for a role's code (no <c>person</c>, <c>for</c> join) and must fit
    /// (<see cref="NameFits"/>). Null when nothing went.</summary>
    public string? Join(Guid link, string? name, DateTimeOffset now)
    {
        string? value;
        lock (gate)
        {
            // encoded under the lock: a pass that ends the try zeroes its pair in place
            if (!Load()) return null;
            value = LinkedCode(codes!, link)?.RD is { } rD ? SharedLinkWire.B64u(rD) : null;
        }
        if (value is null || host.Held(link) is not { Kind: SharedLinkHeldKind.Link, Link: { } held }) return null;
        var role = held.Kind != SharedLinkPurpose.Device && held.Person is null;
        if (role && (name is null || !NameFits(name))) return null;
        var named = role ? name : null;
        var marked = Change(codes =>
        {
            // a second press changes nothing: the value and the name of the first stand until its answer; a try that a
            // pass ended since the read above is pressed no more
            if (LinkedCode(codes, link)?.Tries.Find(record => record.Link == link) is not { } one || one.Pressed) return false;
            one.Pressed = true;
            one.Value = value;
            one.Name = named;
            return true;
        });
        if (marked is not { Value: true, Kept: true }) return null; // a lost answer could not be asked again after a start
        return host.AskWaiting(link, AcceptFields(value, named), now);
    }

    /// <summary>**Back on the join page**: the device does not go on, and its <c>leave</c> goes in the ask's box at once,
    /// so that the place is free (a-join-wire.md section 10). The try then ends with no line.</summary>
    public void Back(Guid link, DateTimeOffset now) => host.Leave(link, now);

    /// <summary>**The check page's digits**: they go to the engine as the page gives them, and its answer comes back. At
    /// the right digits the try's record goes. Null when no store holds the link in checking.</summary>
    public SharedLinkCheck? Check(Guid link, string typed, DateTimeOffset now)
    {
        var result = host.Confirm(link, typed, now);
        if (result?.Kind == SharedLinkCheckKind.Right)
            Change(codes =>
            {
                foreach (var one in codes.Values) one.Tries.RemoveAll(record => record.Link == link);
                return true;
            });
        return result;
    }

    /// <summary>**The code of a try that ended by time** (the check's end, or a wait's end after <c>accept</c>), once, so
    /// that the app opens the code page with the line of a code that does not work now; then it is forgotten.</summary>
    public string? TakeEndedCheck() =>
        Change(codes =>
        {
            foreach (var one in codes.Values)
            {
                if (one.Tries.Find(record => record.Waits) is not { } waiting) continue;
                if (waiting.Gone) one.Tries.Remove(waiting);
                else waiting.CodeKept = false;
                return one.Code;
            }
            return null;
        })?.Value;

    /// <summary>A name that a role's code can join with: the names' rule, at most 40 code points and no digit character
    /// (the hub ends an ask whose name breaks one of them).</summary>
    public static bool NameFits(string name) =>
        SharedLinkNames.Ok(name) && SharedLinkTyped.CodePoints(name).Length <= 40 &&
        !name.EnumerateRunes().Any(rune => Rune.GetUnicodeCategory(rune) is System.Globalization.UnicodeCategory.DecimalDigitNumber or
                                                System.Globalization.UnicodeCategory.LetterNumber or System.Globalization.UnicodeCategory.OtherNumber);

    // ---------------------------------------------------------------- the store's calls back

    /// <summary>**The engine made a link leave for an end that it decided itself after <c>accept</c>**: its cause is kept
    /// on that link's try before the owed <c>leave</c> goes. True once kept; a second call changes nothing. At wrong the
    /// code goes: no page shows it.</summary>
    internal bool Ended(Guid link, SharedLinkCause cause) =>
        Change(codes =>
        {
            if (TryOf(codes, link) is not { Cause: null } one) return true;
            one.Cause = cause;
            one.Unpress();
            if (cause == SharedLinkCause.Wrong) one.CodeKept = false;
            return true;
        })?.Kept == true;

    /// <summary>**The link went from this device whole** (<paramref name="link"/> is its last record): what it said last
    /// counts first, as at a pass (a refusal with its pair and line, its number, an end by time: D183), also when the row
    /// went before the join half's pass; then its try goes, but for a code that waits for the code page, and the state of
    /// its code ends, so that a start makes no link of it again.</summary>
    internal void Gone(SharedLink link, DateTimeOffset now) =>
        Change(codes =>
        {
            foreach (var one in codes.Values)
            {
                if (one.Link == link.Id && one.Step == SharedLinkJoinStep.Linked) Linked(one, link, [], now);
                if (one.Tries.Find(record => record.Link == link.Id) is { } record)
                {
                    if (record.Waits)
                    {
                        record.Gone = true;
                        record.Unpress();
                    }
                    else
                    {
                        one.Tries.Remove(record);
                    }
                }
                if (one.Link == link.Id) one.LinkGone(now);
            }
            return true;
        });

    // ---------------------------------------------------------------- the client's steps

    /// <summary>**The time passes**: the ends of the tries by time and by count; what the store says of each kept offer's
    /// link (its number, its end); and the 8 days of a state that ended. The start steps of a run go at the first pass:
    /// a try with no offer takes a new pair (a key store that went back to a copy must not meet a second offer for an
    /// <c>r_d</c> that a party knows), an ended state drops its pair but after refused. A kept offer whose link the store
    /// does not hold is adopted again, and each "Join pressed" whose answer did not come sends its <c>accept</c> again.</summary>
    internal void Tick(DateTimeOffset now)
    {
        Change(codes =>
        {
            if (started) return false;
            foreach (var one in codes.Values)
            {
                if (one.Step == SharedLinkJoinStep.Finding) one.NewTry(newKey(), newKey(), now, one.TryFind);
                else if (one.Step == SharedLinkJoinStep.Ended && !one.Refused) one.DropPair();
            }
            started = true;
            return true;
        });
        var reads = new Dictionary<Guid, SharedLinkHeld>();
        foreach (var one in Kept())
            if (one is { Step: SharedLinkJoinStep.Linked, Link: { } id } && !reads.ContainsKey(id)) // two states of one link read it once
                reads[id] = host.Held(id);
        var adopts = new List<(Guid Id, string Lookup)>();
        var removes = new List<Guid>();
        Change(codes =>
        {
            foreach (var one in codes.Values.ToList())
            {
                switch (one.Step)
                {
                    case SharedLinkJoinStep.Finding:
                        if (now >= one.TryFind + TryLife) one.End(SharedLinkCodeLine.NotNow, now);
                        else if (one.Hellos >= HellosMost && one.LastHello is { } last && now >= last + HelloGaps[HellosMost - 1])
                            one.End(SharedLinkCodeLine.NotNow, now); // six hellos with no offer, also when each got `full` with busy
                        break;
                    case SharedLinkJoinStep.Linked:
                        if (one.Link is not { } linkId)
                        {
                            one.End(null, now);
                            break;
                        }
                        var held = reads.GetValueOrDefault(linkId);
                        if (held.Kind == SharedLinkHeldKind.Missing)
                        {
                            if (one.Offer is not null) adopts.Add((linkId, one.Lookup));
                            else one.End(null, now);
                        }
                        else if (held is { Kind: SharedLinkHeldKind.Link, Link: { } link })
                        {
                            Linked(one, link, removes, now);
                        }
                        break;
                    case SharedLinkJoinStep.Ended when now >= one.KeptUntil:
                        one.DropPair();
                        codes.Remove(one.Lookup); // a refused state with its pair, and the count, go together
                        break;
                }
            }
            return true;
        });
        foreach (var (id, lookup) in adopts)
        {
            bool due;
            lock (gate)
            {
                due = !adoptTried.TryGetValue(id, out var tried) || now - tried >= AdoptEvery;
                if (due) adoptTried[id] = now;
            }
            if (due) AdoptKept(lookup, id, now);
        }
        foreach (var id in removes) host.Remove(id);
        Pressed(now);
    }

    /// <summary>What the store's link says to its code's state: its number, and its end. A link that left after an end
    /// by time keeps that end's line, also when the hub's answer came before this pass.</summary>
    private static void Linked(SharedLinkJoinCode one, SharedLink link, List<Guid> removes, DateTimeOffset now)
    {
        if (link.AcceptAnswered && !one.Numbered.Contains(link.Id)) one.Numbered.Add(link.Id);
        switch (link.Phase)
        {
            case SharedLinkPhase.Active:
                one.DropPair(); // the link holds its own keys; no offer comes again
                break;
            case SharedLinkPhase.Leaving or SharedLinkPhase.Left:
                one.End(link.LeaveWhy == SharedLinkCause.Time ? SharedLinkCodeLine.NotNow : null, now);
                break;
            case SharedLinkPhase.Refused:
                one.End(new SharedLinkCodeLine(SharedLinkCodeLineKind.Refused, link.From ?? ""), now, keepPair: true);
                break;
            case SharedLinkPhase.Again:
                one.End(SharedLinkCodeLine.Again, now);
                removes.Add(link.Id); // a new round's adopt makes a new link (10b, point 5)
                break;
            case SharedLinkPhase.Failed:
                one.End(SharedLinkCodeLine.NotNow, now);
                removes.Add(link.Id);
                break;
            case SharedLinkPhase.Ended:
                one.End(null, now);
                break;
        }
    }

    /// <summary>At each pass: <c>accept</c> again, with the same value and name, for each try with "Join pressed" whose
    /// link still waits with no answer (the engine's pending requests are in memory only); once the link does not wait,
    /// the value and the name go.</summary>
    private void Pressed(DateTimeOffset now)
    {
        var pressed = Change(codes => codes.Values.SelectMany(one => one.Tries).Where(record => record.Pressed && record.Value is not null)
                                                     .Select(record => (record.Link, Value: record.Value!, record.Name)).ToList())?.Value ?? [];
        var settled = new List<Guid>();
        foreach (var (link, value, name) in pressed)
        {
            if (host.Held(link) is not { Kind: SharedLinkHeldKind.Link, Link: { } held }) continue;
            if (held.Phase == SharedLinkPhase.Waiting && !held.AcceptAnswered) host.AskWaiting(link, AcceptFields(value, name), now);
            else settled.Add(link);
        }
        if (settled.Count > 0)
            Change(codes =>
            {
                foreach (var record in codes.Values.SelectMany(one => one.Tries).Where(record => settled.Contains(record.Link))) record.Unpress();
                return true;
            });
    }

    /// <summary>The codes' boxes that the store's wait names for the join half: the box of each try that has no offer yet.
    /// No engine reads them, and the join half reads no other box.</summary>
    internal IReadOnlySet<string> Boxes()
    {
        lock (gate)
        {
            if (!started || codes is null) return new HashSet<string>();
            return codes.Values.Where(one => one.Step == SharedLinkJoinStep.Finding && one.D is not null && one.Box is not null)
                               .Select(one => one.Box!).ToHashSet(StringComparer.Ordinal);
        }
    }

    /// <summary>The boxes of the codes' wait now: each of <see cref="Boxes"/> that the platform does not hold now.</summary>
    internal IReadOnlySet<string> WaitBoxes(DateTimeOffset now)
    {
        var boxes = Boxes().ToHashSet(StringComparer.Ordinal);
        lock (gate)
        {
            foreach (var gone in boxHeld.Where(pair => pair.Value <= now).Select(pair => pair.Key).ToList()) boxHeld.Remove(gone);
            boxes.ExceptWith(boxHeld.Keys);
        }
        return boxes;
    }

    /// <summary>**A hold of a code's box** (a <c>429</c> of the codes' wait or of a <c>hello</c>, which a stranger with the
    /// code can cause): only the tries of those boxes wait; with the line of a code that does not work now while it is
    /// longer than a wait. The store's calls of its links go on.</summary>
    internal void Held(IReadOnlySet<string> boxes, int seconds, DateTimeOffset now)
    {
        var until = now + TimeSpan.FromSeconds(seconds);
        lock (gate)
            foreach (var held in boxes) boxHeld[held] = boxHeld.TryGetValue(held, out var was) && was > until ? was : until;
        Change(codes =>
        {
            foreach (var one in codes.Values.Where(one => one.Step == SharedLinkJoinStep.Finding && one.Box is { } named && boxes.Contains(named)))
                one.Hold(until, seconds > FindWaitMost);
            return true;
        });
    }

    /// <summary>The lookups whose <c>find</c> is due now: each try with no offer whose next <c>hello</c> is due, past a
    /// find's hold, and with no <c>find</c> in flight. They count as in flight from now on.</summary>
    internal IReadOnlyList<string> TakeFinds(DateTimeOffset now)
    {
        lock (gate)
        {
            if (!started || !Load()) return [];
            var due = codes!.Values.Where(one => one.Step == SharedLinkJoinStep.Finding && one.D is not null && one.Hellos < HellosMost &&
                                                 one.HelloAt <= now && (one.FindAfter is not { } after || after <= now) &&
                                                 !finding.Contains(one.Lookup) && !found.Contains(one.Lookup))
                                   .Select(one => one.Lookup).ToList();
            finding.UnionWith(due);
            return due;
        }
    }

    /// <summary>**<c>find</c>'s answer**: a box (the next <c>hello</c> goes at once; the first box starts the 8 days), a
    /// <c>404</c> (the try ends with the line of a code that does not work now, and starts no clock), a hold (the next
    /// <c>find</c> after its seconds), or a fault (the next <c>find</c> after 5, 10, 20, 40, then 60 seconds; a
    /// <c>503</c> with no Retry-After is one, never an end of the code).</summary>
    internal void Found(string lookup, SharedLinkFound result, DateTimeOffset now)
    {
        int faults;
        lock (gate)
        {
            finding.Remove(lookup);
            if (result.Failure is null && result.Box is not null)
            {
                failures.Remove(lookup);
                found.Add(lookup);
                faults = 0;
            }
            else if (result.Failure is { Kind: not MailboxFailureKind.Held })
            {
                faults = failures[lookup] = failures.GetValueOrDefault(lookup) + 1;
            }
            else
            {
                faults = 0;
            }
        }
        Change(codes =>
        {
            if (!codes.TryGetValue(lookup, out var one) || one.Step != SharedLinkJoinStep.Finding) return true;
            if (result.Failure is { Kind: MailboxFailureKind.Held } held)
                one.Hold(now + TimeSpan.FromSeconds(held.Seconds), held.Seconds > FindWaitMost);
            else if (result.Failure is not null)
                one.Hold(now + SharedLinkEngine.Waits[Math.Min(faults, SharedLinkEngine.Waits.Count) - 1], false); // a fault is no hold: no line
            else if (result.Box is { } codeBox)
            {
                one.Box = codeBox;
                one.FindAfter = null;
                one.HeldLong = false;
                one.FirstFind ??= now; // a 404 starts no clock
            }
            else
                one.End(SharedLinkCodeLine.NotNow, now);
            return true;
        });
    }

    /// <summary>A <c>find</c> that the app's end stopped: no answer and no fault; the next run asks again.</summary>
    internal void FindStopped(string lookup)
    {
        lock (gate) finding.Remove(lookup);
    }

    /// <summary>The <c>hello</c>s that go now: one for each try whose <c>find</c> just gave its box, each sealed anew.</summary>
    internal IReadOnlyList<SharedLinkPut> TakeHellos(DateTimeOffset now)
    {
        HashSet<string> ready;
        lock (gate)
        {
            if (!started || found.Count == 0) return [];
            ready = [.. found];
            found.Clear();
        }
        return Change(codes =>
        {
            var puts = new List<SharedLinkPut>();
            foreach (var one in codes.Values.Where(one => ready.Contains(one.Lookup)))
            {
                if (one.Step != SharedLinkJoinStep.Finding || one.Hellos >= HellosMost || one.D is not { } d || one.RD is not { } rD ||
                    one.Box is not { } named || SharedLinkWire.PublicKey(d) is not { } deviceKey)
                    continue;
                puts.Add(new SharedLinkPut(named, SharedLinkJoinValues.Hello(one.Code, deviceKey, SharedLinkJoinValues.Commit(deviceKey, rD), kind), "hello"));
                one.Hellos++;
                one.LastHello = now;
            }
            return puts;
        })?.Value ?? [];
    }

    /// <summary>**The messages of the codes' boxes** (the join half is their one reader): for a try with no offer, the
    /// first offer that names this device's key and <c>commit</c> is taken; a <c>full</c> with <c>ended</c> ends the try;
    /// a <c>full</c> with <c>busy</c>, and each other message, change nothing (the pair and the pace stay, so a late offer
    /// still names the key).</summary>
    internal void Received(IReadOnlyList<MailboxMessage> messages, DateTimeOffset now)
    {
        if (messages.Count == 0) return;
        lock (gate)
            if (!started) return;
        var kept = Kept(pairs: true);
        try
        {
            // each try of each box: two codes that the platform gave one box each read its messages
            var finding = kept.Where(one => one is { Step: SharedLinkJoinStep.Finding, Box: not null, D: not null, RD: not null }).ToList();
            foreach (var message in messages)
                foreach (var one in finding.Where(one => one.Box == message.Box))
                {
                    var (d, rD) = (one.D!, one.RD!);
                    if (SharedLinkWire.PublicKey(d) is not { } deviceKey) continue;
                    switch (SharedLinkJoinValues.Read(message.Data, message.Own, SharedLinkJoinValues.CodeKey(one.Code), deviceKey,
                                                      SharedLinkJoinValues.Commit(deviceKey, rD)))
                    {
                        case SharedLinkCodeRead.Offered offered:
                            Take(offered.Offer, one.Lookup, one.Code, d, rD, now);
                            break;
                        case SharedLinkCodeRead.Full { Busy: false }:
                            Change(codes =>
                            {
                                if (codes.TryGetValue(one.Lookup, out var state) && state.Step == SharedLinkJoinStep.Finding && state.D is { } held &&
                                    held.AsSpan().SequenceEqual(d))
                                    state.End(SharedLinkCodeLine.NotNow, now); // before an offer: the next press makes a new pair
                                return true;
                            });
                            break;
                    }
                }
        }
        finally
        {
            foreach (var one in kept) one.Wipe();
        }
    }

    /// <summary>The next time that the join half has work, for the store's timer, or null.</summary>
    internal DateTimeOffset? NextDue(DateTimeOffset now)
    {
        lock (gate)
        {
            if (codes is null) return null;
            var times = new List<DateTimeOffset>();
            foreach (var one in codes.Values)
            {
                switch (one.Step)
                {
                    case SharedLinkJoinStep.Finding:
                        if (found.Contains(one.Lookup)) times.Add(now);
                        if (one.Hellos < HellosMost && !finding.Contains(one.Lookup))
                            times.Add(one.FindAfter is { } after && after > one.HelloAt ? after : one.HelloAt);
                        if (one.Hellos >= HellosMost && one.LastHello is { } last) times.Add(last + HelloGaps[HellosMost - 1]);
                        if (one.Box is { } named && boxHeld.TryGetValue(named, out var held) && held > now) times.Add(held); // its box back in the wait
                        times.Add(one.TryFind + TryLife);
                        break;
                    case SharedLinkJoinStep.Linked:
                        if (one.Offer is not null) times.Add(now + AdoptEvery); // an adopt again
                        break;
                    default:
                        times.Add(one.KeptUntil);
                        break;
                }
            }
            return times.Count > 0 ? times.Min() : null;
        }
    }

    // ---------------------------------------------------------------- inside

    /// <summary>**The take** (section 5, step 2): one write of the offer's bytes beside the pair, which refuses when an
    /// offer is kept for this pair already, with the try's record; only after that write the store adopts the link, and
    /// the page shows. A write that the box refuses is undone, and nothing is taken: the hub puts the same offer again at
    /// the next <c>hello</c> of the same key and <c>commit</c>.</summary>
    private void Take(SharedLinkOffer offer, string lookup, string code, byte[] d, byte[] rD, DateTimeOffset now)
    {
        DateTimeOffset firstFind;
        lock (gate) firstFind = codes!.TryGetValue(lookup, out var known) ? known.FirstFind ?? known.TryFind : now;
        if (JoinOf(offer, code, lookup, d, rD, firstFind) is not { Valid: true } join) return;
        var id = Guid.NewGuid();
        var taken = Change(codes =>
        {
            if (!codes.TryGetValue(lookup, out var one) || one.Step != SharedLinkJoinStep.Finding || one.Offer is not null ||
                one.D is not { } held || !held.AsSpan().SequenceEqual(d))
                return false;
            one.Offer = offer.Bytes;
            one.Link = id;
            one.Step = SharedLinkJoinStep.Linked;
            one.Tries.RemoveAll(record => record.Link == id);
            one.Tries.Add(new SharedLinkJoinTry(id));
            return true;
        }, undoUnkept: true);
        if (taken is not { Value: true, Kept: true }) return;
        lock (gate) adoptTried[id] = now;
        Adopted(host.Adopt(join, now, id), id);
    }

    /// <summary>A start found a kept offer and no link of it in the store: adopt again from the kept bytes, with the same
    /// id; never a new offer for that pair.</summary>
    private void AdoptKept(string lookup, Guid id, DateTimeOffset now)
    {
        SharedLinkJoin? join;
        lock (gate)
        {
            if (codes is null || !codes.TryGetValue(lookup, out var one) || one.D is not { } d || one.RD is not { } rD || one.Offer is not { } bytes ||
                SharedLinkWire.PublicKey(d) is not { } deviceKey ||
                SharedLinkOffer.Parse(bytes, deviceKey, SharedLinkJoinValues.Commit(deviceKey, rD)) is not { } offer)
                return;
            join = JoinOf(offer, one.Code, lookup, d, rD, one.FirstFind ?? one.TryFind);
        }
        if (join is not null) Adopted(host.Adopt(join, now, id), id);
    }

    /// <summary>The store keeps the same keys under one link: when it holds them under another id, the try follows it.</summary>
    private void Adopted(Guid? made, Guid id)
    {
        if (made is not { } other || other == id) return;
        Change(codes =>
        {
            foreach (var one in codes.Values)
            {
                if (one.Link == id) one.Link = other;
                foreach (var record in one.Tries.Where(record => record.Link == id)) record.Link = other;
            }
            return true;
        });
    }

    /// <summary>The join of a taken offer: <c>oh</c>, <c>ts</c>, <c>K</c> and the offer's texts; null for keys that give no link.</summary>
    private static SharedLinkJoin? JoinOf(SharedLinkOffer offer, string code, string lookup, byte[] d, byte[] rD, DateTimeOffset firstFind)
    {
        if (offer.HubKey.Length != 32 || offer.Value.Length != 32 || SharedLinkWire.PublicKey(d) is not { } deviceKey) return null;
        var commit = SharedLinkJoinValues.Commit(deviceKey, rD);
        var ts = SharedLinkJoinValues.Ts(SharedLinkJoinValues.Cs(code), deviceKey, commit, offer.HubKey, offer.Value, SharedLinkJoinValues.OfferHash(offer.Bytes));
        // the link's own copy of r_d: the state's pair is zeroed when it goes
        return SharedLinkJoinValues.LinkKey(ts, d, deviceKey, offer.HubKey) is { } k ? SharedLinkJoin.Of(offer, ts, k, deviceKey, rD.ToArray(), firstFind, lookup) : null;
    }

    private static List<(string Key, SharedLinkJson Value)> AcceptFields(string value, string? name)
    {
        List<(string Key, SharedLinkJson Value)> fields = [("value", SharedLinkJson.Text(value))];
        if (name is not null) fields.Add(("name", SharedLinkJson.Text(name)));
        return fields;
    }

    private static SharedLinkJoinTry? TryOf(Dictionary<string, SharedLinkJoinCode> codes, Guid link) =>
        codes.Values.SelectMany(one => one.Tries).FirstOrDefault(record => record.Link == link);

    /// <summary>The state of a code that holds <paramref name="link"/> now (its offer taken, its try not ended).</summary>
    private static SharedLinkJoinCode? LinkedCode(Dictionary<string, SharedLinkJoinCode> codes, Guid link) =>
        codes.Values.FirstOrDefault(one => one.Link == link && one.Step == SharedLinkJoinStep.Linked);

    /// <summary>Copies of the kept states for a step outside the lock, or none while the box cannot give them: never a
    /// state that another thread changes while the step reads it. With <paramref name="pairs"/>, each with its own copy of
    /// its pair, which the step zeroes (<see cref="CodeCopy.Wipe"/>).</summary>
    private List<CodeCopy> Kept(bool pairs = false)
    {
        lock (gate)
            return Load()
                ? [.. codes!.Values.Select(one => new CodeCopy(one.Lookup, one.Code, one.Step, one.Box, one.Link,
                                                               pairs ? one.D?.ToArray() : null, pairs ? one.RD?.ToArray() : null))]
                : [];
    }

    /// <summary>A copy of a kept state's fields that a step reads outside the lock.</summary>
    private sealed record CodeCopy(string Lookup, string Code, SharedLinkJoinStep Step, string? Box, Guid? Link, byte[]? D, byte[]? RD)
    {
        public void Wipe()
        {
            if (D is not null) CryptographicOperations.ZeroMemory(D);
            if (RD is not null) CryptographicOperations.ZeroMemory(RD);
        }

        public override string ToString() => $"CodeCopy(step: {Step}, link: {Link?.ToString("D") ?? "none"})";
    }

    // ---------------------------------------------------------------- the book in the secret box

    /// <summary>**A change of the kept states, then their writes**, under the lock (so two writes never go in the wrong
    /// order): each state whose bytes changed is written to its own item, the list of lookups after a new one and before
    /// a removal. Null while the box cannot give the kept states. <c>Kept</c>: the states are in the box now. With
    /// <paramref name="undoUnkept"/>, a write that the box refuses undoes the change (the take: no page before its write);
    /// else the next change writes it again.</summary>
    private (T Value, bool Kept)? Change<T>(Func<Dictionary<string, SharedLinkJoinCode>, T> body, bool undoUnkept = false)
    {
        bool kept, changed;
        T value;
        lock (gate)
        {
            if (!Load()) return null;
            var before = undoUnkept ? codes!.ToDictionary(pair => pair.Key, pair => Encode(pair.Value), StringComparer.Ordinal) : null;
            try
            {
                value = body(codes!);
                (kept, changed) = Write();
                if (!kept && before is not null)
                {
                    // back to the states before the change; an item that its write left in the box is written again
                    var back = new Dictionary<string, SharedLinkJoinCode>(StringComparer.Ordinal);
                    foreach (var (lookup, bytes) in before)
                        if (Decode(bytes) is { } one) back[lookup] = one;
                    foreach (var one in codes!.Values) one.DropPair();
                    codes = back;
                    changed = false;
                }
            }
            finally
            {
                if (before is not null)
                    foreach (var bytes in before.Values) CryptographicOperations.ZeroMemory(bytes);
            }
        }
        if (changed) Changed?.Invoke();
        return (value, kept);
    }

    /// <summary>The writes that the states need now: whether all went, and whether any state changed. Each state's item,
    /// then the list of lookups, then the removals; <c>written</c> takes a state's bytes only after the list's write, so an
    /// undo goes back to what the box keeps, and an item written by a change that did not all go is written again.</summary>
    private (bool Kept, bool Changed) Write()
    {
        var now = codes!.ToDictionary(pair => pair.Key, pair => Encode(pair.Value), StringComparer.Ordinal);
        try
        {
            dirty.RemoveWhere(lookup => !now.ContainsKey(lookup) && !written.ContainsKey(lookup));
            var changed = now.Where(pair => dirty.Contains(pair.Key) || !written.TryGetValue(pair.Key, out var was) || !was.AsSpan().SequenceEqual(pair.Value))
                             .ToList();
            var gone = written.Keys.Where(lookup => !now.ContainsKey(lookup)).ToList();
            var index = now.Keys.Concat(unreadable).ToHashSet(StringComparer.Ordinal);
            var listed = !index.SetEquals(writtenIndex);
            if (changed.Count == 0 && gone.Count == 0 && !listed) return (true, false);
            foreach (var (lookup, bytes) in changed)
            {
                dirty.Add(lookup);
                box.Write(ItemName(lookup), bytes);
            }
            if (listed)
            {
                box.Write(IndexName, KeptJson.Strings(index.OrderBy(lookup => lookup, StringComparer.Ordinal)));
                writtenIndex = index;
            }
            foreach (var (lookup, bytes) in changed)
            {
                if (written.Remove(lookup, out var old)) CryptographicOperations.ZeroMemory(old);
                written[lookup] = bytes;
                dirty.Remove(lookup);
            }
            foreach (var lookup in gone)
            {
                box.Remove(ItemName(lookup));
                if (written.Remove(lookup, out var old)) CryptographicOperations.ZeroMemory(old);
            }
            return (true, true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException)
        {
            return (false, true);
        }
        finally
        {
            // each state's bytes hold its pair: those that `written` did not take are zeroed
            var taken = new HashSet<byte[]>(written.Values, ReferenceEqualityComparer.Instance);
            foreach (var bytes in now.Values.Where(bytes => !taken.Contains(bytes))) CryptographicOperations.ZeroMemory(bytes);
        }
    }

    /// <summary>Reads the kept states once: the list of lookups, then each state. A state that does not open is left as it
    /// is, and nothing writes over it.</summary>
    private bool Load()
    {
        if (codes is not null) return true;
        byte[]? index;
        try
        {
            index = box.Read(IndexName);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException)
        {
            return false;
        }
        var loaded = new Dictionary<string, SharedLinkJoinCode>(StringComparer.Ordinal);
        IReadOnlyList<string> names = [];
        if (index is not null)
        {
            // a list that does not read is no empty list: nothing is read or written until it reads, so no write of a new
            // list drops a refused state or a count of numbers (D183)
            if (KeptJson.ReadStrings(index) is not { } read) return false;
            names = read;
        }
        var listed = names.Where(SharedLinkWire.IsBox).ToHashSet(StringComparer.Ordinal);
        foreach (var lookup in listed)
        {
            byte[]? bytes;
            try
            {
                bytes = box.Read(ItemName(lookup));
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException)
            {
                unreadable.Add(lookup);
                continue;
            }
            if (bytes is null) continue;
            if (Decode(bytes) is not { } one || one.Lookup != lookup)
            {
                CryptographicOperations.ZeroMemory(bytes);
                unreadable.Add(lookup);
                continue;
            }
            loaded[lookup] = one;
            written[lookup] = bytes;
        }
        writtenIndex = listed;
        codes = loaded;
        return true;
    }

    private static string ItemName(string lookup) => "member-join/" + lookup;

    private static byte[] Encode(SharedLinkJoinCode one) =>
        KeptJson.Write(w =>
        {
            w.WriteStartObject();
            w.WriteString("lookup", one.Lookup);
            w.WriteString("code", one.Code);
            w.WriteString("step", KeptJson.Word(one.Step));
            if (one.D is { } d) w.WriteBase64String("d", d);
            if (one.RD is { } rD) w.WriteBase64String("rD", rD);
            if (one.Box is { } named) w.WriteString("box", named);
            if (one.Offer is { } offer) w.WriteBase64String("offer", offer);
            if (one.Link is { } link) w.WriteString("link", link.ToString("D"));
            KeptJson.WriteTime(w, "firstFind", one.FirstFind);
            KeptJson.WriteTime(w, "tryFind", one.TryFind);
            KeptJson.WriteTime(w, "endedAt", one.EndedAt);
            w.WriteStartArray("numbered");
            foreach (var id in one.Numbered) w.WriteStringValue(id.ToString("D"));
            w.WriteEndArray();
            w.WriteNumber("hellos", one.Hellos);
            KeptJson.WriteTime(w, "lastHello", one.LastHello);
            KeptJson.WriteTime(w, "findAfter", one.FindAfter);
            w.WriteBoolean("heldLong", one.HeldLong);
            if (one.Line is { } line)
            {
                w.WriteStartObject("line");
                w.WriteString("kind", KeptJson.Word(line.Kind));
                if (line.From is { } from) w.WriteString("from", from);
                w.WriteEndObject();
            }
            w.WriteStartArray("tries");
            foreach (var record in one.Tries)
            {
                w.WriteStartObject();
                w.WriteString("link", record.Link.ToString("D"));
                w.WriteBoolean("pressed", record.Pressed);
                if (record.Value is { } value) w.WriteString("value", value);
                if (record.Name is { } name) w.WriteString("name", name);
                if (record.Cause is { } cause) w.WriteString("cause", KeptJson.Word(cause));
                w.WriteBoolean("gone", record.Gone);
                w.WriteBoolean("codeKept", record.CodeKept);
                w.WriteEndObject();
            }
            w.WriteEndArray();
            w.WriteEndObject();
        }, wipe: true);

    /// <summary>A kept state, or null for one that does not read: no lookup, code, step or time of its try, a code whose
    /// lookup is another, a <c>d</c> or <c>r_d</c> that is not 32 bytes, or a count of hellos below none. Each other value
    /// reads softly: a box of another form is none, a number that is no id is left out.</summary>
    private static SharedLinkJoinCode? Decode(byte[] bytes)
    {
        try
        {
            using var document = JsonDocument.Parse(bytes);
            var r = document.RootElement;
            if (KeptJson.Text(r, "lookup") is not { } lookup || KeptJson.Text(r, "code") is not { } code ||
                KeptJson.Enum<SharedLinkJoinStep>(r, "step") is not { } step || KeptJson.Time(r, "tryFind") is not { } tryFind ||
                SharedLinkTyped.Code(code).Value != code || SharedLinkJoinValues.Lookup(code) != lookup)
                return null;
            var (d, rD, hellos) = (KeptJson.Bytes(r, "d"), KeptJson.Bytes(r, "rD"), KeptJson.Int(r, "hellos") ?? 0);
            if (d is not (null or { Length: 32 }) || rD is not (null or { Length: 32 }) || hellos < 0)
            {
                foreach (var key in new[] { d, rD }) if (key is not null) CryptographicOperations.ZeroMemory(key);
                return null;
            }
            var one = new SharedLinkJoinCode(lookup, code)
            {
                Step = step, D = d, RD = rD,
                Box = KeptJson.Text(r, "box") is { } named && SharedLinkWire.IsBox(named) ? named : null, Offer = KeptJson.Bytes(r, "offer"),
                Link = KeptJson.Id(r, "link"), FirstFind = KeptJson.Time(r, "firstFind"), TryFind = tryFind, EndedAt = KeptJson.Time(r, "endedAt"),
                Numbered = [.. KeptJson.Items(r, "numbered").Select(KeptJson.TextOf).Select(text => Guid.TryParse(text, out var id) ? id : Guid.Empty)
                                                            .Where(id => id != Guid.Empty)],
                Hellos = hellos, LastHello = KeptJson.Time(r, "lastHello"), FindAfter = KeptJson.Time(r, "findAfter"),
                HeldLong = KeptJson.Flag(r, "heldLong") ?? false,
            };
            if (r.TryGetProperty("line", out var line) && line.ValueKind == JsonValueKind.Object &&
                KeptJson.Enum<SharedLinkCodeLineKind>(line, "kind") is { } lineKind)
                one.Line = new SharedLinkCodeLine(lineKind, KeptJson.Text(line, "from"));
            foreach (var item in KeptJson.Items(r, "tries"))
            {
                if (KeptJson.Id(item, "link") is not { } link) continue;
                one.Tries.Add(new SharedLinkJoinTry(link)
                {
                    Pressed = KeptJson.Flag(item, "pressed") ?? false, Value = KeptJson.Text(item, "value"), Name = KeptJson.Text(item, "name"),
                    Cause = KeptJson.Enum<SharedLinkCause>(item, "cause"),
                    Gone = KeptJson.Flag(item, "gone") ?? false, CodeKept = KeptJson.Flag(item, "codeKept") ?? true,
                });
            }
            return one;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
