using System;
using System.Linq;
using Founderizer.Core.Members;
using Founderizer.Windows.Marks;
using Founderizer.Windows.Pages.Cards;
using Founderizer.Windows.Pages.FirstRun;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VirtualKey = Windows.System.VirtualKey;

namespace Founderizer.Windows.Pages.Members;

/// <summary>**"Join with a code"** (13-enter-code.png; ELEMENTS.md E5 and its orange lines, E27): the title, the muted line,
/// one field with Paste inside it, and no Continue: a whole code goes by itself (<see cref="SharedLinkTyped.Code"/> reads
/// what he typed or pasted, a whole message too). The letters take their two groups as they come. Under the field, while
/// the code is looked up, a muted line that moves; at an end, the orange line of the code page
/// (<see cref="SharedLinkWords"/>).</summary>
internal sealed class MemberCodePage : IMemberPage
{
    private readonly MemberContext context;
    private readonly Action<string> started;
    private readonly StackPanel column = new() { Width = StepLook.FieldWidth + 120 };
    private readonly MemberBox field;
    private readonly TextBlock line = StepControls.Warning("");
    private readonly ShimmerText looking = MemberLook.Moving(MemberWords.LookingUp);
    /// <summary>The whole code that went last, while the field holds it; null once he types another.</summary>
    private string? code;
    /// <summary>The words that the page put in the field: the box's change of them, which WinUI raises later, is none of
    /// his typing (a code that came back with its line does not go again by itself).</summary>
    private string placed = "";
    private bool detached;

    /// <param name="code">A code that went before (the page comes back with its line), or null.</param>
    /// <param name="started">A whole code went: the join follows it.</param>
    public MemberCodePage(MemberContext context, string? code, Action<string> started)
    {
        this.context = context;
        this.started = started;
        var paste = Capsules.Outline(MemberWords.Paste);
        paste.Click += (_, _) =>
        {
            if (PasteGuard.Clipboard() is { } text) Take(text);
        };
        field = new MemberBox(MemberWords.CodePlaceholder, StepLook.FieldWidth, 50, 22, centred: false, inside: paste);
        field.Box.TextChanged += (_, _) => Typed();
        // Enter tries the whole code in the field again: one that came back with its line goes once more at a press
        field.Box.KeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Enter) return;
            e.Handled = true;
            if (SharedLinkTyped.Code(field.Box.Text) is { Kind: TypedCodeKind.Code, Value: { } whole }) Go(whole);
        };
        column.Children.Add(MemberLook.Title(MemberWords.JoinWithACode));
        var ask = MemberLook.Muted(MemberWords.AskForACode);
        ask.Margin = new Thickness(0, 10, 0, 0);
        column.Children.Add(ask);
        field.Margin = new Thickness(0, 24, 0, 0);
        column.Children.Add(field);
        line.Margin = looking.Margin = new Thickness(0, 14, 0, 0);
        line.Visibility = looking.Visibility = Visibility.Collapsed;
        column.Children.Add(line);
        column.Children.Add(looking);
        column.Loaded += (_, _) => field.Box.Focus(FocusState.Programmatic);
        if (code is not null)
        {
            this.code = code;
            Place(SharedLinkTyped.ShownCode(code));
        }
    }

    public FrameworkElement View => column;

    public void Detach() => detached = true;

    public void Show(SharedLinksSnapshot snapshot)
    {
        if (detached) return;
        var state = code is null ? null : context.Members.CodeState(code);
        bool finding = state?.Stage is SharedLinkCodeStage.Finding or SharedLinkCodeStage.Link;
        looking.Visibility = finding ? Visibility.Visible : Visibility.Collapsed;
        looking.Shimmer = finding && !context.ReduceMotion();
        if (state is { Stage: SharedLinkCodeStage.Line, Line: { } ended }) Say(context.Members.Words.Line(ended));
        else if (finding || state is { Stage: SharedLinkCodeStage.Ended }) Say(null);
    }

    /// <summary>A paste of the whole clipboard: a message that holds one code gives that code, also the code that came
    /// back with its line (it goes again). Other words go into the one line only while they are as short as a code: a
    /// long or many-lined paste stays out of it, with the line of a typing fault.</summary>
    private void Take(string text)
    {
        var typed = SharedLinkTyped.Code(text);
        if (typed.Kind == TypedCodeKind.Code)
        {
            Place(SharedLinkTyped.ShownCode(typed.Value!));
            Go(typed.Value!);
            return;
        }
        code = null;
        looking.Visibility = Visibility.Collapsed;
        looking.Shimmer = false;
        var words = text.Trim();
        if (words.Length <= MemberWords.CodePlaceholder.Length && !words.Contains('\n') && !words.Contains('\r')) Place(words);
        Say(typed.Kind == TypedCodeKind.Fault ? context.Members.Words.TypingFault : null);
    }

    private void Typed()
    {
        if (field.Box.Text == placed) return;
        var typed = SharedLinkTyped.Code(field.Box.Text);
        if (typed.Kind == TypedCodeKind.Code)
        {
            Place(SharedLinkTyped.ShownCode(typed.Value!));
            Go(typed.Value!);
            return;
        }
        code = null;
        looking.Visibility = Visibility.Collapsed;
        looking.Shimmer = false;
        if (typed.Kind == TypedCodeKind.Fault)
        {
            Say(context.Members.Words.TypingFault);
            return;
        }
        // the letters in their two groups as they come
        var letters = new string(field.Box.Text.Where(char.IsAsciiLetter).Select(char.ToUpperInvariant).ToArray());
        Place(letters.Length > 4 ? letters[..4] + "-" + letters[4..] : letters);
        Say(null);
    }

    /// <summary>A whole code goes, unless it is the one that goes now: a code that ended goes again, and the join half
    /// decides what a press of it sends (nothing after a refusal). The join then follows it at once, and draws this page
    /// with the moving line while it stays.</summary>
    private void Go(string whole)
    {
        if (detached || whole == code && context.Members.CodeState(whole)?.Stage is SharedLinkCodeStage.Finding or SharedLinkCodeStage.Link) return;
        code = whole;
        if (context.Members.StartCode(whole) is null)
        {
            Say(context.Members.Words.NotNow);
            return;
        }
        started(whole);
    }

    /// <summary>The field's words, with the caret at their end, as no typing of his.</summary>
    private void Place(string words)
    {
        placed = words;
        if (field.Box.Text == words) return;
        field.Box.Text = words;
        field.Box.SelectionStart = words.Length;
    }

    private void Say(string? words)
    {
        line.Text = words ?? "";
        line.Visibility = words is null ? Visibility.Collapsed : Visibility.Visible;
    }
}
