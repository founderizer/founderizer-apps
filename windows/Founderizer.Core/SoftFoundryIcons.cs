using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Founderizer.Core;

/// <summary>The 32 icons of Soft Foundry (the owner's yes of 5 December 2026, P2), in the catalog's order. The catalog
/// names each one by its name here in camel case ("runsOn").</summary>
public enum SoftFoundryIconId
{
    Needs, Tasks, Agents, Settings, Search, Add, Back,
    General, Servers, Backup, Status, Stats, Secrets, Knowledge, Apps, People, Team, Help,
    RunsOn, Capabilities, Behaviour, Kpis, Memory, Channels,
    Notifications, Fleet, Vault, Folder, Checked, Working, Warning, Delete,
}

/// <summary>An icon's tone: the colour of its accent, and the gradient of its body while it is lit. Violet is the
/// brand's and never a state's (UI-PATTERNS.md, D-8): orange is what needs the owner, green what is well or done, red a
/// removal.</summary>
public enum SoftFoundryTone { Violet, Orange, Green, Red }

/// <summary>What a part of an icon is, by its class in the catalog (sf-styles.css): the body (sf-body), its dimmer
/// second layer (sf-body-dim), a body drawn as a line (sf-body-stroke), the light along its top (sf-sheen), a carved cut
/// (sf-cut, sf-cut-stroke), and the accent pip (sf-accent, sf-accent-stroke).</summary>
public enum SoftFoundryLayer { Body, BodyDim, BodyStroke, Sheen, Cut, CutStroke, Accent, AccentStroke }

/// <summary>The SVG element that a part of an icon was drawn from.</summary>
public enum SoftFoundryShape { Path, Rect, Circle, Ellipse, Polygon }

/// <summary>One part of an icon, in the order of painting: its layer, its element, and its outline in
/// <see cref="SvgPath"/>'s form in the square of 24, with its own turn already in it.</summary>
public sealed record SoftFoundryPart(SoftFoundryLayer Layer, SoftFoundryShape Shape, string Data);

/// <summary>An icon of the catalog: its name there (<c>Key</c>), its group and its English name, its tone, and its parts.</summary>
public sealed record SoftFoundryIcon(SoftFoundryIconId Id, string Key, string Group, string Name, SoftFoundryTone Tone,
                                     IReadOnlyList<SoftFoundryPart> Parts)
{
    /// <summary>The icon mirrored left to right: Forward is Back mirrored, as the catalog has Back alone.</summary>
    public SoftFoundryIcon Mirrored() => this with
    {
        Parts = Parts.Select(p => p with { Data = SvgPath.Write(SvgPath.Mirrored(SvgPath.Parse(p.Data), SoftFoundryIcons.Side)) })
                     .ToArray(),
    };
}

/// <summary>How a layer is painted: a fill, or a line <c>Stroke</c> wide with round ends and joins; in one colour, or in
/// a gradient from <c>Top</c> to <c>Bottom</c> along the icon's gradient line; at <c>Opacity</c>.</summary>
public readonly record struct SoftFoundryPaint(Rgb Top, Rgb Bottom, double Opacity, double Stroke)
{
    /// <summary>One colour.</summary>
    public SoftFoundryPaint(Rgb color, double opacity = 1, double stroke = 0) : this(color, color, opacity, stroke)
    {
    }
}

/// <summary>The catalog's palette: the body's gradient at rest, the grey of the second layer, the dark of a cut, and the
/// gradient of a lit body in each tone.</summary>
public sealed record SoftFoundryPalette((Rgb Top, Rgb Bottom) Rest, Rgb Secondary, double SecondaryOpacity, Rgb Cut,
                                        (Rgb Top, Rgb Bottom) Violet, (Rgb Top, Rgb Bottom) Orange,
                                        (Rgb Top, Rgb Bottom) Green, (Rgb Top, Rgb Bottom) Red)
{
    /// <summary>A lit body's gradient in a tone.</summary>
    public (Rgb Top, Rgb Bottom) Lit(SoftFoundryTone tone) => tone switch
    {
        SoftFoundryTone.Orange => Orange,
        SoftFoundryTone.Green => Green,
        SoftFoundryTone.Red => Red,
        _ => Violet,
    };
}

/// <summary>**The Soft Foundry icons** (FLEET-BUILD-SPEC.md of 5 December 2026, pillar P2; the owner's yes to P1–P5):
/// the catalog app/vectors/soft-foundry-icons.json, which the library carries, read once with no reflection, so that
/// the Mac, the iPhone and the PC draw the same 32 icons. Each icon is its parts in the order of painting, each part an
/// outline in a square of 24 that WinUI's path markup reads as SVG does (<see cref="SvgPath"/>), and its layer, whose
/// paint <see cref="SoftFoundryIcons.Paint"/> gives at rest, lit, and with the owner's system asking for more contrast.
/// The colours and lines that the catalog's palette does not hold are sf-styles.css's, which the approved page draws
/// with.</summary>
public static partial class SoftFoundryIcons
{
    public const string Schema = "founderizer.soft-foundry.icons.v1";

    /// <summary>The side of every icon's square: the catalog's viewBox, "0 0 24 24".</summary>
    public const double Side = 24;

    /// <summary>The line of a body's gradient in the square, the same for every part of an icon: sf-icons.js's
    /// linearGradient, in the icon's own units, from 4,2 to 20,22.</summary>
    public static readonly (double X, double Y) GradientStart = (4, 2), GradientEnd = (20, 22);

    /// <summary>**More contrast** (the spec's Increase Contrast): the rest gradient 14 points of HSL lightness lighter
    /// (<see cref="Brighter"/>), and a contour of 0.75 pixels around the body and its second layer, so that a glyph holds
    /// 4.5:1 against the rail (#202020) and a card (#282828).</summary>
    public const double ContrastBoost = 0.14, ContourWidth = 0.75;

    /// <summary>The fade of a body that lights or goes back to rest: sf-styles.css's "fill 200ms ease".</summary>
    public const double FadeSeconds = 0.2;

    public static IReadOnlyList<SoftFoundryIcon> All => Catalog.Value.Icons;
    public static SoftFoundryIcon Of(SoftFoundryIconId id) => Catalog.Value.Icons[(int)id];
    public static SoftFoundryPalette Palette => Catalog.Value.Palette;

    /// <summary>The live area of the square (the catalog's safeArea).</summary>
    public static (double X, double Y, double Width, double Height) SafeArea => Catalog.Value.SafeArea;

    /// <summary>Where the owner's system asks for less motion, a fade of this long and no motion of the icon's shape (the
    /// catalog's reduceMotion).</summary>
    public static double ReduceMotionSeconds => Catalog.Value.ReduceMotionSeconds;

    /// <summary>The paint of a layer of an icon of <paramref name="tone"/>: at rest, or <paramref name="lit"/> (its row
    /// under the pointer, or its page shown), where only the body changes, to its tone's gradient; and a green icon's
    /// accent line goes dark on its green body. <paramref name="contrast"/>: the rest gradient is brighter.</summary>
    public static SoftFoundryPaint Paint(SoftFoundryLayer layer, SoftFoundryTone tone, bool lit = false, bool contrast = false)
    {
        var palette = Palette;
        (Rgb Top, Rgb Bottom) rest = contrast ? (Brighter(palette.Rest.Top), Brighter(palette.Rest.Bottom)) : palette.Rest;
        var body = lit ? palette.Lit(tone) : rest;
        return layer switch
        {
            SoftFoundryLayer.Body => new(body.Top, body.Bottom, 1, 0),
            SoftFoundryLayer.BodyDim => new(palette.Secondary, palette.SecondaryOpacity),
            SoftFoundryLayer.BodyStroke => new(BodyLine, 0.72, 2.2),
            SoftFoundryLayer.Sheen => new(Rgb.Grey(1), 0.22, 1.05),
            SoftFoundryLayer.Cut => new(palette.Cut),
            SoftFoundryLayer.CutStroke => new(palette.Cut, 1, 2.05),
            SoftFoundryLayer.Accent => new(Pip(tone)),
            _ => new(lit && tone == SoftFoundryTone.Green ? GreenLitLine : Pip(tone), 1, 2.05),
        };
    }

    /// <summary>The accent pip's colour in a tone (sf-styles.css: the page's violet accent, --orange, --green, --red).</summary>
    public static Rgb Pip(SoftFoundryTone tone) => tone switch
    {
        SoftFoundryTone.Orange => Hex("#F08C38"),
        SoftFoundryTone.Green => Hex("#14C371"),
        SoftFoundryTone.Red => Hex("#EF5350"),
        _ => Hex("#A49EFF"),
    };

    /// <summary>The layers that take the contour where the owner's system asks for more contrast: the body and its second
    /// layer, the icon's outline.</summary>
    public static bool TakesContour(SoftFoundryLayer layer) => layer is SoftFoundryLayer.Body or SoftFoundryLayer.BodyDim;

    /// <summary>The contour's colour: the lightest step of the brighter rest gradient, so that the darker end of a body
    /// keeps a light edge too.</summary>
    public static Rgb Contour => Brighter(Palette.Rest.Top);

    /// <summary>A colour <paramref name="points"/> of HSL lightness lighter, with its hue and saturation, at most white.</summary>
    public static Rgb Brighter(Rgb color, double points = ContrastBoost)
    {
        double r = color.Red, g = color.Green, b = color.Blue;
        double max = Math.Max(r, Math.Max(g, b)), min = Math.Min(r, Math.Min(g, b)), range = max - min;
        double light = (max + min) / 2;
        double saturation = range == 0 ? 0 : Math.Min(1, range / (1 - Math.Abs(2 * light - 1)));
        // The hue in sixths of a turn, from 0 up to 6.
        double hue = range == 0 ? 0
                   : max == r ? ((g - b) / range % 6 + 6) % 6
                   : max == g ? (b - r) / range + 2
                   : (r - g) / range + 4;
        light = Math.Min(1, light + points);
        double chroma = (1 - Math.Abs(2 * light - 1)) * saturation, side = chroma * (1 - Math.Abs(hue % 2 - 1));
        double floor = light - chroma / 2;
        var (r1, g1, b1) = (int)hue switch
        {
            0 => (chroma, side, 0.0),
            1 => (side, chroma, 0.0),
            2 => (0.0, chroma, side),
            3 => (0.0, side, chroma),
            4 => (side, 0.0, chroma),
            _ => (chroma, 0.0, side),
        };
        return new Rgb(Math.Clamp(r1 + floor, 0, 1), Math.Clamp(g1 + floor, 0, 1), Math.Clamp(b1 + floor, 0, 1));
    }

    // sf-styles.css: the line of a body drawn as a line (rgba(176, 174, 190, 0.72)), and a green icon's accent line on
    // its lit body.
    private static readonly Rgb BodyLine = Hex("#B0AEBE"), GreenLitLine = Hex("#191A1E");

    private static readonly Dictionary<string, SoftFoundryLayer> Layers = new(StringComparer.Ordinal)
    {
        ["sf-body"] = SoftFoundryLayer.Body,
        ["sf-body-dim"] = SoftFoundryLayer.BodyDim,
        ["sf-body-stroke"] = SoftFoundryLayer.BodyStroke,
        ["sf-sheen"] = SoftFoundryLayer.Sheen,
        ["sf-cut"] = SoftFoundryLayer.Cut,
        ["sf-cut-stroke"] = SoftFoundryLayer.CutStroke,
        ["sf-accent"] = SoftFoundryLayer.Accent,
        ["sf-accent-stroke"] = SoftFoundryLayer.AccentStroke,
    };

    private sealed record Loaded(IReadOnlyList<SoftFoundryIcon> Icons, SoftFoundryPalette Palette,
                                 (double X, double Y, double Width, double Height) SafeArea, double ReduceMotionSeconds);

    private static readonly Lazy<Loaded> Catalog = new(Load);

    private static Loaded Load()
    {
        using var stream = typeof(SoftFoundryIcons).Assembly.GetManifestResourceStream("soft-foundry-icons.json")
                           ?? throw new InvalidOperationException("the library carries no soft-foundry-icons.json");
        using var document = JsonDocument.Parse(stream);
        var root = document.RootElement;
        if (root.GetProperty("schema").GetString() != Schema || root.GetProperty("viewBox").GetString() != "0 0 24 24")
            throw new InvalidDataException("soft-foundry-icons.json is no catalog of " + Schema + " in a square of 24");
        var palette = root.GetProperty("palette");
        (Rgb Top, Rgb Bottom) Pair(string name) =>
            (Opaque(palette.GetProperty(name)[0].GetString()!), Opaque(palette.GetProperty(name)[1].GetString()!));
        var (secondary, secondaryOpacity) = Color(palette.GetProperty("secondaryFill").GetString()!);
        var icons = new SoftFoundryIcon?[Enum.GetValues<SoftFoundryIconId>().Length];
        foreach (var item in root.GetProperty("icons").EnumerateArray())
        {
            var key = item.GetProperty("id").GetString()!;
            var id = Enum.Parse<SoftFoundryIconId>(key, ignoreCase: true);
            var name = id.ToString();
            if (icons[(int)id] is not null || key != char.ToLowerInvariant(name[0]) + name[1..])
                throw new InvalidDataException($"soft-foundry-icons.json: {key} twice, or not as SoftFoundryIconId names it");
            icons[(int)id] = new SoftFoundryIcon(id, key, item.GetProperty("group").GetString()!, item.GetProperty("name").GetString()!,
                                                 Enum.Parse<SoftFoundryTone>(item.GetProperty("semantic").GetString()!, ignoreCase: true),
                                                 Parts(key, item.GetProperty("svgMarkup").GetString()!));
        }
        var area = root.GetProperty("safeArea");
        return new Loaded(
            icons.Select((icon, at) => icon ?? throw new InvalidDataException($"soft-foundry-icons.json has no {(SoftFoundryIconId)at}")).ToArray(),
            new SoftFoundryPalette(Pair("restGradient"), secondary, secondaryOpacity, Opaque(palette.GetProperty("cutoutFill").GetString()!),
                                   Pair("activeViolet"), Pair("semanticOrange"), Pair("semanticGreen"), Pair("semanticRed")),
            (area.GetProperty("x").GetDouble(), area.GetProperty("y").GetDouble(), area.GetProperty("width").GetDouble(),
             area.GetProperty("height").GetDouble()),
            root.GetProperty("motion").GetProperty("reduceMotion").GetProperty("durationMs").GetDouble() / 1000);
    }

    /// <summary>The parts of an icon's markup: its drawn elements in their order, inside groups that carry only the
    /// classes of their motion.</summary>
    private static SoftFoundryPart[] Parts(string key, string markup)
    {
        var parts = new List<SoftFoundryPart>();
        int open = 0, at = 0;
        foreach (Match tag in TagPattern().Matches(markup))
        {
            if (!string.IsNullOrWhiteSpace(markup[at..tag.Index])) throw Unreadable(key, "words between its elements");
            at = tag.Index + tag.Length;
            var element = tag.Groups["name"].Value;
            var attributes = AttributePattern().Matches(tag.Groups["attributes"].Value)
                .ToDictionary(m => m.Groups[1].Value, m => m.Groups[2].Value, StringComparer.Ordinal);
            if (tag.Groups["close"].Success)
            {
                if (element != "g" || open == 0) throw Unreadable(key, "a closing tag that opens nothing");
                open--;
            }
            else if (element == "g")
            {
                if (tag.Groups["self"].Success || attributes.ContainsKey("transform")) throw Unreadable(key, "a group that it cannot draw");
                open++;
            }
            else if (!tag.Groups["self"].Success) throw Unreadable(key, $"a {element} with content");
            else parts.Add(Part(key, element, attributes));
        }
        if (open != 0 || !string.IsNullOrWhiteSpace(markup[at..]) || parts.Count == 0) throw Unreadable(key, "an open group, or no part");
        return parts.ToArray();
    }

    private static SoftFoundryPart Part(string key, string element, Dictionary<string, string> attributes)
    {
        var layers = attributes.GetValueOrDefault("class", "").Split(' ', StringSplitOptions.RemoveEmptyEntries)
            .Where(Layers.ContainsKey).ToArray();
        if (layers.Length != 1) throw Unreadable(key, $"a {element} in {layers.Length} layers");
        double? Given(string name) => attributes.TryGetValue(name, out var value) ? Number(value) : null;
        double Of(string name) => Given(name) ?? 0;
        var (shape, segments) = element switch
        {
            "path" => (SoftFoundryShape.Path, SvgPath.Parse(attributes["d"])),
            "rect" => (SoftFoundryShape.Rect, SvgPath.Rect(Of("x"), Of("y"), Of("width"), Of("height"), Given("rx"), Given("ry"))),
            "circle" => (SoftFoundryShape.Circle, SvgPath.Ellipse(Of("cx"), Of("cy"), Of("r"), Of("r"))),
            "ellipse" => (SoftFoundryShape.Ellipse, SvgPath.Ellipse(Of("cx"), Of("cy"), Of("rx"), Of("ry"))),
            "polygon" => (SoftFoundryShape.Polygon, SvgPath.Polygon(attributes["points"])),
            _ => throw Unreadable(key, "an element " + element),
        };
        if (attributes.TryGetValue("transform", out var transform))
        {
            var turn = RotatePattern().Match(transform);
            if (!turn.Success) throw Unreadable(key, "a transform other than a rotate: " + transform);
            segments = SvgPath.Rotated(segments, Number(turn.Groups[1].Value), Number(turn.Groups[2].Value), Number(turn.Groups[3].Value));
        }
        return new SoftFoundryPart(Layers[layers[0]], shape, SvgPath.Write(segments));
    }

    private static double Number(string text) => double.Parse(text, NumberStyles.Float, CultureInfo.InvariantCulture);

    private static InvalidDataException Unreadable(string key, string what) => new($"soft-foundry-icons.json: {key} has {what}");

    /// <summary>A colour of the catalog, "#RRGGBB" or "rgba(r, g, b, a)", with its opacity.</summary>
    private static (Rgb Color, double Opacity) Color(string text)
    {
        if (text.StartsWith('#')) return (Hex(text), 1);
        var rgba = RgbaPattern().Match(text);
        if (!rgba.Success) throw new InvalidDataException("soft-foundry-icons.json: a colour " + text);
        return (new Rgb(Number(rgba.Groups[1].Value) / 255, Number(rgba.Groups[2].Value) / 255, Number(rgba.Groups[3].Value) / 255),
                Number(rgba.Groups[4].Value));
    }

    private static Rgb Opaque(string text) =>
        Color(text) is (var color, 1) ? color : throw new InvalidDataException("soft-foundry-icons.json: a see-through colour " + text);

    private static Rgb Hex(string text)
    {
        if (text.Length != 7 || text[0] != '#') throw new FormatException("a colour " + text);
        var value = int.Parse(text.AsSpan(1), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
        return new Rgb((value >> 16) / 255.0, ((value >> 8) & 0xFF) / 255.0, (value & 0xFF) / 255.0);
    }

    [GeneratedRegex(@"<(?<close>/)?(?<name>[a-z]+)(?<attributes>(?:\s+[a-zA-Z-]+=""[^""]*"")*)\s*(?<self>/)?>", RegexOptions.CultureInvariant)]
    private static partial Regex TagPattern();

    [GeneratedRegex(@"([a-zA-Z-]+)=""([^""]*)""", RegexOptions.CultureInvariant)]
    private static partial Regex AttributePattern();

    [GeneratedRegex(@"\Arotate\(\s*([-+.\d]+)[\s,]+([-+.\d]+)[\s,]+([-+.\d]+)\s*\)\z", RegexOptions.CultureInvariant)]
    private static partial Regex RotatePattern();

    [GeneratedRegex(@"\Argba\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*([.\d]+)\s*\)\z", RegexOptions.CultureInvariant)]
    private static partial Regex RgbaPattern();
}
