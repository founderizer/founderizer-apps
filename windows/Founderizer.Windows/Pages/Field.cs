using System;
using System.Collections.Generic;
using Founderizer.Core;
using Founderizer.Windows.Marks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;
using Windows.UI;

namespace Founderizer.Windows.Pages;

/// <summary>How a field looks: the composer's fill (a chat, an answer, guidance), or a text box of a page (Settings'
/// address, the code of Add this PC) with its own fill, its placeholder's colour, its words in the middle and semibold.
/// <see cref="Nudge"/> moves the words down, where WinUI's box puts them higher than the pictures.</summary>
internal sealed record FieldLook(Color Fill, Brush? Placeholder = null, bool Centred = false, bool SemiBold = false,
                                 int Spacing = 0, double? Nudge = null)
{
    public static readonly FieldLook Composer = new(Look.ComposerFill);
}

/// <summary>A field he writes in, as the pictures draw the composer, the answer box and the guidance box: the composer's
/// fill, Windows' edge with its lighter bottom line, a corner of 4; the plus of the files at its left where the model
/// offers it, and the Mac's round Send at its right only while there is something to send (SendSlot, SendMark). Enter
/// sends. The plus picks files; the files that he added stand over the line, in the same frame (picture 4 of the second
/// set), and the field grows by their row. **In the composer's look, Shift+Enter makes a new line**, and the line grows
/// with his words to its most lines, then they scroll, with the plus and Send on its last line (<see cref="ComposerKeys"/>,
/// the Mac's ComposerCapsule); a box of a page keeps one line.</summary>
internal sealed class Field : Grid
{
    private readonly Border frame;
    private readonly TextBox box;
    private readonly Button plus;
    private readonly Button send;
    private readonly Ellipse sendFill;
    private readonly Path sendArrow;
    private bool showing;

    /// <summary>His words changed.</summary>
    public event Action<string>? Typed;

    /// <summary>Enter or Send: the words go.</summary>
    public event Action? Sent;

    /// <summary>The plus: he wants to add files.</summary>
    public event Action? PlusPressed;

    /// <summary>"Keep it" of the hold of a key over the line (<see cref="ShowHold"/>), and "Paste it anyway" of the hold of a
    /// paste, which pastes the clipboard's text first.</summary>
    public event Action? KeepPressed;

    /// <summary>"Save it as a secret" of a hold: the key, taken out of his words, or of the clipboard for a held paste (null
    /// where none is there any more). The page opens Save a secret with it (PC piece U5d), and says whether it opened: only
    /// then does the key leave his words, or the hold of the paste go.</summary>
    public Func<string?, bool>? SaveKey { get; set; }

    /// <summary>The hold of a paste of a key into this field now (<see cref="KeyHold.Pasted"/>), or null: no guard of a paste
    /// (<see cref="Cards.PasteGuard"/>). Null by default.</summary>
    public Func<KeyHoldModel?>? PasteHold { get; set; }

    /// <summary>Whether the words of the field wait for his choice now (the store's <see cref="StoreState.HoldsKey"/>):
    /// then Enter and Send do nothing, also in the moment before the next draw shows the hold. Null: no hold.</summary>
    public Func<string, bool>? HoldsKey { get; set; }

    // 12 over the chips, under the field's edge (picture 4: 13 from the edge's top to the chip).
    private readonly QuoteChipKeeper<UIElement> quoteViews = new();
    private readonly StackPanel quoteChips = new() { Orientation = Orientation.Horizontal, Spacing = 6, Padding = new Thickness(6, 10, 8, 0), Visibility = Visibility.Collapsed };
    private readonly StackPanel chips = new() { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(6, 12, 8, 0), Visibility = Visibility.Collapsed };
    /// <summary>The hold of a key, over the line inside the field's edge, as the Mac's stands inside its capsule.</summary>
    private readonly ContentControl hold = new()
    {
        IsTabStop = false,
        HorizontalContentAlignment = HorizontalAlignment.Stretch,
        Margin = new Thickness(6, 6, 6, 0),
        Visibility = Visibility.Collapsed,
    };
    private KeyHoldView? holdView;
    private readonly double lineHeight;
    /// <summary>The composer's look: more lines, Shift+Enter (<see cref="ComposerKeys"/>).</summary>
    private readonly bool composer;
    /// <summary>An input method's text in the making is in the box: its Enter is the method's.</summary>
    private bool composing;
    private readonly Cards.PasteGuard pasteGuard;
    /// <summary>The hold of his words that the page gave last (<see cref="ShowHold"/>); a held paste stands over it.</summary>
    private KeyHoldModel? wordsHold;

    /// <param name="most">The composer's most lines of words, as the Mac's box of the same kind (the chat's 10, a request's
    /// answer and Needs clarification 8, a task's guidance 5); a page box keeps one.</param>
    public Field(double height, double fontSize, double textLeft, FieldLook? look = null, int most = 10)
    {
        composer = look is null || look == FieldLook.Composer;
        look ??= FieldLook.Composer;
        lineHeight = height;
        frame = new Border
        {
            Background = Look.Brush(look.Fill),
            BorderBrush = Look.FieldEdge(height, Look.White(0.45)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(4),
        };

        plus = new Button
        {
            Width = 28,
            Height = 28,
            Margin = new Thickness(5, 0, 0, 0),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            Content = Center(Icons.Of(Icons.Add, Look.Muted)),
            Visibility = Visibility.Collapsed,
            IsTabStop = false,
        };

        box = new TextBox
        {
            FontSize = fontSize,
            FontFamily = Look.TextFont,
            Padding = new Thickness(0),
            MinHeight = 0,
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Color.FromArgb(0, 0, 0, 0)),
            VerticalAlignment = VerticalAlignment.Center,
            // The pictures centre the words' line in the field; WinUI's box draws them 2 pixels higher (2.5 at 15).
            Margin = new Thickness(textLeft, look.Nudge ?? (fontSize >= 15 ? 5 : 4), look.Centred ? textLeft : 40, 0),
            TextAlignment = look.Centred ? TextAlignment.Center : TextAlignment.Left,
            FontWeight = look.SemiBold ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
            CharacterSpacing = look.Spacing,
            AcceptsReturn = composer,
            TextWrapping = composer ? TextWrapping.Wrap : TextWrapping.NoWrap,
        };
        // At rest, under the pointer and with the caret: the same fill and no line of its own (the field's edge is the
        // Border's), the text and the placeholder in the pictures' colours.
        foreach (var state in new[] { "", "PointerOver", "Focused", "Disabled" })
        {
            box.Resources["TextControlBackground" + state] = new SolidColorBrush(Color.FromArgb(0, 0, 0, 0));
            box.Resources["TextControlBorderBrush" + state] = new SolidColorBrush(Color.FromArgb(0, 0, 0, 0));
            box.Resources["TextControlForeground" + state] = Look.Text;
            box.Resources["TextControlPlaceholderForeground" + state] = look.Placeholder ?? Look.Muted;
        }
        box.Resources["TextControlBorderThemeThickness"] = new Thickness(0);
        box.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        // The placeholder in the pictures' colour in each state. WinUI's TextBox reads the placeholder's colour from
        // this property, and its theme resource only while the property is empty: a resource of the box alone left the
        // placeholder in WinUI's own near white, which reads as typed words (measured 28 November 2026).
        box.PlaceholderForeground = look.Placeholder ?? Look.Muted;
        box.TextChanged += (_, _) => Typed?.Invoke(Text);
        if (composer)
        {
            // Before the box's own Enter, which writes a new line in a box that takes them (the Mac's onKeyPress).
            box.PreviewKeyDown += Key;
            box.TextCompositionStarted += (_, _) => composing = true;
            box.TextCompositionEnded += (_, _) => composing = false;
            // No word in the making stays after the box lost the keys, or after its words changed from outside (Load,
            // Clear): an end that never came would take each later Enter from the send and make a line of it.
            box.LostFocus += (_, _) => composing = false;
        }
        else box.KeyDown += Key;
        pasteGuard = new Cards.PasteGuard(box, () => PasteHold?.Invoke());
        pasteGuard.Changed += DrawHold;

        sendFill = new Ellipse { Width = 28, Height = 28 };
        sendArrow = new Path
        {
            Data = (Geometry)Microsoft.UI.Xaml.Markup.XamlBindingHelper.ConvertValue(typeof(Geometry), "M8 12.5V3.5M4.25 7.25 8 3.5 11.75 7.25"),
            StrokeThickness = 1.7,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            StrokeLineJoin = PenLineJoin.Round,
            Width = 16,
            Height = 16,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        send = new Button
        {
            Width = 28,
            Height = 28,
            Margin = new Thickness(0, 0, 5, 0),
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            CornerRadius = new CornerRadius(14),
            Content = new Grid { Children = { sendFill, sendArrow } },
            Visibility = Visibility.Collapsed,
        };
        send.Click += (_, _) => Send();
        Tint(Look.Accent, Color.FromArgb(255, 255, 255, 255));

        plus.Click += (_, _) => PlusPressed?.Invoke();
        var line = new Grid { Height = height - 2, Children = { box, plus, send } };
        if (composer)
        {
            // **The line grows with his words**: the words keep their place of one line at rest, with the same room over
            // and under them as they grow (ComposerKeys.Gap), up to their most lines (ComposerKeys.BoxMost), and then they
            // scroll; the plus and Send stay on the last line, where they stood at rest.
            var words = ComposerKeys.Line(fontSize);
            var nudge = box.Margin.Top;
            var gap = ComposerKeys.Gap(height - 2, nudge, words);
            line.Height = double.NaN;
            line.MinHeight = height - 2;
            box.Margin = new Thickness(box.Margin.Left, nudge + gap, box.Margin.Right, gap);
            box.MaxHeight = ComposerKeys.BoxMost(words, most);
            var under = (height - 2 - plus.Height) / 2;
            plus.VerticalAlignment = send.VerticalAlignment = VerticalAlignment.Bottom;
            plus.Margin = new Thickness(plus.Margin.Left, 0, 0, under);
            send.Margin = new Thickness(0, 0, send.Margin.Right, under);
        }
        var rows = new Grid();
        rows.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rows.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rows.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rows.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rows.Children.Add(quoteChips);
        Grid.SetRow(chips, 1);
        rows.Children.Add(chips);
        Grid.SetRow(hold, 2);
        rows.Children.Add(hold);
        Grid.SetRow(line, 3);
        rows.Children.Add(line);
        frame.Child = rows;
        // The edge's lighter bottom line stays at the foot while the field grows by its files.
        frame.SizeChanged += (_, e) => frame.BorderBrush = Look.FieldEdge(Math.Max(e.NewSize.Height, 2), Look.White(0.45));
        Children.Add(frame);
    }

    /// <summary>Compact quoted reply chips shown above the field line (owner's approval of 2 December 2026), for the box
    /// <paramref name="key"/>. A draw keeps the chip of each quote that did not change in its place, so a chip's editor
    /// that is open stays open with his words (<see cref="QuoteChipKeeper{TView}"/>); <paramref name="make"/> makes the
    /// others.</summary>
    public void ShowQuoteChips(string key, IReadOnlyList<ChatQuote> quotes, Func<ChatQuote, UIElement> make)
    {
        QuoteChipKeeper<UIElement>.Place(quoteChips.Children, quoteViews.Views(key, quotes, make));
        quoteChips.Visibility = quotes.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>The files that he added, over the line (none: the field is one line high again).</summary>
    public void ShowChips(IReadOnlyList<UIElement> files)
    {
        chips.Children.Clear();
        foreach (var file in files) chips.Children.Add(file);
        chips.Visibility = files.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>**The hold of words that look like a key** over the line (the model's <see cref="KeyHoldModel"/>, the
    /// Mac's KeyHoldBanner): its mark, its two lines and "Keep it"; null takes it away. The field grows by its height.</summary>
    public void ShowHold(KeyHoldModel? model)
    {
        wordsHold = model;
        DrawHold();
    }

    /// <summary>The hold that stands: a held paste over the hold of his words.</summary>
    private void DrawHold()
    {
        var model = pasteGuard.Held ?? wordsHold;
        if (model is null)
        {
            hold.Visibility = Visibility.Collapsed;
            return;
        }
        if (holdView is null)
        {
            holdView = new KeyHoldView();
            holdView.Kept += Kept;
            holdView.SavePressed += Saved;
            hold.Content = holdView;
        }
        holdView.Show(model);
        hold.Visibility = Visibility.Visible;
    }

    /// <summary>"Keep it", or "Paste it anyway": the clipboard's text at the cursor first, then his choice goes to the store,
    /// so no second question comes while that key is in his words.</summary>
    private void Kept()
    {
        if (pasteGuard.Held is not null)
        {
            pasteGuard.PasteAnyway();
            // **The words with the key reach the store before his choice** (the readers of U5d): WinUI raises TextChanged
            // after this call, and "Keep it" of words that hold no key yet keeps nothing, so the hold of the words would ask
            // him a second time.
            Typed?.Invoke(Text);
        }
        KeepPressed?.Invoke();
    }

    /// <summary>"Save it as a secret": the key goes into the secure form and out of his words (the Mac's
    /// <c>saveHeldKey</c>); for a held paste, the clipboard's key, read now.</summary>
    private void Saved()
    {
        if (pasteGuard.Held is not null)
        {
            pasteGuard.TakeKey(key => SaveKey?.Invoke(key) == true);
            return;
        }
        if (KeyCut.Split(Text) is { } cut)
        {
            // **The key leaves his words only once the card opened with it** (the readers of U5d): a card that did not open
            // would leave the key nowhere. Then the box forgets its undo, so Ctrl+Z cannot bring the key back as words.
            if (SaveKey?.Invoke(cut.Key) != true) return;
            box.Text = cut.Words;
            box.ClearUndoRedoHistory();
            return;
        }
        SaveKey?.Invoke(null);
    }

    public double LineHeight => lineHeight;

    /// <summary>The plus's and Send's words under the pointer (the models' hovers), also their names for assistive apps.</summary>
    public void Hovers(string? plusWords, string? sendWords)
    {
        ToolTipService.SetToolTip(plus, plusWords);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(plus, plusWords ?? "");
        ToolTipService.SetToolTip(send, sendWords);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(send, sendWords ?? "");
    }

    public TextBox Box => box;

    /// <summary>His words, each line ended with "\n" as the store keeps them (<see cref="BoxDraft.Lines"/>).</summary>
    public string Text => BoxDraft.Lines(box.Text);

    /// <summary>The round Send, for a watch of its pointer presses (a request's second click: AnswerParts).</summary>
    public Button SendButton => send;

    /// <summary>Enter sends even with no Send shown (Settings' address: Enter is Connect).</summary>
    public bool EnterAlwaysSends { get; set; }

    /// <summary>The model's placeholder, whether the plus shows, and whether Send shows.</summary>
    public void Show(string placeholder, bool showsPlus, bool canSend)
    {
        if (box.PlaceholderText != placeholder)
        {
            box.PlaceholderText = placeholder;
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(box, placeholder);
        }
        plus.Visibility = showsPlus ? Visibility.Visible : Visibility.Collapsed;
        showing = canSend;
        send.Visibility = canSend ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>The words of a saved draft, when the page opens; never while he types.</summary>
    public void Load(string draft)
    {
        if (Text == draft) return;
        composing = false;
        box.Text = draft;
    }

    /// <summary>The field empties after a send, in the frame he pressed (the Mac's SendSlot).</summary>
    public void Clear()
    {
        pasteGuard.Drop();
        composing = false;
        box.Text = "";
        send.Visibility = Visibility.Collapsed;
        showing = false;
    }

    /// <summary>Send's colour: the agent's tint in a chat, the violet of what he presses elsewhere.</summary>
    public void Tint(Color fill, Color ink)
    {
        sendFill.Fill = new SolidColorBrush(fill);
        sendArrow.Stroke = new SolidColorBrush(ink);
    }

    /// <summary>Enter (<see cref="ComposerKeys.Enter"/>): in a page box, its action, as before; in a composer, Enter and
    /// Ctrl+Enter send, Shift+Enter makes a new line at the caret, in the place of what is selected, and an input method's
    /// Enter stays the method's.</summary>
    private void Key(object sender, KeyRoutedEventArgs e)
    {
        if (Enter(box, composer, composing, e) && (showing || EnterAlwaysSends)) Send();
    }

    /// <summary>A key in <paramref name="box"/> (<see cref="ComposerKeys.Enter"/>), for a box that takes new lines
    /// (<paramref name="lines"/>: a composer, a quote's reply) or a page box: Shift+Enter writes a new line in the place of
    /// what is selected, as the box's own change, which Ctrl+Z takes back (as a paste's, <c>PasteGuard.Insert</c>), with
    /// the caret after it; a repeat of a held plain Enter does nothing in a box that takes lines (its key status: the key
    /// was down before); an input method's Enter stays the method's. True: the press is the box's action (Send,
    /// Add).</summary>
    internal static bool Enter(TextBox box, bool lines, bool composing, KeyRoutedEventArgs e)
    {
        if (e.Key != VirtualKey.Enter) return false;
        var shift = lines && (Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift)
                              & global::Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
        var press = ComposerKeys.Enter(lines, shift, composing, box.SelectionStart, box.SelectionLength,
                                       held: e.KeyStatus.WasKeyDown);
        if (press.Does == EnterDoes.Theirs) return false;
        e.Handled = true;
        if (press.Does == EnterDoes.Nothing) return false;
        if (press.Edit is not { } edit) return true;
        box.SelectedText = edit.Insert;
        box.Select(edit.Caret, 0);
        return false;
    }

    /// <summary>Enter or Send, unless the words wait for his choice (<see cref="HoldsKey"/>): they stay in the field.</summary>
    private void Send()
    {
        if (HoldsKey?.Invoke(Text) == true) return;
        Sent?.Invoke();
    }

    private static Grid Center(FrameworkElement child)
    {
        child.HorizontalAlignment = HorizontalAlignment.Center;
        child.VerticalAlignment = VerticalAlignment.Center;
        return new Grid { Children = { child } };
    }
}

/// <summary>**The hold of words that look like a key** (the Mac's KeyHoldBanner, in Windows' look): orange at 10 % with an
/// orange edge at 35 %, corners of 4, 10 inside; the key's mark in orange, the hold's words in the text colour and the line
/// under them muted, 12 on 16, and "Keep it", Windows' button, at the right. Longer words take a second line, and the
/// hold grows. The Mac's second button, "Save it as a secret", stands beside it where the hub keeps secrets, white as
/// the Mac's (PC piece U5d, <see cref="KeyHoldModel.SaveWords"/>).</summary>
internal sealed class KeyHoldView : Grid
{
    private readonly TextBlock words = Look.Words("", 12, 16, semibold: true);
    private readonly TextBlock line = Look.Words("", 12, 16, Look.Muted);
    private readonly Button keep;
    private readonly TextBlock keepWords;

    /// <summary>"Keep it", or "Paste it anyway".</summary>
    public event Action? Kept;
    /// <summary>"Save it as a secret".</summary>
    public event Action? SavePressed;
    private readonly Button save;

    public KeyHoldView()
    {
        Background = Look.Brush(Color.FromArgb(26, 0xFF, 0x9F, 0x0A));
        BorderBrush = Look.Brush(Color.FromArgb(89, 0xFF, 0x9F, 0x0A));
        BorderThickness = new Thickness(1);
        CornerRadius = new CornerRadius(4);
        Padding = new Thickness(10, 8, 8, 8);
        // the Mac's key.horizontal: Segoe Fluent Icons' key, which Windows has
        var mark = new FontIcon { Glyph = "\uE8D7", FontSize = 14, Foreground = Look.Orange, VerticalAlignment = VerticalAlignment.Center };
        var lines = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center, Children = { words, line } };
        keep = Buttons.Plain("");
        keepWords = (TextBlock)((Border)keep.Content).Child;
        keep.Click += (_, _) => Kept?.Invoke();
        // the Mac's second button, the hold's white one, where the hub keeps secrets (PC piece U5d)
        save = FirstRun.StepControls.Primary("Save it as a secret", "KeyHoldSave");
        save.Click += (_, _) => SavePressed?.Invoke();
        save.Visibility = Visibility.Collapsed;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center, Children = { keep, save } };
        ColumnSpacing = 10;
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Children.Add(mark);
        SetColumn(lines, 1);
        Children.Add(lines);
        SetColumn(buttons, 2);
        Children.Add(buttons);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(this, "KeyHold");
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(keep, "KeyHoldKeep");
        // an assistive app says the hold when it comes
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetLiveSetting(this, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
    }

    public void Show(KeyHoldModel model)
    {
        words.Text = model.Words;
        line.Text = model.Line;
        keepWords.Text = model.KeepWords;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(this, model.Spoken);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(keep, model.KeepWords);
        save.Visibility = model.SaveWords is null ? Visibility.Collapsed : Visibility.Visible;
    }
}
