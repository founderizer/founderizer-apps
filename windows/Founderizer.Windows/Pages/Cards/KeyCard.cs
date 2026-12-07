using System;
using System.Collections.Generic;
using System.Linq;
using System.Numerics;
using Founderizer.Core;
using Founderizer.Owner.Vault;
using Founderizer.Windows.Fleet;
using Founderizer.Windows.Marks;
using Founderizer.Windows.Pages.FirstRun;
using Microsoft.UI.Composition;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace Founderizer.Windows.Pages.Cards;

/// <summary>**The mark of a key save** (the Mac's <c>KeySaveMark</c>; the owner, 20 November 2026: "no text needed, just a
/// nice animation of loading and then a nice and smooth check"): a third of a circle, round at its ends, in the muted
/// colour, that turns once every 0.9 s while his save runs; then the check in its circle, white, which goes quiet (muted)
/// after 0.31 s over 0.3 s. The folded card of a request that a saved key answered shows the same check at rest. The ring
/// turns by the compositor, so a motion that goes on never makes the window draw again. With Windows' animation effects
/// off the ring is whole and still and the check comes muted at once. The word stands behind the mark: in its hover words
/// and for an assistive app ("Saving…", "Saved").</summary>
internal sealed class KeySaveMark : Grid
{
    private static readonly UISettings Settings = new();
    /// <summary>The check's white time and its quieting, in seconds (the Mac's <c>white</c> and <c>quieting</c>); then the
    /// folded card can take the card's place (<see cref="Settles"/>).</summary>
    public const double White = 0.31, Quieting = 0.3;
    public static TimeSpan Settles => TimeSpan.FromMilliseconds((White + Quieting) * 1000 + 60);

    private readonly double side;
    private readonly Path ring;
    private readonly FrameworkElement check, whiteCheck;
    private bool? saved;
    private bool turning;

    /// <param name="point">The check's size: 14 at the end of a chat card's title (the Mac's <c>chat</c>), 22 in the place
    /// of the answers at hand (<c>step</c>).</param>
    public KeySaveMark(double point = 14)
    {
        side = point + 2;
        Width = Height = side;
        IsHitTestVisible = false;
        // The circle of the check, measured as the Mac measures `checkmark.circle`: across and its line in proportion.
        double width = 1.25 * point / 14, across = 14.75 * point / 14, r = (across - width) / 2, c = side / 2;
        var figure = new PathFigure { StartPoint = new global::Windows.Foundation.Point(c + r, c), IsClosed = false };
        // a third of the circle (the Mac's strokeEnd 0.32), counter-clockwise as the Mac's turns
        double end = -2 * Math.PI * 0.32;
        figure.Segments.Add(new ArcSegment
        {
            Point = new global::Windows.Foundation.Point(c + r * Math.Cos(end), c + r * Math.Sin(end)),
            Size = new global::Windows.Foundation.Size(r, r),
            SweepDirection = SweepDirection.Counterclockwise,
            IsLargeArc = false,
        });
        ring = new Path
        {
            Data = new PathGeometry { Figures = { figure } },
            Stroke = Look.Muted,
            StrokeThickness = width,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
        };
        check = Icons.Of(Icons.CheckCircle20, Look.Muted, point);
        whiteCheck = Icons.Of(Icons.CheckCircle20, Look.Brush(Look.White(1)), point);
        foreach (var part in new[] { check, whiteCheck })
        {
            part.HorizontalAlignment = HorizontalAlignment.Center;
            part.VerticalAlignment = VerticalAlignment.Center;
        }
        Children.Add(ring);
        Children.Add(check);
        Children.Add(whiteCheck);
        Loaded += (_, _) => Turn();
        Unloaded += (_, _) => Rest();
        Show(false, draws: false);
    }

    /// <summary>The ring (false) or the check (true). <paramref name="draws"/>: the check comes now, white, and goes quiet;
    /// false: the check at rest, as the folded card shows it.</summary>
    public void Show(bool isSaved, bool draws)
    {
        if (saved == isSaved) return;
        saved = isSaved;
        var words = isSaved ? KeyCardWords.Saved : KeyCardWords.Saving;
        ToolTipService.SetToolTip(this, words);
        AutomationProperties.SetName(this, words);
        ring.Visibility = isSaved ? Visibility.Collapsed : Visibility.Visible;
        check.Visibility = isSaved ? Visibility.Visible : Visibility.Collapsed;
        whiteCheck.Visibility = isSaved && draws ? Visibility.Visible : Visibility.Collapsed;
        whiteCheck.Opacity = 1;
        if (isSaved) Rest(); else Turn();
        if (!isSaved || !draws) return;
        if (!Settings.AnimationsEnabled)
        {
            whiteCheck.Visibility = Visibility.Collapsed;
            return;
        }
        // white, then quiet over the Mac's 0.3 s
        var visual = ElementCompositionPreview.GetElementVisual(whiteCheck);
        var fade = visual.Compositor.CreateScalarKeyFrameAnimation();
        fade.InsertKeyFrame(0, 1);
        fade.InsertKeyFrame(1, 0);
        fade.DelayTime = TimeSpan.FromSeconds(White);
        fade.Duration = TimeSpan.FromSeconds(Quieting);
        visual.StartAnimation("Opacity", fade);
    }

    private void Turn()
    {
        if (turning || saved == true || !IsLoaded) return;
        // with the animation effects off: the whole circle, still
        if (!Settings.AnimationsEnabled)
        {
            ring.Data = new EllipseGeometry
            {
                Center = new global::Windows.Foundation.Point(side / 2, side / 2),
                RadiusX = (14.75 * (side - 2) / 14 - ring.StrokeThickness) / 2,
                RadiusY = (14.75 * (side - 2) / 14 - ring.StrokeThickness) / 2,
            };
            return;
        }
        var visual = ElementCompositionPreview.GetElementVisual(ring);
        visual.CenterPoint = new Vector3((float)(side / 2), (float)(side / 2), 0);
        var turn = visual.Compositor.CreateScalarKeyFrameAnimation();
        turn.InsertKeyFrame(0, 0);
        turn.InsertKeyFrame(1, -360, visual.Compositor.CreateLinearEasingFunction());
        turn.Duration = TimeSpan.FromSeconds(0.9);
        turn.IterationBehavior = AnimationIterationBehavior.Forever;
        visual.StartAnimation("RotationAngleInDegrees", turn);
        turning = true;
    }

    private void Rest()
    {
        if (!turning) return;
        turning = false;
        var visual = ElementCompositionPreview.GetElementVisual(ring);
        visual.StopAnimation("RotationAngleInDegrees");
        visual.RotationAngleInDegrees = 0;
    }
}

/// <summary>**A field of the key's form** (the Mac's <c>fleetField</c> in Windows' look, as a step's <see cref="SecretField"/>
/// draws it): 32 high, a corner of 4, Windows' fill and its edge with the lighter bottom line, the caret's violet line at
/// its foot while it has the cursor; a text box, or a password box with no button that shows the words. It takes the
/// width of its place: in a request's card from where the values start to the row's end.</summary>
internal sealed class KeyField : Grid
{
    private readonly Border frame = new() { CornerRadius = new CornerRadius(4), BorderThickness = new Thickness(1) };
    private readonly Rectangle focusLine = new()
    {
        Height = 2, VerticalAlignment = VerticalAlignment.Bottom, Fill = Look.Link, RadiusX = 1, RadiusY = 1,
        Visibility = Visibility.Collapsed, Margin = new Thickness(0.5, 0, 0.5, 0),
    };
    public TextBox? Text { get; }
    public PasswordBox? Secret { get; }
    public Control Box => (Control?)Text ?? Secret!;

    /// <summary>His change of the field's words, never a change that the form made.</summary>
    public event Action<string>? Changed;
    /// <summary>Enter in the field.</summary>
    public event Action? Entered;

    private bool setting;
    /// <summary>The field was let go (<see cref="LetGo"/>): no change of its box reaches the form until <see cref="Take"/>
    /// fills it from the form again.</summary>
    private bool letGo;
    /// <summary>The words that the box last gave the form, or that a draw last put in it from the form; null before either,
    /// and after a <see cref="LetGo"/>, so that this memory keeps no key that the field let go (the coordinator's read of
    /// U5d, after round 2).</summary>
    private string? given;

    public KeyField(string placeholder, string id, bool secret, bool code = false, double height = 32, double size = 14)
    {
        Height = height;
        MinWidth = 0;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        Control box;
        if (secret)
        {
            Secret = new PasswordBox { PasswordRevealMode = PasswordRevealMode.Hidden, PlaceholderText = placeholder };
            Secret.PasswordChanged += (_, _) => { if (!setting && !letGo) Changed?.Invoke(given = Secret.Password); };
            box = Secret;
        }
        else
        {
            // its placeholder in the look's muted colour on the box itself: a TextBox takes the resource only while this is empty
            Text = new TextBox { PlaceholderText = placeholder, PlaceholderForeground = Look.Muted, AcceptsReturn = false, TextWrapping = TextWrapping.NoWrap };
            if (code) Text.FontFamily = new FontFamily("Cascadia Mono, Consolas");
            Text.TextChanged += (_, _) => { if (!setting && !letGo) Changed?.Invoke(given = Text.Text); };
            box = Text;
        }
        box.FontSize = size;
        if (!code) box.FontFamily = Look.TextFont;
        box.Padding = new Thickness(0);
        box.MinHeight = 0;
        box.BorderThickness = new Thickness(0);
        box.Background = Look.Clear;
        box.VerticalAlignment = VerticalAlignment.Center;
        box.Margin = new Thickness(11, 1, 11, 0);
        box.VerticalContentAlignment = VerticalAlignment.Center;
        box.Resources["TextControlThemeMinHeight"] = 0d;
        box.Resources["TextControlThemePadding"] = new Thickness(0);
        foreach (var state in new[] { "", "PointerOver", "Focused", "Disabled" })
        {
            box.Resources["TextControlBackground" + state] = Look.Clear;
            box.Resources["TextControlBorderBrush" + state] = Look.Clear;
            box.Resources["TextControlForeground" + state] = Look.Text;
            box.Resources["TextControlPlaceholderForeground" + state] = Look.Muted;
        }
        box.Resources["TextControlBorderThemeThickness"] = new Thickness(0);
        box.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        AutomationProperties.SetName(box, placeholder);
        AutomationProperties.SetAutomationId(box, id);
        box.GotFocus += (_, _) => Paint();
        box.LostFocus += (_, _) => Paint();
        box.KeyDown += (_, e) =>
        {
            if (e.Key != global::Windows.System.VirtualKey.Enter) return;
            e.Handled = true;
            Entered?.Invoke();
        };
        Children.Add(frame);
        Children.Add(box);
        Children.Add(focusLine);
        Paint();
    }

    /// <summary>The words that the form holds now, where they differ from the field's: a change of his never comes back to
    /// him as a change, and the cursor stays where he left it.</summary>
    public void Set(string words)
    {
        var now = Text?.Text ?? Secret!.Password;
        if (now == words) return;
        setting = true;
        try
        {
            if (Text is { } text) text.Text = words;
            else Secret!.Password = words;
        }
        finally
        {
            setting = false;
        }
    }

    /// <summary>**Let go: no later change of the box reaches the form, then the box empties** (the readers of PC piece U5d,
    /// rounds 1 and 2): a field that the view lets go keeps no key in memory, also collapsed or out of the window's tree.
    /// The order matters: a TextBox raises TextChanged after <see cref="Set"/> returns, so without the mark the emptied
    /// box would reach the field's handler and empty the form that is still open (its user name, its address, its
    /// variable, its note), and an Edit would drop the reference of a save that waits.</summary>
    public void LetGo()
    {
        letGo = true;
        given = null;
        Set("");
    }

    /// <summary>**The form's words, and the box is the form's again**: after a <see cref="LetGo"/>, a draw fills the box from
    /// the form, and his changes reach the form again. A change that the box raises later reads its words then, which are
    /// the form's, so the form's own check of a change takes it for none.</summary>
    public void Take(string words)
    {
        // **A draw between his key and its change puts no older words back** (the readers of U5d, round 2): while the form
        // holds what this box gave it last, the box keeps its own words, which can hold a key press whose change has not
        // come yet.
        if (letGo || words != given) Set(words);
        given = words;
        letGo = false;
    }

    /// <summary>The words in the empty field, also its name for assistive apps: a row of the same field can take another
    /// title (Add secret's kind: "Password" or "Key").</summary>
    public void Placeholder(string words)
    {
        if (Text is { } text) text.PlaceholderText = words;
        else Secret!.PlaceholderText = words;
        AutomationProperties.SetName(Box, words);
    }

    /// <summary>His keys reach the field: not while a step of the form runs, which reads the fields after its first calls.</summary>
    public bool Enabled
    {
        get => Box.IsEnabled;
        set { Box.IsEnabled = value; Opacity = value ? 1 : 0.6; }
    }

    private void Paint()
    {
        bool focused = Box.FocusState != FocusState.Unfocused;
        frame.Background = Look.Brush(focused ? Look.Rgb(0x1E, 0x1E, 0x1E) : Look.White(0.06));
        frame.BorderBrush = Look.FieldEdge(Height, focused ? Look.White(0.08) : Look.White(0.45));
        focusLine.Visibility = focused ? Visibility.Visible : Visibility.Collapsed;
    }
}

/// <summary>**The secure form of a key, drawn** (the Mac's <c>SecretEntryView</c> in Windows' look; PC piece U5d, a ported
/// Mac element, the plan's decision 2): the owner types one key or one login, and the fleet's central vault keeps it. The
/// model is the library's <see cref="SecretForm"/>, and what it draws is <see cref="KeyFormLook"/>: this view only draws it
/// and gives his presses to the form. Nothing of a value goes anywhere but the form's own fields: no draft, no file, no
/// log; the form empties them once the hub has the reference, and each draw sets every box from the form, in every phase,
/// so a box empties with it (the readers of U5d); a box that the view lets go is emptied first.
///
/// **In a request's card** (<see cref="KeyFormAt.Card"/>; the owner, 26 November 2026: "also on a card, alignment is very
/// important and this does not look good at all"; the Mac's fix of 27 November, <c>4a7e69f47</c> and <c>fcd608e2c</c>): the
/// form and its buttons take the card's width, with no width of their own, so they end where the card's words and Copy
/// prompt end; the rows' values start after one column of their titles, as wide as the widest title, while the widest
/// value (the variable name's words, or a field's 200) fits beside it, and else every row of the card stands under its
/// title; a field runs to the row's end. **On Needs you** (<see cref="KeyFormAt.Step"/>) a request that names all but
/// the value is its fields alone in the middle, Decline and Save in one row and the link Needs clarification under them;
/// any other keeps its rows. **Save a secret** (<see cref="KeyFormAt.Sheet"/>) has the Kind, the headings and the
/// footer of Add secret.
///
/// **His cursor stays where he types**: each part has one place that a draw shows or hides, a field is made once for its
/// row, and a draw changes only what changed, because a field that leaves the window's tree loses the cursor.</summary>
internal sealed class KeyFormView : StackPanel
{
    private readonly KeyFormAt place;
    private readonly Section fits, rows, access, noVault, saved;
    private readonly Border rowsCard = Card(), accessCard = Card(), savedCard = Card(), noVaultCard = Card(), fitsCard = Card();
    /// <summary>The rows of a card or a sheet, each at a grid row (a field's row never leaves it while its form stands), and
    /// the step's fields alone, in the middle.</summary>
    private readonly Grid rowsPanel = new();
    private readonly StackPanel alonePanel = new() { Spacing = 10, HorizontalAlignment = HorizontalAlignment.Center };
    private readonly StackPanel accessPanel = new(), savedPanel = new(), fitsPanel = new();
    private readonly Grid rowsHost = new();
    private readonly TextBlock message = Look.Words("", 12, 16, Look.Orange);
    private readonly Grid actions = new() { ColumnSpacing = 8, RowSpacing = 0 };
    private readonly StackPanel trailing = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    private readonly Field clarifyBox;
    private readonly ShimmerText waitWords = new();
    private readonly Grid waitRow = new() { Padding = new Thickness(KeyFormLook.RowInset, 12, KeyFormLook.RowInset, 12), Visibility = Visibility.Collapsed };
    private readonly Microsoft.UI.Dispatching.DispatcherQueueTimer? waitTimer;
    private readonly Dictionary<string, KeyField> fields = [];
    private readonly List<KeyRow> rowViews = [];
    /// <summary>The row of each field, made once for the form, by the row's id; and the rules between the rows.</summary>
    private readonly Dictionary<string, KeyRow> fieldRows = new(StringComparer.Ordinal);
    private readonly List<FrameworkElement> rules = [];
    /// <summary>The view stands in the window (<see cref="KeyViewPresence"/>: its Loaded minus its Unloaded, never below zero).</summary>
    private readonly KeyViewPresence presence = new();
    private readonly Dictionary<KeyButton, Button> buttons = [];
    private readonly Button noVaultRetry;
    private KeyFormShelf.Hold? hold;
    private KeyClarifyDrafts? drafts;
    private Uri? hub;
    private string? database;
    private Func<string, string> label = n => n;
    private Func<string, MarkLook?> face = _ => null;
    private bool detailsOpen;
    private KeyFormLook? shown;
    private string shownRows = "", shownAccess = "", shownSaved = "", shownButtons = "", shownFits = "";
    private string clarifyText = "";
    private bool waitHeld, fitting = true;

    /// <summary>The form's look for its card changed (the ring, the check, the card whole): the card draws again.</summary>
    public event Action<KeySaveLook?>? Looked;
    /// <summary>The form is at its end (the Mac's <c>onDone</c>): Done after a save, a decline, his words.</summary>
    public event Action? Ended;

    /// <summary>One section of the form, made once: in Save a secret its heading over its card and its footer under it; in a
    /// card or at hand the card's own words say what it is.</summary>
    private sealed class Section : StackPanel
    {
        public TextBlock Heading { get; }
        public TextBlock Footer { get; }
        public Grid Place { get; } = new();

        public Section(string heading)
        {
            Heading = Form.Heading(heading);
            Footer = Form.Footer("");
            Children.Add(Heading);
            Children.Add(Place);
            Children.Add(Footer);
            Visibility = Visibility.Collapsed;
        }

        public void Show(bool shows, bool heading, string? footer)
        {
            Visibility = shows ? Visibility.Visible : Visibility.Collapsed;
            Heading.Visibility = heading ? Visibility.Visible : Visibility.Collapsed;
            Footer.Text = footer ?? "";
            Footer.Visibility = footer is null ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    private static Border Card() => new()
    {
        Background = Look.SurfaceBrush,
        BorderBrush = Look.CardEdge,
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(8),
    };

    public KeyFormView(KeyFormAt place)
    {
        this.place = place;
        Spacing = 14;
        bool step = place == KeyFormAt.Step;
        HorizontalAlignment = step ? HorizontalAlignment.Center : HorizontalAlignment.Stretch;
        // In a card, the form's own sections stand on the card's surface with its edge, a little lighter than the card.
        if (place == KeyFormAt.Card)
            foreach (var card in new[] { fitsCard, rowsCard, accessCard, savedCard, noVaultCard }) card.Background = Look.Brush(Look.White(0.03));
        fits = new Section(KeyCardWords.InTheVaultAlready);
        rows = new Section(KeyCardWords.AddSecret);
        access = new Section(KeyCardWords.WhoCanUseIt);
        noVault = new Section(KeyCardWords.AddSecret);
        saved = new Section(KeyCardWords.Saved);
        fitsCard.Child = fitsPanel;
        fits.Place.Children.Add(fitsCard);
        rowsCard.Child = rowsPanel;
        rowsHost.Children.Add(rowsCard);
        rowsHost.Children.Add(alonePanel);
        rows.Place.Children.Add(rowsHost);
        accessCard.Child = accessPanel;
        access.Place.Children.Add(accessCard);
        savedCard.Child = savedPanel;
        saved.Place.Children.Add(savedCard);
        noVault.Place.Children.Add(noVaultCard);
        noVaultRetry = Buttons.Plain(KeyCardWords.TryAgain);
        AutomationProperties.SetAutomationId(noVaultRetry, "secret-vault-retry");
        noVaultRetry.Click += (_, _) => { if (hold is { } now) _ = now.Form.StartAsync(); };
        noVaultCard.Child = MarkRow(null, KeyCardWords.NoVault, KeyCardWords.NoVaultDetail, null, noVaultRetry);

        waitRow.Children.Add(waitWords);
        waitTimer = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread()?.CreateTimer();
        if (waitTimer is { } timer)
        {
            // **The app's one loading look**: nothing for a second, then the moving words (the Mac's Held and LoadingLine).
            timer.Interval = TimeSpan.FromSeconds(1);
            timer.IsRepeating = false;
            timer.OnTick(() => { waitHeld = false; DrawWait(); });
        }
        message.IsTextSelectionEnabled = true;
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(message, "secret-message");
        AutomationProperties.SetLiveSetting(message, AutomationLiveSetting.Polite);
        if (step)
        {
            message.TextAlignment = TextAlignment.Center;
            message.HorizontalAlignment = HorizontalAlignment.Center;
            message.FontSize = StepLook.Text;
            message.LineHeight = StepLook.TextLine;
        }
        clarifyBox = new Field(step ? 44 : 40, step ? 15 : 14, 16, most: 8) { Visibility = Visibility.Collapsed };
        clarifyBox.Typed += ClarifyTyped;
        clarifyBox.Sent += () => _ = ClarifyAsync();
        clarifyBox.Hovers(null, KeyCardWords.SendThisMessage);
        AutomationProperties.SetAutomationId(clarifyBox.Box, "secret-clarify-words");
        AutomationProperties.SetName(clarifyBox.SendButton, KeyCardWords.SendMessage);
        if (step)
        {
            clarifyBox.Width = StepLook.FieldWidth;
            clarifyBox.HorizontalAlignment = HorizontalAlignment.Center;
        }
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actions.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        actions.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        if (step)
        {
            // in the middle: Decline and Save in one row, and the link, or its field, under them
            trailing.HorizontalAlignment = HorizontalAlignment.Center;
            Grid.SetColumnSpan(trailing, 3);
        }
        else
        {
            trailing.HorizontalAlignment = HorizontalAlignment.Right;
            Grid.SetColumn(trailing, 2);
            actions.SizeChanged += (_, _) => DispatcherQueue?.Enqueue(FitActions);
        }
        actions.Children.Add(trailing);
        foreach (var part in new FrameworkElement[] { fits, rows, access, noVault, saved }) Children.Add(part);
        Children.Add(message);
        if (!step) Children.Add(clarifyBox);
        Children.Add(actions);
        if (step) Children.Add(clarifyBox);
        // a new width can put the rows under their titles: drawn after the layout pass, never inside it
        SizeChanged += (_, e) =>
        {
            if (e.PreviousSize.Width != e.NewSize.Width) DispatcherQueue?.Enqueue(Draw);
        };
        // **A view that leaves the window keeps no key** (the readers of U5d, round 2): its boxes are let go, and the form
        // keeps the words; its next Loaded draws them back from the form.
        Unloaded += (_, _) =>
        {
            if (!presence.Unloaded()) return;
            foreach (var field in fields.Values) field.LetGo();
            Watch(null, keep: true);
        };
        Loaded += (_, _) =>
        {
            presence.Loaded();
            if (hold is { } kept) Watch(kept);
            Draw();
        };
    }

    /// <summary>The form of <paramref name="next"/>, where it stands now. <paramref name="details"/>: the card's Details are
    /// open, which shows the request's note. <paramref name="names"/>: an agent's name as the app shows it;
    /// <paramref name="faces"/>: its mark for "Who can use it".</summary>
    public void Show(KeyFormShelf.Hold next, KeyClarifyDrafts words, Uri at, string generation, bool details,
                     Func<string, string> names, Func<string, MarkLook?> faces)
    {
        drafts = words;
        hub = at;
        database = generation;
        label = names;
        face = faces;
        detailsOpen = details;
        if (!ReferenceEquals(hold, next))
        {
            Watch(next);
            // the boxes of another form go, and none goes with a key in it: let go first, so their emptying reaches no form
            foreach (var old in fields.Values) old.LetGo();
            fields.Clear();
            foreach (var old in buttons.Values) Remove(old);
            buttons.Clear();
            rowViews.Clear();
            fieldRows.Clear();
            rules.Clear();
            rowsPanel.Children.Clear();
            rowsPanel.RowDefinitions.Clear();
            alonePanel.Children.Clear();
            shownRows = shownAccess = shownSaved = shownButtons = shownFits = "";
            shown = null;
            clarifyText = next.Form.Preset.Need is { } need ? words.Of(at, generation, need) : "";
            // the words that he left here: the field stands again with them (the Mac's clarifying = !words.isEmpty)
            if (clarifyText.Length > 0) next.State.Clarifying = true;
            clarifyBox.Load(clarifyText);
        }
        Start(next);
        Draw();
    }

    /// <summary>**The view lets its form go** (the sheet's close, a card whose form went): every box empties, and the view
    /// hears the form no more. A later <see cref="Show"/> of a form makes its boxes again from the form's words.</summary>
    public void Release()
    {
        foreach (var field in fields.Values) field.LetGo();
        Watch(null);
    }

    /// <summary>The form's changes reach this view on the window's thread, while it stands.</summary>
    private void Watch(KeyFormShelf.Hold? next, bool keep = false)
    {
        if (hold is { } old)
        {
            old.Form.Changed -= Changed;
            old.Form.Done -= Done;
        }
        if (next is null)
        {
            if (!keep) hold = null;
            return;
        }
        hold = next;
        next.Form.Changed += Changed;
        next.Form.Done += Done;
    }

    private void Changed() => DispatcherQueue?.Enqueue(Draw);

    private void Done(string? _) => DispatcherQueue?.Enqueue(End);

    private void End()
    {
        if (hold is null) return;
        if (hold.Form.Preset.Need is { } need && hub is not null) drafts?.Forget(hub, database, need);
        hold.State.Clarifying = false;
        hold.Card.End();
        Ended?.Invoke();
        Draw();
    }

    /// <summary>The form reads the vault's key and the secrets of the list that fit, once (the Mac's <c>.task</c>).</summary>
    private void Start(KeyFormShelf.Hold next)
    {
        if (next.Started) return;
        next.Started = true;
        _ = next.Form.StartAsync();
        _ = FitsAsync(next);
    }

    private async System.Threading.Tasks.Task FitsAsync(KeyFormShelf.Hold next)
    {
        next.State.Fits = await next.Form.FitsAsync();
        if (ReferenceEquals(hold, next)) Draw();
    }

    private void Draw()
    {
        if (hold is not { } h) return;
        var look = KeyFormLook.Of(h.Form, h.State, place, detailsOpen, clarifyText, label);
        var before = shown;
        shown = look;
        bool form = look.Phase == SecretFormPhase.Form;
        fits.Show(form && look.Fits.Count > 0, look.Headings, KeyCardWords.FitsFooter);
        rows.Show(form, look.Headings, look.Footer);
        access.Show(form && look.ShowsAccess, look.Headings, null);
        noVault.Show(look.Phase == SecretFormPhase.NoVault, look.Headings, null);
        saved.Show(look.Phase == SecretFormPhase.Saved, look.Headings, null);
        noVaultRetry.IsEnabled = !h.Form.Busy;
        if (form)
        {
            DrawFits(look, h);
            DrawRows(look, h);
            if (look.ShowsAccess) DrawAccess(look, h);
        }
        if (look.Phase == SecretFormPhase.Saved) DrawSaved(look);
        // **Every box holds the form's words, in every phase** (the readers of U5d, MUST 2): a save or "Answer with it"
        // empties the form, and the box of a form that is no longer drawn as one empties with it.
        foreach (var (id, field) in fields)
        {
            if (presence.OnScreen) field.Take(ValueOf(id, h.Form));
            else field.LetGo();
        }
        message.Text = look.Message ?? "";
        message.Visibility = look.Message is null ? Visibility.Collapsed : Visibility.Visible;
        DrawActions(look, h);
        DrawWait();
#if PROOFS
        Probe(h);
#endif
        if (before is null || before.CardLook != look.CardLook) Looked?.Invoke(look.CardLook);
    }

#if PROOFS
    /// <summary>**The proofs' probe of the key's field** (FOUNDERIZER_KEY_PROBE, a file; a proofs build alone reads it): at
    /// each draw the form's width, where its rows stand, the lengths of the key in its box and in the form, and the box's
    /// focus, never the key. The lane's run proves with it that a change of width while the key is half typed keeps the box,
    /// its words and its cursor.</summary>
    private void Probe(KeyFormShelf.Hold h)
    {
        if (Proofs.Variable("FOUNDERIZER_KEY_PROBE") is not { } path) return;
        var field = fields.GetValueOrDefault("secret-password");
        var box = field?.Secret?.Password.Length ?? field?.Text?.Text.Length ?? -1;
        var userBox = fields.GetValueOrDefault("secret-user")?.Text?.Text.Length ?? -1;
        var mode = rowViews.Count > 0 ? rowViews[0].Mode : "none";
        try
        {
            System.IO.File.AppendAllText(path, $"{DateTime.UtcNow:HH:mm:ss.fff} width {ActualWidth:0} rows {mode} box {box} " +
                                               $"form {h.Form.Login.Password.Length} user {h.Form.Login.Username.Length} ubox {userBox} " +
                                               $"focus {field?.Box.FocusState.ToString() ?? "none"}\n");
        }
        catch (Exception e) when (e is System.IO.IOException or UnauthorizedAccessException)
        {
            // a probe that cannot write changes nothing of the form
        }
    }
#endif

    // ---------------------------------------------------------------- the rows

    private void DrawRows(KeyFormLook look, KeyFormShelf.Hold h)
    {
        bool enabled = !h.Form.Busy;
        bool column = look.InCard && ColumnFits(look);
        // **The rows are made once for their set, and a new width moves no field**: the column or the rows under their
        // titles is a change of the places in each row (KeyRow.Place). The lane's run 3 measured it: a card whose rows
        // were made again under their titles at a narrower window ended the app (0xc000027b in CoreMessagingXP), and
        // a card whose rows only kept their places did not.
        var key = string.Join("|", look.Rows.Select(r => r.Id + ":" + r.Value + ":" + r.Title)) + (look.FieldsAlone ? "#alone" : look.InCard ? "#card" : "#ends");
        rowsCard.Visibility = look.FieldsAlone ? Visibility.Collapsed : Visibility.Visible;
        alonePanel.Visibility = look.FieldsAlone ? Visibility.Visible : Visibility.Collapsed;
        if (key != shownRows)
        {
            shownRows = key;
            if (look.FieldsAlone) PlaceAlone(look, h);
            else PlaceRows(look, h);
        }
        double? place = look.InCard ? (column ? ColumnWidth(look) : -1) : null;
        foreach (var view in rowViews) view.Place(place);
        foreach (var row in look.Rows)
            if (fields.TryGetValue(row.Id, out var field)) field.Enabled = enabled;
    }

    /// <summary>**A new set of rows, and no field leaves its parent** (the readers of U5d, SHOULD 6): Details that open the
    /// note's row, a key found in the note at Save, or Add secret's other kind make again only the rows with no field (the
    /// Kind's choice, Add 2FA code, the request's variable in words). A field's row is made once for the form, and a new set
    /// changes it in place: its grid row, its title, the rule over it, and whether it shows. The lane's run 3 measured why: a
    /// PasswordBox that moved to a new parent ended the app (0xc000027b in CoreMessagingXP).</summary>
    private void PlaceRows(KeyFormLook look, KeyFormShelf.Hold h)
    {
        foreach (var made in rowViews.Where(v => !v.HoldsField)) rowsPanel.Children.Remove(made);
        rowViews.Clear();
        foreach (var rule in rules) rule.Visibility = Visibility.Collapsed;
        var wanted = look.Rows.Select(r => r.Id).ToHashSet(StringComparer.Ordinal);
        foreach (var (id, kept) in fieldRows)
            if (!wanted.Contains(id)) kept.Visibility = Visibility.Collapsed;
        for (int i = 0; i < look.Rows.Count; i++)
        {
            var row = look.Rows[i];
            KeyRow view;
            if (fieldRows.TryGetValue(row.Id, out var kept))
            {
                view = kept;
                view.Retitle(row);
                if (fields.TryGetValue(row.Id, out var field)) field.Placeholder(row.Placeholder);
            }
            else
            {
                view = new KeyRow(row, ValueView(row, h));
                if (view.HoldsField) fieldRows[row.Id] = view;
                rowsPanel.Children.Add(view);
            }
            view.Visibility = Visibility.Visible;
            Grid.SetRow(view, 2 * i);
            if (i > 0)
            {
                var rule = RuleOver(i);
                rule.Visibility = Visibility.Visible;
                Grid.SetRow(rule, 2 * i - 1);
            }
            rowViews.Add(view);
        }
        while (rowsPanel.RowDefinitions.Count < 2 * look.Rows.Count + 1) rowsPanel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        if (!ReferenceEquals(waitRow.Parent, rowsPanel))
        {
            Remove(waitRow);
            rowsPanel.Children.Add(waitRow);
        }
        Grid.SetRow(waitRow, 2 * look.Rows.Count);
    }

    /// <summary>The rule over the row at <paramref name="index"/>, made once.</summary>
    private FrameworkElement RuleOver(int index)
    {
        while (rules.Count < index)
        {
            var rule = Form.Rule();
            rules.Add(rule);
            rowsPanel.Children.Add(rule);
        }
        return rules[index - 1];
    }

    /// <summary>**The step's fields, each a step's field wide, in the middle, and the wait under them**: each field made once
    /// for the form and never moved; a new set shows, hides or adds a field (the note's) before the wait.</summary>
    private void PlaceAlone(KeyFormLook look, KeyFormShelf.Hold h)
    {
        rowViews.Clear();
        var wanted = look.Rows.Select(r => r.Id).ToHashSet(StringComparer.Ordinal);
        foreach (var (id, kept) in fields)
            if (!wanted.Contains(id)) kept.Visibility = Visibility.Collapsed;
        if (!ReferenceEquals(waitRow.Parent, alonePanel))
        {
            Remove(waitRow);
            alonePanel.Children.Add(waitRow);
        }
        int at = 0;
        foreach (var row in look.Rows)
        {
            if (fields.TryGetValue(row.Id, out var field)) field.Placeholder(row.Placeholder);
            else
            {
                field = FieldOf(row, h, step: true);
                alonePanel.Children.Insert(Math.Min(at, alonePanel.Children.IndexOf(waitRow)), field);
            }
            field.Visibility = Visibility.Visible;
            at = alonePanel.Children.IndexOf(field) + 1;
        }
    }

    /// <summary>The column of the titles fits beside the widest value in the card's room (the Mac's <c>ViewThatFits</c> of
    /// <c>rows</c>): its titles and the variable's words measured in the row's own type. Before the form has its width, the
    /// column.</summary>
    private bool ColumnFits(KeyFormLook look)
    {
        double room = ActualWidth > 0 ? ActualWidth : double.PositiveInfinity;
        double words = look.WidestWords.Length > 0 ? Measure(look.WidestWords, code: true) : 0;
        return KeyFormLook.ColumnFits(room, ColumnWidth(look), words);
    }

    private static double ColumnWidth(KeyFormLook look) =>
        look.ColumnTitles.Count == 0 ? 0 : Math.Ceiling(look.ColumnTitles.Max(t => Measure(t, semibold: true)));

    private static double Measure(string words, bool semibold = false, bool code = false)
    {
        var block = Look.Words(words, 14, 20, semibold: semibold, wrap: false);
        if (code) block.FontFamily = new FontFamily("Cascadia Mono, Consolas");
        block.Measure(new global::Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        return block.DesiredSize.Width;
    }

    /// <summary>**One row of the form, made once**: its title, its value and the value's muted detail, in one grid whose
    /// places change with the card's room (<see cref="Place"/>). Null: the value at the row's end, a field 260 wide (Save a
    /// secret, a request at hand that keeps its rows); a width: the title in a column of that width and the value from 16
    /// after it to the row's end, the title on the first line of its value; below zero: the title over its value, which
    /// takes the row's width.</summary>
    private sealed class KeyRow : Grid
    {
        private readonly TextBlock title;
        private readonly StackPanel value = new() { Spacing = 3 };
        private readonly FrameworkElement control;
        private TextBlock? detail;
        private double? placed = double.NaN;

        /// <summary>Its value is a field, which the row keeps for the form's life.</summary>
        public bool HoldsField => control is KeyField;

#if PROOFS
        /// <summary>Where its value stands now: "column", "under" or "ends" (the proofs' probe).</summary>
        public string Mode => placed is null ? "ends" : placed >= 0 ? "column" : "under";
#endif

        public KeyRow(KeyFormRow row, FrameworkElement control)
        {
            this.control = control;
            title = Look.Words(row.Title, 14, 20, semibold: true, wrap: false);
            value.Children.Add(control);
            Retitle(row);
            ColumnDefinitions.Add(new ColumnDefinition());
            ColumnDefinitions.Add(new ColumnDefinition());
            ColumnDefinitions.Add(new ColumnDefinition());
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            Children.Add(title);
            Children.Add(value);
            MinHeight = 44;
        }

        /// <summary>Its title and the muted detail of its value, as the set of rows has them now.</summary>
        public void Retitle(KeyFormRow row)
        {
            title.Text = row.Title;
            if (row.Detail is { } words && detail is null)
            {
                detail = Look.Words(words, 12, 16, Look.Muted);
                value.Children.Add(detail);
            }
            if (detail is not null)
            {
                detail.Text = row.Detail ?? "";
                detail.Visibility = row.Detail is null ? Visibility.Collapsed : Visibility.Visible;
            }
        }

        public void Place(double? column)
        {
            if (Equals(placed, column)) return;
            placed = column;
            if (column is { } width && width >= 0)
            {
                ColumnDefinitions[0].Width = new GridLength(width);
                ColumnDefinitions[1].Width = new GridLength(KeyFormLook.ColumnGap);
                ColumnDefinitions[2].Width = new GridLength(1, GridUnitType.Star);
                Padding = new Thickness(KeyFormLook.RowInset, 8, KeyFormLook.RowInset, 8);
                RowSpacing = 0;
                // the title on the first line of its value: on a field's middle, on the first line of words
                title.VerticalAlignment = VerticalAlignment.Top;
                title.Margin = new Thickness(0, control is KeyField ? 6 : 0, 0, 0);
                Set(title, 0, 0, 1);
                Set(value, 0, 2, 1);
                value.VerticalAlignment = VerticalAlignment.Top;
                control.Width = double.NaN;
            }
            else if (column is not null)
            {
                ColumnDefinitions[0].Width = new GridLength(1, GridUnitType.Star);
                ColumnDefinitions[1].Width = new GridLength(0);
                ColumnDefinitions[2].Width = new GridLength(0);
                Padding = new Thickness(KeyFormLook.RowInset, 10, KeyFormLook.RowInset, 10);
                RowSpacing = 6;
                title.VerticalAlignment = VerticalAlignment.Top;
                title.Margin = new Thickness(0);
                Set(title, 0, 0, 3);
                Set(value, 1, 0, 3);
                control.Width = double.NaN;
            }
            else
            {
                // the value at the row's end; a field 260 wide (the Mac's fieldWidth outside a card), and a two-line row
                // with a detail
                ColumnDefinitions[0].Width = new GridLength(1, GridUnitType.Star);
                ColumnDefinitions[1].Width = new GridLength(16);
                ColumnDefinitions[2].Width = GridLength.Auto;
                Padding = new Thickness(KeyFormLook.RowInset, 10, KeyFormLook.RowInset, 10);
                RowSpacing = 0;
                title.VerticalAlignment = VerticalAlignment.Center;
                title.Margin = new Thickness(0);
                Set(title, 0, 0, 1);
                Set(value, 0, 2, 1);
                value.VerticalAlignment = VerticalAlignment.Center;
                if (control is KeyField) control.Width = 260;
            }
        }

        private static void Set(FrameworkElement element, int row, int column, int span)
        {
            SetRow(element, row);
            SetColumn(element, column);
            SetColumnSpan(element, span);
        }
    }

    /// <summary>What stands at a row's value: the request's words in code's type, a field, the Kind's choice, or Add 2FA code.</summary>
    private FrameworkElement ValueView(KeyFormRow row, KeyFormShelf.Hold h)
    {
        switch (row.Value)
        {
            case KeyRowValue.Code:
            {
                // a name wider than the whole card breaks over lines, never past the card
                var words = Look.Words(row.Words, 14, 20);
                words.FontFamily = new FontFamily("Cascadia Mono, Consolas");
                words.TextWrapping = TextWrapping.Wrap;
                words.IsTextSelectionEnabled = true;
                AutomationProperties.SetAutomationId(words, row.Id);
                return words;
            }
            case KeyRowValue.Kind:
            {
                var choice = new FleetSelect(row.Id);
                bool isLogin = h.Form.Login.Kind == SecretKind.Login;
                choice.Show(KeyCardWords.Kind, isLogin ? KeyCardWords.Login : KeyCardWords.ApiKey,
                    [
                        new FleetSelect.Choice(KeyCardWords.Login, null, isLogin, () => { h.State.WithSeed = false; h.Form.SetKind(SecretKind.Login); }),
                        new FleetSelect.Choice(KeyCardWords.ApiKey, null, !isLogin, () => { h.State.WithSeed = false; h.Form.SetKind(SecretKind.ApiKey); }),
                    ]);
                return choice;
            }
            case KeyRowValue.AddSeed:
            {
                var add = Buttons.Plain(KeyCardWords.AddTwoFactor);
                AutomationProperties.SetAutomationId(add, row.Id);
                add.Click += (_, _) => { h.State.WithSeed = true; Draw(); };
                return add;
            }
            default:
                return Placed(FieldOf(row, h, step: false));
        }
    }

    /// <summary>The field of a row, made once for the form, so his cursor and his words stay through each draw.</summary>
    private KeyField FieldOf(KeyFormRow row, KeyFormShelf.Hold h, bool step)
    {
        if (fields.TryGetValue(row.Id, out var kept)) return kept;
        var field = new KeyField(row.Placeholder, row.Id, row.Value == KeyRowValue.Secret, row.Value == KeyRowValue.CodeText,
                                 step ? 34 : 32, step ? StepLook.Text : 14);
        if (step) field.Width = StepLook.FieldWidth;
        field.Set(ValueOf(row.Id, h.Form));
        field.Changed += words => Typed(row.Id, words, h.Form);
        // Return saves, as a step's way on and as the Mac's onSubmit
        field.Entered += () => { if (h.Form.CanSave && h.Form.Phase == SecretFormPhase.Form) _ = h.Form.SaveAsync(); };
        if (row.Id == "secret-note") ToolTipService.SetToolTip(field, h.Form.Note);
        fields[row.Id] = field;
        return field;
    }

    private static string ValueOf(string id, SecretForm form) => id switch
    {
        "secret-url" => form.Login.Url,
        "secret-user" => form.Login.Username,
        "secret-password" => form.Login.Password,
        "secret-env" => form.Login.Env,
        "secret-totp" => form.Login.Totp,
        "secret-note" => form.Note,
        _ => "",
    };

    private static void Typed(string id, string words, SecretForm form)
    {
        if (id == "secret-note") { form.SetNote(words); return; }
        if (ValueOf(id, form) == words) return;      // never a change that the form made: it would drop a save's reference
        form.Edit(login =>
        {
            switch (id)
            {
                case "secret-url": login.Url = words; break;
                case "secret-user": login.Username = words; break;
                case "secret-password": login.Password = words; break;
                case "secret-env": login.Env = words; break;
                case "secret-totp": login.Totp = words; break;
            }
        });
    }

    // ---------------------------------------------------------------- the secrets that fit

    private void DrawFits(KeyFormLook look, KeyFormShelf.Hold h)
    {
        var key = string.Join("|", look.Fits.Select(f => f.Reference)) + "|" + (!h.Form.Busy && h.Form.Writes);
        if (key == shownFits) return;
        shownFits = key;
        fitsPanel.Children.Clear();
        foreach (var (reference, entry) in look.Fits)
        {
            if (fitsPanel.Children.Count > 0) fitsPanel.Children.Add(Inset(Form.Rule()));
            var answer = Buttons.Plain(KeyCardWords.AnswerWithIt);
            AutomationProperties.SetAutomationId(answer, "secret-answer-with");
            answer.IsEnabled = !h.Form.Busy && h.Form.Writes;
            var (r, e) = (reference, entry);
            answer.Click += (_, _) => _ = h.Form.AnswerWithAsync(r, e);
            var mark = new FontIcon { Glyph = "", FontSize = 15, Foreground = Look.Text };
            fitsPanel.Children.Add(MarkRow(mark, KeyCardWords.InVault(entry.Name), reference, null, answer));
        }
    }

    // ---------------------------------------------------------------- who can use it

    /// <summary>**Who can use it** (the owner, 21 and 23 November 2026, the Mac's <c>SecretAccessFold</c>): a line for each
    /// level that has agents, with their faces (their names under the pointer) and "+N" past eight, and the caret at the end
    /// of the last line; a press opens the row of each agent with its control under the lines, and a second press closes
    /// them. A press changes no access: Save gives what the rows hold, open or closed.</summary>
    private void DrawAccess(KeyFormLook look, KeyFormShelf.Hold h)
    {
        var key = string.Join(";", look.AccessLines.Select(l => l.Level + "=" + string.Join(",", l.Agents))) + "|" + look.Managing + "|" +
                  string.Join(",", look.Holders.Select(a => a + "=" + (look.Access.TryGetValue(a, out var g) ? g.ToString() : "-"))) + "|" + h.Form.Busy;
        if (key == shownAccess) return;
        shownAccess = key;
        accessPanel.Children.Clear();
        var lines = new StackPanel();
        if (look.AccessLines.Count == 0) lines.Children.Add(NoAgentLine(look.Managing));
        for (int i = 0; i < look.AccessLines.Count; i++)
        {
            if (i > 0) lines.Children.Add(Inset(Form.Rule()));
            lines.Children.Add(AccessLineView(look.AccessLines[i], caret: i == look.AccessLines.Count - 1, open: look.Managing));
        }
        var fold = new HandButton
        {
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Content = lines,
        };
        AutomationProperties.SetAutomationId(fold, "secret-access-fold");
        AutomationProperties.SetName(fold, look.AccessLines.Count == 0 ? KeyCardWords.NoAgent
            : string.Join("; ", look.AccessLines.Select(l => KeyCardWords.LevelSpoken(l.Word, string.Join(", ", l.Agents.Select(label))))));
        AutomationProperties.SetHelpText(fold, look.Managing ? "" : KeyCardWords.ShowEachAgent);
        fold.IsEnabled = !h.Form.Busy;
        fold.Click += (_, _) => { h.State.Managing = !h.State.Managing; Draw(); };
        accessPanel.Children.Add(fold);
        if (!look.Managing) return;
        foreach (var agent in look.Holders)
        {
            accessPanel.Children.Add(Inset(Form.Rule()));
            accessPanel.Children.Add(AgentRow(agent, look, h));
        }
    }

    private FrameworkElement AccessLineView(KeyAccessLine line, bool caret, bool open)
    {
        var row = new Grid { Padding = new Thickness(KeyFormLook.RowInset, 8, KeyFormLook.RowInset, 8), MinHeight = 40, ColumnSpacing = 10 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        // the level's mark in the one mark column, then its word, where an open row's name begins
        var mark = new FontIcon { Glyph = line.Level == SecretGrant.Read ? "" : "", FontSize = 12, Foreground = Look.Muted };
        var level = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        level.Children.Add(new Grid { Width = 22, Margin = new Thickness(0, 0, 12, 0), Children = { mark } });
        level.Children.Add(Look.Words(line.Word, 14, 20, semibold: true, wrap: false));
        if (!open) ToolTipService.SetToolTip(level, KeyCardWords.ShowEachAgent);
        row.Children.Add(level);
        var faces = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        foreach (var agent in line.Shown)
        {
            var glyph = new AgentGlyph { Side = 16, Mark = face(agent), Margin = new Thickness(faces.Children.Count == 0 ? 0 : -6, 0, 0, 0) };
            ToolTipService.SetToolTip(glyph, label(agent));
            faces.Children.Add(glyph);
        }
        Grid.SetColumn(faces, 1);
        row.Children.Add(faces);
        if (line.Rest.Count > 0)
        {
            var more = Look.Words(KeyCardWords.More(line.Rest.Count), 12, 16, Look.Muted, wrap: false);
            more.VerticalAlignment = VerticalAlignment.Center;
            ToolTipService.SetToolTip(more, string.Join(", ", line.Rest.Select(label)));
            Grid.SetColumn(more, 2);
            row.Children.Add(more);
        }
        if (caret) row.Children.Add(Caret(open));
        return row;
    }

    private static FrameworkElement NoAgentLine(bool open)
    {
        var row = new Grid { Padding = new Thickness(KeyFormLook.RowInset, 8, KeyFormLook.RowInset, 8), MinHeight = 40 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var words = Look.Words(KeyCardWords.NoAgent, 14, 20, Look.Muted, semibold: true, wrap: false);
        words.Margin = new Thickness(34, 0, 0, 0);
        words.VerticalAlignment = VerticalAlignment.Center;
        if (!open) ToolTipService.SetToolTip(words, KeyCardWords.ShowEachAgent);
        row.Children.Add(words);
        var caret = Caret(open);
        Grid.SetColumn(caret, 1);
        row.Children.Add(caret);
        return row;
    }

    private static FrameworkElement Caret(bool open)
    {
        var caret = Icons.Of(open ? Icons.ChevronDown : Icons.ChevronRight, Look.Muted, 12);
        caret.VerticalAlignment = VerticalAlignment.Center;
        if (!open) ToolTipService.SetToolTip(caret, KeyCardWords.ShowEachAgent);
        Grid.SetColumn(caret, 4);
        return caret;
    }

    /// <summary>The row of one agent: its glyph in the mark column, its name, and the choice of its level (No access, Uses
    /// it, and for an API key Reads it), with the Mac's words for each.</summary>
    private FrameworkElement AgentRow(string agent, KeyFormLook look, KeyFormShelf.Hold h)
    {
        var name = label(agent);
        var row = new Grid { Padding = new Thickness(KeyFormLook.RowInset, 8, KeyFormLook.RowInset, 8), MinHeight = 44 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(34) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var glyph = new AgentGlyph { Side = 16, Mark = face(agent), VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Left };
        row.Children.Add(glyph);
        var words = Look.Words(name, 14, 20, semibold: true, wrap: false);
        words.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(words, 1);
        row.Children.Add(words);
        SecretGrant? now = look.Access.TryGetValue(agent, out var g) ? (look.Login ? SecretGrant.Use : g) : null;
        var choices = new List<FleetSelect.Choice>
        {
            new(KeyCardWords.NoAccess, null, now is null, () => h.Form.SetAccess(agent, null)),
            new(KeyCardWords.UsesIt, KeyCardWords.UsesNeverSees(name), now == SecretGrant.Use, () => h.Form.SetAccess(agent, SecretGrant.Use)),
        };
        if (!look.Login)
            choices.Add(new(KeyCardWords.ReadsIt, KeyCardWords.ReadsCanCopy(name), now == SecretGrant.Read, () => h.Form.SetAccess(agent, SecretGrant.Read)));
        var select = new FleetSelect("secret-give-" + agent);
        select.Show(KeyCardWords.AccessOf(name), now switch { SecretGrant.Read => KeyCardWords.ReadsIt, SecretGrant.Use => KeyCardWords.UsesIt, _ => KeyCardWords.NoAccess }, choices);
        select.IsEnabled = !h.Form.Busy;
        select.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(select, 2);
        row.Children.Add(select);
        return row;
    }

    // ---------------------------------------------------------------- what came of a save

    private void DrawSaved(KeyFormLook look)
    {
        var key = string.Join("|", look.Saved.Select(r => $"{r.Words}/{r.Done}/{r.Detail}/{r.Warning}"));
        if (key != shownSaved)
        {
            shownSaved = key;
            Remove(waitRow);
            savedPanel.Children.Clear();
            foreach (var row in look.Saved)
            {
                if (savedPanel.Children.Count > 0) savedPanel.Children.Add(Inset(Form.Rule()));
                var mark = Icons.Of(row.Done ? Icons.CheckCircle20 : Icons.ErrorCircle, Look.Text, 16);
                savedPanel.Children.Add(MarkRow(mark, row.Words, row.Detail, row.Warning, null));
            }
            savedPanel.Children.Add(waitRow);
        }
    }

    /// <summary>A row with a leading mark in the one mark column (22 wide, 12 after it), its words, a muted detail and an
    /// orange warning under them, and a control at its end.</summary>
    private static FrameworkElement MarkRow(FrameworkElement? mark, string words, string? detail, string? warning, FrameworkElement? control)
    {
        var row = new Grid { Padding = new Thickness(KeyFormLook.RowInset, 10, KeyFormLook.RowInset, 10), MinHeight = 44, ColumnSpacing = 16 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = mark is null ? new GridLength(0) : new GridLength(22) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        if (mark is not null)
        {
            mark.VerticalAlignment = VerticalAlignment.Top;
            mark.HorizontalAlignment = HorizontalAlignment.Left;
            mark.Margin = new Thickness(0, 2, 0, 0);
            row.Children.Add(mark);
        }
        else row.ColumnSpacing = 0;
        var lines = new StackPanel { Spacing = 3, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(mark is null ? 0 : -4, 0, 0, 0) };
        lines.Children.Add(Look.Words(words, 14, 20, semibold: true));
        if (detail is { Length: > 0 }) lines.Children.Add(Selectable(detail, Look.Muted));
        if (warning is { Length: > 0 }) lines.Children.Add(Selectable(warning, Look.Orange));
        Grid.SetColumn(lines, 1);
        row.Children.Add(lines);
        if (control is not null)
        {
            control.VerticalAlignment = VerticalAlignment.Center;
            control.Margin = new Thickness(16, 0, 0, 0);
            Grid.SetColumn(control, 2);
            row.Children.Add(control);
        }
        return row;
    }

    private static TextBlock Selectable(string words, Brush brush)
    {
        var block = Look.Words(words, 12, 16, brush);
        block.IsTextSelectionEnabled = true;
        return block;
    }

    // ---------------------------------------------------------------- the buttons, and Needs clarification

    private void DrawActions(KeyFormLook look, KeyFormShelf.Hold h)
    {
        bool step = place == KeyFormAt.Step;
        var key = string.Join("|", look.Buttons.Select(b => $"{b.Is}/{b.Words}"));
        if (key != shownButtons)
        {
            shownButtons = key;
            foreach (var old in buttons.Values) Remove(old);
            buttons.Clear();
            trailing.Children.Clear();
            foreach (var b in look.Buttons)
            {
                var button = ButtonOf(b, step);
                buttons[b.Is] = button;
                if (b.Is != KeyButton.Clarify) { trailing.Children.Add(button); continue; }
                // **Needs clarification**: in a card a button at the row's leading edge, at hand the link under the row
                if (step)
                {
                    button.HorizontalAlignment = HorizontalAlignment.Center;
                    Grid.SetRow(button, 1);
                    Grid.SetColumnSpan(button, 3);
                    button.Margin = new Thickness(0, 14, 0, 0);
                }
                actions.Children.Add(button);
            }
            fitting = true;
            FitActions();
        }
        foreach (var b in look.Buttons)
        {
            if (!buttons.TryGetValue(b.Is, out var button)) continue;
            button.IsEnabled = b.Enabled;
            // the white button dims while it cannot be pressed (the lane's pictures: its change of state alone did not)
            if (b.Primary) button.Opacity = b.Enabled ? 1 : 0.45;
        }
        clarifyBox.Visibility = look.ClarifyBox ? Visibility.Visible : Visibility.Collapsed;
        if (step) clarifyBox.Margin = new Thickness(0, look.ClarifyBox ? 0 : 0, 0, 0);
        clarifyBox.Show(look.ClarifyPlaceholder, showsPlus: false, look.CanClarify);
        clarifyBox.IsHitTestVisible = !h.Form.Busy;
        if (look.ClarifyBox && h.State.CursorToWords)
        {
            // the cursor comes once the field stands, as the answer box takes it
            h.State.CursorToWords = false;
            var box = clarifyBox.Box;
            box.DispatcherQueue?.Enqueue(() => { box.Focus(FocusState.Programmatic); box.Select(box.Text.Length, 0); });
        }
    }

    /// <summary>The row of the answers with Needs clarification at its leading edge, or Needs clarification on a line of its
    /// own over them where the row is too narrow for both (the Mac's <c>ViewThatFits</c> of <c>actions</c>: a narrow column,
    /// and Spanish's longer words); the answers keep their place at the trailing edge.</summary>
    private void FitActions()
    {
        if (place == KeyFormAt.Step || !buttons.TryGetValue(KeyButton.Clarify, out var clarify) || actions.ActualWidth <= 0)
        {
            Grid.SetRow(trailing, 0);
            return;
        }
        var unlimited = new global::Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity);
        clarify.Measure(unlimited);
        trailing.Measure(unlimited);
        bool fits = clarify.DesiredSize.Width + 8 + trailing.DesiredSize.Width <= actions.ActualWidth;
        if (!fitting && fits == (Grid.GetRow(trailing) == 0)) return;
        fitting = false;
        Grid.SetRow(clarify, 0);
        Grid.SetRow(trailing, fits ? 0 : 1);
        actions.RowSpacing = fits ? 0 : 8;
    }

    private Button ButtonOf(KeyFormButton b, bool step)
    {
        var id = Id(b.Is);
        Button button = b.Primary ? Primary(b.Words, id) : step && b.Is == KeyButton.Clarify ? StepControls.Link(b.Words, id) : Buttons.Plain(b.Words);
        AutomationProperties.SetAutomationId(button, id);
        if (b.Hover is not null) ToolTipService.SetToolTip(button, b.Hover);
        button.HorizontalAlignment = HorizontalAlignment.Left;
        button.VerticalAlignment = VerticalAlignment.Center;
        var press = b.Is;
        button.Click += (_, _) => Press(press);
        return button;
    }

    /// <summary>**The form's white button** (Save, Replace, Done): step 1's white button, 32 high, its words 14 semibold in
    /// the canvas's colour, a corner of 4; dimmed while it cannot be pressed.</summary>
    private static Button Primary(string words, string id)
    {
        return StepControls.Primary(words, id);
    }

    private static string Id(KeyButton b) => b switch
    {
        KeyButton.Clarify => "secret-clarify",
        KeyButton.Decline => "secret-decline",
        KeyButton.Cancel => "secret-cancel",
        KeyButton.Save => "secret-save",
        KeyButton.TryAgain => "secret-retry",
        _ => "secret-done-saving",
    };

    private void Press(KeyButton b)
    {
        if (hold is not { } h) return;
        switch (b)
        {
            case KeyButton.Clarify:
                h.State.Clarifying = true;
                h.State.CursorToWords = true;
                Draw();
                break;
            case KeyButton.Decline:
                _ = h.Form.DeclineAsync();
                break;
            case KeyButton.Cancel:
                h.Form.Close();
                End();
                break;
            case KeyButton.Save:
                _ = h.Form.SaveAsync();
                break;
            case KeyButton.TryAgain:
                _ = h.Form.TryAgainAsync();
                break;
            case KeyButton.Done:
                End();
                break;
        }
    }

    private void ClarifyTyped(string now)
    {
        if (hold is not { } h || now == clarifyText) return;
        var limited = KeyClarifyDrafts.Limited(clarifyText, now);
        clarifyText = limited;
        if (limited != now) clarifyBox.Load(limited);
        h.Form.WordsChanged(limited);
        // kept for the next time this request comes to hand; never words that look like a key
        if (h.Form.Preset.Need is { } need && hub is not null) drafts?.Keep(hub, database, need, limited, h.Form.HoldsKeyIn(limited));
        Draw();
    }

    private async System.Threading.Tasks.Task ClarifyAsync()
    {
        if (hold is not { } h || shown?.CanClarify != true) return;
        h.State.SendingWords = true;
        Draw();
        try
        {
            if (await h.Form.ClarifyAsync(clarifyText))
            {
                clarifyText = "";
                clarifyBox.Clear();
            }
        }
        finally
        {
            h.State.SendingWords = false;
            Draw();
        }
    }

    private void DrawWait()
    {
        if (shown?.Wait is not { } words)
        {
            waitTimer?.Stop();
            waitHeld = false;
            waitRow.Visibility = Visibility.Collapsed;
            return;
        }
        waitWords.Text = words;
        waitWords.Shimmer = new UISettings().AnimationsEnabled;
        if (waitRow.Visibility == Visibility.Collapsed)
        {
            // nothing for a second, then the moving words
            waitHeld = true;
            waitRow.Visibility = Visibility.Visible;
            waitRow.Opacity = 0;
            waitTimer?.Start();
            return;
        }
        if (!waitHeld) waitRow.Opacity = 1;
    }

    private static FrameworkElement Inset(FrameworkElement rule)
    {
        rule.Margin = new Thickness(KeyFormLook.RowInset, 0, KeyFormLook.RowInset, 0);
        return rule;
    }

    /// <summary>An element that this view keeps, out of its old place before it takes a new one.</summary>
    private static T Placed<T>(T element) where T : FrameworkElement
    {
        Remove(element);
        return element;
    }

    private static void Remove(FrameworkElement element)
    {
        if (element.Parent is Panel panel) panel.Children.Remove(element);
    }
}

/// <summary>**A key request's card, its answer part** (the Mac's <c>NeedRequestCard</c> for <c>asksForSecret</c>, PC piece
/// U5d): its form (<see cref="KeyFormView"/>) where the card of any other request has its options and its answer box, and
/// the head that his save makes of the card. **A key request goes to its title and a mark when he saves** (the owner, 20
/// November 2026: "no text needed, just a nice animation of loading and then a nice and smooth check"): from his press of
/// Save, once the checks that end with a line of their own are passed, the card is its title and a ring at its end; the
/// ring becomes a check that draws itself; and the folded card of a request that a saved key answered is that title and
/// that check, with no words. A step that failed, or one that left words for him, opens the card again with the form's
/// rows. At hand on Needs you the ring and the check stand alone in the place of the form, at 22 (the Mac's
/// <c>KeySaveMark.step</c>). The card's own view (U5b's dispatch, <c>KeyFormPlace</c>) asks this part what to draw:
/// <see cref="Holds"/>, <see cref="Collapsed"/>, <see cref="ShowsForm"/> and <see cref="Head"/>.</summary>
internal sealed class KeyCardPart
{
    private readonly KeyFormAt at;
    private readonly KeyFormView form;
    private readonly Grid head = new() { ColumnSpacing = 8 };
    private readonly TextBlock headTitle = Look.Words("", semibold: true, wrap: false);
    private readonly KeySaveMark mark = new();
    private readonly KeySaveMark stepMark = new(22) { HorizontalAlignment = HorizontalAlignment.Center };
    private readonly TextBlock noForm = Look.Words(KeyCardWords.NoForm, 12, 16, Look.Orange);
    private readonly Grid place = new();
    private KeyFormShelf.Hold? hold;
    private KeyFormShelf.Hold? settling;
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? settle;

    /// <summary>The card draws again: its save's look changed, or his save ended.</summary>
    public event Action? Changed;
    /// <summary>His save starts: the card closes its long part (the Mac's <c>took</c>: "a save that starts closes Show all
    /// too, so the card has nothing open under the ring").</summary>
    public event Action? Goes;

    public KeyCardPart(KeyFormAt at = KeyFormAt.Card)
    {
        this.at = at;
        form = new KeyFormView(at);
        form.Looked += Took;
        form.Ended += () => Changed?.Invoke();
        headTitle.TextTrimming = TextTrimming.CharacterEllipsis;
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(headTitle);
        Grid.SetColumn(mark, 1);
        mark.VerticalAlignment = VerticalAlignment.Center;
        head.Children.Add(mark);
        head.Visibility = Visibility.Collapsed;
        stepMark.Visibility = Visibility.Collapsed;
        noForm.Visibility = Visibility.Collapsed;
        place.Children.Add(form);
        place.Children.Add(noForm);
        place.Children.Add(stepMark);
    }

    /// <summary>The form, or the line of a hub that offers none, or at hand the mark of his save; the form stays in its place
    /// while the card is its head, with no height and nothing to press (the Mac's <c>KeptAway</c>), so a save that runs on
    /// finishes there.</summary>
    public FrameworkElement View => place;

    /// <summary>The title and the mark of his save: the card while his save runs, and the folded card of a request that a
    /// saved key answered. The card's view puts it in its title's place.</summary>
    public FrameworkElement Head => head;

    /// <summary>A save holds the card: its ring, a step that failed, or its check that still draws.</summary>
    public bool Holds => hold?.Card.Holds == true;

    /// <summary>The card is its title and the mark of his save, unless he opened it (<see cref="KeySaveCard.Collapsed"/>).</summary>
    public bool Collapsed(bool expanded) => hold?.Card.Collapsed(expanded) == true;

    /// <summary>The form stands in the card: while the request is open, and while the save holds the card.</summary>
    public bool ShowsForm(bool open) => hold?.Card.ShowsForm(open) ?? open;

    /// <summary>The form of <paramref name="need"/>, found: the one that the window keeps for it, or a new one for an open
    /// request (none for an answered one). <paramref name="forms"/>: null on a source with no forms, whose line stands.</summary>
    public void Find(IKeyForms? forms, StoreState? s, OwnerNeed? need)
    {
        var before = hold;
        if (forms is null || s is null || need is null || !SecretForm.IsOffered(s.Fleet?.UiFeatures ?? []) || s.Hub is not { } hub ||
            s.Fleet?.Db is not { } db)
        {
            hold = null;
        }
        else
        {
            KeyCards.Keep(forms, s);
            hold = need.IsOpen
                ? forms.Shelf.Of(hub, db, need.Id, () => SecretPreset.Of(need) is { } preset ? forms.Make(preset) : null)
                : forms.Shelf.Holds.GetValueOrDefault(need.Id);
        }
        // **The card lets its form go: its boxes empty first** (the readers of U5d, MUST 2), so no key stays in a box of a
        // form that this card no longer draws.
        if (before is not null && !ReferenceEquals(before, hold)) form.Release();
    }

    /// <summary>The request of the card, after <see cref="Find"/>. <paramref name="expanded"/>: he opened the card's long
    /// part (its note shows with Details); <paramref name="shows"/>: the form stands (<see cref="ShowsForm"/>);
    /// <paramref name="headShows"/>: the card stands as its head (a save that runs, or the folded card of a saved key).</summary>
    public void Show(IKeyForms? forms, StoreState s, OwnerNeed need, bool expanded, bool shows, bool headShows)
    {
        headTitle.Text = need.Title;
        AutomationProperties.SetName(head, need.Title);
        head.Visibility = headShows ? Visibility.Visible : Visibility.Collapsed;
        // the ring while his save runs; the check after it, at rest on the folded card of a request that a saved key
        // answered (the Mac's keyHead(saved:draws:folded:))
        var look = hold?.Card.Look;
        mark.Show(look != KeySaveLook.Goes, draws: look == KeySaveLook.Saved && hold?.Card.Settled == false);
        bool offered = forms is not null && SecretForm.IsOffered(s.Fleet?.UiFeatures ?? []);
        // A hub without the form says so where the form stands; a request for a cluster's store gives no form here, and its
        // card shows its words alone (SecretRequest.GivesNoForm).
        noForm.Visibility = shows && !offered ? Visibility.Visible : Visibility.Collapsed;
        form.Visibility = shows && hold is not null ? Visibility.Visible : Visibility.Collapsed;
        if (shows && hold is { } kept && forms is not null && s.Hub is { } hub && s.Fleet?.Db is { } generation)
            form.Show(kept, forms.Drafts, hub, generation, expanded, n => s.Names.Label(n),
                      n => s.Agent(n) is null ? null : MarkLook.Of(s.MarkOf(n), AgentState.Online, moves: false));
        bool away = Collapsed(at == KeyFormAt.Step ? false : expanded);
        // at hand: the mark alone in the place of the form while his save runs and as its check draws
        bool stepAway = at == KeyFormAt.Step && away;
        stepMark.Visibility = stepAway ? Visibility.Visible : Visibility.Collapsed;
        if (stepAway) stepMark.Show(look != KeySaveLook.Goes, draws: look == KeySaveLook.Saved && hold?.Card.Settled == false);
        form.Height = away ? 0 : double.NaN;
        form.Opacity = away ? 0 : 1;
        form.IsHitTestVisible = !away;
        AutomationProperties.SetAccessibilityView(form, away ? AccessibilityView.Raw : AccessibilityView.Content);
    }

    /// <summary>The form's look of his save: the card goes to its head, or opens again; the check draws itself, and once it
    /// went quiet the folded card may take the card's place. An assistive app hears "Saved" as the check comes, because the
    /// Save that had its focus went with the form.</summary>
    private void Took(KeySaveLook? look)
    {
        if (hold is not { } h || !h.Card.Take(look)) return;
        if (look == KeySaveLook.Goes) Goes?.Invoke();
        if (look == KeySaveLook.Saved)
        {
            var peer = FrameworkElementAutomationPeer.FromElement(head) ?? FrameworkElementAutomationPeer.CreatePeerForElement(head);
            peer?.RaiseNotificationEvent(AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.ImportantMostRecent,
                                         KeyCardWords.Saved, "key-saved");
            settle ??= MakeSettle();
            settle?.Stop();
            settling = h;
            settle?.Start();
        }
        Changed?.Invoke();
    }

    /// <summary>The check has drawn itself and gone quiet: the folded card, with the same check at rest, may take the card's
    /// place (the Mac's <c>.task(id: keySave.look)</c>).</summary>
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? MakeSettle()
    {
        var timer = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread()?.CreateTimer();
        if (timer is null) return null;
        timer.Interval = KeySaveMark.Settles;
        timer.IsRepeating = false;
        timer.OnTick(() =>
        {
            settling?.Card.Settle();
            settling = null;
            Changed?.Invoke();
        });
        return timer;
    }
}

/// <summary>The forms of the key cards and a new reading (PC piece U5d): each card that finds its form keeps the shelf to
/// the state that it shows, so a form whose request is no longer open goes, its fields emptied, unless a save holds its
/// card, and his unsent words of Needs clarification of a closed request go too.</summary>
internal static class KeyCards
{
    public static void Keep(IKeyForms forms, StoreState s)
    {
        var open = (s.Fleet?.Needs ?? []).Where(n => n.IsOpen).Select(n => n.Id).ToList();
        forms.Shelf.Keep(s.Hub, s.Fleet?.Db, open);
        if (s.Hub is { } hub) forms.Drafts.KeepOnly(hub, s.Fleet?.Db, open);
    }
}
