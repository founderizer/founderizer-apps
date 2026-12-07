using System;
using System.Collections.Generic;
using System.Linq;
using Founderizer.Core;
using Founderizer.Core.Members;
using Founderizer.Windows.Marks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace Founderizer.Windows.Pages.Members;

/// <summary>**The pane of a member's companies** (16-member-window.png, 16b-member-two-companies.png, 17-member-page.png,
/// the owner's pane's proportions): for each company, the oldest first, its heading (the logo at 18 where it has one, its
/// name or "Shared by …", the chevron to its page, "Does not answer" while it does not) and its agents' rows, as the
/// owner's rows: the mark, the name with its role muted, the last message's time and words, the dot of an unread
/// message; a company that waits or checks is one quiet row with its state; one that is over says so. At its foot, under
/// the line: "Join with a code" and "Set up your fleet". Each row is made once and drawn again only where it changed.</summary>
internal sealed class MemberSidebar : Grid
{
    private readonly MemberContext context;
    private readonly Action<MemberPlace> open;
    private readonly StackPanel rows = new() { Spacing = 2, Padding = new Thickness(4, 4, 4, 12) };
    private readonly Dictionary<string, Row> made = new(StringComparer.Ordinal);
    private string[] order = [];

    public MemberSidebar(MemberContext context, Action<MemberPlace> open, Action joinWithACode, Action setUpYourFleet)
    {
        this.context = context;
        this.open = open;
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Children.Add(new ScrollViewer
        {
            Content = rows,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            IsTabStop = false,
        });
        var foot = new StackPanel { Padding = new Thickness(4, 0, 4, 6), Spacing = 2 };
        foot.Children.Add(new Rectangle { Height = 1, Margin = new Thickness(12, 0, 12, 6), Fill = Look.Line });
        foot.Children.Add(FootRow(MemberWords.JoinWithACode, MemberLook.CodeBadge(18, Look.Muted), null, joinWithACode));
        var add = new SoftFoundryGlyph(SoftFoundryIconId.Add, 16);
        foot.Children.Add(FootRow(MemberWords.SetUpYourFleet, add, add, setUpYourFleet));
        SetRow(foot, 1);
        Children.Add(foot);
    }

    /// <summary>The rows of the store's state, with <paramref name="at"/> selected.</summary>
    public void Show(SharedLinksSnapshot snapshot, MemberPlace? at)
    {
        var now = DateTimeOffset.UtcNow;
        var keys = new List<string>();
        foreach (var view in snapshot.Links)
        {
            var link = view.Link;
            var phase = link.Phase;
            if (phase == SharedLinkPhase.Waiting && link.Step != SharedLinkStep.Accepted) continue; // the join page, before Join
            var id = view.Id;
            var name = link.Company?.Name ?? context.Members.Words.SharedBy(link.From ?? "");
            Border? Tile() => view.HasLogo ? MemberLook.Logo(context.Members.Logo(id, large: false), Look.LogoPaneSide) : null;
            // the tile's key is the logo that the store keeps: a logo whose PNG comes later draws as soon as it is kept
            var logo = view.HasLogo ? link.Logo : null;
            if (phase is SharedLinkPhase.Active or SharedLinkPhase.Ended)
            {
                var head = Take("h" + id, 34, () => open(new MemberPlace.Company(id)));
                head.Heading(name, logo, Tile, phase == SharedLinkPhase.Ended ? context.Members.Words.NoLongerShared : view.Silent ? context.Members.Words.DoesNotAnswer : null,
                             at is MemberPlace.Company { Link: var c } && c == id || at is MemberPlace.AddDevice { Link: var d } && d == id);
                keys.Add(head.Key);
                var marks = MemberLook.Marks(link.Agents.Select(agent => agent.Words));
                foreach (var agent in link.Agents)
                {
                    var conversation = link.Conversations.GetValueOrDefault(agent.Agent);
                    var last = conversation?.Messages.LastOrDefault();
                    var row = Take("a" + id + agent.Agent, 52, () => open(new MemberPlace.Chat(id, agent.Agent)));
                    row.Agent(marks.GetValueOrDefault(agent.Words.Name), agent.Words, last is null ? "" : MemberLook.RowTime(last.At, now),
                              last?.Text.Split('\n')[0] ?? "", conversation?.Unread > 0,
                              at is MemberPlace.Chat { Link: var l, Agent: var a } && l == id && a == agent.Agent);
                    keys.Add(row.Key);
                }
                continue;
            }
            // a company that waits for the owner or checks, and one whose code ended before it let this PC in
            var state = phase switch
            {
                SharedLinkPhase.Waiting => context.Members.Words.WaitTitle,
                SharedLinkPhase.Checking => context.Members.Words.CheckTitle,
                _ => MemberWords.CodeEnded,
            };
            bool waits = phase is SharedLinkPhase.Waiting or SharedLinkPhase.Checking;
            MemberPlace place = waits ? new MemberPlace.Waiting(id) : new MemberPlace.Company(id);
            var quiet = Take((waits ? "w" : "e") + id, 34, () => open(place));
            quiet.Heading(name, logo, Tile, state, at == place, chevron: false);
            keys.Add(quiet.Key);
        }
        foreach (var gone in made.Keys.Except(keys).ToList()) made.Remove(gone);
        if (!keys.SequenceEqual(order))
        {
            order = [.. keys];
            rows.Children.Clear();
            foreach (var key in keys) rows.Children.Add(made[key].Button);
        }
    }

    private Row Take(string key, double height, Action pressed)
    {
        if (!made.TryGetValue(key, out var row)) made[key] = row = new Row(key, height, pressed);
        return row;
    }

    /// <summary>A row of the pane's foot (16b): its mark at the rows' place of icons, its words at 48.</summary>
    private static Button FootRow(string words, FrameworkElement mark, SoftFoundryGlyph? lit, Action pressed)
    {
        mark.HorizontalAlignment = HorizontalAlignment.Left;
        mark.VerticalAlignment = VerticalAlignment.Center;
        mark.Margin = new Thickness(lit is null ? 10 : 11, 0, 0, 0);
        var text = Look.Words(words, wrap: false);
        text.Margin = new Thickness(48, 0, 12, 0);
        text.VerticalAlignment = VerticalAlignment.Center;
        var button = new Button
        {
            Height = 36,
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Content = new Grid { Children = { mark, text } },
        };
        lit?.Follow(button, lightsOnHover: true);
        AutomationProperties.SetName(button, words);
        button.Click += (_, _) => pressed();
        return button;
    }

    /// <summary>**One row of the pane**, made once for its key: the selection's fill and bar of the owner's rows, and its
    /// parts, each set only when it changed.</summary>
    private sealed class Row
    {
        public string Key { get; }
        public Button Button { get; }
        private readonly Grid face = new();
        private readonly Border fill = new() { Background = (Brush)Application.Current.Resources["SelectedFillBrush"], CornerRadius = new CornerRadius(4), Visibility = Visibility.Collapsed };
        private readonly Rectangle bar = new() { Width = 3, Height = 16, RadiusX = 1.5, RadiusY = 1.5, Fill = (Brush)Application.Current.Resources["BarBrush"], HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
        private readonly ContentControl lead = new() { IsTabStop = false, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Left };
        private readonly TextBlock title = Look.Words("", wrap: false);
        private readonly TextBlock right = Look.Words("", 12, 20, Look.Muted, wrap: false);
        private readonly TextBlock under = Look.Words("", 12, 16, Look.Muted, wrap: false);
        private readonly FrameworkElement arrow = Icons.Of(Icons.ChevronRight, Look.Muted, 10);
        /// <summary>The logo's value that the tile shows (a company with a new logo draws it again).</summary>
        private string? logo;
        private readonly Ellipse dot = new() { Width = 8, Height = 8, Fill = Look.Brush(Look.Accent), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Visibility = Visibility.Collapsed };
        private readonly AgentGlyph glyph = new() { Side = 28, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(6, 12, 0, 0) };

        public Row(string key, double height, Action pressed)
        {
            Key = key;
            face.Children.Add(fill);
            face.Children.Add(bar);
            Button = new Button
            {
                Height = height,
                Style = (Style)Application.Current.Resources["QuietButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Content = face,
            };
            Button.Click += (_, _) => pressed();
        }

        /// <summary>A company's heading, or its one quiet row: the logo at 18 (<paramref name="tile"/> decodes it, only when
        /// its value changed), the name, then the chevron, and its state at the right. A long name ends in "…" before the
        /// state; the chevron stays right after the name, as 16b draws it.</summary>
        public void Heading(string name, string? value, Func<Border?> tile, string? state, bool selected, bool chevron = true)
        {
            if (face.Children.Count == 2)
            {
                // the logo, the name with its chevron, the state: the name's room is what the other two leave (the gaps are
                // margins, so a part that does not show takes no gap)
                var line = new Grid { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(11, 0, 12, 0) };
                line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                lead.Margin = new Thickness(0, 0, 8, 0);
                line.Children.Add(lead);
                // a grid at the left is as wide as its name and chevron, up to its room: the name gives way first
                var named = new Grid { HorizontalAlignment = HorizontalAlignment.Left };
                named.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                named.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                title.VerticalAlignment = VerticalAlignment.Center;
                named.Children.Add(title);
                arrow.VerticalAlignment = VerticalAlignment.Center;
                arrow.Margin = new Thickness(6, 1, 0, 0);
                Grid.SetColumn(arrow, 1);
                named.Children.Add(arrow);
                Grid.SetColumn(named, 1);
                line.Children.Add(named);
                right.HorizontalAlignment = HorizontalAlignment.Right;
                right.VerticalAlignment = VerticalAlignment.Center;
                right.Margin = new Thickness(8, 0, 0, 0);
                Grid.SetColumn(right, 2);
                line.Children.Add(right);
                face.Children.Add(line);
            }
            if (value != logo)
            {
                logo = value;
                lead.Content = tile();
            }
            lead.Visibility = lead.Content is null ? Visibility.Collapsed : Visibility.Visible;
            title.Text = name;
            title.Foreground = selected ? Look.Text : Look.Brush(Look.Rgb(0xCC, 0xCC, 0xCC));
            arrow.Visibility = chevron ? Visibility.Visible : Visibility.Collapsed;
            right.Text = state ?? "";
            right.Visibility = state is null ? Visibility.Collapsed : Visibility.Visible;
            Select(selected);
            AutomationProperties.SetName(Button, state is null ? name : name + ", " + state);
        }

        /// <summary>An agent's row (the owner's AgentRows): the mark at 28, the name line and the time, the last words, and
        /// the unread dot.</summary>
        public void Agent(MarkLook? mark, SharedAgentName name, string time, string last, bool unread, bool selected)
        {
            if (face.Children.Count == 2)
            {
                face.Children.Add(glyph);
                var top = new Grid { Margin = new Thickness(48, 7, 12, 0), VerticalAlignment = VerticalAlignment.Top, ColumnSpacing = 6 };
                top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                title.LineHeight = 20;
                top.Children.Add(title);
                Grid.SetColumn(right, 1);
                right.Margin = new Thickness(0, 1, 0, 0);
                top.Children.Add(right);
                face.Children.Add(top);
                under.Margin = new Thickness(48, 27, 24, 0);
                under.VerticalAlignment = VerticalAlignment.Top;
                face.Children.Add(under);
                dot.Margin = new Thickness(0, 31, 12, 0);
                face.Children.Add(dot);
            }
            glyph.Mark = mark;
            title.Inlines.Clear();
            title.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = name.Title });
            if (name.Grey is { } grey) title.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = " · " + grey, Foreground = Look.Muted });
            right.Text = time;
            under.Text = last;
            under.Visibility = last.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            dot.Visibility = unread ? Visibility.Visible : Visibility.Collapsed;
            Select(selected);
            AutomationProperties.SetName(Button, unread ? name.Line + ", " + last : name.Line);
        }

        private void Select(bool on)
        {
            fill.Visibility = bar.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        }
    }
}
