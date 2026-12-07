using System;
using System.Collections.Generic;
using Founderizer.Windows.Pages.FirstRun;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace Founderizer.Windows.Pages;

/// <summary>**The Mac's three buttons** (UI-PATTERNS.md, "Buttons"; FormRows.swift's <c>FleetButton</c>): one capsule
/// 28 high, its words 13 medium, 13 in from each end and never wrapped; lighter under the pointer and darker while
/// pressed. White is a page's one main action (<c>FleetPrimaryButtonStyle</c>: white at 94 %, whole under the pointer, 78
/// % pressed, its words black at 92 %). Outline is every other action, and a heading's own (<c>FleetOutlineButtonStyle</c>:
/// the card's grey with an edge of white at 10 %, <see cref="Look.Lifted"/> under the pointer, <see cref="Look.Pressed"/>
/// pressed). Danger is a destructive action, apart from the others (<c>FleetDangerButtonStyle</c>: its red words on the
/// red tint, at 24 % under the pointer and 30 % pressed). One that cannot be pressed: White at half its fill with its
/// words at half, Outline at 60 % with muted words, Danger at 50 %. A mark before the words (a heading's Add with its +)
/// stands 6 from them, in its own paint.</summary>
internal static class Capsules
{
    public const double Height = 28;

    public static Button White(string words, UIElement? mark = null) => Make(words, mark, Kind.White);
    public static Button Outline(string words, UIElement? mark = null) => Make(words, mark, Kind.Outline);
    public static Button Danger(string words, UIElement? mark = null) => Make(words, mark, Kind.Danger);

    private enum Kind { White, Outline, Danger }

    /// <summary>One brush for each colour that a capsule takes: a few fills and inks, shared by every capsule.</summary>
    private static readonly Dictionary<Color, SolidColorBrush> Brushes = new();

    private static SolidColorBrush Brush(Color color)
    {
        if (!Brushes.TryGetValue(color, out var brush)) Brushes[color] = brush = new SolidColorBrush(color);
        return brush;
    }

    private static Button Make(string words, UIElement? mark, Kind kind)
    {
        var label = new TextBlock
        {
            Text = words,
            FontFamily = Look.TextFont,
            FontSize = 13,
            FontWeight = FontWeights.Medium,
            TextWrapping = TextWrapping.NoWrap,
            VerticalAlignment = VerticalAlignment.Center,
        };
        UIElement content = label;
        if (mark is not null)
        {
            if (mark is FrameworkElement placed) placed.VerticalAlignment = VerticalAlignment.Center;
            content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 6,
                VerticalAlignment = VerticalAlignment.Center,
                Children = { mark, label },
            };
        }
        var face = new Border
        {
            Height = Height,
            Padding = new Thickness(13, 0, 13, 0),
            CornerRadius = new CornerRadius(Height / 2),
            Child = content,
        };
        if (kind == Kind.Outline)
        {
            face.BorderBrush = Brush(Look.White(0.10));
            face.BorderThickness = new Thickness(1);
        }
        var button = new Button
        {
            Style = StepControls.Plain,
            CornerRadius = face.CornerRadius,
            HorizontalAlignment = HorizontalAlignment.Left,
            Content = face,
        };
        bool over = false, down = false;
        void Paint()
        {
            bool on = button.IsEnabled, hot = over && on, pressed = down && on;
            var (fill, ink, opacity) = kind switch
            {
                Kind.White => (Look.White(pressed ? 0.78 : !on ? 0.5 : hot ? 1 : 0.94), Color.FromArgb((byte)(on ? 235 : 128), 0, 0, 0), 1.0),
                Kind.Outline => (pressed ? Look.Pressed : hot ? Look.Lifted : Look.CardFill, on ? Look.TextColor : Look.MutedColor, on ? 1 : 0.6),
                _ => (Tint(pressed ? 0.30 : hot ? 0.24 : 0.18), Look.DangerColor, on ? 1 : 0.5),
            };
            face.Background = Brush(fill);
            label.Foreground = Brush(ink);
            face.Opacity = opacity;
        }
        button.PointerEntered += (_, _) =>
        {
            over = true;
            Paint();
        };
        button.PointerExited += (_, _) =>
        {
            over = down = false;
            Paint();
        };
        // Only the main press darkens it, as only that one presses the button: no right click, no pen's barrel.
        button.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            if (!e.GetCurrentPoint(button).Properties.IsLeftButtonPressed) return;
            down = true;
            Paint();
        }), true);
        button.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) =>
        {
            down = false;
            Paint();
        }), true);
        // A press that ends with no release: the pointer gone (canceled), or its capture taken by another element.
        button.AddHandler(UIElement.PointerCanceledEvent, new PointerEventHandler((_, _) =>
        {
            over = down = false;
            Paint();
        }), true);
        button.AddHandler(UIElement.PointerCaptureLostEvent, new PointerEventHandler((_, _) =>
        {
            down = false;
            Paint();
        }), true);
        // A disabled button takes no pointer: no exit or release comes for the pointer or the press that it had.
        button.IsEnabledChanged += (_, _) =>
        {
            if (!button.IsEnabled) over = down = false;
            Paint();
        };
        Paint();
        AutomationProperties.SetName(button, words);
        return button;
    }

    /// <summary>The danger capsule's red at an opacity (<see cref="Look.DangerTint"/> at rest).</summary>
    private static Color Tint(double opacity) =>
        Color.FromArgb((byte)Math.Round(opacity * 255), Look.DangerTint.R, Look.DangerTint.G, Look.DangerTint.B);
}
