using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Windows.Fleet;
using Founderizer.Windows.Marks;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;

namespace Founderizer.Windows.Pages;

/// <summary>A page of the content area: the page of the history that it shows, and its drawing of each new state.</summary>
internal interface IPageView
{
    FrameworkElement View { get; }
    void Show(StoreState state, DateTimeOffset now, bool reduceMotion);

    /// <summary>The line over the page when the page puts it over its main column itself (a chat and a task, beside
    /// their panel); null when the window puts it over the whole page.</summary>
    LineBand? Band => null;

    /// <summary>The request line when the page puts it over its own composer; null when the window puts it at the foot
    /// of the page.</summary>
    PendingBarView? Bar => null;

    /// <summary>**The page leaves the window** (another page takes its place, or the window closes): its timers stop, and
    /// a picture's read, a decode or a queued call that ends later draws nothing. Once; a page that left never shows
    /// again.</summary>
    void Detach() { }
}

/// <summary>A page with the line over it: the line's row, and the page under it, pushed down by the line's height.</summary>
internal static class Banded
{
    public static Grid Wrap(UIElement page, LineBand band, PendingBarView? bar = null)
    {
        var grid = new Grid();
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.Children.Add(band);
        Grid.SetRow((FrameworkElement)page, 1);
        grid.Children.Add(page);
        if (bar is not null)
        {
            Grid.SetRow(bar, 2);
            grid.Children.Add(bar);
        }
        return grid;
    }
}

/// <summary>One agent's chat with its panel, as pictures 1 and 2 draw it (the Mac's ManagerView and AgentStatusPanel):
/// the pill over the chat, the chat at its end with its top faded under the pill, the stamps, his bubbles, the replies,
/// the request cards in their places, the "Thinking" line, the composer, and the panel at the right. The rows are
/// virtualized, and a new state changes only the rows that changed.
///
/// The states of the second set: the line over the chat (9a), an answered card folded to two lines (16), "Earlier
/// messages" over the newest items of a long chat, and the request line of a write that waits over the composer (14).</summary>
internal sealed class ChatPage : Grid, IPageView, IThreadContext
{
    private readonly string agent;
    private readonly IFleetSource source;
    private readonly PageServices services;
    private readonly PictureReads reads;
    private readonly Dictionary<(string, long), ImageSource?> thumbs = new();
    private readonly LineBand band;
    private readonly PendingBarView bar;
    private readonly ThreadList thread;
    private readonly Button latest;
    private readonly FrameworkElement voidMark;
    private readonly ShimmerText loadLine = new();
    private readonly Microsoft.UI.Dispatching.DispatcherQueueTimer loadTimer;
    private bool loading;
    /// <summary>The page left the window (<see cref="Detach"/>).</summary>
    private bool detached;
    private readonly TextBlock note = Look.Words("", 12, 16, Look.Muted);
    private readonly Border pill;
    private readonly AgentGlyph pillMark = new() { Side = 22, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock pillWords = Look.Words("", semibold: true, wrap: false);
    private readonly Field composer;
    private readonly QuoteOverlay quotes;
    private readonly AgentPanelView panel = new();
    private StoreState state = new();
    private DateTimeOffset now;
    private bool loaded;
    /// <summary>The box and the store's draft of it (<see cref="BoxDraft"/>).</summary>
    private readonly BoxDraft boxDraft = new();

    // The scroll reading of slice 1.3 scrolls the whole long chat, end to start: all its items show at once there.
    private int shown = Proofs.Variable("FOUNDERIZER_READING") == "long-chat" ? int.MaxValue : Screens.EarlierStep;

    public ChatPage(string agent, PageServices services)
    {
        this.agent = agent;
        this.services = services;
        source = services.Source;
        // a picture whose read ends after the page left draws nothing
        reads = new PictureReads(source, () => { if (!detached) Show(state, DateTimeOffset.UtcNow, false); });
        band = new LineBand(services);
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        // The room over the composer (the owner, 15 November 2026: "increase the space between the last message received
        // and the text input"): the Mac's 88 under the chat's last row (ManagerView.endRoom).
        thread = new ThreadList(this, new Thickness(0, 70, 0, 12), endRoom: 88);
        thread.Scroll.Margin = new Thickness(0, 0, 0, 64);

        // The top of the chat fades out under the pill: the canvas from 0 to 20, then to clear at 72 (topFade).
        var fade = new Rectangle { Height = 72, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false };
        var gradient = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(0, 1) };
        gradient.GradientStops.Add(new GradientStop { Color = Look.Canvas, Offset = 0 });
        gradient.GradientStops.Add(new GradientStop { Color = Look.Canvas, Offset = 20.0 / 72 });
        gradient.GradientStops.Add(new GradientStop { Color = Color.FromArgb(0, 0x19, 0x19, 0x19), Offset = 1 });
        fade.Fill = gradient;

        pill = new Border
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
        pillWords.VerticalAlignment = VerticalAlignment.Center;
        var shadow = Shadows.Under(pill, Look.Surface, 15, 10, 3, 0.35f);

        composer = new Field(40, 14, 42)
        {
            MaxWidth = 692,
            Margin = new Thickness(23.5, 0, 23.5, 12),
            VerticalAlignment = VerticalAlignment.Bottom,
        };
        composer.Typed += Give;
        // Words that look like a key wait for his choice (KeyHold): they stay in the field, and "Keep it" lets them go.
        composer.HoldsKey = text => source.State.HoldsKey(KeyHold.Chat(agent), ChatQuote.OwnerTypedText(source.State.QuotesFor("agent:" + agent), text));
        quotes = new QuoteOverlay(
            quote => source.AddQuote("agent:" + agent, quote),
            () => composer.Box.Focus(FocusState.Programmatic),
            () => composer.Visibility == Visibility.Visible);
        Unloaded += (_, _) =>
        {
            quotes.Hide();
            boxDraft.Gone = true;
        };
        Loaded += (_, _) => boxDraft.Gone = false;
        composer.KeepPressed += () => source.KeepKey(KeyHold.Chat(agent));
        // A key that he pastes here waits for his choice too, and "Save it as a secret" puts it into Save a secret (U5d).
        composer.PasteHold = () => KeyHold.Pasted(source.State, agent);
        composer.SaveKey = key => Cards.SecretSheet.Save(this, source, agent, key);
        composer.SizeChanged += (_, _) => Lift();
        composer.PlusPressed += AddFiles;
        composer.Sent += () => _ = SendAsync();

        // The request line stands over the composer, and the chat ends over it.
        bar = new PendingBarView(services) { VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 64) };
        bar.SizeChanged += (_, _) => Lift();
        bar.RegisterPropertyChangedCallback(VisibilityProperty, (_, _) => Lift());

        // "Latest" while he reads above the end (the Mac's jump to the newest), and the composer's note over it.
        latest = Buttons.Plain("");
        latest.HorizontalAlignment = HorizontalAlignment.Center;
        latest.VerticalAlignment = VerticalAlignment.Bottom;
        latest.Margin = new Thickness(0, 0, 0, 76);
        latest.Visibility = Visibility.Collapsed;
        latest.Click += (_, _) => thread.Latest();
        // Only while the chat stands away from its end, and nothing brings it there (FleetCore's ChatEnd).
        thread.EndChanged += () => latest.Visibility = thread.End.ShowsLatest && thread.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        note.MaxWidth = 692;
        note.Margin = new Thickness(23.5 + 2, 0, 23.5, 58);
        note.VerticalAlignment = VerticalAlignment.Bottom;
        note.Visibility = Visibility.Collapsed;

        // A chat with no message: the product's mark, muted, in the middle of the room between the pill and the
        // composer (picture 5a of the third set, the Mac's ManagerView); a chat not read yet: "Reading…" in its first
        // place after a second, shimmering (picture 5b, the iPhone's LoadingLine), and no mark.
        voidMark = Marks.ProductMark.Muted(96);
        voidMark.HorizontalAlignment = HorizontalAlignment.Center;
        voidMark.VerticalAlignment = VerticalAlignment.Center;
        voidMark.Margin = new Thickness(0, 80, 0, 64);
        voidMark.Visibility = Visibility.Collapsed;
        loadLine.HorizontalAlignment = HorizontalAlignment.Left;
        var loadPlace = new Grid
        {
            MaxWidth = 692,
            Margin = new Thickness(23.5, 70, 23.5, 0),
            VerticalAlignment = VerticalAlignment.Top,
            Children = { loadLine },
        };
        loadLine.Visibility = Visibility.Collapsed;
        loadTimer = DispatcherQueue.CreateTimer();
        loadTimer.Interval = TimeSpan.FromSeconds(1);
        loadTimer.IsRepeating = false;
        loadTimer.OnTick(() => loadLine.Visibility = loading && !detached ? Visibility.Visible : Visibility.Collapsed);
        var chat = new Grid { Children = { thread.Scroll, voidMark, loadPlace, fade, shadow, pill, latest, bar, note, composer } };
        Children.Add(Banded.Wrap(chat, band));
        SetColumn(panel, 1);
        Children.Add(panel);

    }

    public FrameworkElement View => this;

    public LineBand Band => band;

    public PendingBarView Bar => bar;

    public string Agent => agent;

    /// <summary>The chat's scroll, for the scroll reading (Readings.ScrollWhenAsked).</summary>
    public ScrollViewer Scroll => thread.Scroll;

    public void Show(StoreState next, DateTimeOffset at, bool reduceMotion)
    {
        if (detached) return;
        state = next;
        now = at;
        // A new hub or generation: its files' ids can name other files.
        reads.Keep(next);
        var model = Screens.Chat(next, agent, at, ScreenContext.Local, reduceMotion, shown);
        bar.Show(Screens.PendingBar(next, at));
        voidMark.Visibility = model.Empty ? Visibility.Visible : Visibility.Collapsed;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(voidMark, model.Empty ? model.EmptyWords : "");
        loadLine.Text = model.LoadingWords;
        loadLine.Shimmer = !reduceMotion;
        if (model.Loading != loading)
        {
            loading = model.Loading;
            if (loading) loadTimer.Start();
            else
            {
                loadTimer.Stop();
                loadLine.Visibility = Visibility.Collapsed;
            }
        }
        pillMark.Mark = model.PillMark;
        // The name in the words' colour, then " · " and the role muted, as the Mac's chat header (`AgentNameLine`); an
        // assistive app reads "Chat with <name>", as VoiceOver reads the Mac's header.
        if (pillWords.Inlines.Count != 2)
        {
            pillWords.Inlines.Clear();
            pillWords.Inlines.Add(new Run());
            pillWords.Inlines.Add(new Run { Foreground = Look.Muted });
        }
        ((Run)pillWords.Inlines[0]).Text = model.Label;
        ((Run)pillWords.Inlines[1]).Text = model.PillTrail;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(pillWords, model.PillWords);
        panel.Show(model.Panel);

        composer.Visibility = model.Composer.ShowsField ? Visibility.Visible : Visibility.Collapsed;
        composer.Show(model.Composer.Placeholder, model.Composer.ShowsPlus, model.Composer.CanSend);
        composer.Hovers(model.Composer.PlusHover, model.Composer.SendHover);
        composer.ShowHold(model.Composer.KeyHold);
        ((TextBlock)((Border)latest.Content).Child).Text = model.LatestWords;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(latest, model.LatestWords);
        note.Text = model.Composer.Note ?? "";
        note.Foreground = model.Composer.NoteIsWarning ? Look.Orange : Look.Muted;
        note.Visibility = model.Composer.Note is null ? Visibility.Collapsed : Visibility.Visible;
        var composerKey = "agent:" + agent;
        composer.ShowQuoteChips(model.Composer.Quotes.Select(q => (UIElement)new QuoteChipView(
            q,
            (qid, reply) => source.UpdateQuote(composerKey, qid, reply),
            qid => source.RemoveQuote(composerKey, qid)).View).ToList());
        composer.ShowChips(model.Composer.Chips.Select(chip => (UIElement)new FileChipView(chip, Chip, Thumb(chip))).ToList());
        var tint = Look.Tint(MarkLook.Of(next.MarkOf(agent), AgentState.Online, moves: false));
        composer.Tint(tint.Fill, tint.Ink);
        if (!loaded)
        {
            composer.Load(model.Composer.Draft);
            boxDraft.Showed(model.Composer.Draft, next.Version);
        }
        else Sync(next);

        thread.ReduceMotion = reduceMotion;
        thread.Show(Rows(model, next, at), opening: !loaded);
        loaded = true;
    }

    /// <summary>His words, as he types them: the store's draft (<see cref="BoxDraft.Give"/>).</summary>
    private void Give(string text) => boxDraft.Give(text, words => source.SetDraft(agent, words));

    /// <summary>His Send: the box's words go to the draft first (as Field's Kept does), and the store sends the draft. The
    /// box keeps his words until the store took them (<see cref="Sync"/>). **A press while his Send before runs sends too**
    /// (the readers' round 2): the store reads the draft in its own turn, after the Send before took its words, so the same
    /// words never go twice, and words that he typed after them go before the hub's receipt of the first.</summary>
    private async Task SendAsync()
    {
        try
        {
            Give(composer.Box.Text);
            await source.SendMessageAsync(agent);
        }
        finally
        {
            Sync(source.State);
        }
    }

    /// <summary>**The box shows the store's draft when the store changed it** (<see cref="BoxDraft.Take"/>): the outbox
    /// took the words of his Send, a new database, a refusal of login text. A Send that stops before it goes leaves his
    /// words in the box and in the draft. The box emptied at his press before, and its empty text went to the draft, so a
    /// stopped Send lost his words with no line.</summary>
    private void Sync(StoreState s)
    {
        if (boxDraft.Take(composer.Box.Text, s.Drafts.GetValueOrDefault(agent, ""), s.Version) is not { } shown) return;
        if (shown.Length == 0) composer.Clear();
        else composer.Load(shown);
    }

    /// <summary>The model's rows as the thread's rows, with the room of picture 1 between them.</summary>
    private List<ThreadItem> Rows(ChatModel model, StoreState s, DateTimeOffset at)
    {
        var rows = new List<ThreadItem>();
        RowKind? previous = null;
        void Add(string key, RowKind kind, object row)
        {
            rows.Add(new ThreadItem(key, kind, ThreadList.GapAfter(previous, 28), row));
            previous = kind;
        }
        if (model.Earlier is { } earlier) Add("earlier", RowKind.Earlier, earlier);
        foreach (var row in model.Rows)
        {
            switch (row.Kind)
            {
                case ChatRowKind.Stamp: Add(row.Key, RowKind.Stamp, row); break;
                case ChatRowKind.Message:
                    // A picture whose bytes came draws whole: the row draws again then.
                    Add(row.Key, RowKind.Own, new OwnRow(row, ValueList.Of(row.Files.Select(f => reads.Mark(Screens.Tile(s, f, at))))));
                    break;
                case ChatRowKind.Reply: Add(row.Key, RowKind.Reply, row); break;
                case ChatRowKind.Request when row.Request is { } card:
                    // The pictures of its options, as a message's: the card draws again when one came.
                    Add(row.Key, RowKind.Request, row with { Request = card with { Options = reads.Mark(card.Options) } });
                    break;
            }
        }
        if (model.Waiting is { Shows: true } waiting)
            Add("waiting", RowKind.Waiting, new WaitingRow(waiting.Line, model.WaitingMark));
        return rows;
    }

    /// <summary>A chip's small picture: the bytes he picked, or, for a file on the hub (after a start), its bytes there.</summary>
    private ImageSource? Thumb(FileChip chip)
    {
        if (!chip.IsPicture) return null;
        if (thumbs.TryGetValue((chip.File.Name, chip.File.Size), out var picked)) return picked;
        return chip.File.File is { } file ? reads.Of(file) : null;
    }

    /// <summary>A picture of a message or of a request's option: its image once its bytes came; the first ask starts its
    /// read.</summary>
    public ImageSource? Picture(FileTile tile) => reads.Of(tile.File);

    public void OpenFile(FileTile tile) => reads.Open(tile);

    public void ReadAgain(FileTile tile) => reads.Again(tile);

    /// <summary>The plus: Windows' picker, and each file goes to the composer (the store sends it up).</summary>
    private async void AddFiles()
    {
        List<(string Name, byte[] Bytes, string? Mime)> picked;
        try
        {
            picked = await Files.Pick(services.Window());
        }
        catch (Exception e) when (e is System.IO.IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            Readings.Note("pick: " + e.Message);
            return;
        }
        foreach (var (name, bytes, mime) in picked)
        {
            if (mime?.StartsWith("image/", StringComparison.Ordinal) == true)
                thumbs[(name, bytes.LongLength)] = await Files.Picture(bytes);
            var refused = await source.AddFileAsync("agent:" + agent, name, bytes, mime);
            if (refused is not null) Readings.Note("add file: " + refused);
        }
    }

    /// <summary>A chip's cross (false) or its Send it up again (true).</summary>
    private void Chip(FileChip chip, bool again)
    {
        if (again) _ = source.UploadAsync("agent:" + agent, chip.File.RequestId);
        else source.RemoveFile("agent:" + agent, chip.File.RequestId);
    }

    /// <summary>The thread ends over the request line while it stands, and the line, the note and Latest stand over the
    /// composer while it grows over its one line (a hold of a key, his files).</summary>
    private void Lift()
    {
        var over = Math.Max(0, composer.ActualHeight - composer.LineHeight);
        bar.Margin = new Thickness(0, 0, 0, 64 + over);
        note.Margin = new Thickness(23.5 + 2, 0, 23.5, 58 + over);
        latest.Margin = new Thickness(0, 0, 0, 76 + over);
        thread.Scroll.Margin = new Thickness(0, 0, 0, 64 + over + (bar.Visibility == Visibility.Visible ? bar.ActualHeight : 0));
    }

    /// <summary>"Earlier messages": as many items again (the Mac's 60).</summary>
    public void ShowEarlier()
    {
        shown += Screens.EarlierStep;
        source.ShowChatItems(agent, shown);
        Show(source.State, DateTimeOffset.UtcNow, false);
    }

    public bool CanSendAnswer(RequestCard card) =>
        AnswerBoxModel.CanSend(state, now, card.Id, card.Answer.Draft, card.Answer.Files.Count,
                               held: card.Answer.KeyHold is not null, wordsOnly: card.Answer.WordsOnly);

    public bool HoldsKey(string box, string text) => source.State.HoldsKey(box, text);

    public void KeepKey(string box) => source.KeepKey(box);

    public (IKeyForms Forms, StoreState State)? KeyForms => source is IKeyForms forms ? (forms, state) : null;

    public KeyHoldModel? PasteHold(long need) =>
        source.State.Fleet?.Needs.FirstOrDefault(n => n.Id == need) is { } item ? KeyHold.Pasted(source.State, item.By) : null;

    public bool SaveKey(long need, string? key) =>
        source.State.Fleet?.Needs.FirstOrDefault(n => n.Id == need) is { } item && Cards.SecretSheet.Save(this, source, item.By, key);

    /// <summary>This chat as the page of an answer given here (HeldAnswer.Place): its Undo stands on the card's line here,
    /// and the pane's badge has it on every other page.</summary>
    private Founderizer.Core.Page Here => Founderizer.Core.Page.Chat(agent);

    /// <summary>**The card of <paramref name="need"/> in view** (the Mac's chatFocus): the pane's Undo of an answer given in
    /// this chat opens it with its card open again, after the rows of this opening have their places.</summary>
    public void Reveal(long need) =>
        DispatcherQueue.Enqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => { if (!detached) thread.Reveal("request-" + need); });

    public void Detach()
    {
        if (detached) return;
        detached = true;
        loading = false;
        loadTimer.Stop();
        thread.Detach();
        quotes.Hide();
    }

    // Each answer of a card waits 5 seconds with Undo, then goes (OwnerStore.Hold).
    public void Press(long need, int choice) => source.Hold(need, CardAnswer.Option(choice), Here);

    public string? Reply(long need, string words) => source.Hold(need, CardAnswer.Reply(words), Here);

    public void TicksShown(long need, long number) => source.TicksShown(need, number);

    public void Type(long need, string text) => source.SetAnswerDraft(need, text);

    public void Answer(long need) => source.Hold(need, CardAnswer.Typed, Here);

    public void Undo(long need) => source.Undo(need);

    // A card with steps (owner feature need_steps): a press that goes on shows the next question and sends nothing, the
    // last one waits 5 seconds with Undo (OwnerStore.PressQuestion), and a done mark goes back (OwnerStore.BackTo).
    public void PressQuestion(long need, int question, int choice) => source.PressQuestion(need, question, choice, Here);

    public void BackTo(long need, int question) => source.BackTo(need, question);

    /// <summary>The mark of an answered card opens its task's page, as a task opens from the board.</summary>
    public void OpenTask(long task) => services.Go(Founderizer.Core.Page.OfTask(task));

    public void Pause(long task) => _ = source.ControlAsync(task, TaskControl.Pause);

    public bool OpenClarify(long need) => source.OpenClarify(need);

    public void TypeClarify(long need, string text) => source.SetClarifyDraft(need, text);

    public void SendClarify(long need) => _ = source.TalkAsync(need);

    private readonly HashSet<(long, string)> openParts = new();

    public void Tick(long need, IReadOnlyCollection<int> choices) => source.Hold(need, CardAnswer.Ticked(choices), Here);



    public bool CanSendTicks(long need, int ticked) => OptionsModel.CanSendTicks(state, DateTimeOffset.UtcNow, need, ticked);

    public void AttachQuotable(TextBlock block) => quotes.Attach(block);

    public async void AddFiles(long need)
    {
        try
        {
            foreach (var (name, bytes, mime) in await Files.Pick(services.Window()))
                if (await source.AddFileAsync("need:" + need, name, bytes, mime) is { } refused) Readings.Note("add file: " + refused);
        }
        catch (Exception e) when (e is System.IO.IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            Readings.Note("pick: " + e.Message);
        }
    }

    public void Chip(long need, FileChip chip, bool again)
    {
        if (again) _ = source.UploadAsync("need:" + need, chip.File.RequestId);
        else source.RemoveFile("need:" + need, chip.File.RequestId);
    }

    public bool IsOpen(long need, string part) => openParts.Contains((need, part));

    public void SetOpen(long need, string part, bool open)
    {
        if (open) openParts.Add((need, part));
        else openParts.Remove((need, part));
    }
}
