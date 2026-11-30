#!/usr/bin/env python3
"""Writes CaseFold.cs beside this file: Python's str.casefold, the fold of the hub's compare of typed words with an
option's words (hub.door_answer_words; app/vectors/answer-words.json), where it differs from a rune's own lower case,
which the PC takes from .NET (Rune.ToLowerInvariant). .NET has no casefold: its lower case keeps the ligature "fi"
(U+FB01) and the micro sign (U+00B5), and has no fold of more than one character ("ss" for the sharp s). So the table
holds each code point whose casefold is not its lower case, or whose lower case is more than one character (U+0130,
which .NET's simple lower case cannot give). Run it with the hub's Python, whose Unicode version the file names:

    python3 app/windows/Founderizer.Core/make_case_fold.py
"""
import os
import sys
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
WIDTH = 116


def entries():
    for point in range(0x110000):
        if 0xD800 <= point <= 0xDFFF:
            continue
        char = chr(point)
        fold = char.casefold()
        if fold != char.lower() or len(char.lower()) > 1:
            yield point, fold


def main():
    items = [f"{point:X}:{' '.join(f'{ord(c):X}' for c in fold)}" for point, fold in entries()]
    lines, line = [], ""
    for item in items:
        if line and len(line) + len(item) + 1 > WIDTH - 10:
            lines.append(line)
            line = ""
        line += item + ";"
    lines.append(line)
    table = "\n".join(f'        "{l}" +' for l in lines)[:-2] + ";"
    version = unicodedata.unidata_version
    text = f'''using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace Founderizer.Core;

// Made by make_case_fold.py from Python {sys.version_info.major}.{sys.version_info.minor}'s str.casefold (Unicode {version}). Do not change it by hand.

/// <summary>**Python's str.casefold, rune by rune** (the fold of the hub's compare of typed words, hub.door_answer_words):
/// the table of the code points whose casefold is not their own lower case, and for each other rune its lower case
/// (<see cref="Rune.ToLowerInvariant"/>). .NET has no casefold: its lower case keeps the ligature "\\ufb01" and the micro
/// sign "\\u00b5", and gives no fold of more than one character, such as "ss" for the sharp s.</summary>
internal static class CaseFold
{{
    /// <summary>The Unicode version of the Python that made the table.</summary>
    public const string Unicode = "{version}";

    /// <summary>Each entry: a code point, ":", and its fold's code points, in hexadecimal.</summary>
    private const string Table =
{table}

    private static readonly Lazy<Dictionary<int, string>> Folds = new(() =>
    {{
        var folds = new Dictionary<int, string>();
        foreach (var entry in Table.Split(';', StringSplitOptions.RemoveEmptyEntries))
        {{
            var (point, fold) = (entry[..entry.IndexOf(':')], entry[(entry.IndexOf(':') + 1)..]);
            var text = new StringBuilder();
            foreach (var part in fold.Split(' ')) text.Append(char.ConvertFromUtf32(int.Parse(part, NumberStyles.HexNumber, CultureInfo.InvariantCulture)));
            folds[int.Parse(point, NumberStyles.HexNumber, CultureInfo.InvariantCulture)] = text.ToString();
        }}
        return folds;
    }});

    /// <summary>The fold of <paramref name="rune"/>, as Python's casefold gives it: one character or more.</summary>
    public static string Of(Rune rune) => Folds.Value.TryGetValue(rune.Value, out var fold) ? fold : Rune.ToLowerInvariant(rune).ToString();
}}
'''
    with open(os.path.join(HERE, "CaseFold.cs"), "w", encoding="utf-8", newline="\n") as out:
        out.write(text)
    print(f"CaseFold.cs: {len(items)} entries, Unicode {version}")


if __name__ == "__main__":
    main()
