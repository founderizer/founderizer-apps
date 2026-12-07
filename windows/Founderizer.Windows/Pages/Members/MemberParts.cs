using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using Founderizer.Core;
using Founderizer.Core.Members;
using Founderizer.Windows.Marks;
using Founderizer.Windows.Pages.FirstRun;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using VirtualKey = Windows.System.VirtualKey;

namespace Founderizer.Windows.Pages.Members;

/// <summary>A page of the member's screens: it draws the store's state, and leaves the window once.</summary>
internal interface IMemberPage
{
    FrameworkElement View { get; }

    void Show(SharedLinksSnapshot snapshot);

    /// <summary>The page stays while its link goes (the check's third wrong value: its line and Back alone).</summary>
    bool Holds => false;

    /// <summary>The page leaves the window: its timers stop, and nothing that ends later draws.</summary>
    void Detach() { }
}

/// <summary>What each member page takes: the source, and Windows' wish for less motion.</summary>
internal sealed record MemberContext(Fleet.IMemberSource Members, Func<bool> ReduceMotion);

/// <summary>**The words of the member's screens** that are the app's own and no line of <see cref="SharedLinkWords"/>, as
/// the approved pictures write them (teams-join-people-design, ELEMENTS.md 11, 13, 14, 15, 16, 17 and 17k), in English
/// as every other screen of the PC.</summary>
internal static class MemberWords
{
    public const string JoinWithACode = "Join with a code";
    public const string FromYourCompany = "From your company";
    public const string AskForACode = "Ask the person who runs Founderizer at your company for a code.";
    public const string CodePlaceholder = "XXXX-XXXX";
    public const string Paste = "Paste";
    public const string LookingUp = "Looking up code…";
    public const string YourAgents = "Your agents";
    public const string YourName = "Your name";
    public const string Join = "Join";
    public const string TheyAreAgents = "They are AI agents.";
    public const string Reach = "Where do you want to reach your agents?";
    public const string OnlyHere = "Only here";
    public const string Connecting = "Connecting…";
    public const string Working = "Working…";
    public const string SetUpYourFleet = "Set up your fleet";
    public const string YourChatApps = "Your chat apps";
    public const string YourDevices = "Your devices";
    public const string AddDevice = "Add device";
    public const string ThisPc = "This PC";
    public const string RemoveThisPc = "Remove this PC";
    public const string Connect = "Connect";
    public const string Remove = "Remove";
    public const string Cancel = "Cancel";
    public const string Leave = "Leave";
    public const string Copy = "Copy";
    public const string Done = "Done";
    public const string Continue = "Continue";
    public const string Dismiss = "OK";
    public const string CodeEnded = "Code ended";
    public const string CheckPlaceholder = "0000";
    public const string NumberPlaceholder = "00000 00000";
    public const string DeviceCode = "Type this code on your new device:";
    public const string DeviceNumber = "Type the number that your new device shows:";
    public const string DeviceDigits = "Type these 4 digits on your other device:";
    public const string NumberWrong = "This number does not match. Check it on your new device.";
    public const string DeviceEnded = "This code ended. Start Add device again.";
    /// <summary>The hub's <c>most</c> to a new device code: the person has the most devices of a company.</summary>
    public const string DeviceMost = "You have the most devices that a company allows. Remove one first.";
    /// <summary>Each other refusal of Add device's asks (<c>later</c>, <c>unknown</c>), and an ask that got no answer.</summary>
    public const string DeviceNotNow = "Add device does not work now. Try again later.";
    public const string Leaving = "Leaving…";
    /// <summary>The button of a device code's page (ELEMENTS.md, the new device's page; B9's card b9-e11).</summary>
    public const string AddThisPc = "Add this PC";

    /// <summary>The join page's title (14-join.png): who invites the person, and to which company; a device code's page
    /// names whose devices this PC joins (ELEMENTS.md, the new device's page).</summary>
    public static string Invites(string from, string? company, string? person, SharedLinkPurpose? kind) =>
        kind == SharedLinkPurpose.Device ? person is null ? AddThisPc : $"Add this PC to {person}'s devices"
        : company is null ? $"{from} invites you" : $"{from} invites you to {company}";

    /// <summary>**The one line of a device code's page** (ELEMENTS.md, the new device's page): a code that somebody else
    /// gave would join that person's devices and write in their name, so the page says whose they are before the press.</summary>
    public static string JoinsWhose(string person, string? company, string from) =>
        (company is null ? $"This PC will show {person}'s chats with {from}'s agents" : $"This PC will show {person}'s chats in {company}") +
        $", and what you write here is sent in {person}'s name. Go on only if you are {person}.";

    public static string As(string role) => $"as {role}";
    public static string Message(string agent) => $"Message {agent}";
    public static string LeaveCompany(string company) => $"Leave {company}";
    public static string LeaveAsk(string company) => $"Leave {company}?";
    public static string CannotConnect(string app) => $"{app} cannot connect now.";
    public static string OpenToFinish(string app) => $"Open {app} on your phone to finish.";

    /// <summary>A chat app's name as its brand writes it.</summary>
    public static string AppName(string app) => app == "telegram" ? "Telegram" : "WhatsApp";

    /// <summary>Another device of the person, by its kind (the join wire's four words).</summary>
    public static string DeviceName(string? kind) => kind switch
    {
        "mac" => "Mac",
        "iphone" => "iPhone",
        "android" => "Android",
        _ => "PC",
    };
}

/// <summary>The look of the member's screens over <see cref="Look"/>: a company's logo from its PNG, the agents' marks of a
/// company, an agent's name line, and the code's own mark.</summary>
internal static class MemberLook
{
    /// <summary>The join's centred titles (13, 14, 21, 21k): 24 in Segoe UI Variable Display, semibold.</summary>
    public static TextBlock Title(string words)
    {
        var block = StepLook.Words(words, size: 24, line: 32, semibold: true);
        block.FontFamily = Look.Display;
        AutomationProperties.SetHeadingLevel(block, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1);
        return block;
    }

    /// <summary>Digits that a person reads to someone (the wait's number, the check's 4 digits): spaced, semibold.</summary>
    public static TextBlock Digits(string digits, double size, bool centred = true)
    {
        var block = Look.Words(digits, size, size + 8, semibold: true, wrap: false);
        block.CharacterSpacing = 120;
        block.IsTextSelectionEnabled = true;
        if (centred) block.HorizontalAlignment = HorizontalAlignment.Center;
        return block;
    }

    /// <summary>**A company's logo on its white plate** (<see cref="Look.LogoTile"/>), from the PNG that the store keeps; null
    /// where the company has none, or its bytes do not decode: a company with no logo has no tile.</summary>
    public static Border? Logo(byte[]? png, double side)
    {
        if (png is null) return null;
        try
        {
            var image = new BitmapImage();
            image.SetSource(new MemoryStream(png).AsRandomAccessStream());
            return Look.LogoTile(image, side);
        }
        catch (Exception e) when (e is ArgumentException or System.Runtime.InteropServices.COMException)
        {
            return null;
        }
    }

    /// <summary>**The marks of a company's agents** (the Mac's <c>GlyphLook.team</c>): one look for each agent's name in the
    /// company's order, at rest, so the join page, the pane and the chat give an agent the same mark.</summary>
    public static IReadOnlyDictionary<string, MarkLook> Marks(IEnumerable<SharedAgentName> agents) =>
        GlyphLook.Team(agents.Select(agent => agent.Name))
                 .ToDictionary(pair => pair.Key, pair => MarkLook.Of(pair.Value, AgentState.Online, moves: false), StringComparer.Ordinal);

    /// <summary>**The code's mark** (11-welcome-a.png, 16b): a rounded badge with three dots, drawn at
    /// <paramref name="side"/> in <paramref name="brush"/>.</summary>
    public static FrameworkElement CodeBadge(double side, Brush brush)
    {
        double width = side * 0.86, height = side * 0.58, dot = Math.Max(1.6, side * 0.1);
        var dots = new StackPanel { Orientation = Orientation.Horizontal, Spacing = dot * 0.9, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        for (int i = 0; i < 3; i++) dots.Children.Add(new Ellipse { Width = dot, Height = dot, Fill = brush });
        return new Grid
        {
            Width = side,
            Height = side,
            IsHitTestVisible = false,
            Children =
            {
                new Border
                {
                    Width = width,
                    Height = height,
                    CornerRadius = new CornerRadius(height * 0.28),
                    BorderBrush = brush,
                    BorderThickness = new Thickness(Math.Max(1, side * 0.075)),
                    Child = dots,
                },
            },
        };
    }

    /// <summary>**Muted words that move while the app waits** (the Mac's <c>ShimmeringWords</c>: a band of light crosses
    /// them); the caller stills them where Windows' animation effects are off.</summary>
    public static ShimmerText Moving(string words, double size = StepLook.Text, double line = StepLook.TextLine, bool semibold = false)
    {
        var moving = new ShimmerText { Text = words, HorizontalAlignment = HorizontalAlignment.Center, Light = Look.TextColor };
        moving.Words.FontFamily = semibold ? Look.Display : Look.TextFont;
        moving.Words.FontSize = size;
        moving.Words.LineHeight = line;
        moving.Words.FontWeight = semibold ? FontWeights.SemiBold : FontWeights.Normal;
        moving.Words.Foreground = Look.Muted;
        AutomationProperties.SetName(moving, words);
        return moving;
    }

    /// <summary>A message's time in a row of the pane: its hour today, else its day (the hub's seconds, this PC's zone),
    /// in English as every screen of the PC; none for a second that no date holds (<see cref="SharedLinkTimes"/>).</summary>
    public static string RowTime(long at, DateTimeOffset now)
    {
        if (SharedLinkTimes.Local(at, TimeZoneInfo.Local) is not { } time) return "";
        return time.Date == now.ToLocalTime().Date
            ? time.ToString("HH:mm", System.Globalization.CultureInfo.InvariantCulture)
            : time.ToString("d MMM", System.Globalization.CultureInfo.InvariantCulture);
    }

    /// <summary>The stamp over a chat's messages (16-member-window.png: "Today 10:40"); none for a second that no date
    /// holds.</summary>
    public static string Stamp(long at, DateTimeOffset now)
    {
        if (SharedLinkTimes.Local(at, TimeZoneInfo.Local) is not { } time) return "";
        var today = now.ToLocalTime().Date;
        var hour = time.ToString("HH:mm", System.Globalization.CultureInfo.InvariantCulture);
        return time.Date == today ? "Today " + hour
             : time.Date == today.AddDays(-1) ? "Yesterday " + hour
             : time.ToString("d MMM", System.Globalization.CultureInfo.InvariantCulture) + " " + hour;
    }

    /// <summary>A muted line that the pages say beside a step (a wait, a press that goes).</summary>
    public static TextBlock Muted(string words, bool centred = true)
    {
        var block = centred ? StepLook.Words(words, Look.Muted) : Look.Words(words, brush: Look.Muted);
        AutomationProperties.SetLiveSetting(block, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        return block;
    }
}

/// <summary>**The join's field** (13-enter-code.png, 21k-wait-check.png): a rounded box of the surface, 10 at its corners,
/// its words large and spaced, the accent's edge while it has the caret; a plain button can stand inside its right end
/// (Paste). A code's and digits' box sets its words apart, a name's box does not. Its placeholder stands in the muted
/// colour on the box itself.</summary>
internal sealed class MemberBox : Grid
{
    private static readonly SolidColorBrush Clear = new(Color.FromArgb(0, 0, 0, 0));
    private readonly Border frame;

    public TextBox Box { get; }

    public MemberBox(string placeholder, double width, double height, double size, bool centred, bool spaced = true, UIElement? inside = null)
    {
        Width = width;
        Height = height;
        HorizontalAlignment = HorizontalAlignment.Center;
        frame = new Border { CornerRadius = new CornerRadius(10), Background = Look.SurfaceBrush, BorderThickness = new Thickness(1.5) };
        Box = new PlainTextBox
        {
            FontFamily = Look.TextFont,
            FontSize = size,
            FontWeight = spaced ? FontWeights.Medium : FontWeights.Normal,
            CharacterSpacing = spaced ? 160 : 0,
            Padding = new Thickness(0),
            MinHeight = 0,
            BorderThickness = new Thickness(0),
            Background = Clear,
            VerticalAlignment = VerticalAlignment.Center,
            TextAlignment = centred ? TextAlignment.Center : TextAlignment.Left,
            Margin = new Thickness(centred ? 12 : 22, 0, inside is null ? (centred ? 12 : 22) : 96, 0),
            AcceptsReturn = false,
            TextWrapping = TextWrapping.NoWrap,
            PlaceholderText = placeholder,
            // A code, digits and a person's own name: no spell check, and no prediction that learns them.
            IsSpellCheckEnabled = false,
            IsTextPredictionEnabled = false,
            PlaceholderForeground = Look.Muted,
        };
        foreach (var state in new[] { "", "PointerOver", "Focused", "Disabled" })
        {
            Box.Resources["TextControlBackground" + state] = Clear;
            Box.Resources["TextControlBorderBrush" + state] = Clear;
            Box.Resources["TextControlForeground" + state] = Look.Text;
            Box.Resources["TextControlPlaceholderForeground" + state] = Look.Muted;
        }
        Box.Resources["TextControlBorderThemeThickness"] = new Thickness(0);
        Box.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        AutomationProperties.SetName(Box, placeholder);
        Box.GotFocus += (_, _) => Paint();
        Box.LostFocus += (_, _) => Paint();
        Children.Add(frame);
        Children.Add(Box);
        if (inside is FrameworkElement end)
        {
            end.HorizontalAlignment = HorizontalAlignment.Right;
            end.VerticalAlignment = VerticalAlignment.Center;
            end.Margin = new Thickness(0, 0, 10, 0);
            Children.Add(end);
        }
        Paint();
    }

    private void Paint() =>
        frame.BorderBrush = Box.FocusState != FocusState.Unfocused ? Look.Brush(Look.Accent) : Look.Brush(Look.White(0.10));
}

/// <summary>**The join's frame** (13, 14, 15, 21 and 21k: the first run's frame, <see cref="FirstRunHost"/>): the page fills
/// the window's canvas, its step in the middle of the room, and Back at its top left; Esc is Back.</summary>
internal sealed class MemberJoinFrame : Grid
{
    private readonly Grid room = new();
    private readonly ScrollViewer scroll;
    private readonly Button back;

    public event Action? Back;

    public MemberJoinFrame()
    {
        Background = Look.CanvasBrush;
        scroll = new ScrollViewer
        {
            Content = room,
            HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            IsTabStop = false,
        };
        scroll.SizeChanged += (_, e) => room.MinHeight = e.NewSize.Height;
        Children.Add(scroll);
        back = new Button
        {
            Style = StepControls.Plain,
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(22, 20, 0, 0),
            Padding = new Thickness(6, 4, 8, 4),
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 7,
                Children = { StepLook.Glyph(StepLook.ChevronLeft, 12, Look.Muted), Look.Words(SetupViewWords.Back, StepLook.Text, 20, Look.Muted, wrap: false) },
            },
        };
        AutomationProperties.SetName(back, SetupViewWords.Back);
        back.Click += (_, _) => Back?.Invoke();
        Children.Add(back);
        var escape = new KeyboardAccelerator { Key = VirtualKey.Escape };
        escape.Invoked += (_, e) =>
        {
            e.Handled = true;
            Back?.Invoke();
        };
        KeyboardAccelerators.Add(escape);
    }

    /// <summary>The step that shows, in the middle of the room; a new step opens at the room's top.</summary>
    public void Show(FrameworkElement step)
    {
        if (room.Children.Count == 1 && ReferenceEquals(room.Children[0], step)) return;
        room.Children.Clear();
        step.HorizontalAlignment = HorizontalAlignment.Center;
        step.VerticalAlignment = VerticalAlignment.Center;
        room.Children.Add(step);
        scroll.ChangeView(null, 0, null, disableAnimation: true);
    }
}
