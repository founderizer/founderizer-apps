using System;
using System.Collections.Generic;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Unicode;
using Org.BouncyCastle.Crypto;
using Org.BouncyCastle.Crypto.Parameters;

namespace Founderizer.Core.Members;

/// <summary>**The contract of a member's link, on the member's side** (agent-sharing-spec.md 3.1 to 3.5, with design 4's
/// corrections, and a-join-wire.md for the join): the Mac's <c>SharedLinkWire</c>, held with it and the hub's
/// <c>teams_links.py</c> to the one file of test vectors, <c>app/vectors/agent-sharing-vectors.json</c>. X25519 (RFC
/// 7748) and ChaCha20-Poly1305 (RFC 8439) are BouncyCastle's, HKDF-SHA256 (RFC 5869) and SHA-256 are .NET's. A sealed
/// message is <c>nonce ‖ sealed bytes ‖ tag</c>.
///
/// **What comes from the other side is data.** A name, an agent's id, a code word and a text are checked here and drawn
/// as text; no path, no key of a store and no sentence in the app's own voice is made from any of them (spec 6.2).</summary>
public static class SharedLinkWire
{
    /// <summary>The start of each label of HKDF of the link: the ASCII text <c>fz-link/1 </c>, with its one space.</summary>
    public static ReadOnlySpan<byte> Label => "fz-link/1 "u8;

    /// <summary>A plain text is padded with spaces up to a multiple of this many bytes before it is sealed.</summary>
    public const int PadStep = 256;

    /// <summary>What a seal adds: a nonce of 12 bytes and a tag of 16.</summary>
    public const int SealBytes = 28;

    /// <summary>The bytes of one sealed message at most.</summary>
    public const int SealedMost = 20480;

    /// <summary>Levels of arrays and objects in an opened message at most (the hub's DEPTH_MOST).</summary>
    public const int DepthMost = 32;

    /// <summary>Code points of a message's text at most (<c>too_long</c> past it), counted as Python's <c>len</c> does.</summary>
    public const int TextMost = 4000;

    /// <summary>The highest number that the mailbox (JavaScript) writes exactly.</summary>
    public const long NMost = (1L << 53) - 1;

    // ---------------------------------------------------------------- encodings (3.1)

    /// <summary>base64url with no padding (RFC 4648, 5).</summary>
    public static string B64u(ReadOnlySpan<byte> data) => Convert.ToBase64String(data).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    /// <summary>The bytes of a b64u text that holds exactly <paramref name="length"/> bytes, in its one form (no padding,
    /// no other alphabet, no stray bits); null for any other text.</summary>
    public static byte[]? Unb64u(string text, int length = 32)
    {
        if (!text.All(c => c is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or >= '0' and <= '9' or '-' or '_')) return null;
        var standard = text.Replace('-', '+').Replace('_', '/');
        standard += new string('=', (4 - standard.Length % 4) % 4);
        var data = new byte[standard.Length];
        if (!Convert.TryFromBase64String(standard, data, out var written) || written != length) return null;
        var bytes = data[..written];
        return B64u(bytes) == text ? bytes : null;
    }

    /// <summary>The bytes of a text in standard base64 with its padding, read strictly: no space, no line break and only
    /// its one form (the hub writes a message's <c>data</c> and a logo's PNG so).</summary>
    public static byte[]? Unbase64(string text)
    {
        var data = new byte[text.Length];
        if (!Convert.TryFromBase64String(text, data, out var written)) return null;
        var bytes = data[..written];
        return Convert.ToBase64String(bytes) == text ? bytes : null;
    }

    /// <summary>Lower-case hex.</summary>
    public static string Hex(ReadOnlySpan<byte> data) => Convert.ToHexStringLower(data);

    /// <summary>The fleet's id of a licence (<c>fleet</c> of <c>list</c> and of the offer), and each other id of 16
    /// lower-case hex characters (<c>code_id</c>, <c>ref</c>): the text, or null.</summary>
    public static string? FleetId(string? text) => text is { Length: 16 } && text.All(IsLowerHex) ? text : null;

    /// <summary>True for a box id: 32 lower-case hex characters.</summary>
    public static bool IsBox(string text) => text.Length == 32 && text.All(IsLowerHex);

    private static bool IsLowerHex(char c) => c is >= '0' and <= '9' or >= 'a' and <= 'f';

    // ---------------------------------------------------------------- the primitives

    /// <summary>HKDF-SHA256 of RFC 5869.</summary>
    public static byte[] Hkdf(byte[] salt, byte[] ikm, byte[] info, int length) =>
        HKDF.DeriveKey(HashAlgorithmName.SHA256, ikm, length, salt, info);

    /// <summary><c>dh</c>: X25519 of our private key and the other end's public key; null for keys of another length, and
    /// for a shared secret of 32 zero bytes (RFC 7748, 6.1), which a key of small order gives: the link key would then
    /// come from public values alone.</summary>
    public static byte[]? Shared(byte[] privateKey, byte[] publicKey)
    {
        if (privateKey.Length != 32 || publicKey.Length != 32) return null;
        var secret = new byte[32];
        try
        {
            new X25519PrivateKeyParameters(privateKey).GenerateSecret(new X25519PublicKeyParameters(publicKey), secret, 0);
        }
        catch (InvalidOperationException)
        {
            return null; // BouncyCastle's refusal of an agreement of zeros
        }
        return CryptographicOperations.FixedTimeEquals(secret, new byte[32]) ? null : secret; // no early exit on a secret's byte
    }

    /// <summary>The public key of an X25519 private key of 32 bytes, or null.</summary>
    public static byte[]? PublicKey(byte[] privateKey) =>
        privateKey.Length == 32 ? new X25519PrivateKeyParameters(privateKey).GeneratePublicKey().GetEncoded() : null;

    // ---------------------------------------------------------------- the link's keys (3.3)

    /// <summary><c>K</c>, the key of one device's link, from the secret, the salt (the join's <c>ts</c>), <c>dh</c> and
    /// the device's public key.</summary>
    public static byte[] LinkKey(byte[] secret, byte[] inv, byte[] dh, byte[] deviceKey) =>
        Hkdf(secret, dh, Info("link", inv, deviceKey), 32);

    /// <summary>The keys and the boxes of one link, from <c>K</c>.</summary>
    public static SharedLinkKeys LinkKeys(byte[] inv, byte[] k)
    {
        byte[] Key(string info, int length) => Hkdf(inv, k, Info(info), length);
        return new SharedLinkKeys(Key("app to hub", 32), Key("hub to app", 32), Key("ended", 32),
                                  Hex(Key("box app to hub", 16)), Hex(Key("box hub to app", 16)));
    }

    private static byte[] Info(string word, params byte[][] after)
    {
        var info = new List<byte>(Label.ToArray());
        info.AddRange(Encoding.ASCII.GetBytes(word));
        foreach (var part in after) info.AddRange(part);
        return [.. info];
    }

    // ---------------------------------------------------------------- seal and open (3.1)

    /// <summary>The bytes that are sealed: the JSON's UTF-8 bytes, then spaces up to the next multiple of
    /// <see cref="PadStep"/>.</summary>
    public static byte[] Pad(string json)
    {
        var data = Encoding.UTF8.GetBytes(json);
        var padded = new byte[data.Length + (PadStep - data.Length % PadStep) % PadStep];
        data.CopyTo(padded, 0);
        padded.AsSpan(data.Length).Fill(0x20);
        return padded;
    }

    /// <summary>The bytes of a message once it is padded and sealed: what <see cref="SealedMost"/> bounds.</summary>
    public static int SealedSize(string json)
    {
        var length = Encoding.UTF8.GetByteCount(json);
        return length + (PadStep - length % PadStep) % PadStep + SealBytes;
    }

    /// <summary>One message, padded and sealed with <paramref name="key"/> and a new random nonce: a request that goes
    /// again is sealed anew, so the hub, which drops bytes equal to ones it opened in the last 120 seconds
    /// (<c>REPLAY_KEEP</c>), opens each send. A message over <see cref="SealedMost"/> throws
    /// <see cref="SharedLinkTooLargeException"/> before any work of the cipher.</summary>
    public static byte[] Seal(byte[] key, string json) => Seal(key, json, null);

    /// <summary><see cref="Seal(byte[], string)"/> with a given nonce: only a test's, which holds the bytes to the vectors.</summary>
    internal static byte[] Seal(byte[] key, string json, byte[]? nonce)
    {
        if (SealedSize(json) > SealedMost) throw new SharedLinkTooLargeException();
        var plain = Pad(json);
        nonce ??= RandomNumberGenerator.GetBytes(12);
        try
        {
            var cipher = new Org.BouncyCastle.Crypto.Modes.ChaCha20Poly1305();
            cipher.Init(true, new AeadParameters(new KeyParameter(key), 128, nonce));
            var sealedBytes = new byte[12 + cipher.GetOutputSize(plain.Length)];
            nonce.CopyTo(sealedBytes, 0);
            var length = cipher.ProcessBytes(plain, 0, plain.Length, sealedBytes, 12);
            cipher.DoFinal(sealedBytes, 12 + length);
            return sealedBytes;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plain);
        }
    }

    /// <summary>The message (a JSON object) that <paramref name="key"/> opens from <paramref name="data"/>; null for bytes
    /// that are too many, that this key does not open, or that hold no JSON object of the contract.</summary>
    public static SharedLinkMessage? Open(byte[] key, byte[] data)
    {
        if (OpenBytes(key, data) is not { } plain) return null;
        try
        {
            return SharedLinkMessage.Parse(plain);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plain);
        }
    }

    /// <summary>The padded plain bytes that <paramref name="key"/> opens from <paramref name="data"/>, or null. The size is
    /// checked first, and no word is read before the tag. Each buffer that it lets go is zeroed: the bytes of a tag that
    /// failed too, which the cipher wrote before its check.</summary>
    internal static byte[]? OpenBytes(byte[] key, byte[] data)
    {
        if (key.Length != 32 || data.Length > SealedMost || data.Length <= SealBytes) return null;
        var cipher = new Org.BouncyCastle.Crypto.Modes.ChaCha20Poly1305();
        cipher.Init(false, new AeadParameters(new KeyParameter(key), 128, data[..12]));
        var plain = new byte[cipher.GetOutputSize(data.Length - 12)];
        try
        {
            var length = cipher.ProcessBytes(data, 12, data.Length - 12, plain, 0);
            length += cipher.DoFinal(plain, length);
            if (length == plain.Length) return plain;
            var exact = plain[..length];
            CryptographicOperations.ZeroMemory(plain);
            return exact;
        }
        catch (InvalidCipherTextException)
        {
            CryptographicOperations.ZeroMemory(plain);
            return null;
        }
    }

    /// <summary>True when the JSON has more than <see cref="DepthMost"/> levels of arrays and objects outside its strings,
    /// or closes a level that it did not open (no JSON, and no count below zero): read before the parser, which would
    /// build each level.</summary>
    internal static bool TooDeep(ReadOnlySpan<byte> bytes)
    {
        int depth = 0;
        bool quoted = false, escaped = false;
        foreach (var b in bytes)
        {
            if (quoted)
            {
                if (escaped) escaped = false;
                else if (b == 0x5c) escaped = true;
                else if (b == 0x22) quoted = false;
            }
            else if (b == 0x22) quoted = true;
            else if (b is 0x5b or 0x7b)
            {
                if (++depth > DepthMost) return true;
            }
            else if (b is 0x5d or 0x7d)
            {
                if (depth == 0) return true;
                depth--;
            }
        }
        return false;
    }

    /// <summary>A member's text as the hub takes it: not empty, a text that UTF-8 can write, and at most
    /// <see cref="TextMost"/> code points (<c>not_text</c>, <c>too_long</c>). The sealed size is the second limit, which
    /// <see cref="Seal(byte[], string)"/> checks.</summary>
    public static string? TextProblem(string text)
    {
        if (text.Length == 0 || !Utf8Writes(text)) return "not_text";
        return SharedLinkTyped.CodePoints(text).Length > TextMost ? "too_long" : null;
    }

    /// <summary>True for a text with no lone surrogate.</summary>
    internal static bool Utf8Writes(string text)
    {
        for (var i = 0; i < text.Length; i++)
        {
            if (char.IsHighSurrogate(text[i]) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1])) i++;
            else if (char.IsSurrogate(text[i])) return false;
        }
        return true;
    }
}

/// <summary>The keys and the boxes of one link (agent-sharing-spec.md 3.3). Its text names no key.</summary>
public sealed record SharedLinkKeys(byte[] Up, byte[] Down, byte[] End, string BoxUp, string BoxDown)
{
    public override string ToString() => $"SharedLinkKeys(boxUp: {BoxUp}, boxDown: {BoxDown})";
}

/// <summary>A message over <see cref="SharedLinkWire.SealedMost"/>: nothing was sealed (the code <c>too_long</c>).</summary>
public sealed class SharedLinkTooLargeException() : Exception("the message is larger than a sealed message may be");

// ---------------------------------------------------------------- the JSON of the wire

/// <summary>**A message to write**, with its keys in the protocol's order, written as the hub writes it: UTF-8 with no
/// escape of a character that is not ASCII and none of <c>/</c>, no space, and Python's escapes of the rest
/// (<see cref="CanonicalJson.Quote"/>). The .NET writer orders and escapes its own way, so the app writes its messages
/// here, and the vectors' <c>write_and_compare</c> hold it to the hub's bytes.</summary>
public sealed class SharedLinkJson
{
    private readonly string written;

    private SharedLinkJson(string written) => this.written = written;

    public static SharedLinkJson Text(string text) => new(CanonicalJson.Quote(text));

    public static SharedLinkJson Number(long number) => new(number.ToString(System.Globalization.CultureInfo.InvariantCulture));

    public static SharedLinkJson Flag(bool flag) => new(flag ? "true" : "false");

    public static readonly SharedLinkJson Null = new("null");

    public static SharedLinkJson List(IEnumerable<SharedLinkJson> items) => new("[" + string.Join(",", items.Select(item => item.written)) + "]");

    public static SharedLinkJson Object(IEnumerable<(string Key, SharedLinkJson Value)> fields) =>
        new("{" + string.Join(",", fields.Select(field => CanonicalJson.Quote(field.Key) + ":" + field.Value.written)) + "}");

    /// <summary>The text of the value.</summary>
    public string Written => written;

    public override string ToString() => written;
}

/// <summary>**A message that was opened**: a JSON object, read by its keys. A key that the app does not know is ignored
/// (spec 3.1), a key given twice takes its last value (as the hub's <c>json.loads</c>), and each value is read strictly:
/// a whole number is no flag and no fraction, a flag is only <c>true</c> or <c>false</c>, a text is a text.</summary>
public sealed class SharedLinkMessage
{
    private readonly JsonElement fields;

    private SharedLinkMessage(JsonElement fields) => this.fields = fields;

    /// <summary>The object of a JSON text with its trailing spaces (the padding), or null: no UTF-8, more than
    /// <see cref="SharedLinkWire.DepthMost"/> levels, no JSON, or no object.</summary>
    public static SharedLinkMessage? Parse(ReadOnlySpan<byte> json)
    {
        var end = json.Length;
        while (end > 0 && json[end - 1] == 0x20) end--;
        var bytes = json[..end];
        if (SharedLinkWire.TooDeep(bytes) || !Utf8.IsValid(bytes)) return null;
        var copy = bytes.ToArray();
        try
        {
            using var document = JsonDocument.Parse(copy, new JsonDocumentOptions { MaxDepth = SharedLinkWire.DepthMost });
            return document.RootElement.ValueKind == JsonValueKind.Object ? new SharedLinkMessage(document.RootElement.Clone()) : null;
        }
        catch (JsonException)
        {
            return null;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(copy); // the clone holds its own copy; this one may hold a key's words
        }
    }

    public string? Text(string key) => fields.TryGetProperty(key, out var value) ? TextOf(value) : null;

    /// <summary>A whole number from 0 to 2^53 − 1; null for a flag, a fraction, an exponent or anything else.</summary>
    public long? Whole(string key)
    {
        if (!fields.TryGetProperty(key, out var value) || value.ValueKind != JsonValueKind.Number) return null;
        if (value.GetRawText().AsSpan().IndexOfAny('.', 'e', 'E') >= 0 || !value.TryGetInt64(out var number)) return null;
        return number is >= 0 and <= SharedLinkWire.NMost ? number : null;
    }

    /// <summary>A strict flag: only JSON <c>true</c> or <c>false</c>, never 1 or a text.</summary>
    public bool? Flag(string key) =>
        fields.TryGetProperty(key, out var value) && value.ValueKind is JsonValueKind.True or JsonValueKind.False ? value.GetBoolean() : null;

    public SharedLinkMessage? Object(string key) =>
        fields.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Object ? new SharedLinkMessage(value) : null;

    /// <summary>The objects of a list, in their order (each other element is left out); null for no list.</summary>
    public IReadOnlyList<SharedLinkMessage>? Objects(string key) =>
        fields.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Array
            ? value.EnumerateArray().Where(item => item.ValueKind == JsonValueKind.Object).Select(item => new SharedLinkMessage(item)).ToList()
            : null;

    /// <summary>The texts of a list, in their order (each other element is left out); null for no list.</summary>
    public IReadOnlyList<string>? Texts(string key) =>
        fields.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Array
            ? value.EnumerateArray().Select(TextOf).OfType<string>().ToList()
            : null;

    /// <summary>The elements of a list of any kind, or null for no list.</summary>
    public int? Count(string key) =>
        fields.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Array ? value.GetArrayLength() : null;

    public bool Has(string key) => fields.TryGetProperty(key, out _);

    public bool IsNull(string key) => fields.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Null;

    public override string ToString() => fields.GetRawText();

    /// <summary>A JSON text's value, or null for another kind and for a text with a lone surrogate, which no UTF-8 holds.</summary>
    private static string? TextOf(JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.String) return null;
        try
        {
            return value.GetString();
        }
        catch (InvalidOperationException)
        {
            return null;
        }
    }
}

// ---------------------------------------------------------------- names (3.4, 6.2; D75)

/// <summary>**What runs an agent** (<c>ai</c> of an agent of <c>list</c> and of the offer): a maker alone, or a maker of
/// the eight (or none) with <c>via</c>, a route of the three. A value that the app does not know reads as
/// <see cref="Unknown"/>.</summary>
public sealed record SharedAgentAI(string? Maker, string? Via)
{
    public static readonly SharedAgentAI Unknown = new("none", null);

    private static readonly HashSet<string> Alone = ["own", "anthropic", "openai", "xai", "google", "none"];
    private static readonly HashSet<string> Makers = ["anthropic", "openai", "google", "xai", "deepseek", "meta", "mistral", "qwen"];
    private static readonly HashSet<string> Routes = ["openrouter", "ollama-cloud", "opencode-go"];

    /// <summary>The <c>ai</c> of an entry: null when the entry has none (a hub before it), <see cref="Unknown"/> for a
    /// value of another form.</summary>
    public static SharedAgentAI? Of(SharedLinkMessage entry)
    {
        if (!entry.Has("ai")) return null;
        if (entry.Object("ai") is not { } ai) return Unknown;
        if (ai.Has("via"))
        {
            if (ai.Text("via") is not { } via || !Routes.Contains(via)) return Unknown;
            if (ai.IsNull("maker")) return new SharedAgentAI(null, via);
            return ai.Text("maker") is { } maker && Makers.Contains(maker) ? new SharedAgentAI(maker, via) : Unknown;
        }
        return ai.Text("maker") is { } alone && Alone.Contains(alone) ? new SharedAgentAI(alone, null) : Unknown;
    }
}

/// <summary>**An agent of a link, as the member reads it** (D75, D78, F16): in a list its name with its role in grey
/// ("Atlas · Customer Support"), in a sentence "Name (Role)"; the name alone for no role, and the role alone where one
/// word of the role is the name ("Studio Ops" for Studio). Made from <c>name</c> and <c>role</c> only: never from a
/// <c>label</c> of the other side.</summary>
public sealed record SharedAgentName(string Name, string Role)
{
    private bool RoleSaysName
    {
        get
        {
            if (Role.Length == 0) return false;
            var name = Name.ToLowerInvariant();
            var words = new List<string>();
            var word = new StringBuilder();
            foreach (var rune in Role.ToLowerInvariant().EnumerateRunes())
            {
                if (Rune.IsLetterOrDigit(rune) || Rune.GetUnicodeCategory(rune) is System.Globalization.UnicodeCategory.LetterNumber or
                    System.Globalization.UnicodeCategory.OtherNumber)
                {
                    word.Append(rune.ToString());
                }
                else if (word.Length > 0)
                {
                    words.Add(word.ToString());
                    word.Clear();
                }
            }
            if (word.Length > 0) words.Add(word.ToString());
            return words.Contains(name, StringComparer.Ordinal);
        }
    }

    /// <summary>The words in the line of a list or a header, in the primary colour.</summary>
    public string Title => RoleSaysName ? Role : Name;

    /// <summary>The role after the middle dot, in grey; null when there is none to show.</summary>
    public string? Grey => Role.Length == 0 || RoleSaysName ? null : Role;

    /// <summary>"Name · Role" as one text, for a place of one colour (an accessible name).</summary>
    public string Line => Grey is { } grey ? Title + " · " + grey : Title;

    /// <summary>"Name (Role)", for a sentence.</summary>
    public string Sentence => Grey is { } grey ? Title + " (" + grey + ")" : Title;
}

/// <summary>The company of <c>list</c> and of the join's offer (D87, D149): its name, and the values (the first 16 hex
/// characters of the PNG's SHA-256) of its logo of 64 pixels and of its large one of 128.</summary>
public sealed record SharedLinkCompany(string? Name, string? Logo, string? Logo128)
{
    /// <summary>The company of a <c>company</c> object: its name by the names' rule, and each logo's value only as 16 hex
    /// characters; null for no object and for one with neither a name nor a logo.</summary>
    public static SharedLinkCompany? Read(SharedLinkMessage? company)
    {
        if (company is null) return null;
        var name = company.Text("name") is { } text && SharedLinkNames.Ok(text) ? text : null;
        var logo = LogoValue(company.Text("logo"));
        return name is null && logo is null ? null : new SharedLinkCompany(name, logo, LogoValue(company.Text("logo128")));
    }

    /// <summary>A logo's value: 16 lower-case hex characters, or null.</summary>
    public static string? LogoValue(string? text) => SharedLinkWire.FleetId(text);
}

/// <summary>What an offer asks the device to join: a company (<c>join</c>), or the person's own devices
/// (<c>device</c>, a-join-wire.md section 9).</summary>
public enum SharedLinkPurpose
{
    Join,
    Device,
}

/// <summary>An agent of the offer: its name and role, and what runs it (10b, point 2). No <c>label</c>.</summary>
public sealed record SharedLinkJoinAgent(SharedAgentName Words, SharedAgentAI? AI);

/// <summary>**The offer of the join, as the device reads it** (a-join-wire.md section 5, step 2; section 10): the hub's
/// answer to this device's <c>hello</c> in the code's box. It is taken only when it names this device's own key in
/// <c>to</c> and its own <c>commit</c>, and says the owner's <c>digits</c> (10). Its texts (the company, <c>from</c>, the
/// role, the person, each agent's name and role) must keep the names' rule and <see cref="SharedLinkNames.PageText"/>: a
/// bad part refuses the whole offer. An agent's <c>label</c> is never read. The device keeps the offer's bytes as they
/// opened (<see cref="Bytes"/>, the pad's spaces taken off), because the keys of the join hash them (<c>oh</c>).</summary>
public sealed class SharedLinkOffer
{
    /// <summary>Agents of an offer at most.</summary>
    public const int AgentsMost = 16;

    private SharedLinkOffer(byte[] hubKey, byte[] value, SharedLinkPurpose purpose, string from, string? role, string? person,
                            IReadOnlyList<SharedLinkJoinAgent> agents, SharedLinkCompany? company, string? fleet, string? signin, byte[] bytes)
    {
        HubKey = hubKey;
        Value = value;
        Purpose = purpose;
        From = from;
        Role = role;
        Person = person;
        Agents = agents;
        Company = company;
        Fleet = fleet;
        Signin = signin;
        Bytes = bytes;
    }

    /// <summary>The hub's key of this ask.</summary>
    public byte[] HubKey { get; }
    /// <summary><c>r_h</c>, the hub's value of this ask.</summary>
    public byte[] Value { get; }
    public SharedLinkPurpose Purpose { get; }
    /// <summary>The owner's name.</summary>
    public string From { get; }
    /// <summary>The role of a role's code, or null.</summary>
    public string? Role { get; }
    /// <summary>The person of a person's code and of a device code, or null.</summary>
    public string? Person { get; }
    public IReadOnlyList<SharedLinkJoinAgent> Agents { get; }
    public SharedLinkCompany? Company { get; }
    /// <summary>The fleet's id of its licence, or null while the fleet holds none.</summary>
    public string? Fleet { get; }
    /// <summary>The sign-in that the code asks for (<c>google</c>, <c>microsoft</c>), or null.</summary>
    public string? Signin { get; }
    /// <summary>The offer's plain bytes as they opened, with the pad's spaces taken off their end.</summary>
    public byte[] Bytes { get; }

    /// <summary>The offer of the opened plain bytes, for the device whose public key is <paramref name="deviceKey"/> and
    /// whose <c>hello</c> sent <paramref name="commit"/>; null for each other message and each offer that breaks a rule.</summary>
    public static SharedLinkOffer? Parse(ReadOnlySpan<byte> plain, byte[] deviceKey, byte[] commit)
    {
        var end = plain.Length;
        while (end > 0 && plain[end - 1] == 0x20) end--;
        var bytes = plain[..end].ToArray();
        if (SharedLinkMessage.Parse(bytes) is not { } message || message.Text("t") != "offer" ||
            message.Text("to") != SharedLinkWire.B64u(deviceKey) || message.Text("commit") != SharedLinkWire.B64u(commit) ||
            message.Whole("digits") != SharedLinkTyped.NumberDigits ||
            message.Text("key") is not { } keyText || SharedLinkWire.Unb64u(keyText) is not { } hubKey ||
            message.Text("value") is not { } valueText || SharedLinkWire.Unb64u(valueText) is not { } value ||
            message.Text("for") is not { } purposeText || PurposeOf(purposeText) is not { } purpose ||
            message.Text("from") is not { } from || !PageName(from) ||
            !NameOrNull(message, "role", out var role) || !NameOrNull(message, "person", out var person) ||
            !(!message.Has("fleet") || message.IsNull("fleet") || SharedLinkWire.FleetId(message.Text("fleet")) is not null) ||
            message.Objects("agents") is not { } list ||
            !(message.IsNull("signin") || message.Text("signin") is "google" or "microsoft"))
            return null;
        if (list.Count > AgentsMost || message.Count("agents") != list.Count) return null;
        var agents = new List<SharedLinkJoinAgent>();
        foreach (var entry in list)
        {
            // the label joins name and role (up to 123 characters) and is never drawn: the page's rule is for the name and
            // the role (an agent "Ops 2024" with the role "Team 12" passes)
            if (entry.Text("name") is not { } name || !PageName(name) ||
                entry.Text("role") is not { } agentRole || !SharedLinkNames.RoleOk(agentRole) || !SharedLinkNames.PageText(agentRole))
                return null;
            agents.Add(new SharedLinkJoinAgent(new SharedAgentName(name, agentRole), SharedAgentAI.Of(entry)));
        }
        SharedLinkCompany? company = null;
        if (!message.IsNull("company"))
        {
            if (message.Object("company") is not { } named) return null;
            if (named.Has("name") && !named.IsNull("name") && (named.Text("name") is not { } companyName || !PageName(companyName))) return null;
            company = SharedLinkCompany.Read(named);
        }
        return new SharedLinkOffer(hubKey, value, purpose, from, role, person, agents, company,
                                   SharedLinkWire.FleetId(message.Text("fleet")), message.Text("signin"), bytes);
    }

    internal static SharedLinkPurpose? PurposeOf(string? text) => text switch
    {
        "join" => SharedLinkPurpose.Join,
        "device" => SharedLinkPurpose.Device,
        _ => null,
    };

    internal static string PurposeText(SharedLinkPurpose purpose) => purpose == SharedLinkPurpose.Device ? "device" : "join";

    /// <summary>A name of the join page: the names' rule and the page's rule.</summary>
    internal static bool PageName(string text) => SharedLinkNames.Ok(text) && SharedLinkNames.PageText(text);

    /// <summary>A key that holds a name of the page or null: true with the name (or null), false for anything else and for
    /// a key that is not there.</summary>
    private static bool NameOrNull(SharedLinkMessage message, string key, out string? name)
    {
        name = null;
        if (message.IsNull(key)) return true;
        name = message.Text(key);
        return name is not null && PageName(name);
    }

    public override string ToString() => $"SharedLinkOffer(for: {PurposeText(Purpose)}, agents: {Agents.Count})";
}
