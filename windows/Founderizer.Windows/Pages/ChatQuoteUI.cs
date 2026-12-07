using System;
using System.Collections.Generic;
using Founderizer.Core;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.System;
using Windows.UI;

namespace Founderizer.Windows.Pages;

/// <summary>Quote selection pill, right-click Quote item and inline reply popover for WinUI 3 chats and task threads
/// (mirroring the Mac app's <c>ChatQuoteUI.swift</c>; owner's approval of 2 December 2026).</summary>
internal sealed class QuoteOverlay
{
    private static readonly Color MenuFill = Color.FromArgb(255, 0x2C, 0x2C, 0x2C);
    private static readonly Color LinkColor = Color.FromArgb(255, 0x8F, 0x88, 0xFF);
    private readonly Action<ChatQuote> onAdd;
    private readonly Action onFocusComposer;
    private readonly Func<bool> canQuote;
    private readonly Popup pillPopup = new() { IsLightDismissEnabled = false };
    private readonly Popup replyPopup = new() { IsLightDismissEnabled = true };
    private string? activeExcerpt;
    private FrameworkElement? activeAnchor;
    private Rect activeSelectionRect;

    public QuoteOverlay(Action<ChatQuote> onAdd, Action onFocusComposer, Func<bool> canQuote)
    {
        this.onAdd = onAdd;
        this.onFocusComposer = onFocusComposer;
        this.canQuote = canQuote;
    }

    /// <summary>Wires a selectable <see cref="TextBlock"/> in a reply or task note so highlighting shows the floating
    /// Quote pill and right-click offers Copy and Quote.</summary>
    public void Attach(TextBlock block)
    {
        if (block.Tag is string tag && tag == "quotable") return;
        block.Tag = "quotable";
        block.SelectionChanged += (_, _) => OnSelectionChanged(block);
        var flyout = new MenuFlyout();
        var copy = new MenuFlyoutItem { Text = "Copy" };
        copy.Click += (_, _) =>
        {
            if (!string.IsNullOrEmpty(block.SelectedText)) ClipboardText.Copy(block.SelectedText);
        };
        var quote = new MenuFlyoutItem { Text = "Quote" };
        quote.Click += (_, _) =>
        {
            if (!canQuote()) return;
            var excerpt = ChatQuote.NormalizeExcerpt(block.SelectedText);
            if (excerpt.Length == 0) return;
            var rect = SelectionRectInRoot(block);
            OpenReplyPopover(excerpt, block, rect);
        };
        flyout.Opening += (_, _) =>
        {
            var hasSelection = canQuote() && ChatQuote.NormalizeExcerpt(block.SelectedText).Length > 0;
            copy.IsEnabled = !string.IsNullOrEmpty(block.SelectedText);
            quote.Visibility = hasSelection ? Visibility.Visible : Visibility.Collapsed;
        };
        flyout.Items.Add(copy);
        flyout.Items.Add(quote);
        block.ContextFlyout = flyout;
    }

    public void Hide()
    {
        pillPopup.IsOpen = false;
        replyPopup.IsOpen = false;
    }

    private void OnSelectionChanged(TextBlock block)
    {
        if (!canQuote() || replyPopup.IsOpen)
        {
            pillPopup.IsOpen = false;
            return;
        }
        var excerpt = ChatQuote.NormalizeExcerpt(block.SelectedText);
        if (excerpt.Length == 0 || block.XamlRoot is null)
        {
            pillPopup.IsOpen = false;
            return;
        }
        activeExcerpt = excerpt;
        activeAnchor = block;
        activeSelectionRect = SelectionRectInRoot(block);
        ShowPill(block.XamlRoot, activeSelectionRect);
    }

    private void ShowPill(XamlRoot root, Rect rect)
    {
        var label = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Children =
            {
                new TextBlock { Text = "\u201C", FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = Look.Brush(LinkColor), VerticalAlignment = VerticalAlignment.Center },
                new TextBlock { Text = "Quote", FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = Look.Text, VerticalAlignment = VerticalAlignment.Center },
            },
        };
        var button = new Button
        {
            Content = label,
            Padding = new Thickness(10, 5, 12, 5),
            CornerRadius = new CornerRadius(15),
            Background = Look.Brush(MenuFill),
            BorderBrush = new SolidColorBrush(Color.FromArgb(46, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            IsTabStop = false,
        };
        button.Click += (_, _) =>
        {
            if (activeExcerpt is { } excerpt && activeAnchor is { } anchor)
                OpenReplyPopover(excerpt, anchor, activeSelectionRect);
        };
        pillPopup.XamlRoot = root;
        pillPopup.Child = button;
        const double pillWidth = 84, pillHeight = 30;
        var rootSize = root.Size;
        var x = Math.Clamp(rect.X + rect.Width / 2 - pillWidth / 2, 12, Math.Max(12, rootSize.Width - pillWidth - 12));
        var above = rect.Y - pillHeight - 8;
        var y = above >= 12 ? above : Math.Min(rootSize.Height - pillHeight - 12, rect.Bottom + 8);
        pillPopup.HorizontalOffset = x;
        pillPopup.VerticalOffset = y;
        pillPopup.IsOpen = true;
    }

    private void OpenReplyPopover(string excerpt, FrameworkElement anchor, Rect rect)
    {
        pillPopup.IsOpen = false;
        if (anchor.XamlRoot is not { } root) return;

        var excerptText = new TextBlock
        {
            Text = excerpt,
            FontSize = 12,
            Foreground = Look.Muted,
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 2,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var excerptBox = new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(10, 255, 255, 255)),
            CornerRadius = new CornerRadius(6),
            Padding = new Thickness(8, 5, 8, 5),
            Child = new Grid
            {
                ColumnSpacing = 8,
                ColumnDefinitions =
                {
                    new ColumnDefinition { Width = GridLength.Auto },
                    new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) },
                },
                Children =
                {
                    new Rectangle { Width = 2, Fill = Look.Brush(LinkColor), RadiusX = 1, RadiusY = 1 },
                },
            },
        };
        Grid.SetColumn(excerptText, 1);
        ((Grid)excerptBox.Child).Children.Add(excerptText);

        var input = new TextBox
        {
            PlaceholderText = "Add your reply…",
            PlaceholderForeground = Look.Muted,
            FontSize = 13.5,
            FontFamily = Look.TextFont,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            Background = Look.Brush(Look.ComposerFill),
            BorderBrush = Look.Brush(Look.Accent),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
        };
        var add = new Button
        {
            Content = "Add",
            Height = 32,
            Padding = new Thickness(13, 0, 13, 0),
            CornerRadius = new CornerRadius(16),
            Background = Look.Text,
            Foreground = Look.CanvasBrush,
            FontSize = 12.5,
            FontWeight = FontWeights.Medium,
            VerticalAlignment = VerticalAlignment.Bottom,
        };

        void Commit()
        {
            var reply = BoxDraft.Lines(input.Text).Trim();
            replyPopup.IsOpen = false;
            if (ChatQuote.Make(excerpt, reply) is { } created)
            {
                onAdd(created);
                if (created.Reply.Length == 0) onFocusComposer();
            }
        }

        add.Click += (_, _) => Commit();
        // **Shift+Enter makes a new line in the reply, up to 4 lines, then they scroll; Enter adds it** (the owner, 3
        // December 2026; the Mac's reply box, `.lineLimit(1...4)`), and an input method's Enter is the method's: before the
        // box's own Enter, which writes a new line in a box that takes them (Field.Enter).
        var composing = false;
        input.TextCompositionStarted += (_, _) => composing = true;
        input.TextCompositionEnded += (_, _) => composing = false;
        input.LostFocus += (_, _) => composing = false;
        input.Loaded += (_, _) => input.MaxHeight = ComposerKeys.BoxMost(ComposerKeys.Line(input.FontSize), 4)
            + input.Padding.Top + input.Padding.Bottom + input.BorderThickness.Top + input.BorderThickness.Bottom;
        input.PreviewKeyDown += (_, e) =>
        {
            if (Field.Enter(input, lines: true, composing, e)) Commit();
        };
        input.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape)
            {
                e.Handled = true;
                replyPopup.IsOpen = false;
            }
        };

        var inputRow = new Grid
        {
            ColumnSpacing = 7,
            ColumnDefinitions =
            {
                new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) },
                new ColumnDefinition { Width = GridLength.Auto },
            },
        };
        inputRow.Children.Add(input);
        Grid.SetColumn(add, 1);
        inputRow.Children.Add(add);

        var hint = new Grid
        {
            ColumnDefinitions =
            {
                new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) },
                new ColumnDefinition { Width = GridLength.Auto },
            },
        };
        hint.Children.Add(new TextBlock { Text = "Enter adds to composer · Esc cancels", FontSize = 11.5, Foreground = Look.Muted });
        var blankHint = new TextBlock { Text = "Leave blank to quote only", FontSize = 11.5, Foreground = Look.Muted };
        Grid.SetColumn(blankHint, 1);
        hint.Children.Add(blankHint);

        var rootSize = root.Size;
        var popWidth = Math.Min(420, Math.Max(280, rootSize.Width - 32));
        var card = new Border
        {
            Width = popWidth,
            Background = Look.Brush(MenuFill),
            BorderBrush = new SolidColorBrush(Color.FromArgb(46, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(10),
            Child = new StackPanel { Spacing = 8, Children = { excerptBox, inputRow, hint } },
        };

        replyPopup.XamlRoot = root;
        replyPopup.Child = card;
        // The card's height with a reply of one line (before this piece, the one height of the card), and with its most
        // lines (4): it stands under the quoted words where it fits there with its most lines, and else over them, its
        // foot 8 over the words as the reply gets lines (ComposerKeys.ReplyCardTop), so it stays in the window and off
        // the quoted words.
        const double oneLine = 132;
        var most = oneLine + 3 * ComposerKeys.Line(input.FontSize);
        double Top(double height) => ComposerKeys.ReplyCardTop(rect.Y, rect.Bottom, rootSize.Height, height, most);
        var x = Math.Clamp(rect.X + rect.Width / 2 - popWidth / 2, 12, Math.Max(12, rootSize.Width - popWidth - 12));
        replyPopup.HorizontalOffset = x;
        replyPopup.VerticalOffset = Top(oneLine);
        card.SizeChanged += (_, e) => replyPopup.VerticalOffset = Top(e.NewSize.Height);
        replyPopup.IsOpen = true;
        input.Focus(FocusState.Programmatic);
    }

    private static Rect SelectionRectInRoot(TextBlock block)
    {
        try
        {
            var start = block.SelectionStart?.GetCharacterRect(LogicalDirection.Forward) ?? new Rect(0, 0, block.ActualWidth, 20);
            var end = block.SelectionEnd?.GetCharacterRect(LogicalDirection.Backward) ?? start;
            var left = Math.Min(start.Left, end.Left);
            var top = Math.Min(start.Top, end.Top);
            var right = Math.Max(start.Right, end.Right);
            var bottom = Math.Max(start.Bottom, end.Bottom);
            var local = new Rect(left, top, Math.Max(12, right - left), Math.Max(18, bottom - top));
            var transform = block.TransformToVisual(null);
            return transform.TransformBounds(local);
        }
        catch
        {
            var transform = block.TransformToVisual(null);
            return transform.TransformBounds(new Rect(0, 0, Math.Max(40, block.ActualWidth), Math.Max(20, block.ActualHeight)));
        }
    }
}

/// <summary>Compact quoted chip rendered inside <see cref="Field"/> above the text input; click to edit inline or press
/// the cross to remove. The chip is <see cref="View"/>, which the caller places: WinUI's Border is sealed, so the view
/// holds one.</summary>
internal sealed class QuoteChipView
{
    private static readonly Color LinkColor = Color.FromArgb(255, 0x8F, 0x88, 0xFF);
    private readonly ChatQuote item;
    private readonly Action<Guid, string> onSave;
    private readonly Action<Guid> onRemove;
    private bool editing;

    /// <summary>The chip itself.</summary>
    public Border View { get; } = new()
    {
        CornerRadius = new CornerRadius(10),
        Padding = new Thickness(8, 5, 6, 5),
        BorderThickness = new Thickness(1),
        MaxWidth = 360,
    };

    public QuoteChipView(ChatQuote item, Action<Guid, string> onSave, Action<Guid> onRemove)
    {
        this.item = item;
        this.onSave = onSave;
        this.onRemove = onRemove;
        Render();
    }

    private void Render()
    {
        View.Background = editing ? Look.Brush(Color.FromArgb(255, 0x2C, 0x2C, 0x2C)) : Look.SurfaceBrush;
        View.BorderBrush = editing
            ? new SolidColorBrush(Color.FromArgb(115, 0x8F, 0x88, 0xFF))
            : new SolidColorBrush(Color.FromArgb(36, 255, 255, 255));

        var bar = new Rectangle { Width = 2, Fill = Look.Brush(LinkColor), RadiusX = 1, RadiusY = 1, Margin = new Thickness(0, 1, 0, 1) };
        var body = new StackPanel { Spacing = editing ? 4 : 1 };
        body.Children.Add(new TextBlock
        {
            Text = $"\u201C{item.Quote}\u201D",
            FontSize = 12,
            Foreground = Look.Muted,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });

        TextBox? editor = null;
        if (editing)
        {
            var box = new TextBox
            {
                PlaceholderText = "Add your reply…",
                PlaceholderForeground = Look.Muted,
                FontSize = 13,
                FontFamily = Look.TextFont,
                MinWidth = 180,
                AcceptsReturn = true,
                TextWrapping = TextWrapping.Wrap,
                Background = Look.Brush(Look.ComposerFill),
                BorderBrush = Look.Brush(Look.Accent),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
            };
            // The reply's words go in only now: a box of one line (WinUI's default, until AcceptsReturn) keeps only the
            // first line of the words that it gets, and the lost focus then saves that (measured on a lane: a reply of 4
            // lines opened as "Check this" alone).
            box.Text = item.Reply;
            editor = box;
            // The chip closes its editor itself: a reply that did not change leaves the quote as it was, and the page's
            // next draw keeps this view (QuoteChipKeeper), so no new chip closes it.
            void Finish(bool save)
            {
                if (!editing) return;
                editing = false;
                if (save) onSave(item.Id, BoxDraft.Lines(box.Text));
                Render();
            }
            // **The chip's reply keeps its lines** (the readers of composer-newline, round 2, MUST 1): the reply box's rules,
            // so a reply that he wrote in lines comes back whole, Shift+Enter makes a new line, up to 4 lines, then they
            // scroll, Enter saves, and an input method's Enter is the method's (Field.Enter).
            var composing = false;
            box.TextCompositionStarted += (_, _) => composing = true;
            box.TextCompositionEnded += (_, _) => composing = false;
            box.Loaded += (_, _) => box.MaxHeight = ComposerKeys.BoxMost(ComposerKeys.Line(box.FontSize), 4)
                + box.Padding.Top + box.Padding.Bottom + box.BorderThickness.Top + box.BorderThickness.Bottom;
            box.PreviewKeyDown += (_, e) =>
            {
                if (Field.Enter(box, lines: true, composing, e)) Finish(true);
            };
            box.KeyDown += (_, e) =>
            {
                if (e.Key == VirtualKey.Escape) { e.Handled = true; Finish(false); }
            };
            box.LostFocus += (_, _) =>
            {
                composing = false;
                Finish(true);
            };
            body.Children.Add(box);
        }
        else if (item.Reply.Length > 0)
        {
            body.Children.Add(new TextBlock
            {
                Text = item.Reply,
                FontSize = 13,
                Foreground = Look.Text,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
        }

        var remove = new Button
        {
            Width = 20,
            Height = 20,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(10),
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            Content = new TextBlock { Text = "\u00D7", FontSize = 13, Foreground = Look.Muted, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
            IsTabStop = false,
            VerticalAlignment = VerticalAlignment.Center,
        };
        ToolTipService.SetToolTip(remove, "Remove quote");
        remove.Click += (_, _) => onRemove(item.Id);

        var grid = new Grid
        {
            ColumnSpacing = 8,
            ColumnDefinitions =
            {
                new ColumnDefinition { Width = GridLength.Auto },
                new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) },
                new ColumnDefinition { Width = GridLength.Auto },
            },
        };
        grid.Children.Add(bar);
        Grid.SetColumn(body, 1);
        grid.Children.Add(body);
        Grid.SetColumn(remove, 2);
        grid.Children.Add(remove);
        View.Child = grid;

        if (!editing)
        {
            body.Tapped += (_, _) =>
            {
                editing = true;
                Render();
            };
        }
        else if (editor is not null)
        {
            editor.Focus(FocusState.Programmatic);
            editor.SelectionStart = editor.Text.Length;
        }
    }
}
