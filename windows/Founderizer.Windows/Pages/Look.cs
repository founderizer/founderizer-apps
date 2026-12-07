using System;
using Founderizer.Core;
using Founderizer.Windows.Marks;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using Windows.UI.Text;

namespace Founderizer.Windows.Pages;

/// <summary>The look of the pages as the approved pictures draw it (windows-app-pictures.html: the Mac's FleetStyle
/// colours, Windows' type and corners). One place for each colour, size and edge, so that the pages agree.</summary>
internal static class Look
{
    public static readonly Color Canvas = Rgb(0x19, 0x19, 0x19);
    public static readonly Color Rail = Rgb(0x20, 0x20, 0x20);
    public static readonly Color Chrome = Rgb(0x25, 0x25, 0x25);
    public static readonly Color Surface = Rgb(0x22, 0x22, 0x22);
    public static readonly Color Select = Rgb(0x30, 0x30, 0x30);
    public static readonly Color ComposerFill = Rgb(0x34, 0x34, 0x34);
    public static readonly Color Own = Rgb(0x3D, 0x3D, 0x3D);
    public static readonly Color TextColor = Rgb(0xE6, 0xE6, 0xE6);
    public static readonly Color MutedColor = Rgb(0x99, 0x99, 0x99);
    public static readonly Color LinkColor = Rgb(0x8F, 0x88, 0xFF);
    public static readonly Color Accent = Rgb(0x63, 0x5B, 0xFF);
    public static readonly Color OrangeColor = Rgb(0xFF, 0x9F, 0x0A);
    public static readonly Color GreenColor = Rgb(0x30, 0xD1, 0x58);
    public static readonly Color Ink = Rgb(0x11, 0x12, 0x13);

    // The Mac's form grammar (UI-PATTERNS.md; FleetStyle and FormMetrics), for the pages that take it.
    /// <summary>A page's card on the Mac (FleetStyle.surface): #282828, fifteen levels over the canvas.</summary>
    public static readonly Color CardFill = Rgb(0x28, 0x28, 0x28);
    /// <summary>An outline capsule under the pointer (FleetStyle.lifted): six levels over the card.</summary>
    public static readonly Color Lifted = Rgb(0x2E, 0x2E, 0x2E);
    /// <summary>An outline capsule while it is pressed (FleetStyle.pressed): six levels over <see cref="Lifted"/>.</summary>
    public static readonly Color Pressed = Rgb(0x34, 0x34, 0x34);
    /// <summary>The words of a destructive action and of a menu's item that deletes (FleetDangerButtonStyle,
    /// FleetMenu.danger: 0.93, 0.42, 0.38).</summary>
    public static readonly Color DangerColor = Rgb(0xED, 0x6B, 0x61);
    /// <summary>The red tint under a destructive action's words: 0.86, 0.25, 0.22 at 18 % (FleetDangerButtonStyle).</summary>
    public static readonly Color DangerTint = Color.FromArgb(46, 0xDB, 0x40, 0x38);
    /// <summary>The Mac's widths: a form page's header and cards (FormMetrics.formWidth, D-8), a conversation and a task
    /// thread (FleetStyle.readingWidth), and every page's column (FleetStyle.pageWidth).</summary>
    public const double FormWidth = 680, ReadingWidth = 780, PageWidth = 1100;

    private static SolidColorBrush? danger;
    public static SolidColorBrush Danger => danger ??= new(DangerColor);

    private static SolidColorBrush? text, muted, link, orange, green, line, cardEdge, surface, chrome, rail, canvas, own, select;

    public static SolidColorBrush Text => text ??= new(TextColor);
    public static SolidColorBrush Muted => muted ??= new(MutedColor);
    public static SolidColorBrush Link => link ??= new(LinkColor);
    public static SolidColorBrush Orange => orange ??= new(OrangeColor);
    /// <summary>Lines added to a file (the panel's changed files, the Mac's .green).</summary>
    public static SolidColorBrush Green => green ??= new(GreenColor);
    /// <summary>The hairline between parts: white at 6.5 %.</summary>
    public static SolidColorBrush Line => line ??= new(White(0.065));
    /// <summary>A card's edge: white at 8 %.</summary>
    public static SolidColorBrush CardEdge => cardEdge ??= new(White(0.08));
    public static SolidColorBrush SurfaceBrush => surface ??= new(Surface);
    public static SolidColorBrush ChromeBrush => chrome ??= new(Chrome);
    public static SolidColorBrush RailBrush => rail ??= new(Rail);
    public static SolidColorBrush CanvasBrush => canvas ??= new(Canvas);
    public static SolidColorBrush OwnBrush => own ??= new(Own);
    public static SolidColorBrush SelectBrush => select ??= new(Select);

    private static SolidColorBrush? ownOutline, markRing, clear;
    /// <summary>No colour, but a fill that takes the pointer: an outlined bubble's inside stays part of its row's hover.</summary>
    public static SolidColorBrush Clear => clear ??= new(Color.FromArgb(0, 0, 0, 0));
    /// <summary>The outline of his bubble of words that another hand sent for him: white at 16 %, one pixel (the Mac's
    /// <c>FleetStyle.hairline(0.16)</c>, owner feature `message_hands`).</summary>
    public static SolidColorBrush OwnOutline => ownOutline ??= new(White(0.16));
    /// <summary>The ring of the small round tile of a mark on a bubble's corner: white at 14 % (the Mac's ChatAppMark).</summary>
    public static SolidColorBrush MarkRing => markRing ??= new(White(0.14));

    /// <summary>**His bubble by the hand that sent its words** (<see cref="OwnerHand"/>; the Mac's <c>OwnerBubble</c>): his
    /// own words filled with his bubble's grey; words that another hand sent for him in the bubble's outline, with a clear
    /// fill (not none: a bubble with no fill takes no pointer inside its edge, and its row's hover went off there, so the
    /// footer's time and "Copy message" flickered), and the same room around the words (<paramref name="room"/>, the
    /// outline's pixel inside it).</summary>
    public static void OwnBubble(Border bubble, HandLook hand, Thickness room)
    {
        bubble.Background = hand.Outlined ? Clear : OwnBrush;
        bubble.BorderBrush = hand.Outlined ? OwnOutline : null;
        bubble.BorderThickness = new Thickness(hand.Outlined ? 1 : 0);
        bubble.Padding = hand.Outlined ? new Thickness(room.Left - 1, room.Top - 1, room.Right - 1, room.Bottom - 1) : room;
    }

    /// <summary>The pictures' type: Segoe UI Variable's Text instance for all words, its Display instance for titles.
    /// Named, so that small words do not take a smaller optical size than the pictures have.</summary>
    public static readonly FontFamily TextFont = new("Segoe UI Variable Text");
    public static readonly FontFamily Display = new("Segoe UI Variable Display");

    public static Color Rgb(byte r, byte g, byte b) => Color.FromArgb(255, r, g, b);

    public static Color White(double alpha) => Color.FromArgb((byte)Math.Round(alpha * 255), 255, 255, 255);

    public static SolidColorBrush Brush(Color color) => new(color);

    /// <summary>A text block: 14 on 20 unless asked, wrapping, in the text colour.</summary>
    public static TextBlock Words(string words, double size = 14, double lineHeight = 20, Brush? brush = null,
                                  bool semibold = false, bool wrap = true)
    {
        var block = new TextBlock
        {
            Text = words,
            FontFamily = TextFont,
            FontSize = size,
            LineHeight = lineHeight,
            LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
            Foreground = brush ?? Text,
            TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
            TextTrimming = wrap ? TextTrimming.None : TextTrimming.CharacterEllipsis,
        };
        if (semibold) block.FontWeight = FontWeights.SemiBold;
        return block;
    }

    /// <summary>A page's title: Segoe UI Variable Display, 28 on 36, semibold. WinUI sets its line 2.5 pixels higher in
    /// the line box than the pictures do, so a title's margin takes 2.5 from below and gives it above.</summary>
    public const double TitleNudge = 2.5;

    /// <summary>A page's title: Segoe UI Variable Display, 28 on 36, semibold.</summary>
    public static TextBlock PageTitle(string words)
    {
        var block = Words(words, 28, 36, semibold: true, wrap: false);
        block.FontFamily = Display;
        return block;
    }

    /// <summary>A field's edge as Windows draws it: the edge all round, and a lighter bottom line of one pixel.</summary>
    public static Brush FieldEdge(double height, Color bottom) => FieldEdge(height, White(0.08), bottom);

    public static Brush FieldEdge(double height, Color edge, Color bottom)
    {
        var brush = new LinearGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            StartPoint = new global::Windows.Foundation.Point(0, 0),
            EndPoint = new global::Windows.Foundation.Point(0, height),
        };
        double at = (height - 1) / height;
        brush.GradientStops.Add(new GradientStop { Color = edge, Offset = 0 });
        brush.GradientStops.Add(new GradientStop { Color = edge, Offset = at });
        brush.GradientStops.Add(new GradientStop { Color = bottom, Offset = at });
        brush.GradientStops.Add(new GradientStop { Color = bottom, Offset = 1 });
        return brush;
    }

    /// <summary>A card: the surface, its 8-% edge, a corner of 8.</summary>
    public static Border Card(UIElement child, Thickness padding, Color? fill = null) => new()
    {
        Background = Brush(fill ?? Surface),
        BorderBrush = CardEdge,
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(8),
        Padding = padding,
        Child = child,
    };

    /// <summary>An agent's mark at a side, at rest unless its look moves.</summary>
    public static AgentGlyph Glyph(MarkLook? mark, double side) => new() { Side = side, Mark = mark };

    /// <summary>The sides of a company's logo: the row Logo of Settings › General › Your profile (D88), the heading of the
    /// company's group in a member's pane (D87), and the top of the join page (14-join.png: the large logo of 128 pixels,
    /// D149, at 64).</summary>
    public const double LogoSettingsSide = 28, LogoPaneSide = 18, LogoJoinSide = 64;

    private static SolidColorBrush? plate;

    /// <summary>**A company's logo on its tile** (the Mac's <c>LogoTile</c>, D88): the PNG on a white plate, its corners a
    /// quarter of its side, with no edge; a logo that is not square keeps its form, centred. It stands only where the
    /// company has a logo: no initials stand in for one (N1 of the logo's design, 25 November 2026), and a page with no
    /// logo has no tile.</summary>
    public static Border LogoTile(ImageSource logo, double side) => new()
    {
        Width = side,
        Height = side,
        CornerRadius = new CornerRadius(side / 4),
        Background = plate ??= new(Colors.White),
        Child = new Image { Source = logo, Stretch = Stretch.Uniform },
    };

    /// <summary>The colour of a chat's Send: the middle of the agent's gradient, with white or the ink on it by white's
    /// contrast (the Mac's AgentTint, WCAG 2).</summary>
    public static (Color Fill, Color Ink) Tint(MarkLook? mark)
    {
        if (mark is null) return (Accent, Colors.White);
        double r = (mark.Light.Red + mark.Deep.Red) / 2, g = (mark.Light.Green + mark.Deep.Green) / 2,
            b = (mark.Light.Blue + mark.Deep.Blue) / 2;
        static double Linear(double v) => v <= 0.04045 ? v / 12.92 : Math.Pow((v + 0.055) / 1.055, 2.4);
        double luminance = 0.2126 * Linear(r) + 0.7152 * Linear(g) + 0.0722 * Linear(b);
        var fill = Color.FromArgb(255, (byte)Math.Round(r * 255), (byte)Math.Round(g * 255), (byte)Math.Round(b * 255));
        return (fill, 1.05 / (luminance + 0.05) >= 3 ? Colors.White : Ink);
    }

    private static class Colors
    {
        public static readonly Color White = Color.FromArgb(255, 255, 255, 255);
    }
}
