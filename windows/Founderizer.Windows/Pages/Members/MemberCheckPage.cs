using System;
using System.Linq;
using Founderizer.Core.Members;
using Founderizer.Windows.Pages.FirstRun;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Founderizer.Windows.Pages.Members;

/// <summary>**One more step** (21k-wait-check.png; a-join-wire.md 5b): the title, a box of 4 digits that goes by itself
/// when 4 ASCII digits are in it, and the line of whose digits to type. A wrong value says so in orange and empties the
/// box; the third leaves only its orange line and Back. **Fixed words only**: nothing of the other end stands on this
/// page (MemberUiRulesTests holds it).</summary>
internal sealed class MemberCheckPage : IMemberPage
{
    private readonly MemberContext context;
    private readonly Guid link;
    private readonly SharedLinkPurpose? kind;
    private readonly StackPanel column = new() { Width = 560 };
    private readonly MemberBox digits;
    private readonly TextBlock line;
    private readonly TextBlock wrong = StepControls.Warning("");
    private bool ended;

    public MemberCheckPage(MemberContext context, MemberLinkView check)
    {
        this.context = context;
        link = check.Id;
        kind = check.Link.Kind;
        var words = context.Members.Words;
        column.Children.Add(MemberLook.Title(words.CheckTitle));
        digits = new MemberBox(MemberWords.CheckPlaceholder, 140, 48, 22, centred: true) { Margin = new Thickness(0, 22, 0, 0) };
        digits.Box.MaxLength = 8;
        digits.Box.TextChanged += (_, _) => Typed();
        column.Children.Add(digits);
        line = MemberLook.Muted(words.CheckLine(kind));
        line.Margin = wrong.Margin = new Thickness(0, 16, 0, 0);
        column.Children.Add(line);
        wrong.Visibility = Visibility.Collapsed;
        column.Children.Add(wrong);
        column.Loaded += (_, _) => digits.Box.Focus(FocusState.Programmatic);
    }

    public FrameworkElement View => column;

    /// <summary>After the third wrong value the link leaves, and the page stays with its line until Back.</summary>
    public bool Holds => ended;

    public void Show(SharedLinksSnapshot snapshot)
    {
        if (ended || snapshot.Links.FirstOrDefault(view => view.Id == link) is not { ChecksLeft: 0, Link.Phase: SharedLinkPhase.Checking }) return;
        End();
    }

    private void Typed()
    {
        if (ended || SharedLinkTyped.Check(digits.Box.Text) is not { } typed) return;
        switch (context.Members.Confirm(link, typed)?.Kind)
        {
            case SharedLinkCheckKind.Wrong:
                wrong.Text = context.Members.Words.CheckWrong(kind);
                wrong.Visibility = Visibility.Visible;
                digits.Box.Text = "";
                break;
            case SharedLinkCheckKind.Third:
                End();
                break;
        }
    }

    /// <summary>The third wrong value: only its orange line, and Back.</summary>
    private void End()
    {
        ended = true;
        digits.Visibility = line.Visibility = Visibility.Collapsed;
        wrong.Text = context.Members.Words.CheckEnd(kind);
        wrong.Visibility = Visibility.Visible;
    }
}
