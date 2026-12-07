using System;
using System.Collections.Generic;
using System.Linq;
using Founderizer.Core.Members;
using Founderizer.Windows.Marks;
using Founderizer.Windows.Pages.FirstRun;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;

namespace Founderizer.Windows.Pages.Members;

/// <summary>**A member's chat with one agent of a company** (16-member-window.png; UI-PATTERNS.md, a conversation): the pill
/// with the agent's mark and name over the chat, whose top fades under it, as the owner's chat; the messages in one column
/// of at most 692 with no card around them: the stamp, the agent's words bare at the left, the person's in their
/// grey bubble at the right, a message that goes dimmed, one that did not go with its orange line and Remove, and the
/// moving "Working…" while the agent answers; the composer at the foot, "Message Iris", Enter sends and Shift+Enter
/// makes a line. While the company does not answer, a quiet band over the chat says so; once it ended the share, the
/// composer's place says "No longer shared". The words of the other end are text only, never a link or a file.</summary>
internal sealed class MemberChatPage : IMemberPage
{
    /// <summary>A stamp stands over a message that comes more than this long after the one before it (an hour, as the
    /// owner's chat: UI-PATTERNS.md, ChatStamp).</summary>
    private const long StampGap = 60 * 60;

    private readonly MemberContext context;
    private readonly Guid link;
    private readonly string agent;
    private readonly Grid page = new();
    private readonly Border band = new()
    {
        Background = Look.SurfaceBrush,
        BorderBrush = Look.Line,
        BorderThickness = new Thickness(0, 0, 0, 1),
        Padding = new Thickness(16, 9, 16, 9),
        Visibility = Visibility.Collapsed,
    };
    private readonly TextBlock bandWords = Look.Words("", 12, 16, Look.Muted);
    private readonly ScrollViewer scroll;
    private readonly StackPanel messages = new();
    /// <summary>What follows the kept messages: the ones that go or did not go, and the agent's "Working…".</summary>
    private readonly StackPanel tail = new();
    private readonly AgentGlyph pillMark = new() { Side = 22, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock pillWords = Look.Words("", semibold: true, wrap: false);
    private readonly Field composer;
    private readonly TextBlock notSent = Look.Words("", 12, 16, Look.Orange);
    private readonly Border ended;
    /// <summary>The <c>n</c> of each message drawn, in order: a newer one is drawn after them, any other change draws all.</summary>
    private readonly List<long> drawn = [];
    private string placeholder = "";
    private string tailKey = "";
    private bool detached;

    public MemberChatPage(MemberContext context, Guid link, string agent)
    {
        this.context = context;
        this.link = link;
        this.agent = agent;
        page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        bandWords.TextAlignment = TextAlignment.Center;
        band.Child = bandWords;
        page.Children.Add(band);

        // A column of at most 692 in a full-width grid, as the owner's chat (ThreadList), over the composer's 692: a
        // MaxWidth on the scroll's own content stood ~270 to the right of the middle in WinUI 3.
        var column = new StackPanel
        {
            MaxWidth = 692,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Top,
            Children = { messages, tail },
        };
        scroll = new ScrollViewer
        {
            Content = new Grid { Padding = new Thickness(23.5, 70, 23.5, 88 + 52), Children = { column } },
            HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            IsTabStop = false,
        };

        // The top of the chat fades out under the pill, as the owner's chat: the canvas to 20, then clear at 72.
        var fade = new Rectangle { Height = 72, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false };
        var gradient = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(0, 1) };
        gradient.GradientStops.Add(new GradientStop { Color = Look.Canvas, Offset = 0 });
        gradient.GradientStops.Add(new GradientStop { Color = Look.Canvas, Offset = 20.0 / 72 });
        gradient.GradientStops.Add(new GradientStop { Color = Color.FromArgb(0, 0x19, 0x19, 0x19), Offset = 1 });
        fade.Fill = gradient;
        pillWords.VerticalAlignment = VerticalAlignment.Center;
        var pill = new Border
        {
            Height = 32,
            Padding = new Thickness(4, 0, 13, 0),
            Margin = new Thickness(0, 14, 0, 0),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Background = Look.SurfaceBrush,
            BorderBrush = Look.Line,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(15),
            Child = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, Children = { pillMark, pillWords } },
        };
        var shadow = Shadows.Under(pill, Look.Surface, 15, 10, 3, 0.35f);

        composer = new Field(40, 14, 16);
        composer.Typed += text => composer.Show(placeholder, showsPlus: false, canSend: text.Trim().Length > 0);
        composer.Sent += Send;
        notSent.Margin = new Thickness(2, 0, 0, 0);
        notSent.Visibility = Visibility.Collapsed;
        // the orange line stands over the composer, which grows with its lines under it: the two never overlap
        var foot = new StackPanel
        {
            Spacing = 6,
            MaxWidth = 692,
            Margin = new Thickness(23.5, 0, 23.5, 12),
            VerticalAlignment = VerticalAlignment.Bottom,
            Children = { notSent, composer },
        };
        ended = new Border
        {
            Height = 40,
            MaxWidth = 692,
            Margin = new Thickness(23.5, 0, 23.5, 12),
            VerticalAlignment = VerticalAlignment.Bottom,
            CornerRadius = new CornerRadius(4),
            Background = Look.Brush(Look.Surface),
            BorderBrush = Look.CardEdge,
            BorderThickness = new Thickness(1),
            Child = new TextBlock
            {
                Text = context.Members.Words.NoLongerShared,
                FontFamily = Look.TextFont,
                FontSize = 14,
                Foreground = Look.Muted,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            },
            Visibility = Visibility.Collapsed,
        };
        var chat = new Grid { Children = { scroll, fade, shadow, pill, foot, ended } };
        Grid.SetRow(chat, 1);
        page.Children.Add(chat);
        // A chat opens at its newest message, and its first draw in the window takes its unread (Drew waits for the page
        // to be loaded: a chat drawn before that has shown nothing yet).
        page.Loaded += (_, _) =>
        {
            if (detached) return;
            if (composer.Visibility == Visibility.Visible) composer.Box.Focus(FocusState.Programmatic);
            scroll.UpdateLayout();
            scroll.ChangeView(null, scroll.ScrollableHeight, null, disableAnimation: true);
            Show(context.Members.Snapshot);
        };
    }

    public FrameworkElement View => page;

    public void Detach() => detached = true;

    public void Show(SharedLinksSnapshot snapshot)
    {
        if (detached || snapshot.Links.FirstOrDefault(view => view.Id == link) is not { } view ||
            view.Link.Agents.FirstOrDefault(one => one.Agent == agent) is not { } shown)
            return;
        var shared = view.Link;
        var name = shown.Words;
        var mark = MemberLook.Marks(shared.Agents.Select(one => one.Words)).GetValueOrDefault(name.Name);
        pillMark.Mark = mark;
        pillWords.Inlines.Clear();
        pillWords.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = name.Title });
        if (name.Grey is { } grey) pillWords.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = " · " + grey, Foreground = Look.Muted, FontWeight = Microsoft.UI.Text.FontWeights.Normal });
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(pillWords, name.Line);

        var company = shared.Company?.Name ?? context.Members.Words.SharedBy(shared.From ?? "");
        bandWords.Text = context.Members.Words.CompanyDoesNotAnswer(company);
        band.Visibility = view.Silent ? Visibility.Visible : Visibility.Collapsed;
        bool open = shared.Phase == SharedLinkPhase.Active;
        composer.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        ended.Visibility = open ? Visibility.Collapsed : Visibility.Visible;
        if (!open) notSent.Visibility = Visibility.Collapsed;
        var (fill, ink) = Look.Tint(mark);
        composer.Tint(fill, ink);
        placeholder = MemberWords.Message(name.Title);
        composer.Show(placeholder, showsPlus: false, canSend: composer.Text.Trim().Length > 0);

        var conversation = shared.Conversations.GetValueOrDefault(agent);
        bool atEnd = scroll.ScrollableHeight - scroll.VerticalOffset < 24;
        bool grew = Draw(conversation?.Messages ?? [], name);
        grew |= DrawTail(conversation, name);
        if (grew && atEnd)
        {
            scroll.UpdateLayout();
            scroll.ChangeView(null, scroll.ScrollableHeight, null, disableAnimation: true);
        }
        // The chat drew the conversation to its newest message: no unread, and the next message's seen.
        if (conversation?.Unread > 0 && page.IsLoaded) context.Members.Drew(link, agent);
    }

    /// <summary>The kept messages: a newer one is drawn after those drawn, with its stamp; any other change (a new
    /// generation of the hub, an old start that went) draws them all again. True when something new stands.</summary>
    private bool Draw(IReadOnlyList<SharedMessage> kept, SharedAgentName name)
    {
        var now = DateTimeOffset.UtcNow;
        bool prefix = drawn.Count <= kept.Count && drawn.Select((n, i) => kept[i].N == n).All(same => same);
        if (!prefix)
        {
            messages.Children.Clear();
            drawn.Clear();
        }
        if (drawn.Count == kept.Count) return !prefix;
        for (int i = drawn.Count; i < kept.Count; i++)
        {
            var message = kept[i];
            if ((i == 0 || message.At - kept[i - 1].At > StampGap) && MemberLook.Stamp(message.At, now) is { Length: > 0 } words)
            {
                var stamp = Look.Words(words, 12, 16, Look.Muted, wrap: false);
                stamp.HorizontalAlignment = HorizontalAlignment.Center;
                stamp.Margin = new Thickness(0, i == 0 ? 0 : 10, 0, 18);
                messages.Children.Add(stamp);
            }
            messages.Children.Add(message.Who == SharedWho.Agent ? AgentWords(message.Text, name) : Bubble(message.Text, 1));
            drawn.Add(message.N);
        }
        return true;
    }

    /// <summary>The person's messages that go or did not go, and the agent's "Working…" while it answers. A message that
    /// the agent's newer one sent back goes to the composer (after what the person typed there since, never in its place),
    /// and leaves the chat.</summary>
    private bool DrawTail(SharedConversation? conversation, SharedAgentName name)
    {
        var outbox = conversation?.Outbox ?? [];
        foreach (var back in outbox.Where(one => one.State == SharedOutgoingState.Newer).ToList())
        {
            var typed = composer.Text.TrimEnd('\n');
            composer.Load(typed.Trim().Length == 0 ? back.Text : typed + "\n" + back.Text);
            composer.Box.SelectionStart = composer.Box.Text.Length;
            context.Members.Drop(link, agent, back.Id);
        }
        bool working = conversation?.Replying == true;
        bool still = context.ReduceMotion();
        var key = string.Join("|", outbox.Select(one => one.Id + ":" + one.State + ":" + one.Code)) + (working ? "|working" : "") + (still ? "|still" : "");
        if (key == tailKey) return false;
        tailKey = key;
        tail.Children.Clear();
        foreach (var one in outbox.Where(one => one.State != SharedOutgoingState.Newer))
        {
            tail.Children.Add(Bubble(one.Text, 0.55));
            if (one.State != SharedOutgoingState.Refused) continue;
            // the line wraps under its bubble on a narrow window; Remove stays at its end
            var line = new Grid { ColumnSpacing = 10, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(80, -8, 0, 16) };
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var said = Look.Words(context.Members.Words.NotSent(one.Code ?? "", name) ?? "", 12, 16, Look.Orange);
            said.TextAlignment = TextAlignment.Right;
            line.Children.Add(said);
            var remove = StepControls.Link(MemberWords.Remove, "member-remove-message");
            remove.Padding = new Thickness(0);
            remove.VerticalAlignment = VerticalAlignment.Top;
            if (remove.Content is TextBlock words) words.FontSize = 12;
            remove.Click += (_, _) => context.Members.Drop(link, agent, one.Id);
            Grid.SetColumn(remove, 1);
            line.Children.Add(remove);
            tail.Children.Add(line);
        }
        if (working)
        {
            var moving = MemberLook.Moving(MemberWords.Working, 14, 22);
            moving.HorizontalAlignment = HorizontalAlignment.Left;
            moving.Shimmer = !still;
            tail.Children.Add(moving);
        }
        return true;
    }

    /// <summary>The agent's words, bare, as the owner's chat draws a reply: 14 on 22, selectable.</summary>
    private static TextBlock AgentWords(string text, SharedAgentName name)
    {
        var words = Look.Words(text, 14, 22);
        words.IsTextSelectionEnabled = true;
        words.Margin = new Thickness(0, 0, 0, 18);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(words, name.Title + ": " + text);
        return words;
    }

    /// <summary>The person's words in their grey bubble at the right (the owner's bubble: 14 corners, 12 by 8).</summary>
    private static Border Bubble(string text, double opacity)
    {
        var words = Look.Words(text, 14, 22);
        words.IsTextSelectionEnabled = true;
        return new Border
        {
            Background = Look.OwnBrush,
            CornerRadius = new CornerRadius(14),
            Padding = new Thickness(12, 8, 12, 8),
            MaxWidth = 560,
            HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(80, 0, 0, 18),
            Opacity = opacity,
            Child = words,
        };
    }

    /// <summary>Enter or Send: the words go to the store, which keeps them until the hub's answer. A refusal in the app
    /// keeps them in the box, with its orange line.</summary>
    private void Send()
    {
        var text = composer.Text;
        if (text.Trim().Length == 0) return;
        var start = context.Members.Send(link, agent, text);
        if (start.Sent)
        {
            composer.Clear();
            notSent.Visibility = Visibility.Collapsed;
            scroll.ChangeView(null, scroll.ScrollableHeight, null, disableAnimation: true);
            return;
        }
        var name = context.Members.Snapshot.Links.FirstOrDefault(view => view.Id == link)?.Link.Agents.FirstOrDefault(one => one.Agent == agent)?.Words
                   ?? new SharedAgentName(agent, "");
        notSent.Text = context.Members.Words.NotSent(start.Code ?? "", name) ?? "";
        notSent.Visibility = notSent.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }
}
