using System;
using System.Collections.Frozen;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;

namespace Founderizer.Core.Members;

/// <summary>What a typed or pasted code is (a-join-wire.md section 3): the code, a typing fault, or a text that is not
/// whole yet.</summary>
public enum TypedCodeKind
{
    /// <summary>8 upper-case letters with a right check letter: it goes on to <c>find</c>.</summary>
    Code,
    /// <summary>The line "This code has a typing fault. Check it.", and no call goes out.</summary>
    Fault,
    /// <summary>Nothing shows yet.</summary>
    Short,
}

/// <summary>The result of <see cref="SharedLinkTyped.Code"/>: its kind, and the code's 8 letters for
/// <see cref="TypedCodeKind.Code"/>.</summary>
public readonly record struct TypedCode(TypedCodeKind Kind, string? Value)
{
    public static readonly TypedCode Fault = new(TypedCodeKind.Fault, null);
    public static readonly TypedCode Short = new(TypedCodeKind.Short, null);
}

/// <summary>**The typed forms of the join** (a-join-wire.md section 3; the Mac's <c>SharedLinkTyped</c>, the hub's
/// <c>teams_links.py</c>): what a person types or pastes, read in one way on each end, as the shared vectors' group
/// <c>join2</c> (<c>typed</c>, <c>typed_numbers</c>, <c>typed_checks</c>) holds it. A text is read as code points, never as
/// UTF-16 units; a lone surrogate is one code point of its own, as Python reads it. Only <c>a</c> to <c>z</c> become
/// upper case, by their code points, and every list is a fixed list of code points, so each end computes the same with
/// no table of Unicode.</summary>
public static class SharedLinkTyped
{
    /// <summary>The 20 letters of a code (no vowel and no Y), in their order: a letter's place gives the check letter.</summary>
    public const string Alphabet = "BCDFGHJKLMNPQRSTVWXZ";

    /// <summary>The weights of the code's first 7 letters: the check letter has the place (Σ weight × place) mod 20.</summary>
    public static readonly IReadOnlyList<int> Weights = [3, 1, 7, 9, 11, 17, 13];

    /// <summary>Step 0: a text that holds one of these direction controls is a fault (the screen could show its letters in
    /// another order than the text has).</summary>
    public static readonly FrozenSet<int> Direction =
        new[] { 0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069 }.ToFrozenSet();

    /// <summary>Step 1: the invisible characters, which the clean text has none of.</summary>
    public static readonly FrozenSet<int> Invisible = new[] { 0x00AD, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF }.ToFrozenSet();

    /// <summary>Step 1: the spaces, which the reduced text has none of.</summary>
    public static readonly FrozenSet<int> Spaces =
        new[] { 0x000A, 0x000C, 0x000D, 0x001C, 0x001D, 0x001E, 0x0020, 0x0085, 0x00A0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003,
                0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 }.ToFrozenSet();

    /// <summary>Step 1: the dashes, which the reduced text has none of.</summary>
    public static readonly FrozenSet<int> Dashes =
        new[] { 0x002D, 0x058A, 0x05BE, 0x1400, 0x1806, 0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2015, 0x2212, 0x2E17, 0x2E1A,
                0x2E3A, 0x2E3B, 0x2E40, 0x2E5D, 0x301C, 0x3030, 0x30A0, 0xFE31, 0xFE32, 0xFE58, 0xFE63, 0xFF0D }.ToFrozenSet();

    /// <summary>Step 3: the one character at most that can stand between the two groups of a code in a pasted message.</summary>
    public static readonly FrozenSet<int> Separators =
        new[] { 0x0020, 0x00A0, 0x002D, 0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2212 }.ToFrozenSet();

    /// <summary>The digits of a typed number (the owner's answer to q29: "48291 37506").</summary>
    public const int NumberDigits = 10;

    /// <summary>The digits of the check (section 5b).</summary>
    public const int CheckDigits = 4;

    /// <summary>**The typed code** (section 3, steps 0 to 3): a direction control is a fault; else the typed form, when
    /// the reduced text has 8 code letters or fewer (fewer is <see cref="TypedCodeKind.Short"/>); else the rule of a pasted
    /// message, on the clean text: each candidate with a right check letter must give the same code.</summary>
    public static TypedCode Code(string text)
    {
        var points = CodePoints(text);
        if (points.Any(Direction.Contains)) return TypedCode.Fault;
        var clean = points.Where(point => !Invisible.Contains(point)).ToArray();
        var reduced = clean.Where(point => !Spaces.Contains(point) && !Dashes.Contains(point)).ToArray();
        if (reduced.Length <= 8 && reduced.All(IsCodeLetter))
        {
            if (reduced.Length < 8) return TypedCode.Short;
            var typed = reduced.Select(Upper).ToArray();
            return RightCheckLetter(typed) ? new TypedCode(TypedCodeKind.Code, Text(typed)) : TypedCode.Fault;
        }
        var found = new HashSet<string>(StringComparer.Ordinal);
        for (var start = 0; start < clean.Length; start++)
        {
            if (start > 0 && IsAsciiLetterOrDigit(clean[start - 1])) continue;
            if (Letters(clean, start) is not { } first) continue;
            var next = start + 4;
            if (next < clean.Length && Separators.Contains(clean[next])) next++;
            if (Letters(clean, next) is not { } second) continue;
            if (next + 4 < clean.Length && IsAsciiLetterOrDigit(clean[next + 4])) continue;
            int[] candidate = [.. first, .. second];
            if (RightCheckLetter(candidate)) found.Add(Text(candidate));
        }
        return found.Count == 1 ? new TypedCode(TypedCodeKind.Code, found.First()) : TypedCode.Fault;
    }

    /// <summary>**The typed number** (section 3): the reduced text of step 1, which must be exactly 10 ASCII digits; null
    /// for each other text (9 or 11 digits, a letter, a digit of another script), which counts no wrong try.</summary>
    public static string? Number(string typed) => Digits(typed, NumberDigits);

    /// <summary>**The check's 4 digits** (sections 3 and 5b), in the same form as a number: null for a value of another
    /// form, which counts no wrong value.</summary>
    public static string? Check(string typed) => Digits(typed, CheckDigits);

    /// <summary>A code as a person reads it: its two groups with a hyphen ("KTPD-QXMJ").</summary>
    public static string ShownCode(string code) => code.Length == 8 ? code[..4] + "-" + code[4..] : code;

    /// <summary>A number as a person reads it: its two groups of 5 with a space ("48291 37506").</summary>
    public static string ShownNumber(string number) => number.Length == NumberDigits ? number[..5] + " " + number[5..] : number;

    /// <summary>The code points of a text: a pair of surrogates is one, and a lone surrogate is one of its own.</summary>
    internal static int[] CodePoints(string text)
    {
        var points = new List<int>(text.Length);
        for (var i = 0; i < text.Length; i++)
        {
            if (char.IsHighSurrogate(text[i]) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1]))
            {
                points.Add(char.ConvertToUtf32(text[i], text[i + 1]));
                i++;
            }
            else
            {
                points.Add(text[i]);
            }
        }
        return [.. points];
    }

    private static string? Digits(string typed, int count)
    {
        var points = CodePoints(typed);
        if (points.Any(Direction.Contains)) return null; // step 0, as for a code: the screen could show the digits in another order
        var reduced = points.Where(point => !Invisible.Contains(point) && !Spaces.Contains(point) && !Dashes.Contains(point)).ToArray();
        return reduced.Length == count && reduced.All(point => point is >= '0' and <= '9') ? Text(reduced) : null;
    }

    private static bool IsCodeLetter(int point) => Upper(point) is var upper && upper < 0x80 && Alphabet.Contains((char)upper);

    /// <summary><c>a</c> to <c>z</c> as <c>A</c> to <c>Z</c>, by their code points; each other one as it is.</summary>
    private static int Upper(int point) => point is >= 'a' and <= 'z' ? point - 0x20 : point;

    private static bool IsAsciiLetterOrDigit(int point) => point is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or >= '0' and <= '9';

    /// <summary>The 4 code letters at <paramref name="start"/>, in upper case, or null.</summary>
    private static int[]? Letters(int[] points, int start)
    {
        if (start + 4 > points.Length) return null;
        var four = points[start..(start + 4)];
        return four.All(IsCodeLetter) ? four.Select(Upper).ToArray() : null;
    }

    /// <summary>True for 8 upper-case code letters whose last is the check letter of the first 7.</summary>
    private static bool RightCheckLetter(int[] code)
    {
        if (code.Length != 8) return false;
        var sum = 0;
        for (var i = 0; i < 7; i++)
        {
            var place = Alphabet.IndexOf((char)code[i], StringComparison.Ordinal);
            if (place < 0) return false;
            sum += Weights[i] * place;
        }
        return Alphabet[sum % Alphabet.Length] == code[7];
    }

    private static string Text(IEnumerable<int> points)
    {
        var text = new StringBuilder();
        foreach (var point in points) text.Append((char)point);
        return text.ToString();
    }
}

/// <summary>**A name from the other side** (agent-sharing-spec.md 3.4, 6.2; the hub's <c>name_ok</c>), and the rule of a
/// text of the join page (a-join-wire.md section 10).</summary>
public static class SharedLinkNames
{
    /// <summary>Code points of a name from the other side at most (<c>from</c>, a name, a role, a person's and a
    /// company's name).</summary>
    public const int Most = 60;

    /// <summary>Code points of an agent's id in <c>list</c> at most: kept as text, and no path or key is made from it.</summary>
    public const int AgentMost = 64;

    /// <summary>Digit characters (Nd, Nl, No) that one text of the join page holds at most: so no number of the owner's
    /// length can stand in a name, and "Studio 54", "Level 2" and "Studio 2024" pass.</summary>
    public const int DigitsInText = 4;

    /// <summary>**True for a name as the spec takes it**: 1 to <paramref name="most"/> code points, not only spaces, and
    /// none of them a control, format or direction character, a separator of lines or paragraphs, a surrogate, a private
    /// one or one with no meaning yet. Such a name is refused, never cleaned.</summary>
    public static bool Ok(string text, int most = Most)
    {
        var points = SharedLinkTyped.CodePoints(text);
        if (points.Length < 1 || points.Length > most || text.Trim().Length == 0) return false;
        return points.All(point => Category(point) is not (UnicodeCategory.Control or UnicodeCategory.Format or
            UnicodeCategory.LineSeparator or UnicodeCategory.ParagraphSeparator or UnicodeCategory.Surrogate or
            UnicodeCategory.PrivateUse or UnicodeCategory.OtherNotAssigned));
    }

    /// <summary>A role from the other side: empty, or a name.</summary>
    public static bool RoleOk(string text) => text.Length == 0 || Ok(text);

    /// <summary>An agent's id from <c>list</c>: 1 to <see cref="AgentMost"/> code points by the names' rule.</summary>
    public static bool AgentOk(string text) => Ok(text, AgentMost);

    /// <summary>**True for a text of the join page** (a-join-wire.md section 10): at most 60 code points, and at most
    /// <see cref="DigitsInText"/> digit characters. An agent's <c>label</c> is no text of the page: the app never reads it.</summary>
    public static bool PageText(string text)
    {
        var points = SharedLinkTyped.CodePoints(text);
        return points.Length <= Most && points.Count(point => Category(point) is UnicodeCategory.DecimalDigitNumber or
            UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber) <= DigitsInText;
    }

    private static UnicodeCategory Category(int point) =>
        point is >= 0xD800 and <= 0xDFFF ? UnicodeCategory.Surrogate : CharUnicodeInfo.GetUnicodeCategory(point);
}
