using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace Founderizer.Core;

/// <summary>**What looks like a key in a text that the owner is about to send** (FleetCore's KeyInText, rule for rule;
/// UI-API 1.249: the Mac's and a PC's apps hold text that looks like a key before it goes). The hub masks only the values
/// that it already knows, so a key in a message is in the agent's conversation, its runtime's own transcript and the
/// hub's records before anything can mask it.
///
/// It looks for two things: the shapes of the keys that the common services issue (each with its own prefix, so a match
/// is all but certain), and a long unbroken run of letters and digits in both cases that reads as random. It is a guard
/// and not a filter: the owner can always go on (<see cref="KeyHold"/>), and a text that it misses is no worse than
/// before. Its places are UTF-16 units, as the Mac's NSRange: the vectors of app/vectors/key-in-text.json, which the
/// Swift rule writes, hold the two equal.</summary>
public static partial class KeyInText
{
    /// <summary>The keys with a shape of their own that a plain search of their pattern finds, as FleetCore's
    /// KeyInText.swift writes them, literal for literal (a test compares the two files). A private key
    /// (<see cref="PrivateKeys"/>) and a signed token (<see cref="TokenPattern"/>) have a walk of their own;
    /// <see cref="ShapeFinds"/> reads all of them in one order. No part is written <c>[set]{n,}</c>: ICU's backtrack
    /// stack overflowed on it at some 350,000 to 600,000 letters, and the Mac then found no key of that shape in the whole
    /// text; <c>[set]{n}[set]*</c> matches the same letters in the same order of tries. .NET has no such stack, so here
    /// the form only keeps the literals the Mac's.</summary>
    internal static readonly string[] ShapePatterns =
    {
        // Anthropic, OpenAI, OpenRouter
        @"\bsk-(?:ant-[a-z0-9]+-|proj-|svcacct-|admin-|or-v1-)?[A-Za-z0-9_-]{20}[A-Za-z0-9_-]*",
        // Stripe
        @"\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16}[A-Za-z0-9]*",
        @"\bwhsec_[A-Za-z0-9]{20}[A-Za-z0-9]*",
        // GitHub, GitLab
        @"\bgh[pousr]_[A-Za-z0-9]{30}[A-Za-z0-9]*",
        @"\bgithub_pat_[A-Za-z0-9_]{40}[A-Za-z0-9_]*",
        @"\bglpat-[A-Za-z0-9_-]{20}[A-Za-z0-9_-]*",
        // Slack
        @"\bxox[abposr]-[A-Za-z0-9-]{10}[A-Za-z0-9-]*",
        @"\bxapp-[A-Za-z0-9-]{10}[A-Za-z0-9-]*",
        // AWS, Google
        @"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b",
        @"\bAIza[0-9A-Za-z_-]{35}",
        // SendGrid
        @"\bSG\.[A-Za-z0-9_-]{16}[A-Za-z0-9_-]*\.[A-Za-z0-9_-]{16}[A-Za-z0-9_-]*",
        // Hugging Face, Groq, Replicate, npm, xAI, Perplexity, Tavily, Linear, Shopify, DigitalOcean
        @"\b(?:hf|gsk|r8|npm|xai|pplx|tvly|lin_api|shpat|shpss|dop_v1)_[A-Za-z0-9_-]{20}[A-Za-z0-9_-]*",
        @"\b(?:xai|pplx)-[A-Za-z0-9]{30}[A-Za-z0-9]*",
    };

    /// <summary>**A private key: its header, then its END line**, which begins at most <see cref="PrivateMost"/> UTF-16
    /// units after the header's end (<see cref="PrivateKeys"/>). <see cref="PrivateEndsPattern"/> finds each start of an
    /// END line, so each is read once.</summary>
    internal const string PrivateHeadPattern = @"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----";
    internal const string PrivateEndPattern = @"-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----";
    internal const string PrivateEndsPattern = @"(?=-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----)";
    private const int PrivateMost = 20_000;

    /// <summary>**A signed token: three parts, each of 8 to 4,096 letters** (28 November 2026; the hub's and the Mac's
    /// copies have the same pattern). On the Mac, with no top, ICU's backtrack stack overflowed at about 100,000 letters
    /// after " eyJ" with no ".", and then the Mac found no token in the whole text. With the top, a try costs at most
    /// about 8,200 steps. The third part takes at most 4,096 letters too: a find ends 4,096 letters into a longer run,
    /// in all three copies. Each find begins at a start of <see cref="TokenStartPattern"/> (<see cref="Finds"/>).</summary>
    internal const string TokenPattern = @"\beyJ[A-Za-z0-9_-]{8,4096}\.eyJ[A-Za-z0-9_-]{8,4096}\.[A-Za-z0-9_-]{8,4096}";
    internal const string TokenStartPattern = @"\beyJ";

    /// <summary>The most letters of one part of a signed token, as <see cref="TokenPattern"/> writes it.</summary>
    private const int TokenPartMost = 4096;

    /// <summary>A run that can be a key with no shape of its own: base64 and URL-safe letters, at least 32 of them.</summary>
    internal const string RunPattern = @"[A-Za-z0-9+/=_-]{32,4096}";

    /// <summary>The literal start of each shape of <see cref="ShapePatterns"/>, which every find of it begins with, in
    /// their order: the hub's <c>KEY_SHAPE_HEADS</c>. Each shape's pattern begins with `\b` and its start
    /// (<see cref="Compile"/> checks it).</summary>
    internal static readonly string[] ShapeHeads =
    [
        "sk-", "(?:sk|rk)_", "whsec_", "gh[pousr]_", "github_pat_", "glpat-", "xox[abposr]-", "xapp-", "(?:AKIA|ASIA)",
        "AIza", @"SG\.", "(?:hf|gsk|r8|npm|xai|pplx|tvly|lin_api|shpat|shpss|dop_v1)_", "(?:xai|pplx)-",
    ];

    /// <summary>One shape that begins with `\b` and a literal start, as .NET runs it: <c>Starts</c>, its start alone,
    /// which .NET finds with its fast search for a literal, and <c>Anchored</c>, its pattern without the `\b` at its
    /// start or its end, tried at one place; <see cref="Boundary"/> checks each `\b` as ICU does (<c>After</c>: the
    /// pattern ends with one). <c>SkipsRun</c>: a failed try leaves out later starts (<see cref="Finds"/>).</summary>
    private sealed record Shape(Regex Starts, Regex Anchored, bool After, bool SkipsRun);

    /// <summary>The shapes of <see cref="ShapePatterns"/>, then the signed token.</summary>
    private static readonly Shape[] Shapes = CompileAll();

    private static readonly Regex PrivateHead = new(PrivateHeadPattern, RegexOptions.CultureInvariant);
    private static readonly Regex PrivateEnd = new(@"\G" + PrivateEndPattern, RegexOptions.CultureInvariant);
    private static readonly Regex PrivateEnds = new(PrivateEndsPattern, RegexOptions.CultureInvariant);

    private static readonly Regex Run = new(RunPattern, RegexOptions.CultureInvariant);

    /// <summary>Each shape of <see cref="ShapePatterns"/> with its start, then the signed token. A shape with no start
    /// would not run at all (a zip leaves it out), so a count that differs stops here.</summary>
    private static Shape[] CompileAll()
    {
        if (ShapePatterns.Length != ShapeHeads.Length)
            throw new InvalidOperationException($"{ShapePatterns.Length} shapes and {ShapeHeads.Length} starts of shapes");
        return [.. ShapePatterns.Zip(ShapeHeads, (pattern, head) => Compile(pattern, head, skipsRun: false)),
                Compile(TokenPattern, TokenStartPattern[2..], skipsRun: true)];
    }

    /// <summary>One shape that begins with `\b` and <paramref name="head"/>. With <paramref name="skipsRun"/> (the
    /// signed token), each of its three parts has the top that the skip rule of <see cref="Finds"/> counts with,
    /// <see cref="TokenPartMost"/>: a top in the pattern that differs from it skips starts that can match.</summary>
    private static Shape Compile(string pattern, string head, bool skipsRun)
    {
        var top = "{8," + TokenPartMost + "}";
        if (skipsRun && pattern.Split(top).Length - 1 != 3)
            throw new InvalidOperationException($"a signed token whose three parts do not each have {top}: " + pattern);
        var after = pattern.EndsWith(@"\b", StringComparison.Ordinal);
        if (!pattern.StartsWith(@"\b", StringComparison.Ordinal))
            throw new InvalidOperationException("a shape that does not begin with a word boundary: " + pattern);
        var body = pattern[2..^(after ? 2 : 0)];
        if (body.Contains(@"\b", StringComparison.Ordinal))
            throw new InvalidOperationException("a word boundary inside a shape: " + pattern);
        if (!body.StartsWith(head, StringComparison.Ordinal))
            throw new InvalidOperationException("a shape that does not begin with its start: " + pattern);
        return new Shape(new Regex(head, RegexOptions.CultureInvariant), new Regex(@"\G" + body, RegexOptions.CultureInvariant),
                         after, skipsRun);
    }

    /// <summary>**Each find of each key with a shape of its own**, by shape, each in the order of the text (FleetCore's
    /// <c>shapeFinds</c>): a private key (<see cref="PrivateKeys"/>), each shape of <see cref="ShapePatterns"/>, and a
    /// signed token. Each find is the one that a plain search of its shape gives, as NSRegularExpression gives it: the
    /// first match at or after the end of the one before.</summary>
    private static IEnumerable<IEnumerable<(int Start, int Length)>> ShapeFinds(string text)
    {
        yield return PrivateKeys(text);
        foreach (var shape in Shapes) yield return Finds(shape, text);
    }

    /// <summary>**The finds of one shape whose word boundaries hold where ICU, the Mac's regular expressions, sees them.**
    /// A boundary is zero-width, so the first place that passes gives the match that ICU gives. The shape is tried only
    /// where its start is and ICU's boundary holds, in place (the hub's <c>key_shape_finds_by_start</c>, 25 November
    /// 2026): a search from each place ran the shape's tail over the whole run at each start whose boundary failed, so
    /// <c>"ask-"</c> repeated took minutes for a megabyte.
    ///
    /// A failed try of the signed token leaves out the later starts that fail too (<c>" " + "eyJ-"</c> repeated read the
    /// run again from each start). Let e be the end of the run of <c>[A-Za-z0-9_-]</c> that begins at the start s: no
    /// letter of the run is ".", so the first part of each start in the run ends at e. When the first part at s has at
    /// most 4,096 letters (e - s - 3), each later start in the run fails too (the same rest after e, a shorter first
    /// part), and the walk goes on at e. When it has more, a later start whose first part has at most 4,096 letters can
    /// match, so the walk goes on at the first of them, e - 4,099 (<c>" eyJ" + 5,000 letters + "-eyJ…"</c> holds a token
    /// after the "-"). The same walk in the hub's and the Mac's copies; the finds stay those of a plain search.</summary>
    private static IEnumerable<(int Start, int Length)> Finds(Shape shape, string text)
    {
        for (var at = 0; at < text.Length; )
        {
            var head = shape.Starts.Match(text, at);
            if (!head.Success) yield break;
            // The next start can begin inside this one: the search goes on from the unit after it.
            var start = head.Index;
            at = start + 1;
            // A start after an ASCII letter, digit or "_" has no boundary for ICU either: every start begins with an
            // ASCII letter.
            if (start > 0 && IsAsciiWord(text[start - 1]) || !Boundary(text, start)) continue;
            var match = shape.Anchored.Match(text, start);
            if (match.Success)
            {
                if (shape.After && !Boundary(text, match.Index + match.Length)) continue;
                yield return (match.Index, match.Length);
                at = match.Index + match.Length;
            }
            else if (shape.SkipsRun)
            {
                var end = RunEnd(text, start);
                at = end - start - 3 <= TokenPartMost ? end : end - TokenPartMost - 3;
            }
        }
    }

    /// <summary>**The private keys of a text in one pass**, as the hub's <c>key_private_finds</c> and FleetCore's
    /// <c>privateKeys</c> find them: the first header from the end of the find before, with the first END line that
    /// begins at or after the header's end and at most <see cref="PrivateMost"/> UTF-16 units after it, else the header
    /// alone. Each start of an END line is found once, and the first one after each header by a binary search. The lazy
    /// search (<c>[\s\S]{0,20000}?</c>) read up to 20,000 units after each header, so a megabyte of headers with no END
    /// line took seconds; and ICU counted its 20,000 in code points, so a block of more than 10,000 emoji was one part on
    /// the Mac and the header alone here and on the hub (the validator's N2, 28 November 2026).</summary>
    private static IEnumerable<(int Start, int Length)> PrivateKeys(string text)
    {
        List<int>? ends = null;
        for (var at = 0; ; )
        {
            var header = PrivateHead.Match(text, at);
            if (!header.Success) yield break;
            ends ??= PrivateEnds.Matches(text).Select(m => m.Index).ToList();
            var after = header.Index + header.Length;
            var end = after;
            var next = ends.BinarySearch(after);
            if (next < 0) next = ~next;
            if (next < ends.Count && ends[next] - after <= PrivateMost && PrivateEnd.Match(text, ends[next]) is { Success: true } line)
                end = line.Index + line.Length;
            yield return (header.Index, end - header.Index);
            at = end;
        }
    }

    /// <summary>Whether <paramref name="range"/> overlaps one of <paramref name="ranges"/>, which do not overlap each
    /// other and are in the order of the text: the first of them that ends after <paramref name="range"/> begins is the
    /// only one that can.</summary>
    private static bool Overlaps((int Start, int Length) range, List<(int Start, int Length)> ranges)
    {
        int low = 0, high = ranges.Count;
        while (low < high)
        {
            var middle = low + (high - low) / 2;
            if (ranges[middle].Start + ranges[middle].Length > range.Start) high = middle;
            else low = middle + 1;
        }
        return low < ranges.Count && ranges[low].Start < range.Start + range.Length;
    }

    /// <summary>**ICU's `\b`** (its isWordBoundary): no boundary before a joiner that it looks past
    /// (<see cref="Skipped"/>: the marks, the format characters such as a zero-width space or joiner, the spacing marks of
    /// Grapheme_Extend and Apple's private-use joiners); else a boundary where a word character (<see cref="IsWord"/>)
    /// meets a character that is none, with the joiners before the place skipped. .NET's own `\b` reads a combining mark
    /// as a word character, a format character as none, and half of a pair as none, so a key after " \u0301", after
    /// "a\u200B" or after a letter outside the first plane was held on the Mac and not here.</summary>
    internal static bool Boundary(string text, int at)
    {
        var here = false;
        if (at < text.Length)
        {
            var rune = RuneAt(text, at);
            if (Skipped(rune)) return false;
            here = IsWord(rune);
        }
        var before = false;
        for (var end = at; end > 0; )
        {
            Rune rune;
            if (end >= 2 && char.IsLowSurrogate(text[end - 1]) && char.IsHighSurrogate(text[end - 2]))
            {
                rune = new Rune(text[end - 2], text[end - 1]);
                end -= 2;
            }
            else
            {
                rune = char.IsSurrogate(text[end - 1]) ? Rune.ReplacementChar : new Rune(text[end - 1]);
                end -= 1;
            }
            if (Skipped(rune)) continue;
            before = IsWord(rune);
            break;
        }
        return here != before;
    }

    private static bool IsAsciiWord(char c) => c is (>= 'A' and <= 'Z') or (>= 'a' and <= 'z') or (>= '0' and <= '9') or '_';

    /// <summary>The end of the run of <c>[A-Za-z0-9_-]</c> that begins at <paramref name="start"/>.</summary>
    private static int RunEnd(string text, int start)
    {
        var end = start;
        while (end < text.Length && text[end] is (>= 'A' and <= 'Z') or (>= 'a' and <= 'z') or (>= '0' and <= '9') or '_' or '-') end++;
        return end;
    }

    private static Rune RuneAt(string text, int at) =>
        Rune.TryGetRuneAt(text, at, out var rune) ? rune : Rune.ReplacementChar;

    /// <summary>**A scalar that ICU's boundary looks past**, as measured on the Mac that wrote the shared vectors
    /// (<see cref="BoundarySkips"/>, <c>tables.boundary_skips</c>): the marks that do not stand alone, the format
    /// characters, every character of Grapheme_Extend (a spacing one too, such as U+09BE or U+1D165) and Apple's
    /// private-use joiners (U+F870-F87F, U+F884-F899, U+F89F). Not .NET's own Unicode data, which has none of the last two
    /// kinds (the Door area's reader, 25 November 2026).</summary>
    private static bool Skipped(Rune rune) => InRanges(rune.Value, BoundarySkips);

    /// <summary><paramref name="value"/> is in one of <paramref name="ranges"/>, which are in order and do not touch.</summary>
    private static bool InRanges(int value, (int First, int Last)[] ranges)
    {
        int low = 0, high = ranges.Length - 1;
        while (low <= high)
        {
            var middle = low + (high - low) / 2;
            if (value < ranges[middle].First) high = middle - 1;
            else if (value > ranges[middle].Last) low = middle + 1;
            else return true;
        }
        return false;
    }

    /// <summary>**A word character as ICU reads one**: a scalar that ICU's <c>\w</c> matches on the Mac that wrote the
    /// shared vectors (<see cref="WordCharacters"/>, <c>tables.word</c>): letters, letter numbers, marks, digits,
    /// connector punctuation, the zero-width joiner and non-joiner, the circled and squared Latin letters, and Apple's
    /// private-use letters. Not .NET's own Unicode data, which reads Apple's private-use letters (such as U+F882) as no
    /// letter and may lack the newest letters (Unicode 17's, such as U+A7CE), so that it saw a boundary between such a
    /// letter and a key, where the Mac sees none. Half of a pair (U+FFFD here) is none.</summary>
    private static bool IsWord(Rune rune) => InRanges(rune.Value, WordCharacters);

    /// <summary>The patterns as written, by the name of the <c>static let</c> of KeyInText.swift that holds each (the 13
    /// shapes of a plain search are its <c>patterns</c>, in their order): what the test compares with FleetCore's
    /// file.</summary>
    internal static IReadOnlyDictionary<string, IReadOnlyList<string>> Patterns => new Dictionary<string, IReadOnlyList<string>>
    {
        ["patterns"] = ShapePatterns,
        ["privateHead"] = [PrivateHeadPattern],
        ["privateEnd"] = [PrivateEndPattern],
        ["privateEnds"] = [PrivateEndsPattern],
        ["token"] = [TokenPattern],
        ["tokenStart"] = [TokenStartPattern],
        ["run"] = [RunPattern],
    };

    /// <summary>**The finds of the keys with a shape of their own that count**, in the order of the text (FleetCore's
    /// <c>shaped</c>): each find of each shape, in the order of <see cref="ShapeFinds"/>, that overlaps no find of a
    /// shape before it. The finds of one shape do not overlap each other, so each shape's finds merge into the list once,
    /// and the list stays in the order of the text. <see cref="First"/> takes the first of them, so it is the first part
    /// of <see cref="All"/> (Readers A and B, 28 November 2026: "glpat-sk-…" gave the GitLab find from the first and the
    /// OpenAI find from all, because each shape's first find was compared by its place alone).</summary>
    private static List<(int Start, int Length)> Shaped(string text)
    {
        var shaped = new List<(int Start, int Length)>();
        foreach (var finds in ShapeFinds(text))
        {
            var own = finds.Where(find => !Overlaps(find, shaped)).ToList();
            if (own.Count == 0) continue;
            shaped.AddRange(own);
            shaped.Sort((one, other) => one.Start.CompareTo(other.Start));
        }
        return shaped;
    }

    /// <summary>The first part of <paramref name="text"/> that looks like a key (its first UTF-16 unit and its count of
    /// them), or null: the first part of <see cref="All"/>.</summary>
    public static (int Start, int Length)? First(string text)
    {
        var shaped = Shaped(text);
        (int Start, int Length)? found = shaped.Count > 0 ? shaped[0] : null;
        // A run comes first only when it ends before the key with a shape begins: a run that holds that key is no better
        // a guess at it, and `NAME=sk-…` is the key and not its name.
        var read = new Words(text);
        foreach (Match match in Run.Matches(text))
        {
            if (found is { } key && match.Index + match.Length > key.Start) continue;
            var value = Assigned(match.Index, match.Length, text);
            if (value.Length >= 32 && !read.InPicture(value.Start, value.Length) && !read.InAddressPath(value.Start) &&
                LooksRandom(text.Substring(value.Start, value.Length)))
            {
                found = value;
                break;
            }
        }
        return found;
    }

    /// <summary>**Every part of <paramref name="text"/> that looks like a key** (FleetCore's <c>all</c>, the hub's
    /// <c>keys_in_text</c>), each as its first UTF-16 unit and its count of them, in the order of the text: each key with a
    /// shape of its own, and each run that reads as random outside of them (<see cref="First"/> finds one). A find that
    /// overlaps a find of a shape before it (in the order of <see cref="ShapeFinds"/>) is no part of its own, and a run
    /// that holds a key with a shape is that key. These are the parts that a knowledge file's "Keep it" hashes for the
    /// hub (<c>key_kept</c>); the PC writes no knowledge file yet, so only the shared vectors' <c>parts</c> read it.</summary>
    public static IReadOnlyList<(int Start, int Length)> All(string text)
    {
        var shaped = Shaped(text);
        var found = new List<(int Start, int Length)>(shaped);
        var read = new Words(text);
        foreach (Match match in Run.Matches(text))
        {
            var value = Assigned(match.Index, match.Length, text);
            if (value.Length >= 32 && !Overlaps(value, shaped) && !read.InPicture(value.Start, value.Length) &&
                !read.InAddressPath(value.Start) && LooksRandom(text.Substring(value.Start, value.Length)))
                found.Add(value);
        }
        found.Sort((one, other) => one.Start.CompareTo(other.Start));
        return found;
    }

    /// <summary>Whether <paramref name="text"/> holds something that looks like a key.</summary>
    public static bool Contains(string text) => First(text) is not null;

    /// <summary>**A knowledge file's text as the hub saves it** (FleetCore's <c>savedForm</c>, the hub's
    /// <c>knowledge_saved_text</c>): one "\n" for each line end ("\r\n" and "\r"), and a space for each other control
    /// character (U+0000-0008, U+000B-001F and U+007F-009F; a tab and "\n" stay). A knowledge file's check, and the
    /// parts that he keeps with "Keep it", read this form, as the hub checks it: in the raw text a private key's lines can
    /// end in "\r\n", and U+001F joins words that the saved file parts. Each other guard (a chat, a request's answer, the
    /// field of Needs clarification) reads the raw text. The PC writes no knowledge file yet, so nothing calls this; it
    /// is here, held to the shared vectors' <c>saved</c> cases, for the day it does.</summary>
    public static string SavedForm(string text)
    {
        var saved = new StringBuilder(text.Length);
        var afterReturn = false;
        foreach (var unit in text)
        {
            if (afterReturn && unit == '\n')
            {
                // "\r\n": the "\n" of its "\r"
                afterReturn = false;
                continue;
            }
            afterReturn = unit == '\r';
            if (unit == '\r') saved.Append('\n');
            else if (unit <= (char)0x08 || unit is >= (char)0x0B and <= (char)0x1F || unit is >= (char)0x7F and <= (char)0x9F) saved.Append(' ');
            else saved.Append(unit);
        }
        return saved.ToString();
    }

    /// <summary>The part of a run after its last `=` that is not base64's padding: the value of `NAME=value`, or the run.</summary>
    internal static (int Start, int Length) Assigned(int start, int length, string text)
    {
        var body = text.Substring(start, length).TrimEnd('=');
        var sign = body.LastIndexOf('=');
        if (sign < 0) return (start, length);
        var skip = sign + 1;
        return (start + skip, length - skip);
    }

    /// <summary>A run that reads as random: capitals, small letters and digits all three, not a path, about as varied as
    /// random letters are, changing between them as often, and with few runs of small letters that read as words. A name
    /// in camel case, a hash in hex, a path and a UUID are none of these. Of random runs of 32 letters and digits, about 1
    /// in 40 passes as not random; of longer ones, almost none.</summary>
    internal static bool LooksRandom(string run)
    {
        var scalars = run.EnumerateRunes().ToArray();
        if (scalars.Length < 32 || run.StartsWith('/') || run.Contains("//", StringComparison.Ordinal)) return false;
        var kinds = scalars.Select(Kind).ToArray();
        if (!kinds.Contains(0) || !kinds.Contains(1) || !kinds.Contains(2)) return false;
        var counts = new Dictionary<Rune, int>();
        foreach (var scalar in scalars) counts[scalar] = counts.GetValueOrDefault(scalar) + 1;
        double total = scalars.Length;
        var entropy = 0.0;
        foreach (var count in counts.Values)
        {
            var share = count / total;
            entropy -= share * Math.Log2(share);
        }
        var changes = kinds.Zip(kinds.Skip(1)).Count(pair => pair.First != pair.Second) / (total - 1);
        // The letters that stand in runs of four or more small letters: most of a name, little of a key.
        int wordy = 0, small = 0;
        foreach (var kind in kinds.Append(0))
        {
            if (kind == 1) { small++; continue; }
            if (small >= 4) wordy += small;
            small = 0;
        }
        return entropy >= 4.2 && changes >= 0.4 && wordy / total < 0.4;
    }

    /// <summary>**Apple's whitespacesAndNewlines**, as measured on the Mac that wrote the shared vectors
    /// (<see cref="Breaks"/>, <c>tables.breaks</c>: U+0009-000D, U+0020, U+0085, U+00A0, U+1680, U+2000-200B, U+2028,
    /// U+2029, U+202F, U+205F and U+3000), not .NET's own whitespace (which lacks U+200B).</summary>
    private static bool IsBreak(char c) => InRanges(c, Breaks);

    /// <summary>**The words of a text, read once from its first unit to its last** (FleetCore's <c>Words</c>, d739adb48):
    /// each run read its word back to the space before it, so a long word, such as a picture's data in a Markdown file,
    /// took seconds for a megabyte. A word reaches from the last whitespace (<see cref="IsBreak"/>) or half of a pair
    /// before a place, as a run's word was read (the Mac reads one UTF-16 unit as a scalar, which stops at half of a
    /// pair); each place asked for is at or after the one before.</summary>
    internal struct Words(string text)
    {
        private const string ImageMark = "data:image/", Base64Mark = ";base64,";

        /// <summary>The part of a picture's address that <see cref="at"/> stands in (<see cref="Read"/>): its media type
        /// after "data:image/" (<see cref="Picture.Type"/>), or its base64 after ";base64," (<see cref="Picture.Data"/>).</summary>
        private enum Picture { None, Type, Data }

        /// <summary>The units read: up to here.</summary>
        private int at;
        private Picture picture;
        /// <summary>Of the word that begins at <see cref="word"/>: the end of its first <c>://</c>, and the place of the
        /// first <c>?</c> or <c>#</c> after it, as the words before a run were searched; found once for the whole word
        /// (<see cref="Facts"/>).</summary>
        private int word = -1;
        private int? scheme, query;

        /// <summary>The first unit of the word that the next unread unit stands in.</summary>
        public int Start { get; private set; }

        /// <summary>**Whether a run stands in the base64 of a picture's <c>data:</c> address** (in a Markdown or HTML
        /// file: <c>![logo](data:image/png;base64,…)</c>), whose letters read as random and are no key. All of this, in
        /// one word:
        /// 1. "data:image/", then ";base64,", and between them only the units of a media type and its parameters: A-Z,
        ///    a-z, 0-9 and <c>. + - _ ; = %</c>;
        /// 2. from just after ";base64," to the run, only base64's letters: A-Z, a-z, 0-9, "+" and "/";
        /// 3. the run itself is base64: those letters, and "=" only at its end.
        /// Any other unit ends the picture for good, "=" too: a later ";base64," of the word opens nothing until another
        /// "data:image/" (25 November 2026: <c>…=","k":"x;base64,RUN</c> and <c>…=token=RUN</c> were let through). So a
        /// comma, a quote, a bracket or a colon before ";base64,", and a run right after the "=" of a picture, are read as
        /// any text, as is a <c>data:</c> address of another kind. A picture longer than one run (4,096 letters) stays a
        /// picture in each of its runs. A key with a shape of its own is found there all the same. The same rule in each
        /// port of <c>app/vectors/key-in-text.json</c>.
        ///
        /// What it still lets through: a random run, and a key whose shape needs a word boundary at its start or its end
        /// (AWS, Google, SendGrid), that is base64 letters and touches a picture's letters with no mark between: it reads
        /// as more of the picture, at any length (the rule before 24 November 2026 held it from 32 letters). So a key
        /// that is the whole of a picture's data (<c>data:image/png;base64,&lt;key&gt;</c>), a key at the start of the
        /// data with letters of the picture after it, and a key joined to them with "+" or "/", which are base64's letters
        /// too. After "=", a quote, a bracket or a space every key is found again, and a run with "-" or "_" in it is no
        /// base64 (3).
        ///
        /// What it holds that is no key, by choice: a picture whose base64 a "-" or "_" follows with no mark between, as
        /// the end of an HTML comment (<c>data:image/png;base64,…--&gt;</c>): the run holds them, so it is no base64 (3).
        /// He can keep it with "Keep it".</summary>
        public bool InPicture(int location, int length)
        {
            Read(location);
            if (picture != Picture.Data) return false;
            // a run's value holds "=" only at its end (Assigned); this holds the rule also for a caller that does not
            var padding = false;
            for (var index = location; index < location + length; index++)
            {
                var unit = text[index];
                if (unit == '=') padding = true;
                else if (padding || !IsLetter(unit)) return false;
            }
            return true;
        }

        /// <summary>**Whether a run that begins at <paramref name="location"/> stands in the path of a web address**,
        /// where the id of a document, a file or a commit reads as random and is no key: after the word's first
        /// <c>://</c> and before its query or fragment (<c>?</c> or <c>#</c>). A run in a query (<c>?key=…</c>) is looked
        /// at, and a key with a shape of its own is found anywhere. The word's <c>://</c> and its <c>?</c> or <c>#</c>
        /// are found once for all its runs (each run searched its word up to itself, so a line of thousands of hashes or
        /// ids took minutes); a find before the run's start is a find of the words before it, because whether it counts
        /// reads only the unit after it (<see cref="Stands"/>).</summary>
        public bool InAddressPath(int location)
        {
            Read(location);
            if (word != Start) Facts();
            if (scheme is not { } after || after > location) return false;
            return query is not { } mark || mark >= location;
        }

        /// <summary>The word's first <c>://</c> that counts, and the first <c>?</c> or <c>#</c> that counts after it
        /// (<see cref="Stands"/>): read once from the word's start to its end, as the hub's port reads them
        /// (<c>key_word_facts</c>).</summary>
        private void Facts()
        {
            word = Start;
            scheme = null;
            query = null;
            var end = Start;
            while (end < text.Length && !Stops(text[end])) end++;
            for (var index = Start; index + 3 <= end; index++)
            {
                if (text[index] == ':' && text[index + 1] == '/' && text[index + 2] == '/' && Stands(index + 3, end))
                {
                    scheme = index + 3;
                    break;
                }
            }
            if (scheme is not { } from) return;
            for (var mark = from; mark < end; mark++)
            {
                if (text[mark] is '?' or '#' && Stands(mark + 1, end))
                {
                    query = mark;
                    return;
                }
            }
        }

        /// <summary>**Whether a find that ends before unit <paramref name="at"/> counts**: not when that unit joins the find's
        /// last character (<see cref="ExtendsFind"/>), as Foundation's search read the words before a run, whatever came
        /// after them. Half of a pair stands. The same in the Mac's and the hub's ports (<c>stands</c>,
        /// <c>key_stands</c>).</summary>
        private readonly bool Stands(int at, int end) => at >= end || !ExtendsFind(text[at]);

        /// <summary>**A unit that joins the character before it, so that a find of <c>://</c>, <c>?</c> or <c>#</c> before it
        /// does not count**, as Foundation's search reads it: one of the 1,141 units of the first plane that the Mac which
        /// wrote the shared vectors measured (<see cref="AddressMarks"/>, <c>tables.address_marks</c>): every non-spacing
        /// and enclosing mark, U+200C, the spacing marks of Grapheme_Extend, and the marks that Unicode 16 and 17 added.
        /// Not .NET's own Unicode data, which may lack the newest ones (the validator's M1: "https://" + U+1ACF + "x/" +
        /// RUN). Half of a pair is no mark.</summary>
        internal static bool ExtendsFind(char unit) => InRanges(unit, AddressMarks);

        /// <summary>Reads up to <paramref name="location"/>, where the run begins; <see cref="Start"/> is then its word's
        /// first unit.</summary>
        private void Read(int location)
        {
            while (at < location)
            {
                var unit = text[at];
                if (Stops(unit))
                {
                    Start = at + 1;
                    picture = Picture.None;
                }
                else
                {
                    switch (picture)
                    {
                        case Picture.Type:
                            // ";base64," cannot reach back into "data:image/", which holds no ";"
                            if (Ends(at, Base64Mark)) picture = Picture.Data;
                            else if (!IsType(unit)) picture = Picture.None;
                            break;
                        case Picture.Data:
                            // "=" ends the base64 too: what follows it is no picture
                            if (!IsLetter(unit)) picture = Picture.None;
                            break;
                    }
                    // the ":" of "data:image/" ended any picture before it, so this begins a picture of its own
                    if (picture == Picture.None && Ends(at, ImageMark)) picture = Picture.Type;
                }
                at++;
            }
        }

        /// <summary>The units up to <paramref name="index"/> end with <paramref name="mark"/>.</summary>
        private readonly bool Ends(int index, string mark) =>
            index + 1 >= mark.Length && text.AsSpan(index + 1 - mark.Length, mark.Length).SequenceEqual(mark);

        /// <summary>A unit that ends a word: Apple's whitespace (<see cref="IsBreak"/>), or half of a pair, where the walk
        /// back from a run stopped.</summary>
        private static bool Stops(char unit) => char.IsSurrogate(unit) || IsBreak(unit);

        /// <summary>Base64's letters, without its "=".</summary>
        private static bool IsLetter(char c) => c is (>= 'A' and <= 'Z') or (>= 'a' and <= 'z') or (>= '0' and <= '9') or '+' or '/';

        /// <summary>The units of a media type and its parameters (<c>image/svg+xml;charset=utf-8</c>).</summary>
        private static bool IsType(char c) =>
            c is (>= 'A' and <= 'Z') or (>= 'a' and <= 'z') or (>= '0' and <= '9') or '.' or '+' or '-' or '_' or ';' or '=' or '%';
    }

    private static int Kind(Rune scalar) => scalar.Value switch
    {
        >= 'A' and <= 'Z' => 0,
        >= 'a' and <= 'z' => 1,
        >= '0' and <= '9' => 2,
        _ => 3,
    };
}
