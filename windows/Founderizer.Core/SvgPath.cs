using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace Founderizer.Core;

/// <summary>**SVG path data in the one form that every drawing of the apps reads alike**: each command absolute and with
/// its letter, and only M, L, C, Q, A and Z (an H or a V becomes an L, an S a C and a T a Q, with its control point
/// reflected), each number written whole after a space. WinUI's path markup starts a relative "m" after a "z" from the
/// last point drawn, where SVG starts it from the figure's first point (Marks/Icons.cs); in this form no path has a
/// relative command, a number that runs into the next ("-.72.55"), or a command that repeats without its letter.</summary>
public static class SvgPath
{
    /// <summary>One command of the form: its letter and its absolute numbers (an arc's two flags as 0 or 1).</summary>
    public readonly record struct Segment(char Op, double[] Args);

    /// <summary>SVG path data in this form.</summary>
    public static string Absolute(string data) => Write(Parse(data));

    /// <summary>The commands of SVG path data, in this form. Data that SVG does not take throws a
    /// <see cref="FormatException"/>.</summary>
    public static IReadOnlyList<Segment> Parse(string data)
    {
        var reader = new Reader(data);
        var segments = new List<Segment>();
        double x = 0, y = 0, startX = 0, startY = 0;
        // The last control point of a curve, and the kind of that curve, for the reflection of an S or a T.
        double controlX = 0, controlY = 0;
        char curve = ' ';
        var op = reader.Command() ?? throw new FormatException("a path with no command");
        if (op is not ('M' or 'm')) throw new FormatException($"a path that starts with {op}");
        while (true)
        {
            var relative = char.IsLower(op);
            var kind = char.ToUpperInvariant(op);
            if (kind == 'Z')
            {
                segments.Add(new('Z', []));
                (x, y, curve) = (startX, startY, ' ');
            }
            else
            {
                do
                {
                    double dx = relative ? x : 0, dy = relative ? y : 0;
                    switch (kind)
                    {
                        case 'M':
                            (x, y) = (dx + reader.Number(), dy + reader.Number());
                            segments.Add(new('M', [x, y]));
                            (startX, startY) = (x, y);
                            // SVG: the pairs after a move are lines.
                            kind = 'L';
                            break;
                        case 'L':
                            (x, y) = (dx + reader.Number(), dy + reader.Number());
                            segments.Add(new('L', [x, y]));
                            break;
                        case 'H':
                            x = dx + reader.Number();
                            segments.Add(new('L', [x, y]));
                            break;
                        case 'V':
                            y = dy + reader.Number();
                            segments.Add(new('L', [x, y]));
                            break;
                        case 'C' or 'S':
                        {
                            var (x1, y1) = kind == 'S' ? (curve == 'C' ? (2 * x - controlX, 2 * y - controlY) : (x, y))
                                                       : (dx + reader.Number(), dy + reader.Number());
                            (controlX, controlY) = (dx + reader.Number(), dy + reader.Number());
                            (x, y) = (dx + reader.Number(), dy + reader.Number());
                            segments.Add(new('C', [x1, y1, controlX, controlY, x, y]));
                            break;
                        }
                        case 'Q' or 'T':
                            (controlX, controlY) = kind == 'T' ? (curve == 'Q' ? (2 * x - controlX, 2 * y - controlY) : (x, y))
                                                               : (dx + reader.Number(), dy + reader.Number());
                            (x, y) = (dx + reader.Number(), dy + reader.Number());
                            segments.Add(new('Q', [controlX, controlY, x, y]));
                            break;
                        case 'A':
                        {
                            double rx = Math.Abs(reader.Number()), ry = Math.Abs(reader.Number()), turn = reader.Number();
                            double large = reader.Flag(), sweep = reader.Flag();
                            (x, y) = (dx + reader.Number(), dy + reader.Number());
                            segments.Add(new('A', [rx, ry, turn, large, sweep, x, y]));
                            break;
                        }
                        default:
                            throw new FormatException($"an unknown command {op}");
                    }
                    curve = (segments[^1].Op is 'C' or 'Q') ? segments[^1].Op : ' ';
                } while (reader.NumberNext());
            }
            if (reader.Command() is not { } next) break;
            op = next;
        }
        return segments;
    }

    /// <summary>The commands as path data: each letter with its numbers, one space between all of them.</summary>
    public static string Write(IEnumerable<Segment> segments) =>
        string.Join(" ", segments.Select(s => s.Op + string.Join(" ", s.Args.Select(Number))));

    /// <summary>A number of the form: at most four decimals, no exponent, and no "-0". A number that is not finite throws.</summary>
    public static string Number(double value)
    {
        if (!double.IsFinite(value)) throw new FormatException("a number that is not finite");
        var rounded = Math.Round(value, 4);
        return (rounded == 0 ? 0 : rounded).ToString("0.####", CultureInfo.InvariantCulture);
    }

    /// <summary>SVG's rect: its four corners rounded by rx and ry (each the other's where only one is given, and at most
    /// half the side), drawn clockwise from the top edge.</summary>
    public static IReadOnlyList<Segment> Rect(double x, double y, double width, double height, double? rx, double? ry)
    {
        double a = Math.Min(rx ?? ry ?? 0, width / 2), b = Math.Min(ry ?? rx ?? 0, height / 2);
        double right = x + width, bottom = y + height;
        if (a <= 0 || b <= 0)
            return [new('M', [x, y]), new('L', [right, y]), new('L', [right, bottom]), new('L', [x, bottom]), new('Z', [])];
        Segment Corner(double toX, double toY) => new('A', [a, b, 0, 0, 1, toX, toY]);
        return
        [
            new('M', [x + a, y]), new('L', [right - a, y]), Corner(right, y + b),
            new('L', [right, bottom - b]), Corner(right - a, bottom),
            new('L', [x + a, bottom]), Corner(x, bottom - b),
            new('L', [x, y + b]), Corner(x + a, y), new('Z', []),
        ];
    }

    /// <summary>SVG's ellipse (and a circle, whose two radii are one): two half turns from its left end.</summary>
    public static IReadOnlyList<Segment> Ellipse(double cx, double cy, double rx, double ry) =>
    [
        new('M', [cx - rx, cy]), new('A', [rx, ry, 0, 1, 1, cx + rx, cy]), new('A', [rx, ry, 0, 1, 1, cx - rx, cy]), new('Z', []),
    ];

    /// <summary>SVG's polygon: its points ("x,y x,y …"), closed.</summary>
    public static IReadOnlyList<Segment> Polygon(string points)
    {
        var reader = new Reader(points);
        var segments = new List<Segment>();
        while (reader.NumberNext()) segments.Add(new(segments.Count == 0 ? 'M' : 'L', [reader.Number(), reader.Number()]));
        if (segments.Count < 3) throw new FormatException("a polygon of fewer than three points");
        segments.Add(new('Z', []));
        return segments;
    }

    /// <summary>The commands turned by SVG's rotate(degrees, cx, cy): clockwise on the screen, whose y grows downward.</summary>
    public static IReadOnlyList<Segment> Rotated(IEnumerable<Segment> segments, double degrees, double cx, double cy)
    {
        double cos = Math.Cos(degrees * Math.PI / 180), sin = Math.Sin(degrees * Math.PI / 180);
        return Mapped(segments, (x, y) => (cx + (x - cx) * cos - (y - cy) * sin, cy + (x - cx) * sin + (y - cy) * cos),
                      arc => arc[2] += degrees);
    }

    /// <summary>The commands mirrored left to right in a square of <paramref name="side"/>: an arc turns the other way.</summary>
    public static IReadOnlyList<Segment> Mirrored(IEnumerable<Segment> segments, double side) =>
        Mapped(segments, (x, y) => (side - x, y), arc =>
        {
            arc[2] = -arc[2];
            arc[4] = 1 - arc[4];
        });

    /// <summary>Each point of the commands moved by <paramref name="point"/>; an arc's radii stay and its other numbers
    /// change by <paramref name="arc"/>.</summary>
    private static IReadOnlyList<Segment> Mapped(IEnumerable<Segment> segments, Func<double, double, (double, double)> point,
                                                 Action<double[]> arc) =>
        segments.Select(s =>
        {
            var args = (double[])s.Args.Clone();
            // An arc's end is its sixth and seventh number; every other command is all points.
            for (int i = s.Op == 'A' ? 5 : 0; i + 1 < args.Length; i += 2) (args[i], args[i + 1]) = point(args[i], args[i + 1]);
            if (s.Op == 'A') arc(args);
            return s with { Args = args };
        }).ToArray();

    /// <summary>Reads SVG's grammar of path data: commas and white space between numbers, a sign or a second point that
    /// starts the next number, and an arc's flag as one character.</summary>
    private sealed class Reader(string text)
    {
        private int at;

        private void Skip()
        {
            while (at < text.Length && (char.IsWhiteSpace(text[at]) || text[at] == ',')) at++;
        }

        public char? Command()
        {
            Skip();
            if (at == text.Length) return null;
            var c = text[at];
            if ("MmLlHhVvCcSsQqTtAaZz".IndexOf(c) < 0) throw new FormatException($"'{c}' where a command should stand, at {at}");
            at++;
            return c;
        }

        public bool NumberNext()
        {
            Skip();
            return at < text.Length && (char.IsAsciiDigit(text[at]) || text[at] is '.' or '-' or '+');
        }

        public double Number()
        {
            Skip();
            int start = at;
            if (at < text.Length && text[at] is '-' or '+') at++;
            int digits = Digits();
            if (at < text.Length && text[at] == '.')
            {
                at++;
                digits += Digits();
            }
            if (digits == 0) throw new FormatException($"no number at {start}");
            if (at + 1 < text.Length && text[at] is 'e' or 'E' &&
                (char.IsAsciiDigit(text[at + 1]) || at + 2 < text.Length && text[at + 1] is '-' or '+' && char.IsAsciiDigit(text[at + 2])))
            {
                at += 2;
                Digits();
            }
            return double.Parse(text.AsSpan(start, at - start), NumberStyles.Float, CultureInfo.InvariantCulture);
        }

        public double Flag()
        {
            Skip();
            if (at == text.Length || text[at] is not ('0' or '1')) throw new FormatException($"no arc flag at {at}");
            return text[at++] - '0';
        }

        private int Digits()
        {
            int from = at;
            while (at < text.Length && char.IsAsciiDigit(text[at])) at++;
            return at - from;
        }
    }
}
