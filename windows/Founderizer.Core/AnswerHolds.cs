using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace Founderizer.Core;

/// <summary>An answer that a request's card sends (the presses that the Mac's AnswerHolds holds): an option, the ticked
/// options, one of the app's quick replies, his words in the answer box with its files, the last press of a card with
/// steps, an option of its last question (<see cref="CardAnswer.Pressed"/>), or a time that sets the card aside
/// (<see cref="CardAnswer.Until"/>, owner feature `need_later`), which is no answer to the hub and leaves the card open.</summary>
public enum CardAnswerKind { Option, Ticks, Reply, Words, Questions, Later }

/// <summary>One answer that a card sends (<see cref="OwnerStore.Hold"/>). <see cref="Words"/> of a typed answer
/// (<see cref="Typed"/>) are the box's draft at the press, which the store reads itself.</summary>
public sealed record CardAnswer
{
    public CardAnswerKind Kind { get; private init; }
    /// <summary>The option's 0-based index (<see cref="CardAnswerKind.Option"/>), else -1.</summary>
    public int Choice { get; private init; } = -1;
    /// <summary>The ticked options in order (<see cref="CardAnswerKind.Ticks"/>), else none.</summary>
    public ValueList<int> Ticks { get; private init; } = ValueList<int>.Empty;
    /// <summary>A quick reply's words, or his typed words once the store read them from the box.</summary>
    public string Words { get; init; } = "";
    /// <summary>On a card with steps (owner feature `need_steps`): the index that he pressed at each question, of every
    /// question for its last press (<see cref="CardAnswerKind.Questions"/>), or of the questions before his words
    /// (<see cref="CardAnswerKind.Words"/>, as the store read them at his Send); else none.</summary>
    public ValueList<int> Pressed { get; init; } = ValueList<int>.Empty;
    /// <summary>The time until which the card goes aside (<see cref="CardAnswerKind.Later"/>), as a Unix time; else 0.</summary>
    public double Until { get; private init; }

    public static CardAnswer Option(int choice) => new() { Kind = CardAnswerKind.Option, Choice = choice };
    public static CardAnswer Ticked(IEnumerable<int> choices) =>
        new() { Kind = CardAnswerKind.Ticks, Ticks = ValueList.Of(choices.Distinct().Order()) };
    public static CardAnswer Reply(string words) => new() { Kind = CardAnswerKind.Reply, Words = words.Trim() };
    /// <summary>His words in the box, with the box's files.</summary>
    public static readonly CardAnswer Typed = new() { Kind = CardAnswerKind.Words };
    /// <summary>The last press of a card with steps: an option of its last question, after his presses of the others.</summary>
    public static CardAnswer Questions(IEnumerable<int> pressed) => new() { Kind = CardAnswerKind.Questions, Pressed = ValueList.Of(pressed) };
    /// <summary>The card goes aside until <paramref name="until"/> (owner feature `need_later`).</summary>
    public static CardAnswer Later(double until) => new() { Kind = CardAnswerKind.Later, Until = until };
}

/// <summary>**His answer on a card, which waits 5 seconds with Undo before it goes** (<see cref="OwnerStore.Hold"/>):
/// the request, the hub and the generation of the press, the answer, and what the card shows meanwhile
/// (<see cref="Shown"/>: the answer as one on its way shows, never saved and never sent). <see cref="Leaving"/>: its wait
/// ended and its press runs now, so the card stays folded, with no Undo, until the press went or was dropped.</summary>
public sealed record HeldAnswer(long Need, Uri Hub, string Database, CardAnswer Answer, PendingRequest Shown, long Number)
{
    public bool Leaving { get; init; }
    internal long DraftScrub { get; init; }
    /// <summary>**Where he gave it** (the Mac's AnswerHolds.Place, F12 and the owner's words of 26 November 2026): the page
    /// of the window, Needs you or an agent's chat, or null for a card on no page. Its one Undo stands there: under the
    /// request at hand on Needs you, at the end of the folded card's line in that chat; on every other page the pane's
    /// badge has it (<see cref="AnswerBadgeModel"/>).</summary>
    public Page? Place { get; init; }
}

/// <summary>What his last Undo of a card gave back (<see cref="OwnerStore.Undo"/>): its number, which no other Undo has,
/// and the options that he had ticked. The card's box loads its words again, and ticks them again, once for each
/// number.</summary>
public sealed record UndoneAnswer(long Number, ValueList<int> Ticks);

/// <summary>**What a card's answer box and its ticks take at a draw** (the view's AnswerParts.Show; as
/// <see cref="ClarifyField"/> for the field of Needs clarification): the store's draft and the ticks that an Undo gave
/// back go in when the view shows another card (a chat row that the list uses again, the next request at hand), and when
/// an Undo, or an answer that did not go, gave them back (<see cref="AnswerBoxModel.Given"/>); never at another draw,
/// which can come from a state older than his last key. **The ticks go to whichever view shows the card next, once**
/// (the Mac's restoredTicks(of:)): that view tells the store that it took them (<see cref="OwnerStore.TicksShown"/>).
/// An Undo that gives back no ticks (his typed words) leaves the ticks that the view shows.</summary>
public sealed class AnswerBoxLoad
{
    private long? need;
    private long given;
    /// <summary>The question of a card with steps that the box showed (-1 for a card with none): a press that goes on
    /// took his words out of the store's draft, and another question loads the draft again, as another card does.</summary>
    private int question = -1;

    /// <summary>A draw of card <paramref name="id"/>: the words to put in its box (null: leave it as it is), and the ticks
    /// to show in place of the view's (null: keep them).</summary>
    public (string? Load, IReadOnlyList<int>? Ticks) Show(long id, OptionsModel options, AnswerBoxModel box)
    {
        if (need != id || question != options.Question)
        {
            need = id;
            question = options.Question;
            given = box.Given;
            return (box.Draft, options.Ticked);
        }
        if (box.Given == given) return (null, null);
        given = box.Given;
        return (box.Draft, options.Ticked.Count > 0 ? options.Ticked : null);
    }
}

public sealed partial class OwnerStore
{
    /// <summary>How long his answer waits on its card with Undo: 5 seconds (the owner's "Yes, 5 seconds (Recommended)",
    /// 21 November 2026).</summary>
    public static readonly TimeSpan AnswerWait = TimeSpan.FromSeconds(5);

    /// <summary>The wait of each answer that waits, by request: its hold's number and its cancel. Under
    /// <see cref="gate"/>, with the card's press and quick reply that wait (<see cref="pressWaits"/>,
    /// <see cref="replyWaits"/>).</summary>
    private readonly Dictionary<long, (long Number, CancellationTokenSource Cancel)> answerWaits = new();
    private long draftScrubs; // under gate, increased when a 422 clears the drafts
    private long holdNumbers;
    private long undoNumbers;

    /// <summary>**His answer waits 5 seconds on its card, with Undo, before it goes** (the owner, 21 November 2026:
    /// "Sometimes I can make a mistake replying to a card... we need a way to be able to UNDO very easily", and his "Yes,
    /// 5 seconds (Recommended)": "Nothing goes to the hub until the 5 seconds end. A click on Undo opens the card again as
    /// it was."; the Mac's AnswerHolds). Each answer that a card sends waits here, whole, in the store's state
    /// (<see cref="StoreState.HeldAnswers"/>), so every page reads the same hold, and its card completes at once (F12):
    /// nothing of it reaches the outbox or the hub meanwhile, and the hub has no part in it. Then it goes on the
    /// path that it took before: <see cref="Press"/>, <see cref="TickAsync"/>, <see cref="Reply"/>, or his typed words
    /// with the box's files (<see cref="AnswerAsync"/>'s path, with the words that he sent). A newer answer of the same
    /// request takes the place of one that waits, also of a press or a quick reply that waits for the store.
    ///
    /// Not held, as before: the card of a key or a login (a held secret would stay in memory), a card whose own request
    /// waits unsent (its press is dropped), and a quick reply while a file of its box still goes up (its words stand in
    /// the box for Enter or Send). A message under a card (Needs clarification) is no answer.
    ///
    /// **One held answer for the whole app** (the Mac's F12, Founderizer 0.1.482: AnswerHolds.hold; the owner, 22 November
    /// 2026: "complete it immediately ... and include a button link to undo"): his answer on any card sends the answer that
    /// waits on another card at once (<see cref="SendOthers"/>), so Undo is for his last answer only, and the app's end
    /// has at most one answer to send. <paramref name="place"/>: the page where he gave it (<see cref="HeldAnswer.Place"/>),
    /// which decides where its one Undo stands; the hold keeps its 5 seconds when he opens another page.
    ///
    /// **His typed words stay in the store's draft, and in its file, while they wait** (<see cref="SetAnswerDraft"/>): the
    /// box that empties at his Send is the view's change, so a crash, a kill or the app's end in the 5 seconds loses
    /// nothing, except words with a key that he kept, which the drafts' file never holds, by design
    /// (<see cref="KeepDrafts"/>); the outbox's receipt takes them out of the draft, as before (Finish). One more
    /// exception: his words at a later question of a card with steps, which the drafts' file no longer keeps, because its
    /// presses are in memory only: a crash or a kill in the 5 seconds loses them, and the app's normal end still sends
    /// them (<see cref="ReleaseHeld"/>).</summary>
    /// <returns>The words that the card's box shows now, where the store put them into its draft at once: a quick reply
    /// that waits for nothing (a card whose own request waits unsent, a file of its box that goes up), whose
    /// words stand in the box as before. Null where the box keeps what it shows.</returns>
    public string? Hold(long need, CardAnswer answer, Page? place = null)
    {
        StoreState s;
        long scrub;
        lock (gate) { scrub = draftScrubs; s = state; }
        if (s.Hub is not { } hub || s.Fleet is not { } fleet || fleet.Needs.FirstOrDefault(n => n.Id == need && n.IsOpen) is not { } item)
            return null;
        // an answer of his that leaves now holds the card; a Later on its way does not (the Mac's pendingNeedIDs leaves the
        // Laters out): his answer takes its place, and goes after it in the card's line of the outbox
        if (s.AnswerHeldOn(need) is { Leaving: true }) return null;
        // **a key request takes no answer by its route** (PC piece U5d; the hub's SECRET_NO_WORDS): its secure form answers
        // it, so nothing of it waits and nothing goes, also before the store's last wall (OwnerStore.Request)
        if (item.AsksForSecret) return null;
        // an option that has no action on this PC (OwnerNeed.NoAction) is no answer of this app: nothing waits, and the
        // card stays open
        if (answer.Kind == CardAnswerKind.Option && item.NoAction(answer.Choice) ||
            answer.Kind == CardAnswerKind.Ticks && answer.Ticks.Any(c => item.NoAction(c)))
            return null;
        // on a card with steps an option's press is the first question's (No) only while it is at hand: an index of a
        // later question's option is no No (the readers' round 1; PressQuestion names its question)
        if (answer.Kind == CardAnswerKind.Option && CardQuestions.Drawn(s, item).Count > 0 && s.PressedOn(need).Count > 0)
            return null;
        if (answer.Kind == CardAnswerKind.Words) answer = answer with { Words = s.AnswerDrafts.GetValueOrDefault(need, "").Trim() };
        // typed words that look like a key wait for his choice in the box, and do not fold the card (KeyHold)
        if (answer.Kind == CardAnswerKind.Words && s.HoldsKey(KeyHold.Answer(need), answer.Words)) return null;
        if (answer.Kind == CardAnswerKind.Words && CardQuestions.Drawn(s, item) is { Count: > 0 } questions)
        {
            // **On a card with steps, typed words that are an option of the question at hand go as its press**
            // (steps-build-design.md, section 2: his own apps never show the hub's refusal of them), and leave the box;
            // other words go at the question at hand, after his presses before it
            var at = s.PressedOn(need).Count;
            if (CardQuestions.Typed(questions, at, answer.Words) is { } typed)
            {
                WriteDraft(need, "");
                PressQuestion(need, at, typed, place);
                return null;
            }
            answer = answer with { Pressed = s.PressedOn(need) };
        }
        // a press behind this card's own request that waits unsent is dropped at once, as before (Press)
        if (s.WaitsUnsent(need) || answer.Kind == CardAnswerKind.Reply && s.FilesWait("need:" + need))
        {
            // an answer that goes at once is his next answer too (the Mac's 1bf823237); a press that is dropped is none,
            // and neither is a reply whose words wait in the box for its files
            if (!s.WaitsUnsent(need) && !(answer.Kind == CardAnswerKind.Reply && s.FilesWait("need:" + need))) SendOthers(need);
            _ = Go(need, answer, hub, fleet.Db, scrub);
            return answer.Kind == CardAnswerKind.Reply ? answer.Words : null;
        }
        if (Shown(s, hub, fleet.Db, item, answer) is not { } shown) return null;
        Keep(need, answer, hub, fleet.Db, shown, place, scrub);
        return null;
    }

    /// <summary>**He sets a card aside for later, and it waits 5 seconds with Undo as an answer does** (owner feature
    /// `need_later`; the Mac's AnswerHolds.holdLater): the card leaves the lane at once into the row "N later" with its
    /// time, and the badge under the next request says "Back at 18:00" with Undo (<see cref="NeedLater.BackLabel"/>,
    /// <see cref="StoreState.LaterOnTheirWay"/>). Undo brings it back and sends nothing; after the 5 seconds the time goes
    /// to the hub through the outbox (<see cref="LaterAsync"/>). It is one held answer of the app as an answer is: an answer
    /// on another card sends it at once, and his answer on this card takes its place. Only on a hub that names the
    /// feature, for an open card with no answer of his on its way and no request of it that waits unsent, and for a time
    /// after the hub's clock. True where the card left the lane.</summary>
    public bool HoldLater(long need, double until, Page? place = null, ScreenContext? context = null)
    {
        StoreState s;
        long scrub;
        lock (gate) { scrub = draftScrubs; s = state; }
        var now = s.HubNow(clock.Now);
        if (s.Hub is not { } hub || s.Fleet is not { } fleet || !s.Offers(NeedLater.Feature) || until <= now ||
            !fleet.Needs.Any(n => n.Id == need && n.IsOpen) || s.AnswerHeldOn(need) is { Leaving: true } ||
            s.AnswersOnTheirWay().Contains(need) || s.WaitsUnsent(need))
            return false;
        // the badge's words, and the request line's if the hub does not take it (NeedLater.RequestName)
        var words = NeedLater.BackLabel(until, now, context ?? ScreenContext.Local);
        var shown = PendingRequest.New(hub, fleet.Db, settings.ClientLabel, words, needId: need);
        Keep(need, CardAnswer.Later(until) with { Words = words }, hub, fleet.Db, shown, place, scrub);
        return true;
    }

    /// <summary>The answer waits on its card from now (<see cref="Hold"/>, <see cref="HoldLater"/>): the answer that
    /// waits on another card goes at once, a press or a reply of this card that waits for the store goes nowhere, and the
    /// 5 seconds start.</summary>
    private void Keep(long need, CardAnswer answer, Uri hub, string database, PendingRequest shown, Page? place, long scrub)
    {
        SendOthers(need);
        var number = Interlocked.Increment(ref holdNumbers);
        var held = new HeldAnswer(need, hub, database, answer, shown, number) { Place = place, DraftScrub = scrub };
        var wait = new CancellationTokenSource();
        var token = wait.Token;
        var inserted = false;
        CancellationTokenSource? press = null, before = null;
        // **The hold takes the card's place in one step** (under gate): the press and the quick reply that waited for the
        // store go, and the hold before it, so no press of the card that comes meanwhile waits beside the hold. Their
        // cancels end after the step.
        Update(x =>
        {
            if (pressWaits.Remove(need, out var pressed)) press = pressed.Cancel;
            replyWaits.Remove(need);
            if (answer.Kind == CardAnswerKind.Words && draftScrubs != scrub) return x;
            if (answerWaits.Remove(need, out var replaced)) before = replaced.Cancel;
            answerWaits[need] = (number, wait);
            inserted = true;
            return x with { HeldAnswers = x.HeldAnswers.SetItem(need, held), WaitingPresses = x.WaitingPresses.Remove(need) };
        });
        Stop(press);
        Stop(before);
        if (inserted) _ = WaitAsync(need, number, wait, token);
        else wait.Dispose();
    }

    /// <summary>**His answer on one card sends the answer that waits on any other card now** (the Mac's AnswerHolds.hold:
    /// one held answer for the whole app): each goes on its path at once, as at the end of its wait.</summary>
    private void SendOthers(long need)
    {
        foreach (var (other, held) in State.HeldAnswers)
            if (other != need && !held.Leaving) Release(other, held.Number);
    }

    /// <summary>**Undo of the one answer that waits on a page** (the pane's badge, and Ctrl+Z outside a text box; the Mac's
    /// AnswerBadge.undo and Edit › Undo): the answer goes nowhere, as at <see cref="Undo"/>, and the page where he gave it
    /// comes back, with the card (the window opens it). Null where none waits.</summary>
    public HeldAnswer? UndoOnAPage()
    {
        if (State.HeldOnAPage() is not { } held) return null;
        return Undo(held.Need) ? held : null;
    }

    /// <summary>A view showed the ticks that Undo <paramref name="number"/> gave back to card <paramref name="need"/>
    /// (<see cref="AnswerBoxLoad"/>): no other view ticks them again (the Mac's restoredTicks(of:), once).</summary>
    public void TicksShown(long need, long number) =>
        Update(x => x.Undone.TryGetValue(need, out var undone) && undone.Number == number && undone.Ticks.Count > 0
            ? x with { Undone = x.Undone.SetItem(need, undone with { Ticks = ValueList<int>.Empty }) } : x);

    /// <summary>**Undo**: the answer that waits on this request goes nowhere, and the card opens as it was: his typed
    /// words back in the box (the draft kept them while the box was empty), the options that he had ticked
    /// (<see cref="StoreState.Undone"/>), and his files, which stayed in the box. True when an answer waited; after its
    /// wait ended, Undo does nothing.</summary>
    public bool Undo(long need)
    {
        HeldAnswer? taken = null;
        var number = Interlocked.Increment(ref undoNumbers);
        Update(x =>
        {
            if (x.HeldOn(need) is not { Leaving: false } held ||
                held.Answer.Kind == CardAnswerKind.Words && held.DraftScrub != draftScrubs) return x;
            taken = held;
            var words = held.Answer.Kind == CardAnswerKind.Words ? held.Answer.Words : "";
            var givesBack = words.Length > 0 && x.AnswerDrafts.GetValueOrDefault(need, "").Length == 0;
            return x with
            {
                HeldAnswers = x.HeldAnswers.Remove(need),
                AnswerDrafts = givesBack ? x.AnswerDrafts.SetItem(need, words) : x.AnswerDrafts,
                // words with a key that come back stay out of the drafts' file, as typed ones do (StoreState.KeyDrafts):
                // a refusal of registered login text can have emptied the box, and its mark, while they waited
                KeyDrafts = givesBack && KeyInText.Contains(words) ? x.KeyDrafts.Add(KeyHold.Answer(need)) : x.KeyDrafts,
                // a card set aside gives nothing back to its box
                Undone = held.Answer.Kind == CardAnswerKind.Later ? x.Undone : x.Undone.SetItem(need, new UndoneAnswer(number, held.Answer.Ticks)),
            };
        });
        if (taken is null) return false;
        CancellationTokenSource? cancel = null;
        lock (gate)
        {
            if (answerWaits.TryGetValue(need, out var wait) && wait.Number == taken.Number)
            {
                answerWaits.Remove(need);
                cancel = wait.Cancel;
            }
        }
        Stop(cancel);
        if (taken.Answer.Kind == CardAnswerKind.Words) KeepDrafts();
        return true;
    }

    /// <summary>What the card shows while the answer waits, as an answer on its way shows; null for an answer that the
    /// card cannot send (an option that is not there, ticks of options that do not combine, no words and no file, more
    /// than the limit).</summary>
    private PendingRequest? Shown(StoreState s, Uri hub, string database, OwnerNeed item, CardAnswer answer)
    {
        var questions = CardQuestions.Drawn(s, item);
        switch (answer.Kind)
        {
            case CardAnswerKind.Option when answer.Choice >= 0 && answer.Choice < item.Choices.Count:
                // on a card with steps only an option of the first question that ends it, with the hub's line
                if (questions.Count > 0 && !CardQuestions.Ends(questions, answer.Choice)) return null;
                return PendingRequest.New(hub, database, settings.ClientLabel,
                                          questions.Count > 0 ? CardQuestions.Lines(questions, [answer.Choice]) : item.Choices[answer.Choice],
                                          needId: item.Id, choice: answer.Choice);
            case CardAnswerKind.Questions when Whole(questions, answer.Pressed):
                return PendingRequest.New(hub, database, settings.ClientLabel, CardQuestions.Lines(questions, answer.Pressed),
                                          needId: item.Id, steps: answer.Pressed.Select(i => (long)i));
            case CardAnswerKind.Words when answer.Pressed.Count > 0:
                // his words at a later question go with his presses before it, and only with words: files go with words
                if (questions.Count == 0 || answer.Pressed.Count >= questions.Count || answer.Words.Length == 0 ||
                    new StringInfo(answer.Words).LengthInTextElements > StoreState.TextLimit)
                    return null;
                return PendingRequest.New(hub, database, settings.ClientLabel, answer.Words, needId: item.Id,
                                          steps: answer.Pressed.Select(i => (long)i), stepsWithWords: true);
            case CardAnswerKind.Ticks when item.Combines && answer.Ticks.Count > 0 && answer.Ticks.All(c => c >= 0 && c < item.Choices.Count):
                // The Mac's words of ticked options (FleetStore.answer(choices:)), as TickAsync writes them.
                return PendingRequest.New(hub, database, settings.ClientLabel, string.Join("; ", answer.Ticks.Select(c => item.Choices[c])),
                                          needId: item.Id, choices: answer.Ticks.Select(c => (long)c));
            case CardAnswerKind.Reply when answer.Words.Length > 0 && questions.Count == 0:
            // (on a card with steps files go only with words, as the Mac's rule: steps-build-design.md, section 5)
            case CardAnswerKind.Words when (answer.Words.Length > 0 || questions.Count == 0 && s.ReadyFiles("need:" + item.Id).Count > 0) &&
                                           new StringInfo(answer.Words).LengthInTextElements <= StoreState.TextLimit:
                return PendingRequest.New(hub, database, settings.ClientLabel, answer.Words, needId: item.Id);
            default:
                return null;
        }
    }

    /// <summary>A whole press of a card with steps: an index of each question's options, for each question, and a first
    /// that goes on (the press of an option that ends the card is the item's `choice`).</summary>
    private static bool Whole(IReadOnlyList<CardQuestion> questions, IReadOnlyList<int> pressed) =>
        questions.Count > 0 && pressed.Count == questions.Count && !CardQuestions.Ends(questions, pressed[0]) &&
        pressed.Select((index, k) => index >= 0 && index < questions[k].Options.Count).All(ok => ok);

    private async Task WaitAsync(long need, long number, CancellationTokenSource source, CancellationToken cancel)
    {
        try
        {
            try
            {
                await clock.Delay(AnswerWait, cancel);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            Release(need, number);
        }
        finally
        {
            // its entry goes with it, if Undo, Release or a newer hold has not taken it; then no one cancels it after
            lock (gate)
                if (answerWaits.TryGetValue(need, out var wait) && wait.Cancel == source) answerWaits.Remove(need);
            source.Dispose();
        }
    }

    /// <summary>**The answer that waits on this request goes now**, once: at the end of its wait (<paramref name="number"/>,
    /// its hold's), or at the app's end (null). It is taken in one step with the check that it still waits, so the wait,
    /// the app's end and Undo never send it twice and never send one that he took back. It goes only to the hub and
    /// generation of the press; it stays on the card as on its way (<see cref="HeldAnswer.Leaving"/>) until its press
    /// went or was dropped, so the card does not open for a moment before the outbox has it.</summary>
    private void Release(long need, long? number)
    {
        HeldAnswer? taken = null;
        Update(x =>
        {
            if (!x.HeldAnswers.TryGetValue(need, out var held) || held.Leaving || number is { } n && held.Number != n) return x;
            taken = held;
            return x with { HeldAnswers = x.HeldAnswers.SetItem(need, held with { Leaving = true }) };
        });
        if (taken is null) return;
        // its wait ends with it (at the app's end the 5 seconds still ran)
        CancellationTokenSource? cancel = null;
        lock (gate)
        {
            if (answerWaits.TryGetValue(need, out var wait) && wait.Number == taken.Number)
            {
                answerWaits.Remove(need);
                cancel = wait.Cancel;
            }
        }
        Stop(cancel);
        var s = State;
        var going = s.Hub == taken.Hub && s.Fleet?.Db == taken.Database
            ? Go(need, taken.Answer, taken.Hub, taken.Database, taken.DraftScrub) : Task.CompletedTask;
        _ = LeftAsync(taken, going);
    }

    /// <summary>The press of a held answer ended: the hold goes. **An answer that did not go opens its card as it was**
    /// (the reviewer's round 1): where the request is still open on the hub and generation of the press, with no
    /// request of it on its way or taken, its card gets back its ticks and the box its words, as at an Undo (his typed
    /// words stayed in the draft; a quick reply's words are there now), so the box never shows other words than the
    /// draft that a Send would send.</summary>
    private async Task LeftAsync(HeldAnswer held, Task going)
    {
        try
        {
            await going;
        }
        finally
        {
            var number = Interlocked.Increment(ref undoNumbers);
            Update(x =>
            {
                if (!x.HeldAnswers.TryGetValue(held.Need, out var now) || now.Number != held.Number) return x;
                x = x with { HeldAnswers = x.HeldAnswers.Remove(held.Need) };
                var stays = !disposed && held.Answer.Kind is not (CardAnswerKind.Option or CardAnswerKind.Questions or CardAnswerKind.Later) && x.Hub == held.Hub &&
                            x.Fleet is { } fleet && fleet.Db == held.Database && fleet.Needs.Any(n => n.Id == held.Need && n.IsOpen) &&
                            !x.HasPendingAnswer(held.Need) && !x.AnswersTaken.ContainsKey(held.Need);
                return stays ? x with { Undone = x.Undone.SetItem(held.Need, new UndoneAnswer(number, held.Answer.Ticks)) } : x;
            });
        }
    }

    /// <summary>**At the app's end every answer that waits goes at once** (the Mac's releaseAll at a quit): each takes its
    /// path now, in this call, so one that the store can write now is in the outbox before the store ends, and the next
    /// start has it there. One that cannot go in this run (another write on its way, or a reading that is not current)
    /// goes nowhere, and its request stays open on the hub, as a press that waits for the store does at the app's end.
    /// So does one whose file must go up again first (of another hub or database, or older than
    /// <see cref="StoreState.UploadStaysFor"/>: OwnerStore's FreshFilesAsync): it waits for that upload, the store ends
    /// meanwhile, and the answer does not reach the outbox; its words stay in its draft.</summary>
    private void ReleaseHeld() => ReleaseEach(State.HeldAnswers.Keys.ToList(), need =>
    {
        if (ReleaseFault?.Invoke(need) is { } fault) throw fault;
        Release(need, null);
    });

    /// <summary>A test's fault in the synchronous path of one held answer at the store's end (the dispose's tests);
    /// null in the app.</summary>
    internal Func<long, Exception?>? ReleaseFault { get; set; }

    /// <summary>Each answer goes, also when one before it throws; then the first throw goes on (all of them, when more
    /// than one threw), and the dispose keeps it for the end of its synchronous part (<see cref="DisposeAsync"/>).</summary>
    internal static void ReleaseEach(IReadOnlyList<long> needs, Action<long> release)
    {
        List<Exception>? faults = null;
        foreach (var need in needs)
        {
            try
            {
                release(need);
            }
            catch (Exception e)
            {
                (faults ??= []).Add(e);
            }
        }
        if (faults is null) return;
        if (faults.Count == 1) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(faults[0]).Throw();
        throw new AggregateException(faults);
    }

    /// <summary>The press of an answer, on the path that it took before the hold; the ticks and his typed words wait for
    /// the store as an option's press and a quick reply do (<see cref="WritableAsync"/>). **His typed words carry the
    /// count of the refusals of login text at his press** (<paramref name="scrub"/>, R23's readers of round 4): a refusal
    /// that came while they waited for a slot, after their hold ended, ends their wait, and the locked enqueue never
    /// saves them (OwnerStore.Enqueue).</summary>
    private Task Go(long need, CardAnswer answer, Uri hub, string database, long scrub) => answer.Kind switch
    {
        CardAnswerKind.Option => PressAsync(need, answer.Choice),
        CardAnswerKind.Ticks => WritableAsync(need, hub, database, () => TickAsync(need, answer.Ticks)),
        CardAnswerKind.Reply => ReplyGoes(need, answer.Words),
        CardAnswerKind.Questions => WritableAsync(need, hub, database, () => SendQuestionsAsync(need, answer.Pressed)),
        CardAnswerKind.Later => WritableAsync(need, hub, database, () => LaterAsync(need, answer.Until, answer.Words)),
        _ => WritableAsync(need, hub, database, () => Answer(need, answer.Words, still: null, pressed: answer.Pressed, scrub: scrub),
                           scrub),
    };

    /// <summary>**The card goes aside on the hub** once its 5 seconds ended (POST /ui/needs/&lt;id&gt;/later, owner API
    /// 1.431; the Mac's FleetStore.setNeedLater): through the outbox, as an owner command (<see cref="OwnerCommand.Later"/>),
    /// to the hub and generation of the press while the card is open there, once the store can write
    /// (<see cref="WritableAsync"/>). The outbox saves it before it goes, so the app's end does not lose it, and a Try
    /// again sends the same request; a refusal or a send with no receipt stands in the request line with the badge's
    /// words (<paramref name="words"/>) and the card's title, as each write of his that did not go (the brief's B6). The
    /// reading after the receipt has the card's `later_until`.</summary>
    private async Task<string?> LaterAsync(long need, double until, string words)
    {
        var failure = await WriteAsync(words, command: OwnerCommand.Later(need, until), feature: NeedLater.Feature);
        // one that the outbox keeps (refused, or with no receipt) stands in the request line, and is no reason to write it
        // again: the hold ends, and the card shows as that request says
        return failure is not null && State.OutboxRequests.Any(r => r.LaterNeed == need) ? null : failure;
    }

    /// <summary>**Held ticks and typed words wait until the store can write, as an option's press does** (PressAsync; the
    /// reviewer's round 1, as the Mac's round 1, FleetStore.writable): when their wait ends the store can be unable to
    /// write for a cause that WriteAsync takes as lasting (a request that waits in the outbox, a reading that is not
    /// current), and then they went nowhere. They go once it can write, only to the hub and generation of the press,
    /// while the request is open, the outbox can be used and the card's own request does not wait unsent; no clock ends
    /// the wait. A write that another write took the turn from in the meantime tries again: one that the outbox saved is
    /// the card's own request then, and ends the wait. **Only words while the store cannot write to the card's scope try
    /// again** (a reading that is not current while the window is in the back; a request of this card that waits in the
    /// outbox, where the next pass ends at WaitsUnsent): the next pass decides. Words of the write's own cause, while the
    /// store can still write to the scope (a file of its box that did not go up, a refusal before the outbox), end the
    /// wait, so the card opens again with his words (LeftAsync), as the Mac's held go() ends when its send gives nil while
    /// a file waits; a write again every 250 ms kept the card on its way with no end and no line.
    /// **They wait for the card's own scope only** (R23's first reader of round 5): while every send slot is taken their
    /// request waits in line for one in the outbox, which a wait for a free slot never did while four scopes stayed
    /// busy.</summary>
    private async Task WritableAsync(long need, Uri hub, string database, Func<Task<string?>> write, long? scrub = null)
    {
        var scope = OutboxScope.Need(need);
        while (!disposed)
        {
            if (scrub is { } epoch)
                lock (gate)
                    if (draftScrubs != epoch) return;
            var s = State;
            if (s.Hub != hub || s.Fleet?.Db != database || s.StorageError is not null || s.WaitsUnsent(need) ||
                s.Fleet?.Needs.Any(n => n.Id == need && n.IsOpen) != true)
                return;
            if (s.CanWrite(scope, clock.Now))
            {
                if (await write() is null) return;
                // words while the store cannot write to the card's scope try again; the next pass decides
                if (State.CanWrite(scope, clock.Now)) return;
            }
            // the store's end ends the wait: the answer goes nowhere, and its request stays open on the hub
            try { await clock.Delay(TimeSpan.FromMilliseconds(250), ending); }
            catch (OperationCanceledException) { return; }
        }
    }
}
