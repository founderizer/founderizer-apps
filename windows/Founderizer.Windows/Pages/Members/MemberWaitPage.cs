using System;
using System.Linq;
using Founderizer.Core.Members;
using Founderizer.Windows.Marks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Founderizer.Windows.Pages.Members;

/// <summary>**The wait to be let in** (21-wait-plain.png and 21-wait-10.png; a-join-wire.md section 10): the moving title,
/// the number of 10 digits in its two groups, and the line that says to tell only this number. **Fixed words only**: no
/// name, no tile and no other text of the other end stands beside the number, so a stranger who made an offer cannot put
/// words of his own next to it (MemberUiRulesTests holds this page to that).</summary>
internal sealed class MemberWaitPage : IMemberPage
{
    private readonly MemberContext context;
    private readonly Guid link;
    private readonly StackPanel column = new() { Width = 520 };
    private readonly ShimmerText title;
    private readonly TextBlock number = MemberLook.Digits("", 26);
    private readonly TextBlock line;

    public MemberWaitPage(MemberContext context, Guid link)
    {
        this.context = context;
        this.link = link;
        var words = context.Members.Words;
        title = MemberLook.Moving(words.WaitTitle, 24, 32, semibold: true);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetHeadingLevel(title, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1);
        column.Children.Add(title);
        number.Margin = new Thickness(0, 22, 0, 0);
        column.Children.Add(number);
        line = MemberLook.Muted(words.WaitLine);
        line.Margin = new Thickness(0, 16, 0, 0);
        column.Children.Add(line);
    }

    public FrameworkElement View => column;

    /// <summary>The number and its line come together, once the hub answered <c>accept</c>: before it, the line would ask
    /// to tell a number that does not show.</summary>
    public void Show(SharedLinksSnapshot snapshot)
    {
        title.Shimmer = !context.ReduceMotion();
        var shown = snapshot.Links.FirstOrDefault(view => view.Id == link)?.Number;
        number.Text = shown is null ? "" : SharedLinkTyped.ShownNumber(shown);
        number.Visibility = line.Visibility = shown is null ? Visibility.Collapsed : Visibility.Visible;
    }
}
