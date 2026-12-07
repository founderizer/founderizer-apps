using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using static Founderizer.Core.SoftFoundryLayer;
using static Founderizer.Core.SoftFoundryTone;

namespace Founderizer.Core.Tests;

/// <summary>**The Soft Foundry icons** (the owner's yes of 5 December 2026 to P1–P5): the catalog that the library
/// carries, the outlines that WinUI draws from it, their paints, and the chat apps' marks that the same form draws.</summary>
[TestClass]
public sealed class SoftFoundryIconsTests
{

    /// <summary>**Every outline is in the one form that WinUI's path markup reads as SVG does, inside the square**: each
    /// command absolute with its letter, its count of numbers, an arc's flags 0 or 1, and every point within 0 to 24 (an
    /// arc's radii aside); the knowledge icon's leaning volume turned by its rotate(-11 17.5 12.4). The bugs that this
    /// catches: a relative move after a close, which WinUI starts from another point (Marks/Icons.cs); a command that
    /// repeats without its letter; a number that runs into the next; a rect, circle or polygon drawn outside its place;
    /// and a transform that the reader skips.</summary>
    [TestMethod]
    public void EveryOutlineIsInWinUIsFormInsideTheSquare()
    {
        foreach (var icon in SoftFoundryIcons.All)
            foreach (var part in icon.Parts)
                InTheForm(part.Data, $"{icon.Key} {part.Layer} {part.Shape}");
        var leaning = SvgPath.Parse(SoftFoundryIcons.Of(SoftFoundryIconId.Knowledge).Parts.Single(p => p.Layer == Accent).Data)[0].Args;
        // its first point: the top edge's start, x 15.2 + rx 2.2 and y 5, turned about 17.5, 12.4
        double turn = -11 * Math.PI / 180, x = 17.4 - 17.5, y = 5 - 12.4;
        Assert.AreEqual(17.5 + x * Math.Cos(turn) - y * Math.Sin(turn), leaning[0], 1e-4);
        Assert.AreEqual(12.4 + x * Math.Sin(turn) + y * Math.Cos(turn), leaning[1], 1e-4);
    }

    /// <summary>**The reader takes SVG's path grammar as SVG does.** The bugs that this catches, one case each: a relative
    /// move after a close from the last point drawn (WinUI's reading), the pairs after a move read as moves, a number that
    /// starts with a sign or a second point read as part of the one before, a smooth curve whose control point is not
    /// reflected, flags written together, an exponent; and data that SVG refuses, read as something.</summary>
    [TestMethod]
    public void APathReadsAsSvgReadsIt()
    {
        foreach (var (svg, absolute) in new[]
        {
            ("M10 10 h2 v2 z m1 1 l1 0", "M10 10 L12 10 L12 12 Z M11 11 L12 11"),
            ("m16 16 4.4 4.4", "M16 16 L20.4 20.4"),
            ("M1 1c-.72.55-1.72.05-1.72-.82", "M1 1 C0.28 1.55 -0.72 1.05 -0.72 0.18"),
            ("M0 0C1 1 2 2 3 3S5 5 6 6", "M0 0 C1 1 2 2 3 3 C4 4 5 5 6 6"),
            ("M0 0Q1 1 2 0T4 0", "M0 0 Q1 1 2 0 Q3 -1 4 0"),
            ("M0 0a1 1 0 011 1", "M0 0 A1 1 0 0 1 1 1"),
            ("M0 0 1e1 0", "M0 0 L10 0"),
        })
            Assert.AreEqual(absolute, SvgPath.Absolute(svg), svg);
        foreach (var wrong in new[] { "L1 1", "M0 0 Z 1 1", "M0 0 A1 1 0 2 0 1 1", "M0 0 X", "M0" })
            Assert.ThrowsExactly<FormatException>(() => SvgPath.Absolute(wrong), wrong);
    }

    /// <summary>**Forward is Back mirrored** (the catalog has Back alone): each point at 24 less its x, and each arc turning
    /// the other way; mirrored twice, Back again. The bug that this catches: a mirror that keeps an arc's sweep, so the
    /// capsule's corners bulge inward on Forward.</summary>
    [TestMethod]
    public void ForwardIsBackMirroredWithItsArcsTurningTheOtherWay()
    {
        var back = SoftFoundryIcons.Of(SoftFoundryIconId.Back);
        foreach (var (left, right) in back.Parts.Zip(back.Mirrored().Parts))
        {
            InTheForm(right.Data, "forward");
            foreach (var (a, b) in SvgPath.Parse(left.Data).Zip(SvgPath.Parse(right.Data)))
            {
                Assert.AreEqual(a.Op, b.Op);
                for (int i = a.Op == 'A' ? 5 : 0; i + 1 < a.Args.Length; i += 2)
                {
                    Assert.AreEqual(24 - a.Args[i], b.Args[i], 1e-4);
                    Assert.AreEqual(a.Args[i + 1], b.Args[i + 1], 1e-4);
                }
                if (a.Op == 'A') Assert.AreEqual(1 - a.Args[4], b.Args[4], "an arc turns the other way");
            }
        }
        CollectionAssert.AreEqual(back.Parts.Select(p => p.Data).ToArray(), back.Mirrored().Mirrored().Parts.Select(p => p.Data).ToArray());
    }

    /// <summary>**More contrast lightens every colour by 14 points of lightness, within its range, and gives the rest body
    /// 4.5:1** against the rail (#202020) and a card (#282828), the spec's aim; a lit body keeps its tone. The bugs that
    /// this catches: a boost that darkens a colour or leaves it, a channel past 1 that wraps to a dark byte, a boost too
    /// small for 4.5:1, and a lit body that the boost changes.</summary>
    [TestMethod]
    public void MoreContrastLightensEveryColourWithinItsRange()
    {
        var steps = new[] { 0, 0.2, 0.4, 0.6, 0.8, 1 };
        foreach (var colour in steps.SelectMany(r => steps.SelectMany(g => steps.Select(b => new Rgb(r, g, b)))))
        {
            var lighter = SoftFoundryIcons.Brighter(colour);
            Assert.IsTrue(new[] { lighter.Red, lighter.Green, lighter.Blue }.All(part => part is >= 0 and <= 1), lighter.ToString());
            if (colour != Rgb.Grey(1)) Assert.IsTrue(Luminance(lighter) > Luminance(colour), $"{colour.Hex} to {lighter.Hex}");
        }
        Assert.AreEqual(Rgb.Grey(1), SoftFoundryIcons.Brighter(Rgb.Grey(1)));
        Assert.AreEqual("#242424", SoftFoundryIcons.Brighter(Rgb.Grey(0)).Hex);
        var rest = SoftFoundryIcons.Paint(Body, Violet, contrast: true);
        foreach (var ground in new[] { new Rgb(0x20 / 255.0, 0x20 / 255.0, 0x20 / 255.0), new Rgb(0x28 / 255.0, 0x28 / 255.0, 0x28 / 255.0) })
            foreach (var end in new[] { rest.Top, rest.Bottom })
                Assert.IsGreaterThanOrEqualTo(4.5, Contrast(end, ground), $"{end.Hex} on {ground.Hex}");
        Assert.AreEqual(SoftFoundryIcons.Paint(Body, Orange, lit: true), SoftFoundryIcons.Paint(Body, Orange, lit: true, contrast: true));
    }

    private static readonly Regex Written = new(@"\A(?:[MLCQA]-?\d+(?:\.\d+)?(?: -?\d+(?:\.\d+)?)*|Z)(?: (?:[MLCQA]-?\d+(?:\.\d+)?(?: -?\d+(?:\.\d+)?)*|Z))*\z");
    private static readonly Dictionary<char, int> Numbers = new() { ['M'] = 2, ['L'] = 2, ['C'] = 6, ['Q'] = 4, ['A'] = 7, ['Z'] = 0 };

    /// <summary>The outline is in <see cref="SvgPath"/>'s form, reads back as itself, and has each point in the square.</summary>
    private static void InTheForm(string data, string what)
    {
        Assert.IsTrue(Written.IsMatch(data), $"{what}: {data}");
        Assert.AreEqual(data, SvgPath.Absolute(data), what);
        var segments = SvgPath.Parse(data);
        Assert.AreEqual('M', segments[0].Op, what);
        foreach (var segment in segments)
        {
            Assert.AreEqual(Numbers[segment.Op], segment.Args.Length, $"{what}: {segment.Op}");
            if (segment.Op == 'A')
                Assert.IsTrue(segment.Args[0] > 0 && segment.Args[1] > 0 && segment.Args[3] is 0 or 1 && segment.Args[4] is 0 or 1, $"{what}: an arc");
            for (int i = segment.Op == 'A' ? 5 : 0; i < segment.Args.Length; i++)
                Assert.IsTrue(segment.Args[i] is >= 0 and <= SoftFoundryIcons.Side, $"{what}: {segment.Op} {segment.Args[i]} outside the square");
        }
    }

    /// <summary>WCAG 2's relative luminance.</summary>
    private static double Luminance(Rgb c)
    {
        static double Linear(double v) => v <= 0.04045 ? v / 12.92 : Math.Pow((v + 0.055) / 1.055, 2.4);
        return 0.2126 * Linear(c.Red) + 0.7152 * Linear(c.Green) + 0.0722 * Linear(c.Blue);
    }

    private static double Contrast(Rgb a, Rgb b) =>
        (Math.Max(Luminance(a), Luminance(b)) + 0.05) / (Math.Min(Luminance(a), Luminance(b)) + 0.05);
}
