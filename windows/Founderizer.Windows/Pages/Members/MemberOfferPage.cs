using System;
using System.Collections.Generic;
using System.Linq;
using Founderizer.Core;
using Founderizer.Core.Members;
using Founderizer.Windows.Pages.FirstRun;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VirtualKey = Windows.System.VirtualKey;

namespace Founderizer.Windows.Pages.Members;

/// <summary>**What the person gets, before they ask** (14-join.png; ELEMENTS.md E6, E6b and round 6): the company's logo at
/// 64 only where it has one (it can come after the page, with the offer's <c>logo</c> op), "Carlos Ruiz invites you to
/// Costa Studio" and "as Sales" under it, the agents as tiles, the person's name (a field for a role's code; for a
/// person's own code, the name as plain words, since such a code sends none), the white Join while the name fits, and
/// "They are AI agents.". **A device code's page** (a-join-wire.md section 9; ELEMENTS.md, the new device's page) says
/// whose devices this PC joins, and what that means, before its white "Add this PC": it never asks a name. Every text is
/// the offer's, which the join half checked; nothing goes before the press.</summary>
internal sealed class MemberOfferPage : IMemberPage
{
    /// <summary>The agents' tiles of one row at most, and a tile's width.</summary>
    private const int TilesInRow = 3;
    private const double TileWidth = 172;

    private readonly MemberContext context;
    private readonly Guid link;
    private readonly StackPanel column = new() { Width = 600 };
    private readonly ContentControl logo = new()
    {
        IsTabStop = false,
        HorizontalAlignment = HorizontalAlignment.Center,
        Margin = new Thickness(0, 0, 0, 20),
        Visibility = Visibility.Collapsed,
    };
    /// <summary>The logos that the tile drew: the store's 64 and 128 as the page last saw them.</summary>
    private (bool HasLogo, bool HasLogo128) logoDrawn;
    private readonly MemberBox? name;
    private readonly Button join;

    public MemberOfferPage(MemberContext context, MemberLinkView offer)
    {
        this.context = context;
        link = offer.Id;
        var shared = offer.Link;
        bool device = shared.Kind == SharedLinkPurpose.Device;
        column.Children.Add(logo);
        DrawLogo(offer);
        column.Children.Add(MemberLook.Title(MemberWords.Invites(shared.From ?? "", shared.Company?.Name, shared.Person, shared.Kind)));
        if (shared.Role is { } role)
        {
            var under = MemberLook.Muted(MemberWords.As(role));
            under.Margin = new Thickness(0, 6, 0, 0);
            column.Children.Add(under);
        }
        if (shared.JoinAgents.Count > 0)
        {
            var heading = StepLook.Words(MemberWords.YourAgents);
            heading.Margin = new Thickness(0, 28, 0, 12);
            column.Children.Add(heading);
            var marks = MemberLook.Marks(shared.JoinAgents.Select(agent => agent.Words));
            foreach (var row in shared.JoinAgents.Chunk(TilesInRow))
            {
                var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 14) };
                foreach (var agent in row) line.Children.Add(Tile(agent.Words, marks));
                column.Children.Add(line);
            }
        }

        // A role's code asks the name; a person's own code names the person already; a device code says whose devices
        // this PC joins, and asks no name.
        if (device)
        {
            if (shared.Person is { } owner)
            {
                var whose = StepLook.Words(MemberWords.JoinsWhose(owner, shared.Company?.Name, shared.From ?? ""));
                whose.Margin = new Thickness(0, 20, 0, 0);
                column.Children.Add(whose);
            }
        }
        else if (shared.Person is { } person)
        {
            var named = new Border
            {
                Width = 340,
                Height = 44,
                CornerRadius = new CornerRadius(10),
                Background = Look.SurfaceBrush,
                Padding = new Thickness(18, 0, 18, 0),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 16, 0, 0),
                Child = new TextBlock
                {
                    Text = person,
                    FontFamily = Look.TextFont,
                    FontSize = StepLook.Text,
                    Foreground = Look.Text,
                    VerticalAlignment = VerticalAlignment.Center,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                },
            };
            column.Children.Add(named);
        }
        else
        {
            name = new MemberBox(MemberWords.YourName, 340, 44, StepLook.Text, centred: false, spaced: false) { Margin = new Thickness(0, 16, 0, 0) };
            name.Box.MaxLength = 80;
            name.Box.TextChanged += (_, _) => Fits();
            name.Box.KeyDown += (_, e) =>
            {
                if (e.Key != VirtualKey.Enter) return;
                e.Handled = true;
                Join();
            };
            column.Children.Add(name);
            column.Loaded += (_, _) => name.Box.Focus(FocusState.Programmatic);
        }
        join = Capsules.White(device ? MemberWords.AddThisPc : MemberWords.Join);
        join.HorizontalAlignment = HorizontalAlignment.Center;
        join.Margin = new Thickness(0, 20, 0, 0);
        join.Click += (_, _) => Join();
        column.Children.Add(join);
        var agents = MemberLook.Muted(MemberWords.TheyAreAgents);
        agents.Margin = new Thickness(0, 16, 0, 0);
        column.Children.Add(agents);
        Fits();
    }

    public FrameworkElement View => column;

    public void Show(SharedLinksSnapshot snapshot)
    {
        if (snapshot.Links.FirstOrDefault(view => view.Id == link) is { } offer) DrawLogo(offer);
    }

    /// <summary>**The company's logo at 64**, the large one where the store keeps it: the offer's <c>logo</c> op brings it
    /// after the page opens, so the tile comes when its PNG does. A company with no logo has no tile.</summary>
    private void DrawLogo(MemberLinkView offer)
    {
        var kept = (offer.HasLogo, offer.HasLogo128);
        if (kept == logoDrawn) return;
        logoDrawn = kept;
        var png = (offer.HasLogo128 ? context.Members.Logo(link, large: true) : null) ?? (offer.HasLogo ? context.Members.Logo(link, large: false) : null);
        var tile = MemberLook.Logo(png, Look.LogoJoinSide);
        logo.Content = tile;
        logo.Visibility = tile is null ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>An agent's tile (14-join.png): its mark at 36, its name, and its role muted under it.</summary>
    private static Border Tile(SharedAgentName agent, IReadOnlyDictionary<string, MarkLook> marks)
    {
        var words = new StackPanel { Spacing = 2, HorizontalAlignment = HorizontalAlignment.Center };
        var glyph = Look.Glyph(marks.GetValueOrDefault(agent.Name), 36);
        glyph.HorizontalAlignment = HorizontalAlignment.Center;
        glyph.Margin = new Thickness(0, 0, 0, 10);
        words.Children.Add(glyph);
        var title = StepLook.Words(agent.Title, semibold: true);
        title.TextWrapping = TextWrapping.NoWrap;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        words.Children.Add(title);
        if (agent.Grey is { } grey)
        {
            var role = StepLook.Words(grey, Look.Muted, size: 14, line: 20);
            role.TextWrapping = TextWrapping.NoWrap;
            role.TextTrimming = TextTrimming.CharacterEllipsis;
            words.Children.Add(role);
        }
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(words, agent.Line);
        return new Border
        {
            Width = TileWidth,
            Padding = new Thickness(16, 18, 16, 18),
            CornerRadius = new CornerRadius(12),
            Background = Look.Brush(Look.CardFill),
            BorderBrush = Look.CardEdge,
            BorderThickness = new Thickness(1),
            Child = words,
        };
    }

    /// <summary>Join can be pressed while the name of a role's code fits the names' rule.</summary>
    private void Fits() => join.IsEnabled = name is null || SharedLinkJoins.NameFits(name.Box.Text.Trim());

    private void Join()
    {
        if (!join.IsEnabled) return;
        context.Members.Join(link, name?.Box.Text.Trim());
    }
}
