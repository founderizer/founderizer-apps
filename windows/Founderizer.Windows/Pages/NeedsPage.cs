using System;
using System.Collections.Generic;
using System.Linq;
using Founderizer.Core;
using Founderizer.Windows.Fleet;
using Founderizer.Windows.Marks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Page = Founderizer.Core.Page;

namespace Founderizer.Windows.Pages;

/// <summary>Needs you, as picture 3 draws it (the Mac's NeedsBoard): the page's title, the Open lane with its count and a
/// card for each request, and the request at hand beside it, with its options and its answer box. A press on a card
/// brings that request to hand; a press on an option answers it, and the next request comes to hand.
///
/// The second set adds the row of the answered requests ("2 answered", opened by day), "Nothing needs you" where a
/// request stands (picture 12), Details opened (2b), and an answered request at hand.</summary>
internal sealed class NeedsPage : Grid, IPageView, IAnswers, ILaneContext
{
    private readonly IFleetSource source;
    private int limit = 60;
    private readonly PageServices services;
    private readonly Action<Page> go;
    private readonly LaneView lane;
    private readonly RequestStepView step;
    private readonly PictureReads reads;
    private readonly ScrollViewer stage;
    private readonly EndedView ended;
    /// <summary>The row "N later" over the answered ones (owner feature `need_later`).</summary>
    private readonly LaterView later;
    /// <summary>The cards of "N later" in the last drawing.</summary>
    private IReadOnlySet<long> laterIds = new HashSet<long>();
    /// <summary>"Nothing needs you", at the top of its column: its height is its own, which the badge's place reads.</summary>
    private readonly StackPanel empty = new()
    {
        Spacing = 12, Padding = new Thickness(0, 66, 0, 0), HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Top,
    };
    private readonly TextBlock emptyWords = Look.Words("", brush: Look.Muted, wrap: false);
    /// <summary>**The badge of his held answer under the request at hand** (the Mac's NeedsBoard.answerBadge): 20 under the
    /// end of what stands at hand, in the middle of its column, as wide as its words and at most as wide as the request;
    /// it moves with the next request to that request's end over 0.2 s, and stays at the column's foot when the request
    /// is higher than the column.</summary>
    private readonly AnswerBadgeView badge = new()
    {
        HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Top,
        MaxWidth = 540,
        Margin = new Thickness(16, 0, 16, 0),
    };
    private readonly Microsoft.UI.Xaml.Media.TranslateTransform badgeTop = new();
    private Microsoft.UI.Xaml.Media.Animation.Storyboard? badgeMove;
    /// <summary>Where the badge stands now, from the column's top (NaN before its first place).</summary>
    private double badgePlace = double.NaN;
    private StoreState state = new();
    private DateTimeOffset now;
    private bool reduceMotion;
    private long? chosen;
    private ValueList<long>? order;
    /// <summary>The request at hand in the last drawing, null for none.</summary>
    private long? shownAtHand;

    public NeedsPage(PageServices services, long? chosen)
    {
        this.services = services;
        source = services.Source;
        go = services.Go;
        this.chosen = chosen;
        reads = new PictureReads(source, () => Show(state, DateTimeOffset.UtcNow, reduceMotion));
        ended = new EndedView(OpenNeed);
        // the Mac's laterRows: a press on a row puts its card at hand, and a close of the row takes it away
        later = new LaterView(OpenNeed, () =>
        {
            if (chosen is { } c && laterIds.Contains(c)) Choose(null);
        });
        Padding = new Thickness(24, 0, 24, 0);
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        var title = Look.PageTitle("Needs you");
        title.Margin = new Thickness(0, 28 + Look.TitleNudge, 0, 22 - Look.TitleNudge);
        Children.Add(title);

        var lanes = new Grid { ColumnSpacing = 24 };
        lanes.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(341) });
        lanes.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        lane = new LaneView(this) { MoreRows = () => { limit += 60; Show(state, now, reduceMotion); } };
        lane.Footer(later);
        lane.Footer(ended);
        lanes.Children.Add(lane);
        // at the top of its column, so that its height is its own and not the column's, which a scroll gives to what
        // stretches in it: the badge of his held answer stands 20 under its end (PlaceBadge; lane run 1 of U5a put the
        // badge at the column's foot). **56 under it, as the Mac's stage** (NeedsBoard: padding 56 under NeedStep): a long
        // request at its end stood 24 over the column's foot, and the badge that his answer brings stands 24 to 52 over
        // it (PlaceBadge), so a double click on its last row put the second click on the badge, whose Undo took his
        // answer back.
        step = new RequestStepView(this) { Margin = new Thickness(0, 66, 0, 56), VerticalAlignment = VerticalAlignment.Top };
        var mark = Icons.Of(Icons.CheckCircle, Look.Text, 22);
        mark.HorizontalAlignment = HorizontalAlignment.Center;
        emptyWords.HorizontalAlignment = HorizontalAlignment.Center;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(emptyWords, "NeedsEmpty");
        empty.Children.Add(mark);
        empty.Children.Add(emptyWords);
        stage = new ScrollViewer
        {
            Content = new Grid { Children = { step, empty } },
            HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            IsTabStop = false,
        };
        SetColumn(stage, 1);
        lanes.Children.Add(stage);
        badge.RenderTransform = badgeTop;
        // **The second click of a double click on an answer does not press the badge's Undo** (the review of 1 December
        // 2026): the next request comes to hand at once, and the badge 20 under its end can stand under his pointer,
        // where the second click took his answer back. The rule is the answering controls' (SecondClick), on the same
        // presses, so a quick click of Undo after another press elsewhere goes.
        step.WatchPress(badge.UndoButton);
        badge.Undone += b => { if (!step.SecondClick()) Undo(b.Need); };
        SetColumn(badge, 1);
        lanes.Children.Add(badge);
        step.SizeChanged += (_, _) => PlaceBadge(animate: true);
        empty.SizeChanged += (_, _) => PlaceBadge(animate: true);
        stage.SizeChanged += (_, _) => PlaceBadge(animate: false);
        SetRow(lanes, 1);
        Children.Add(lanes);
    }

    public FrameworkElement View => this;

    public void Show(StoreState next, DateTimeOffset at, bool reduce)
    {
        state = next;
        now = at;
        reduceMotion = reduce;
        // A new hub or generation: its files' ids can name other files.
        reads.Keep(next);
        var model = Screens.Needs(next, chosen, order, at, ScreenContext.Local, limit);
        order = model.Order;
        // a request that his answer here sent away gives its place to the one at hand now (NeedsModel.Choice), so that it
        // does not come back to hand when the reading folds it
        chosen = model.Choice;
        source.ObserveNeeds(chosen, limit);
        lane.Show(model.LaneHeading, model.OpenCount, model.Cards.Select(LaneCard.Of).ToList());
        laterIds = model.Later.Select(r => r.Id).ToHashSet();
        later.Show(model.LaterWords, model.Later);
        ended.Show([], model.EndedCount == 0 ? null : model.EndedWords,
                   model.Ended.Select(day => (day.Day, (IReadOnlyList<EndedLine>)day.Rows
                       .Select(r => new EndedLine(r.Key, r.Mark, r.Title, r.Badge, r.Id)).ToList())).ToList());
        if (model.AtHand is { } hand)
        {
            step.Visibility = Visibility.Visible;
            // The pictures of its options, as a message's: the request draws again when one came.
            step.Show(hand with { Options = reads.Mark(hand.Options) },
                      AnswerBoxModel.CanSend(next, at, hand.Id, hand.Answer.Draft, hand.Answer.Files.Count,
                                            held: hand.Answer.KeyHold is not null, wordsOnly: hand.Answer.WordsOnly));
            // **A request that comes to hand stands at its top** (the Mac's stage: a new scroll view for each request at
            // hand): the stage kept the place of the request before it, so after his answer at the foot of a long
            // request the next one came at that place, its question over the view and its lower rows under his
            // pointer. A drawing of the same request keeps his place in it.
            if (hand.Id != shownAtHand) stage.ChangeView(null, 0, null, true);
        }
        else step.Visibility = Visibility.Collapsed;
        shownAtHand = model.AtHand?.Id;
        emptyWords.Text = model.EmptyWords;
        empty.Visibility = model.AtHand is null && model.Empty ? Visibility.Visible : Visibility.Collapsed;
        bool came = !badge.Shows && model.Badge is not null;
        badge.Show(model.Badge, reduce);
        PlaceBadge(animate: !came);
    }

    /// <summary>The badge's place (the Mac's answerBadge: badgeGap 20, badgeFoot 24, badgeHeight 28): 20 under the end of
    /// the request at hand, or of "Nothing needs you", at most at the column's foot less 24, and never over the request's
    /// top; over 0.2 s, ease-out, when it moves with the next request, else at once.</summary>
    private void PlaceBadge(bool animate)
    {
        if (!badge.Shows) return;
        const double top = 66, gap = 20, foot = 24;
        double end = step.Visibility == Visibility.Visible ? top + step.ActualHeight + gap
            : empty.Visibility == Visibility.Visible ? empty.ActualHeight + gap : top + gap;
        double place = Math.Max(Math.Min(end, stage.ActualHeight - AnswerBadgeView.CapsuleHeight - foot), top);
        if (place == badgePlace) return;
        bool moves = animate && !double.IsNaN(badgePlace) && !reduceMotion;
        var from = badgePlace;
        badgePlace = place;
        badgeMove?.Stop();
        // the end as the element's own value, so a move that stops leaves the badge at its place
        badgeTop.Y = place;
        if (!moves) return;
        var part = new Microsoft.UI.Xaml.Media.Animation.DoubleAnimation
        {
            From = from,
            To = place,
            Duration = TimeSpan.FromSeconds(0.2),
            EasingFunction = new Microsoft.UI.Xaml.Media.Animation.CubicEase { EasingMode = Microsoft.UI.Xaml.Media.Animation.EasingMode.EaseOut },
        };
        Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTarget(part, badgeTop);
        Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTargetProperty(part, "Y");
        badgeMove = new Microsoft.UI.Xaml.Media.Animation.Storyboard();
        badgeMove.Children.Add(part);
        badgeMove.Begin();
    }

    public void Open(LaneCard card)
    {
        if (card.IsTask) { go(Page.OfTask(card.Id)); return; }
        chosen = card.Id;
        Show(state, DateTimeOffset.UtcNow, reduceMotion);
    }

    public void OpenNeed(long need) => Choose(need);

    /// <summary>The request at hand: <paramref name="need"/>, or the lane's first for null.</summary>
    private void Choose(long? need)
    {
        chosen = need;
        Show(state, DateTimeOffset.UtcNow, reduceMotion);
    }

    // Each answer of the request at hand waits 5 seconds with Undo (OwnerStore.Hold), and its request leaves at once: the
    // next one comes to hand, with the badge of his answer under it (the Mac's F12).
    public void Press(long need, int choice) => Answered(need, () => source.Hold(need, CardAnswer.Option(choice), Page.Needs));

    public string? Reply(long need, string words)
    {
        string? standing = null;
        Answered(need, () => standing = source.Hold(need, CardAnswer.Reply(words), Page.Needs));
        return standing;
    }

    /// <summary>**His answer on this page, and what an assistive app hears of it** (the Mac's NeedsBoard.settle): where it
    /// waits with Undo, the focus was on what he pressed, which left; one announcement says his answer as the badge says
    /// it ("Answered: …") and what stands at hand now.</summary>
    private void Answered(long need, Action answer)
    {
        answer();
        var s = source.State;
        if (s.HeldOnAPage() is not { Place.Kind: PageKind.Needs } held || held.Need != need || AnswerBadgeModel.Of(s, held) is not { } said)
            return;
        var model = Screens.Needs(s, chosen, order, DateTimeOffset.UtcNow, ScreenContext.Local, limit);
        var heard = said.Announced + (model.AtHand is { } next ? "\n" + next.Title : model.Empty ? "\n" + model.EmptyWords : "");
        var peer = Microsoft.UI.Xaml.Automation.Peers.FrameworkElementAutomationPeer.FromElement(this)
                   ?? Microsoft.UI.Xaml.Automation.Peers.FrameworkElementAutomationPeer.CreatePeerForElement(this);
        peer?.RaiseNotificationEvent(Microsoft.UI.Xaml.Automation.Peers.AutomationNotificationKind.ActionCompleted,
                                     Microsoft.UI.Xaml.Automation.Peers.AutomationNotificationProcessing.ImportantMostRecent, heard, "answer-badge");
    }

    public void TicksShown(long need, long number) => source.TicksShown(need, number);

    public void Type(long need, string text) => source.SetAnswerDraft(need, text);

    public void Answer(long need) => Answered(need, () => source.Hold(need, CardAnswer.Typed, Page.Needs));

    // A card with steps (owner feature need_steps): a press that goes on shows the next question at hand and sends
    // nothing, the last one waits 5 seconds with Undo (OwnerStore.PressQuestion), and a done mark goes back.
    public void PressQuestion(long need, int question, int choice) =>
        Answered(need, () => source.PressQuestion(need, question, choice, Page.Needs));

    public void BackTo(long need, int question) => source.BackTo(need, question);

    /// <summary>Undo (the badge's under the request at hand): the answer goes nowhere, and the request is at hand again,
    /// opened as it was; the store's change draws it.</summary>
    public void Undo(long need)
    {
        chosen = need;
        source.Undo(need);
    }

    public bool OpenClarify(long need) => source.OpenClarify(need);

    public void TypeClarify(long need, string text) => source.SetClarifyDraft(need, text);

    public void SendClarify(long need) => _ = source.TalkAsync(need);

    public bool HoldsKey(string box, string text) => source.State.HoldsKey(box, text);

    public void KeepKey(string box) => source.KeepKey(box);

    public (IKeyForms Forms, StoreState State)? KeyForms => source is IKeyForms forms ? (forms, state) : null;

    public KeyHoldModel? PasteHold(long need) =>
        source.State.Fleet?.Needs.FirstOrDefault(n => n.Id == need) is { } item ? KeyHold.Pasted(source.State, item.By) : null;

    public bool SaveKey(long need, string? key) =>
        source.State.Fleet?.Needs.FirstOrDefault(n => n.Id == need) is { } item && Cards.SecretSheet.Save(this, source, item.By, key);

    private readonly HashSet<(long, string)> openParts = new();

    public void Tick(long need, IReadOnlyCollection<int> choices) => Answered(need, () => source.Hold(need, CardAnswer.Ticked(choices), Page.Needs));

    // The clock's menu (owner feature need_later): its times from the hub's time now, in this PC's days; a row sets the
    // card aside, which waits 5 seconds with Undo under the request at hand ("Back at …") as an answer does.
    public IReadOnlyList<LaterChoice> LaterChoices() => NeedLater.Choices(source.State.HubNow(DateTimeOffset.UtcNow), ScreenContext.Local);

    public void Later(long need, double until) => Answered(need, () => source.HoldLater(need, until, Page.Needs));


    public bool CanSendTicks(long need, int ticked) => OptionsModel.CanSendTicks(state, DateTimeOffset.UtcNow, need, ticked);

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

    public Microsoft.UI.Xaml.Media.ImageSource? Picture(FileTile tile) => reads.Of(tile.File);

    public void OpenFile(FileTile tile) => reads.Open(tile);

    public void ReadAgain(FileTile tile) => reads.Again(tile);

    public bool IsOpen(long need, string part) => openParts.Contains((need, part));

    public void SetOpen(long need, string part, bool open)
    {
        if (open) openParts.Add((need, part));
        else openParts.Remove((need, part));
    }
}
