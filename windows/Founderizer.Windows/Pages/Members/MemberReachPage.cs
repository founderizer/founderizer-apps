using System;
using System.Linq;
using Founderizer.Core;
using Founderizer.Core.Members;
using Founderizer.Windows.Marks;
using Founderizer.Windows.Pages.FirstRun;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Founderizer.Windows.Pages.Members;

/// <summary>**Where do you want to reach your agents?** (15-reach.png; ELEMENTS.md E18, with B9 10.21's rule 2: no Discord
/// in a member app at the launch): one card for WhatsApp and one for Telegram with their marks, and the quiet link "Only
/// here". A press starts Connect of that app for the first agent of the company, in the language of the screens, and its
/// answer shows under the cards.</summary>
internal sealed class MemberReachPage : IMemberPage
{
    private readonly MemberContext context;
    private readonly Guid link;
    private readonly StackPanel column = new() { Width = 520 };
    private readonly Button whatsApp, telegram;
    private readonly ShimmerText connecting = MemberLook.Moving(MemberWords.Connecting);
    private readonly TextBlock said = MemberLook.Muted("");

    public MemberReachPage(MemberContext context, Guid link, Action onlyHere)
    {
        this.context = context;
        this.link = link;
        column.Children.Add(MemberLook.Title(MemberWords.Reach));
        whatsApp = Card(ChatBrand.WhatsApp, "whatsapp");
        telegram = Card(ChatBrand.Telegram, "telegram");
        var cards = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 14,
            HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 28, 0, 0),
            Children = { whatsApp, telegram },
        };
        column.Children.Add(cards);
        connecting.Margin = said.Margin = new Thickness(0, 18, 0, 0);
        connecting.Visibility = said.Visibility = Visibility.Collapsed;
        column.Children.Add(connecting);
        column.Children.Add(said);
        var only = StepControls.Link(MemberWords.OnlyHere, "member-only-here");
        only.Margin = new Thickness(0, 22, 0, 0);
        only.Click += (_, _) => onlyHere();
        column.Children.Add(only);
    }

    public FrameworkElement View => column;

    public void Show(SharedLinksSnapshot snapshot)
    {
        var view = snapshot.Links.FirstOrDefault(one => one.Id == link);
        // Connect opens the account of the company's first agent: none before `list` answered
        whatsApp.IsEnabled = telegram.IsEnabled = view?.Link.Agents.Count > 0;
        if (view?.Connect is not { } connect)
        {
            connecting.Visibility = said.Visibility = Visibility.Collapsed;
            connecting.Shimmer = false;
            return;
        }
        var app = MemberWords.AppName(connect.App);
        bool waits = connect.Answer is null && !context.Members.GaveUp(link, connect.Request);
        connecting.Visibility = waits ? Visibility.Visible : Visibility.Collapsed;
        connecting.Shimmer = waits && !context.ReduceMotion();
        said.Visibility = waits ? Visibility.Collapsed : Visibility.Visible;
        bool took = connect.Answer?.Flag("ok") == true;
        said.Text = took ? MemberWords.OpenToFinish(app) : MemberWords.CannotConnect(app);
        said.Foreground = took ? Look.Muted : Look.Orange;
    }

    /// <summary>A chat app's card (15-reach.png): its mark and name on the card's grey, 52 high, a little lighter under the
    /// pointer.</summary>
    private Button Card(ChatBrand brand, string app)
    {
        var face = new Border
        {
            Height = 52,
            MinWidth = 164,
            Padding = new Thickness(18, 0, 22, 0),
            CornerRadius = new CornerRadius(10),
            Background = Look.Brush(Look.CardFill),
            BorderBrush = Look.CardEdge,
            BorderThickness = new Thickness(1),
            Child = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 10,
                VerticalAlignment = VerticalAlignment.Center,
                Children = { Icons.Of(brand, 20), Look.Words(MemberWords.AppName(app), StepLook.Text, 20, wrap: false) },
            },
        };
        var card = new Button { Style = StepControls.Plain, CornerRadius = face.CornerRadius, Content = face };
        card.PointerEntered += (_, _) => face.Background = Look.Brush(Look.Lifted);
        card.PointerExited += (_, _) => face.Background = Look.Brush(Look.CardFill);
        card.IsEnabledChanged += (_, _) =>
        {
            face.Opacity = card.IsEnabled ? 1 : 0.5;
            // a card that turns disabled gets no exit of the pointer: its lighter grey goes with it
            if (!card.IsEnabled) face.Background = Look.Brush(Look.CardFill);
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(card, MemberWords.AppName(app));
        card.Click += (_, _) =>
        {
            if (context.Members.Snapshot.Links.FirstOrDefault(one => one.Id == link)?.Link.Agents.FirstOrDefault() is { } first)
                context.Members.Connect(link, app, first.Agent);
        };
        return card;
    }
}
