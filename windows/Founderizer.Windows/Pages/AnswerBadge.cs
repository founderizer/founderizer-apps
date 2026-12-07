using System;
using Founderizer.Core;
using Founderizer.Windows.Fleet;
using Founderizer.Windows.Marks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;

namespace Founderizer.Windows.Pages;

/// <summary>**The badge of his held answer** (the Mac's AnswerBadgeCapsule, F12 of 22 November 2026, F22 of 23 November and
/// his words of 26 November: <see cref="AnswerBadgeModel"/>): one line in a capsule, the hover tag's look (the Mac's
/// FleetStyle.lifted, #2E2E2E, with an edge of white at 12 %), a check for an option that he pressed or ticked (a clock
/// for a card that he set aside, owner feature `need_later`), the folded card's words of his answer, cut with "…" where
/// the room ends, and "Undo" in the link's colour with the hand, never cut; 12 on 16, 12 in from each side and 6 over and
/// under the words. As wide as its words, at most as wide as it is given. No title, no count, no close button. It comes
/// up 8 and fades in over 0.18 s, ease-out, fades out over 0.12 s, and a new answer's words fade in over 0.15 s in its
/// place; with Windows' animation effects off it stands and goes in one frame.
/// An assistive app reads one group, "&lt;title&gt;, answered: &lt;words&gt;", with its button Undo. Needs you puts it under
/// the request at hand, and the pane at its foot.</summary>
internal sealed class AnswerBadgeView : Grid
{
    /// <summary>The hover tag's fill (the Mac's FleetStyle.lifted).</summary>
    private static readonly SolidColorBrush Lifted = Look.Brush(Look.Rgb(0x2E, 0x2E, 0x2E));
    /// <summary>Its one-pixel edge (the Mac's FleetStyle.hairline(0.12)).</summary>
    private static readonly SolidColorBrush Edge = Look.Brush(Look.White(0.12));
    /// <summary>The capsule's own height: one line of 16 in 6 over and under it, and its edge.</summary>
    public const double CapsuleHeight = 28;

    private readonly Border capsule;
    private readonly FrameworkElement check;
    /// <summary>The clock of a card set aside (owner feature `need_later`), in the check's place.</summary>
    private readonly FrameworkElement clock;
    private readonly TextBlock words = Look.Words("", 12, 16, Look.Text, wrap: false);
    private readonly Button undo;
    private readonly TranslateTransform rise = new();
    private Storyboard? motion;
    private AnswerBadgeModel? shown;

    /// <summary>A press of Undo: the answer of the badge goes nowhere, and its card comes back where he gave it.</summary>
    public event Action<AnswerBadgeModel>? Undone;

    /// <summary>Its Undo, for a page whose double click on an answer can reach it (Needs you's SecondClick).</summary>
    public Button UndoButton => undo;

    public AnswerBadgeView()
    {
        check = Icons.Of(Icons.Check, Look.Text, 12);
        check.VerticalAlignment = VerticalAlignment.Center;
        check.Margin = new Thickness(0, 0, 5, 0);
        AutomationProperties.SetAccessibilityView(check, AccessibilityView.Raw);
        clock = Icons.Of(Icons.Clock, Look.Text, 12);
        clock.VerticalAlignment = VerticalAlignment.Center;
        clock.Margin = new Thickness(0, 0, 5, 0);
        AutomationProperties.SetAccessibilityView(clock, AccessibilityView.Raw);
        words.MaxLines = 1;
        words.TextTrimming = TextTrimming.CharacterEllipsis;
        words.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetAccessibilityView(words, AccessibilityView.Raw);
        undo = RequestCardView.LinkPress("Undo", 12, 16);
        ((TextBlock)undo.Content).FontWeight = Microsoft.UI.Text.FontWeights.Medium;
        undo.Margin = new Thickness(8, 0, 0, 0);
        undo.Click += (_, _) => { if (shown is { } badge) Undone?.Invoke(badge); };
        AutomationProperties.SetAutomationId(undo, "AnswerBadgeUndo");
        var line = new Grid();
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.Children.Add(check);
        line.Children.Add(clock);
        SetColumn(words, 1);
        line.Children.Add(words);
        SetColumn(undo, 2);
        line.Children.Add(undo);
        capsule = new Border
        {
            Background = Lifted,
            BorderBrush = Edge,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(CapsuleHeight / 2),
            Padding = new Thickness(11, 5, 11, 5),
            Child = line,
            HorizontalAlignment = HorizontalAlignment.Left,
            RenderTransform = rise,
        };
        AutomationProperties.SetAutomationId(capsule, "AnswerBadge");
        Children.Add(capsule);
        Visibility = Visibility.Collapsed;
    }

    /// <summary>The badge shows now (not while it fades out).</summary>
    public bool Shows => shown is not null;

    /// <summary>The model of the badge, or null for none: it comes, changes its words in place, or goes. Each motion runs
    /// on the end values as the element's own (Opacity 1, the rise 0), so a motion that stops leaves the badge in view.</summary>
    public void Show(AnswerBadgeModel? next, bool reduceMotion)
    {
        var was = shown;
        shown = next;
        if (next is null)
        {
            if (was is null || leaving) return;
            Stop();
            if (reduceMotion) { Visibility = Visibility.Collapsed; return; }
            leaving = true;
            motion = Board(Part(capsule, "Opacity", 1, 0, 0.12));
            motion.OnCompleted(() =>
            {
                if (!leaving) return;
                leaving = false;
                Visibility = Visibility.Collapsed;
            });
            motion.Begin();
            return;
        }
        check.Visibility = next.Check ? Visibility.Visible : Visibility.Collapsed;
        clock.Visibility = next.Clock ? Visibility.Visible : Visibility.Collapsed;
        words.Text = next.Words;
        AutomationProperties.SetName(capsule, next.Spoken);
        AutomationProperties.SetName(undo, next.UndoWords);
        if (was is null || leaving || Visibility == Visibility.Collapsed)
        {
            Stop();
            leaving = false;
            Visibility = Visibility.Visible;
            if (reduceMotion) return;
            // up 8 and in, as his own message comes (the Mac's AnyTransition.answerBadge, FleetMotion.sent)
            motion = Board(Part(capsule, "Opacity", 0, 1, 0.18), Part(rise, "Y", 8, 0, 0.18));
            motion.Begin();
            return;
        }
        // a new answer's words in their place (FleetMotion.badgeWords)
        if (reduceMotion || was.Words == next.Words) return;
        wordsMotion?.Stop();
        wordsMotion = Board(Part(words, "Opacity", 0, 1, 0.15));
        wordsMotion.Begin();
    }

    private bool leaving;
    private Storyboard? wordsMotion;

    private void Stop()
    {
        motion?.Stop();
        motion = null;
    }

    private static Storyboard Board(params Timeline[] parts)
    {
        var board = new Storyboard();
        foreach (var part in parts) board.Children.Add(part);
        return board;
    }

    private static DoubleAnimation Part(DependencyObject target, string property, double from, double to, double seconds)
    {
        var part = new DoubleAnimation
        {
            From = from,
            To = to,
            Duration = TimeSpan.FromSeconds(seconds),
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut },
        };
        Storyboard.SetTarget(part, target);
        Storyboard.SetTargetProperty(part, property);
        return part;
    }
}
