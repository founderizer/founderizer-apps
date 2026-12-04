using System;
using System.Collections.Generic;
using Founderizer.Core;
using Founderizer.Windows.Marks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Founderizer.Windows.Fleet;

namespace Founderizer.Windows.Pages;

/// <summary>The "Thinking" line's model: the library's waiting line and the agent's mark beside it.</summary>
internal sealed record WaitingRow(ChatWaiting Line, MarkLook Mark);

/// <summary>What a thread's rows need from their page: the request controls, and whether a request's answer can go.</summary>
internal interface IThreadContext : IAnswers
{
    bool CanSendAnswer(RequestCard card);

    /// <summary>"Earlier messages" over the first row: the chat shows more of its items.</summary>
    void ShowEarlier() { }

    // A file of a message (Picture, OpenFile and ReadAgain) is a member of IAnswers: a request's pictures use it too.

    /// <summary>A press on a result's check: it opens, or folds again.</summary>
    void ToggleCheck() { }

    /// <summary>"View outputs" or "Reload outputs": the result's checked outputs are read again (ArtifactSection).</summary>
    void ListOutputs() { }

    /// <summary>"View" on a checked output: it is read, checked and opened under the list.</summary>
    void ViewOutput(ArtifactFile file) { }

    /// <summary>"Close" on the output opened: the file and the list go.</summary>
    void CloseOutput() { }

    /// <summary>A press on "Verified download": its facts open, or fold again.</summary>
    void ToggleVerify() { }

    /// <summary>A press on a fold of the thread (a run of steps, a permission, a step, a script's result): it opens, or
    /// folds again.</summary>
    void ToggleFold(string key) { }

    /// <summary>"Open agent thread", or a child agent in the panel: its thread takes the task thread's place.</summary>
    void OpenChild(ToolKey child) { }

    /// <summary>Wires a selectable text block in a reply or task note for Quote and inline reply.</summary>
    void AttachQuotable(TextBlock block) { }

    /// <summary>"Back" over a child agent's thread: one level up.</summary>
    void CloseChild() { }

    /// <summary>"Earlier activity": 80 rows more over the thread.</summary>
    void ShowEarlierActivity() { }
}

/// <summary>His message with its files under it (picture 4).</summary>
internal sealed record OwnRow(ChatRow Row, ValueList<FileTile> Files);

/// <summary>A thread's rows in a virtualized list (ItemsRepeater in a ScrollViewer: only the rows in view and near it
/// exist), in a column of at most 692. A new model changes only the rows that came, went, moved or changed.</summary>
internal sealed class ThreadList
{
    private readonly KeyedItems<ThreadItem> items = new(item => item.Key, item => (int)item.Kind);
    private readonly ItemsRepeater repeater;

    /// <summary><paramref name="endRoom"/>: empty room under the last row, over the composer (the Mac's ManagerView.endRoom,
    /// 88): the view opens and follows with it, and "Latest" leaves it out of its measure (keepsEnd(room:)).</summary>
    public ThreadList(IThreadContext context, Thickness padding, double endRoom = 0)
    {
        this.endRoom = endRoom;
        padding.Bottom += endRoom;
        repeater = new ItemsRepeater
        {
            Layout = new StackLayout { Spacing = 0 },
            ItemTemplate = new RowFactory(context, Shrinks, Grows),
            ItemsSource = items.Items,
            MaxWidth = 692,
            Margin = padding,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            // at its own height over the room of a folded card (FoldFloor)
            VerticalAlignment = VerticalAlignment.Top,
        };
        content = new FloorPanel(new Grid { Children = { repeater }, Padding = new Thickness(23.5, 0, 23.5, 0) });
        Scroll = new ScrollViewer
        {
            Content = content,
            HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            // The top of what he reads stays in place (rows that come above him, a taller window that shows more below
            // him, up to the end, as the Mac's chat does); while the view follows its end, it goes there itself.
            VerticalAnchorRatio = 0,
            IsTabStop = false,
        };
        // The scroll's own measure for the library's ChatEnd: where the view stands each time its offset, its content's
        // height or its room changes; where it rests; and when he takes it in hand: the wheel (an inertial change of the
        // view, which the scroll view starts before any event of the page sees the wheel), a touch or a touchpad, the
        // keys, and a press on the scroll bar.
        Scroll.ViewChanged += (_, e) =>
        {
            if (detached) return;
            Measure();
            if (e.IsIntermediate) return;
            if (Trace) App.Note(FormattableString.Invariant($"thread {Environment.TickCount64 % 100000:D5} rested under {Under:F0} jumping {scroll.Jumping} taken {scroll.Taken}"));
            // A rest after his scroll or after the view's own jump (ChatEnd.Rested); a rest after a correction of the
            // layout is neither, and changes nothing (measured: it stopped the following short of the end).
            var (counts, own) = scroll.Rest();
            if (counts) End.Rested(Rows, own);
            Changed();
        };
        Scroll.SizeChanged += (_, _) => { if (!detached) Measure(); };
        // Measured on 14 November 2026 (FOUNDERIZER_THREAD_TRACE): the wheel's scroll comes as inertial changes of the
        // view; the corrections of the layout after a long jump (an end that became shorter as rows got their height,
        // rows put into place) come as changes that are not inertial, with no input of his. Those are not his.
        Scroll.ViewChanging += (_, e) =>
        {
            if (Trace) App.Note(FormattableString.Invariant(
                $"thread {Environment.TickCount64 % 100000:D5} changing to {e.NextView.VerticalOffset:F0} final {e.FinalView.VerticalOffset:F0} inertial {e.IsInertial} jumping {scroll.Jumping}"));
            if (e.IsInertial && !detached) Take();
        };
        Scroll.AddHandler(UIElement.PointerPressedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, e) =>
        {
            for (var node = e.OriginalSource as DependencyObject; node is not null; node = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetParent(node))
            {
                if (node is Microsoft.UI.Xaml.Controls.Primitives.ScrollBar) { Take(); return; }
                if (ReferenceEquals(node, Scroll)) return;
            }
        }), true);
        // Content that changed is measured after this layout: rows that come into view above him make it longer before
        // the view keeps his top in place, and that is no content under the view.
        content.SizeChanged += (_, _) =>
        {
            if (measureQueued) return;
            measureQueued = true;
            Scroll.DispatcherQueue.Enqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
            {
                measureQueued = false;
                if (!detached) Measure();
            });
        };
        Scroll.AddHandler(UIElement.PointerWheelChangedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => Take()), true);
        Scroll.DirectManipulationStarted += (_, _) => Take();
        Scroll.AddHandler(UIElement.KeyDownEvent, new Microsoft.UI.Xaml.Input.KeyEventHandler((_, e) =>
        {
            if (e.Key is global::Windows.System.VirtualKey.Up or global::Windows.System.VirtualKey.Down or
                global::Windows.System.VirtualKey.PageUp or global::Windows.System.VirtualKey.PageDown or
                global::Windows.System.VirtualKey.Home or global::Windows.System.VirtualKey.End) Take();
        }), true);
        // The rows' own height changed with no change of the content's (Undo opened a card into the room of its fold):
        // rows that fill the room leave none (FoldFloor.LaidOut).
        repeater.SizeChanged += (_, _) =>
        {
            if (closing is null && fold.LaidOut(Natural)) Floor();
        };
        // A thread that follows its end goes there after the rows that came have their height (a few layouts).
        // His hand ends every jump still due (ThreadScroll.Take): a layout after his scroll no longer takes the view back
        // to the end.
        Scroll.LayoutUpdated += (_, _) =>
        {
            closesNow = false;
            if (detached) return;
            // no settle jumps over a card that a press made taller (TopKeep): its growth stays under the view
            if (keep.Keeps) scroll.StopSettling();
            if (scroll.Layout()) Jump(animate: false);
        };
    }

    public ScrollViewer Scroll { get; }

    public int Count => items.Items.Count;

    /// <summary>Whether the view stands at its end and follows it, and whether "Latest" shows (the library's ChatEnd,
    /// FleetCore's): one for this view, from its first drawing.</summary>
    public ChatEnd End { get; } = new();

    /// <summary>The end's answer may have changed: "Latest" draws again.</summary>
    public event Action? EndChanged;

    /// <summary>Who moves the view, the layouts that still jump to its end, and its own scroll in flight.</summary>
    private readonly ThreadScroll scroll = new();
    private bool measureQueued;
    /// <summary>The page left the window (<see cref="Detach"/>): nothing that comes later moves or measures the view.</summary>
    private bool detached;
    private double offset = -1, extent = -1, room = -1;
    private readonly double endRoom;

    /// <summary>**A request's card that folds keeps its top edge where it stands** (<see cref="FoldFloor"/>; the owner, 1
    /// December 2026, of his press of Done on a card: "the UI did not respond at all ... ALL cards need to be super
    /// responsive and smooth"): the content's least height, so the rows over the card stay under his pointer.</summary>
    private readonly FoldFloor fold = new();
    /// <summary>**A card that a press made taller keeps the thread's top** (<see cref="TopKeep"/>): Show all or the field
    /// of Needs clarification opened at the thread's end moved the card and every row over it up by all that it opened,
    /// under his pointer.</summary>
    private readonly TopKeep keep = new();
    private readonly FloorPanel content;
    /// <summary>The key of the thread's last row in its last model: a new one is the thread's move to its newest
    /// row.</summary>
    private string? lastKey;
    /// <summary>The cards whose answer waited with Undo in the last model (<see cref="RequestCard.Holds"/>).</summary>
    private HashSet<long> held = new();
    /// <summary>The room's close in its motion, a step in each frame, while it runs (<see cref="CloseRoom"/>).</summary>
    private EventHandler<object>? closing;
    /// <summary>The model that the next layout draws moves the thread to its newest row, and closes a room that stands
    /// (<see cref="Fold"/>): a card that gets smaller in that layout keeps nothing (<see cref="Shrinks"/>). Its hold
    /// stopped that close before its first frame, or kept a room that the close had cleared, or one where none stood,
    /// and the thread stood with an empty room under its newest row. Till the end of that layout (the scroll's
    /// LayoutUpdated).</summary>
    private bool closesNow;

    /// <summary>Windows' animation effects are off: the room of a folded card closes at once.</summary>
    public bool ReduceMotion { get; set; }

    /// <summary>The rows' own height in their last layout, with their padding and the end room, and no least height.</summary>
    private double Natural => repeater.DesiredSize.Height;

    /// <summary>The empty room of folded cards under the last row now, its close in motion included.</summary>
    private double FoldRoom => Math.Max(0, content.Least - Natural);

    /// <summary>The points of content under the view's bottom edge.</summary>
    private double Under => Math.Max(0, Scroll.ExtentHeight - Scroll.VerticalOffset - Scroll.ViewportHeight);

    /// <summary>The points of rows under the view: <see cref="Under"/> without the empty room under the last row, which is
    /// no part of the chat. The library's ChatEnd takes this measure, so "Latest" shows when 100 points of messages stand
    /// under the view, as before the room.</summary>
    private double Rows => Math.Max(0, Under - endRoom - FoldRoom);

    private void Measure()
    {
        double o = Scroll.VerticalOffset, x = Scroll.ExtentHeight, v = Scroll.ViewportHeight;
        if (o == offset && x == extent && v == room) return;
        bool moved = offset >= 0 && o != offset && x == extent && v == room;
        bool smaller = room >= 0 && v < room, grew = extent >= 0 && x > extent;
        (offset, extent, room) = (o, x, v);
        // The room of a folded card (FoldFloor), while no close of it runs: rows that fill it leave none; a room that
        // stands wholly under the view goes at once, where nothing that shows moves; and a smaller room for the view
        // (the composer grew, the window) moves the thread's end, and the room closes in that move, in its motion: gone
        // in one layout, every row dropped by it.
        if (fold.Least > 0 && closing is null)
        {
            bool gone = fold.LaidOut(Natural);
            gone |= fold.Scrolled(Under, Natural);
            if (gone) Floor();
            else if (smaller) CloseRoom();
        }
        // The view moved itself only by his hand: a move of the layout's own (rows put into place) is not his.
        End.Stands(Rows, moved && scroll.Taken);
        // A view at its true end is his own again: rows that grow there are the ones it brought (and a top that a press
        // kept is kept no more).
        if (Under <= 0.5)
        {
            scroll.AtEnd();
            keep.End();
        }
        // While the view follows its end: a room that became smaller keeps the end in view; and while nobody took the
        // view since its own last jump (the opening, a row it followed, "Latest"), any layout that leaves it short of its
        // true end brings it there: rows that it brought get their height after a few layouts on Windows (at once on
        // the Mac), and a long list puts its rows into place after a jump. After he took it, the view follows only the
        // rows that came at its end (Show), not a row near the view that changed its height. **Nor while a card that a press
        // made taller keeps the thread's top** (TopKeep): only a smaller room takes it to its end then.
        if ((smaller || !scroll.Taken) && End.FollowsLatest && Under > 0.5 && keep.Follows(smaller)) Follow(room: smaller);
        if (Trace) App.Note(FormattableString.Invariant(
            $"thread {Environment.TickCount64 % 100000:D5} offset {o:F0} extent {x:F0} room {v:F0} under {Under:F0} moved {moved} grew {grew} jumping {scroll.Jumping} taken {scroll.Taken} follows {End.FollowsLatest}"));
        Changed();
    }

    /// <summary>The proofs' trace of each measure of the view (FOUNDERIZER_THREAD_TRACE=1 with FOUNDERIZER_DEBUG_LOG).</summary>
    private static readonly bool Trace = Proofs.Variable("FOUNDERIZER_THREAD_TRACE") == "1";

    private bool followQueued, followRoom;

    /// <summary>Goes to the end after this layout. A follow for a smaller room holds whatever he did; one for content
    /// that grew holds only while nobody took the view meanwhile.</summary>
    private void Follow(bool room)
    {
        followRoom |= room;
        if (followQueued) return;
        followQueued = true;
        Scroll.DispatcherQueue.Enqueue(() =>
        {
            bool forRoom = followRoom;
            followQueued = followRoom = false;
            if (detached) return;
            if (End.FollowsLatest && Under > 0.5 && (forRoom || !scroll.Taken && !keep.Keeps)) Jump(animate: false);
        });
    }

    private void Take()
    {
        Taken();
        keep.End();
        Changed();
    }

    /// <summary>**A press inside a card made it taller** (Show all, the field of Needs clarification; <see
    /// cref="TopKeep"/>), while the thread follows its end: from now on it keeps its top, so the card grows toward the
    /// composer and nothing over it moves; its next move to its newest row, a smaller room, his own scroll and its true
    /// end end that. A thread that does not follow its end keeps its top anyway.</summary>
    private void Grows()
    {
        if (!End.FollowsLatest) return;
        keep.Grows();
        // a settle that an earlier model left (each model sets one while the thread follows, the window's clock too)
        // jumped to the end in the layout of the press (both readings of 1 December 2026)
        scroll.StopSettling();
    }

    /// <summary>He took the view in hand: no jump of its own is due or in flight any more (ThreadScroll.Take).</summary>
    private void Taken()
    {
        if (Trace) App.Note(FormattableString.Invariant($"thread {Environment.TickCount64 % 100000:D5} taken"));
        scroll.Take();
        End.Taken();
    }

    private void Changed() => EndChanged?.Invoke();

    /// <summary>The rows of a new model; only the rows that came, went, moved or changed are drawn again. The first
    /// rows of a long thread go in at once: the list takes them without the repeater, which then reads them once. The
    /// view goes to its newest row when it opens (<paramref name="opening"/>) and while it follows its end.</summary>
    public void Show(IReadOnlyList<ThreadItem> next, bool opening)
    {
        bool follow = opening || End.FollowsLatest;
        if (opening) scroll.Release();
        bool moved = Fold(next, opening, follow);
        bool first = items.Items.Count == 0 && next.Count > 32;
        if (first) repeater.ItemsSource = null;
        items.Show(next);
        if (first) repeater.ItemsSource = items.Items;
        // (a model that only changed the rows of a card that a press made taller leaves the thread where it stands:
        // TopKeep)
        if (follow && Count > 0 && keep.Follows(opening || moved)) scroll.SettleFor(opening ? 6 : 2);
    }

    /// <summary>**The row <paramref name="key"/> in view** (the Mac's FleetStore.chatFocus, as Undo of the pane's badge
    /// brings a chat's card back, 23 November 2026): the repeater makes its view, and the scroll brings it into the middle
    /// of the view, with no motion. A row at the end needs no scroll: the view stands at its end and follows it. A view
    /// that this move takes from its end no longer follows it, as after his own scroll.</summary>
    public void Reveal(string key)
    {
        int at = -1;
        for (int i = 0; i < items.Items.Count; i++)
            if (items.Items[i].Item.Key == key) { at = i; break; }
        if (at < 0 || at == items.Items.Count - 1 && End.FollowsLatest) return;
        var row = repeater.GetOrCreateElement(at);
        repeater.UpdateLayout();
        // the opening's own jumps to the end stop here (Show's settle), and the view no longer follows its end
        Taken();
        row.StartBringIntoView(new BringIntoViewOptions { VerticalAlignmentRatio = 0.5, AnimationDesired = false });
    }

    /// <summary>"Latest": the view goes to its end, with motion, and follows it again.</summary>
    public void Latest()
    {
        End.FollowsLatest = true;
        scroll.Release();
        keep.End();
        StopClosing();
        if (fold.Clear()) Floor();
        Jump(animate: true);
        Changed();
    }

    /// <summary>The cards of the next model against the rows that stand now, before the layout that draws them (<see
    /// cref="FoldFloor.Look"/>): a card that folds with its top in the view keeps the thread's height, so nothing over
    /// it moves; one that folds while the room closes stops that close where it stands (<see cref="FoldFloor.Hold"/>).
    /// Then the thread's move to its newest row closes the room: a row that came at its end while it follows, unless an
    /// answer of his in the thread waits with Undo (<see cref="FoldFloor.Moved"/>), and the end of that wait when the
    /// answer went out (<see cref="FoldFloor.AnswersEnd"/>). True when the model moves the thread to its newest row: a row
    /// that came at its end while it follows, or the end of an answer's wait that went out (as on the iPhone, where that
    /// ends a top that a press kept: <see cref="TopKeep"/>).</summary>
    private bool Fold(IReadOnlyList<ThreadItem> next, bool opening, bool follow)
    {
        if (opening)
        {
            StopClosing();
            fold.Reset();
            Floor();
        }
        var open = new List<long>();
        var folded = new HashSet<long>();
        var holds = new HashSet<long>();
        foreach (var item in next)
        {
            if (item.Kind != RowKind.Request || item.Model is not ChatRow { Request: { } card }) continue;
            if (card.Folded) folded.Add(card.Id);
            else open.Add(card.Id);
            if (card.Holds) holds.Add(card.Id);
        }
        int folds = fold.Folds;
        bool changed = fold.Look(open, folded, Natural, TopInView);
        if (closing is not null && fold.Folds != folds)
        {
            // the height that shows now, between the close's two ends
            StopClosing();
            changed |= fold.Hold(Math.Max(content.Least, Natural));
        }
        if (changed)
        {
            StopClosing();
            Floor();
        }
        var last = next.Count > 0 ? next[^1].Key : null;
        bool moved = !opening && follow && lastKey is not null && last != lastKey;
        lastKey = last;
        bool waitEnds = held.Count > 0 && holds.Count == 0;
        bool went = waitEnds && held.Overlaps(folded);
        held = holds;
        // the thread's move to its newest row, also where no room stands yet: a card that gets smaller in this model
        // then keeps nothing, and the view does not follow into an empty room under the newest row
        if (moved ? holds.Count == 0 : waitEnds && follow && went) closesNow = true;
        if (moved ? fold.Moved(holds.Count > 0) : waitEnds && follow && fold.AnswersEnd(went)) CloseRoom();
        return moved || waitEnds && follow && went;
    }

    /// <summary>The card of request <paramref name="id"/> stands with its top in the view, in the layout before its fold.
    /// A card whose view the list does not hold stands far from the view.</summary>
    private bool TopInView(long id)
    {
        for (int i = 0; i < items.Items.Count; i++)
        {
            if (items.Items[i].Item.Model is not ChatRow { Request: { } card } || card.Id != id) continue;
            return repeater.TryGetElement(i) is UIElement row && TopInView(row);
        }
        return false;
    }

    /// <summary>The row's top stands in the view, where the last layout put it.</summary>
    private bool TopInView(UIElement row)
    {
        var top = row.TransformToVisual(Scroll).TransformPoint(new global::Windows.Foundation.Point(0, 0)).Y;
        return top >= 0 && top < Scroll.ViewportHeight;
    }

    /// <summary>**A request's card that stays open got smaller in the rows' measure that runs now** (<see
    /// cref="FoldFloor.Shrinks"/>; the owner, 1 December 2026: "ALL cards need to be super responsive and smooth"):
    /// Show less, the field of Needs clarification back to its link, a line under the box that goes, a line that he
    /// deletes in the box. The thread at its end stood shorter in the layout of his click, and every row over the card
    /// moved down by the height that it gave up. Its top in the view: the thread keeps the height that it showed, the
    /// rows' own before this measure (the list's measure has not ended), or the close's own while the room closes, which
    /// stops there, as at a fold. Its top out of the view: the room goes, and the close with it. **Not in a layout of a
    /// model that closes the room** (<see cref="closesNow"/>): that close goes on. The content's measure, which comes
    /// after the row's changed size (<see cref="FloorPanel"/>), already has the least height.</summary>
    private void Shrinks(UIElement row)
    {
        if (closesNow) return;
        bool inView = TopInView(row);
        double shown = Math.Max(content.Least, Natural);
        StopClosing();
        if (fold.Shrinks(inView, shown) || content.Least != fold.Least) Floor();
    }

    /// <summary>The content takes the least height now (0: its own height).</summary>
    private void Floor() => content.Least = fold.Least;

    /// <summary>**The room closes at the thread's move to its newest row, over 0.25 s, easing out** (the Mac's Latest
    /// motion, FleetMotion.latest): the rows go down to the end as the room goes; at once where Windows' animation effects
    /// are off, or where the rows fill it.</summary>
    private void CloseRoom()
    {
        // a close that runs goes on to its end (the second reading of 1 December 2026): a second one found no room and
        // cleared it at once, and every row dropped by what the first had not closed yet
        if (closing is not null) return;
        double from = content.Least, to = Natural;
        if (ReduceMotion || from <= to || !fold.Closing(to))
        {
            fold.Clear();
            Floor();
            return;
        }
        var clock = System.Diagnostics.Stopwatch.StartNew();
        EventHandler<object> step = (_, _) =>
        {
            var t = Math.Min(1, clock.Elapsed.TotalMilliseconds / 250);
            if (t >= 1)
            {
                StopClosing();
                fold.Clear();
                Floor();
                return;
            }
            content.Least = from + (to - from) * (1 - Math.Pow(1 - t, 3));
        };
        closing = step;
        Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += step;
    }

    /// <summary>The room's close in motion stops: at its end, at Latest, when the thread opens again, or where it
    /// stands when a card folds during it (<see cref="Fold"/>, which then holds the height that shows).</summary>
    private void StopClosing()
    {
        if (closing is not { } step) return;
        Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= step;
        closing = null;
    }

    /// <summary>A scroll that the view makes itself, to its newest row. A view at its end makes none: a scroll that
    /// changes nothing ends with no rest, and the view would count his next scroll as its own.</summary>
    private void Jump(bool animate)
    {
        if (detached || Under <= 0.5) return;
        scroll.Jumped(Scroll.ChangeView(null, Scroll.ScrollableHeight, null, !animate));
    }

    /// <summary>**The page left the window**: a room's close in motion stops (CompositionTarget.Rendering is the whole
    /// app's, and its handler held the page), and a measure, a follow or a rest that comes later changes nothing.</summary>
    public void Detach()
    {
        detached = true;
        StopClosing();
        scroll.StopSettling();
    }

    /// <summary>The rows' room: 28 between rows (21 in a task's thread), none under a stamp, which keeps its own 14.</summary>
    public static double GapAfter(RowKind? previous, double gap) => previous is null or RowKind.Stamp ? 0 : gap;
}

/// <summary>**The thread's content: its rows at their own height, at its top, and under them the room of a card that
/// folded or got smaller, up to <see cref="Least"/>** (FoldFloor; FleetCore's LeastHeight, the iPhone's). The least
/// height is read in this panel's own measure, after the rows' measure, so a request's card that gets smaller in a
/// row's measure (<see cref="RequestRowView"/>) keeps the thread's height in the same layout: WinUI measures the row
/// either inside this measure (the panel was dirty: a close's frame, a fold, a new width) or before it, in its walk to
/// a dirty card, and then the row's smaller size and the new least height make the panel measure again, before any
/// arrange. The content's MinHeight was read before the rows' measure, and the thread stood a layout shorter.</summary>
internal sealed partial class FloorPanel : Panel
{
    private readonly UIElement rows;
    private double least;

    public FloorPanel(UIElement rows)
    {
        this.rows = rows;
        Children.Add(rows);
    }

    /// <summary>The thread's least height (0: the rows' own).</summary>
    public double Least
    {
        get => least;
        set
        {
            if (least == value) return;
            least = value;
            InvalidateMeasure();
        }
    }

    protected override global::Windows.Foundation.Size MeasureOverride(global::Windows.Foundation.Size available)
    {
        rows.Measure(available);
        return new global::Windows.Foundation.Size(rows.DesiredSize.Width, Math.Max(rows.DesiredSize.Height, least));
    }

    protected override global::Windows.Foundation.Size ArrangeOverride(global::Windows.Foundation.Size final)
    {
        rows.Arrange(new global::Windows.Foundation.Rect(0, 0, final.Width, rows.DesiredSize.Height));
        return final;
    }
}

/// <summary>Makes and reuses the view of each kind of row: the repeater asks for a row's view when it comes into view
/// and gives it back when it leaves, so a long thread holds the views of the rows near the view only.</summary>
internal sealed class RowFactory : IElementFactory
{
    private readonly IThreadContext context;
    private readonly Action<UIElement> shrinks;
    private readonly Action grows;
    private readonly Dictionary<RowKind, Stack<RowView>> pool = new();

    /// <summary><paramref name="shrinks"/>: a request's card got smaller in the measure that runs now (<see
    /// cref="RequestRowView"/>); <paramref name="grows"/>: a press inside a request's card makes it taller.</summary>
    public RowFactory(IThreadContext context, Action<UIElement> shrinks, Action grows)
    {
        this.context = context;
        this.shrinks = shrinks;
        this.grows = grows;
    }

    /// <summary>For the scroll reading: the rows that came into view, and the views that had to be made for them.</summary>
    public static int Realized, Made;

    public UIElement GetElement(ElementFactoryGetArgs args)
    {
        var holder = (Holder<ThreadItem>)args.Data;
        var kind = holder.Item.Kind;
        Realized++;
        var view = pool.TryGetValue(kind, out var free) && free.Count > 0 ? free.Pop() : Make(kind);
        view.Hold(holder);
        return view;
    }

    public void RecycleElement(ElementFactoryRecycleArgs args)
    {
        if (args.Element is not RowView view) return;
        (view as RequestRowView)?.Recycled();
        view.Hold(null);
        if (!pool.TryGetValue(view.Kind, out var free)) pool[view.Kind] = free = new Stack<RowView>();
        free.Push(view);
    }

    private RowView Make(RowKind kind)
    {
        Made++;
        return MakeView(kind);
    }

    private RowView MakeView(RowKind kind) => kind switch
    {
        RowKind.Stamp => new StampRowView(),
        RowKind.Own => new OwnRowView(context),
        RowKind.Reply => new ReplyRowView(context),
        RowKind.Request => new RequestRowView(context, shrinks, grows),
        RowKind.Waiting => new WaitingRowView(),
        RowKind.Earlier => new EarlierRowView(context),
        RowKind.Rule => new RuleRowView(),
        RowKind.Check => new CheckRowView(context),
        RowKind.Detail => new DetailRowView(),
        RowKind.OutputFile => new OutputFileRowView(context),
        RowKind.OutputBox => new OutputBoxRowView(context),
        RowKind.Fold => new FoldRowView(context),
        RowKind.Step => new StepRowView(context),
        RowKind.Line => new LineRowView(),
        RowKind.Guidance => new GuidanceRowView(),
        RowKind.Plan => new PlanRowView(),
        RowKind.EarlierActivity => new EarlierActivityRowView(context),
        RowKind.ChildHead => new ChildHeadRowView(context),
        _ => new WhoRowView(),
    };
}

/// <summary>A row's view: its kind, and the room above it.</summary>
internal abstract class RowView : HeldView<ThreadItem>
{
    public abstract RowKind Kind { get; }

    protected override void Draw(ThreadItem item)
    {
        Padding = new Thickness(0, item.Gap, 0, 0);
        DrawRow(item);
    }

    protected abstract void DrawRow(ThreadItem item);
}

/// <summary>The footer of a message or a reply (the Mac's message footer): how long ago it came, with its exact date and
/// time under the pointer (messageAge, Founderizer 0.1.239; the owner, 15 November 2026: "apply the style of the hover
/// time (relative too)"), and "Copy message", under the pointer only; a word of its state on its way ("Sending…")
/// stays.</summary>
internal sealed class MessageFooter : StackPanel
{
    private readonly TextBlock time = Look.Words("", 12, 16, Look.Muted, wrap: false);
    private readonly Button copy;
    private ChatRow? row;
    private string text = "";
    private bool pointer;
    private bool always;

    public MessageFooter(bool right)
    {
        Orientation = Orientation.Horizontal;
        Spacing = 10;
        // In the room under its row (the next row's gap of 28): it takes no height, so nothing moves when it shows. Its
        // own room of 4 over its words takes the pointer, so the pointer goes from the message to its time without
        // leaving the row, and the time's tooltip (the exact date and time) can be reached.
        Margin = new Thickness(0, 0, 0, -20);
        Padding = new Thickness(0, 4, 0, 0);
        Height = 20;
        Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent);
        HorizontalAlignment = right ? HorizontalAlignment.Right : HorizontalAlignment.Left;
        var words = Look.Words("", 12, 16, Look.Link, wrap: false);
        copy = new Button { Style = (Style)Application.Current.Resources["QuietButtonStyle"], Content = words };
        copy.Click += (_, _) => ClipboardText.Copy(text);
        Children.Add(time);
        Children.Add(copy);
        Visibility = Visibility.Collapsed;
    }

    /// <summary>Shows the footer of a row; the row's view tells it when the pointer comes and goes.</summary>
    public void Show(ChatRow row)
    {
        this.row = row;
        text = row.Text;
        time.Text = row.AgeWords ?? "";
        time.Foreground = row.SlotIsWarning ? Look.Orange : Look.Muted;
        ToolTipService.SetToolTip(time, row.AgeHover);
        ((TextBlock)copy.Content).Text = row.CopyWords;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(copy, row.CopyWords);
        // A word of the message's way (the slot) stays; its time shows under the pointer.
        always = row.TimeWords is { } words && words.EndsWith('\u2026');
        copy.Visibility = always ? Visibility.Collapsed : Visibility.Visible;
        Draw();
    }

    public void Hide() { always = false; Draw(); }

    public void Pointer(bool over)
    {
        pointer = over;
        // An age reads again when the footer shows, as the Mac reads it then.
        if (over && row is { AgeMoves: true } r) time.Text = Screens.MessageAge(r.Time, DateTimeOffset.UtcNow, ScreenContext.Local);
        Draw();
    }

    private void Draw() => Visibility = always || (pointer && time.Text.Length > 0) ? Visibility.Visible : Visibility.Collapsed;
}

/// <summary>The time stamp over a message (ChatStamp): 12 on 16, muted, in the middle, 14 above the row under it.</summary>
internal sealed class StampRowView : RowView
{
    private readonly TextBlock words = Look.Words("", 12, 16, Look.Muted, wrap: false);

    public StampRowView()
    {
        words.HorizontalAlignment = HorizontalAlignment.Center;
        words.Margin = new Thickness(0, 0, 0, 14);
        Children.Add(words);
    }

    public override RowKind Kind => RowKind.Stamp;

    protected override void DrawRow(ThreadItem item) => words.Text = ((ChatRow)item.Model).Text;
}

/// <summary>His message in his bubble (OwnerBubble): at the right, at most 72 % of the column, a corner of 16. Words that
/// another hand sent for him stand in the bubble's outline, and an AI session's have its mark at the bubble's lower left
/// corner (owner feature `message_hands`, <see cref="ChatRow.Hand"/>).</summary>
internal sealed class OwnRowView : RowView
{
    private static readonly Thickness Room = new(16, 12, 16, 12);
    private readonly IThreadContext? context;
    private readonly TextBlock words = Blocks.Selectable("", lineHeight: 20);
    private readonly Border bubble;
    private readonly AiSessionMark mark = new();
    private readonly Grid bubbleCell;
    private readonly StackPanel files = new() { Spacing = 8, Margin = new Thickness(0, 6, 0, 0), HorizontalAlignment = HorizontalAlignment.Right };
    private readonly MessageFooter footer = new(right: true);

    public OwnRowView(IThreadContext? context = null)
    {
        this.context = context;
        bubble = new Border
        {
            Background = Look.OwnBrush,
            CornerRadius = new CornerRadius(16),
            Padding = Room,
            MaxWidth = 692 * 0.72,
            Child = words,
        };
        bubbleCell = new Grid { HorizontalAlignment = HorizontalAlignment.Right, Children = { bubble, mark } };
        Children.Add(new StackPanel { Children = { bubbleCell, files, footer } });
        PointerEntered += (_, _) => footer.Pointer(true);
        PointerExited += (_, _) => footer.Pointer(false);
    }

    public override RowKind Kind => RowKind.Own;

    protected override void DrawRow(ThreadItem item)
    {
        var text = item.Model switch
        {
            OwnRow own => own.Row.Text,
            ChatRow row => row.Text,
            string asks => asks,
            _ => "",
        };
        if (text.Length > 0 && MessageBlock.Parse(text) is { Count: > 0 } blocks &&
            (blocks.Count > 1 || blocks[0].Kind != MessageBlock.Kinds.Paragraph))
        {
            bubble.Child = Blocks.Of(blocks, text, inBubble: true);
        }
        else
        {
            words.Text = text;
            bubble.Child = words;
        }
        bubbleCell.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        var hand = item.Model switch { OwnRow own => own.Row.Hand, ChatRow row => row.Hand, _ => HandLook.His };
        Look.OwnBubble(bubble, hand, Room);
        mark.Show(hand.Mark);
        if (item.Model is OwnRow { Row: var chatRow }) footer.Show(chatRow);
        else if (item.Model is ChatRow plain) footer.Show(plain);
        else footer.Hide();
        files.Children.Clear();
        if (item.Model is OwnRow { Files.Count: > 0 } withFiles && context is not null)
            foreach (var tile in withFiles.Files)
                files.Children.Add(new FileTileView(tile, context.Picture(tile), context.OpenFile, context.ReadAgain));
        files.Visibility = files.Children.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }
}

/// <summary>An agent's reply, or a task's progress note, as plain text in its blocks (AgentReply), 14 on 22.</summary>
internal sealed class ReplyRowView : RowView
{
    private readonly IThreadContext? context;
    private readonly ContentControl content = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
    // Most replies are one paragraph: the view keeps its one text block and changes only its words.
    private readonly TextBlock paragraph = Blocks.Selectable("");
    private readonly MessageFooter footer = new(right: false);

    public ReplyRowView(IThreadContext? context = null)
    {
        this.context = context;
        context?.AttachQuotable(paragraph);
        Children.Add(new StackPanel { Children = { content, footer } });
        PointerEntered += (_, _) => footer.Pointer(true);
        PointerExited += (_, _) => footer.Pointer(false);
    }

    public override RowKind Kind => RowKind.Reply;

    protected override void DrawRow(ThreadItem item)
    {
        var (blocks, text) = item.Model switch
        {
            ChatRow row => (row.Blocks, row.Text),
            NoteRow note => (note.Blocks, note.Text),
            // A result's words (ResultModel.What), as the agent's words.
            string words => (MessageBlock.Parse(words) is { } parsed ? ValueList.Of(parsed) : ValueList<MessageBlock>.Empty, words),
            _ => (ValueList<MessageBlock>.Empty, ""),
        };
        if (item.Model is ChatRow chatRow) footer.Show(chatRow);
        else footer.Hide();
        if (blocks.Count <= 1 && (blocks.Count == 0 || blocks[0].Kind == MessageBlock.Kinds.Paragraph))
        {
            Blocks.Fill(paragraph, blocks.Count == 0 ? text : blocks[0].Text);
            content.Content = paragraph;
        }
        else content.Content = Blocks.Of(blocks, text, onText: context is null ? null : context.AttachQuotable);
    }
}

/// <summary>A request card at its place in the chat.</summary>
internal sealed class RequestRowView : RowView
{
    private readonly IThreadContext context;
    private readonly RequestCardView card;
    private readonly Action<UIElement> shrinks;
    /// <summary>The card's own heights in its measures (<see cref="CardHeights"/>), for the card that this view holds.</summary>
    private readonly CardHeights heights = new();
    /// <summary>The request whose card this view holds now; -1 before the first.</summary>
    private long shown = -1;

    /// <summary><paramref name="shrinks"/>: the card got smaller in the measure that runs now (ThreadList.Shrinks);
    /// <paramref name="grows"/>: his press inside it makes it taller (ThreadList.Grows).</summary>
    public RequestRowView(IThreadContext context, Action<UIElement> shrinks, Action grows)
    {
        this.context = context;
        this.shrinks = shrinks;
        card = new RequestCardView(context);
        card.Grows += grows;
        Children.Add(card);
    }

    public override RowKind Kind => RowKind.Request;

    /// <summary>The list took the view back: the card that it held starts again when a view holds it next, so a height
    /// that it had before it left the view never counts against its next one.</summary>
    public void Recycled()
    {
        heights.Forget(shown);
        shown = -1;
    }

    protected override void DrawRow(ThreadItem item)
    {
        var request = ((ChatRow)item.Model).Request!;
        // a view that holds another card starts it again: no height of the card before counts
        if (request.Id != shown) heights.Forget(shown);
        shown = request.Id;
        card.Show(request, context.CanSendAnswer(request));
    }

    /// <summary>**The card's height in the measure that draws it** (<see cref="CardHeights"/>): a card that got smaller
    /// in it says so before the thread's content measures with it (<see cref="FloorPanel"/>), so the thread keeps its
    /// height in this layout (FoldFloor.Shrinks). A height that the thread set after this layout came a layout late, and
    /// the rows over the card stood lower for that layout.</summary>
    protected override global::Windows.Foundation.Size MeasureOverride(global::Windows.Foundation.Size available)
    {
        var size = base.MeasureOverride(available);
        if (shown >= 0 && double.IsFinite(available.Width) &&
            heights.Measured(shown, available.Width, size.Height, Environment.TickCount64 / 1000.0)) shrinks(this);
        return size;
    }
}

/// <summary>"Thinking" under his last message (ChatWaitingLine): the agent's mark at 16 and the words, 12 on 16, muted;
/// while the agent works, the mark moves and a band of light crosses the words, in the compositor.</summary>
internal sealed class WaitingRowView : RowView
{
    private readonly AgentGlyph mark = new() { Side = 16, VerticalAlignment = VerticalAlignment.Center };
    private readonly ShimmerText words = new() { VerticalAlignment = VerticalAlignment.Center };

    public WaitingRowView()
    {
        Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { mark, words } });
    }

    public override RowKind Kind => RowKind.Waiting;

    protected override void DrawRow(ThreadItem item)
    {
        var row = (WaitingRow)item.Model;
        mark.Mark = row.Mark;
        words.Text = row.Line.Says;
        words.Shimmer = row.Line.Moving && row.Mark.Moves;
    }
}

/// <summary>Who did a task's work, at the end of its thread: 12 on 16, muted.</summary>
internal sealed class WhoRowView : RowView
{
    private readonly TextBlock words = Look.Words("", 12, 16, Look.Muted, wrap: false);

    public WhoRowView() => Children.Add(words);

    public override RowKind Kind => RowKind.Who;

    protected override void DrawRow(ThreadItem item)
    {
        // Who did the work, muted; a line of what holds the task (stalled, its usage limit, a lost session), orange; a
        // line of the checked outputs (none to list), muted.
        words.Text = item.Model switch { AlertLine alert => alert.Words, MutedLine line => line.Words, _ => (string)item.Model };
        words.Foreground = item.Model is AlertLine ? Look.Orange : Look.Muted;
        words.TextWrapping = item.Model is string ? TextWrapping.NoWrap : TextWrapping.Wrap;
    }
}

/// <summary>A line of what holds a task, at the end of its thread.</summary>
internal sealed record AlertLine(string Words);

/// <summary>"Earlier messages" over the first row of a chat that holds more than it shows (the Mac's ThreadViews): a
/// link in the middle, 12 on 16; a press shows as many items again.</summary>
internal sealed class EarlierRowView : RowView
{
    private readonly TextBlock words = Look.Words("", 12, 16, Look.Link, wrap: false);

    public EarlierRowView(IThreadContext context)
    {
        var button = new Button
        {
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 0, 0, 14),
            Content = words,
        };
        button.Click += (_, _) => context.ShowEarlier();
        this.button = button;
        Children.Add(button);
    }

    public override RowKind Kind => RowKind.Earlier;

    private readonly Button button;

    protected override void DrawRow(ThreadItem item)
    {
        words.Text = (string)item.Model;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, words.Text);
    }
}
