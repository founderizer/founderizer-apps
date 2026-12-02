using System;
using System.Collections.Generic;
using System.Linq;

namespace Founderizer.Core;

/// <summary>**A request's card that folds in a thread keeps its top edge where it stands** (FleetCore's FoldFloor, the
/// iPhone's rule; the Mac's FoldRoom; the owner, 1 December 2026, of his press of Done on a card in his chat: "the UI
/// did not respond at all ... ALL cards need to be super responsive and smooth").
///
/// His press folds the card at once. A thread that stands at its end cannot stand past it, so the height that the card
/// gave up pulled every row over it down by that height in the same layout, and an older card stood under his pointer,
/// where his next click went. **So the thread keeps its height as a least height** (<see cref="Least"/>), set before
/// the layout that folds the card: nothing over the card moves, and the rows under it come up into a room at the
/// thread's end.
///
/// **Only for a card whose top stands in the view**: a card whose top stands over the view (he pressed an option at the
/// foot of a long card) folds as before, toward the rows under it, so that the folded card comes into the view. The
/// room goes when the rows fill it (<see cref="LaidOut"/>), when it stands wholly under the view (<see
/// cref="Scrolled"/>), and at the thread's next move to its newest row (<see cref="Moved"/>, <see cref="AnswersEnd"/>),
/// in a motion (<see cref="Closing"/>) that a new fold stops where it stands (<see cref="Hold"/>). **A card that stays
/// open and gets smaller keeps its top in the same way** (<see cref="Shrinks"/>).</summary>
public sealed class FoldFloor
{
    /// <summary>The cards that stood open at the last look; null before the first look of this view.</summary>
    private HashSet<long>? open;

    /// <summary>The thread's least height now, 0 for none.</summary>
    public double Least { get; private set; }

    /// <summary>One more for each look that found a card folding with its top in the view, also one that left
    /// <see cref="Least"/> as it was: a close of the room that such a fold meets stops where it stands.</summary>
    public int Folds { get; private set; }

    /// <summary>A look at the thread's cards before the layout that draws them: <paramref name="nowOpen"/> stand open,
    /// <paramref name="folded"/> stand folded. <paramref name="natural"/> is the thread's own height in its last
    /// layout, with no least height. A card that stood open at the last look and stands folded now folds in this
    /// layout: when each such card's top stands in the view (<paramref name="topInView"/>), the thread keeps the height
    /// that it had; when one stands out of the view, the room goes and the cards fold as before. A card that comes
    /// folded folds nothing. True when <see cref="Least"/> changed.</summary>
    public bool Look(IEnumerable<long> nowOpen, IEnumerable<long> folded, double natural, Func<long, bool> topInView)
    {
        var before = open;
        open = new HashSet<long>(nowOpen);
        if (before is null) return false;
        var foldsNow = folded.Where(before.Contains).ToList();
        if (foldsNow.Count == 0) return false;
        if (!foldsNow.All(topInView)) return Clear();
        Folds++;
        return Hold(natural);
    }

    /// <summary>The thread keeps at least <paramref name="shown"/>: the height that it shows while a close of its room
    /// runs, when a card folds then. True when <see cref="Least"/> changed.</summary>
    public bool Hold(double shown)
    {
        var kept = Math.Max(Least, shown);
        if (kept == Least) return false;
        Least = kept;
        return true;
    }

    /// <summary>**A request's card that stays open gets smaller** (the owner's "ALL cards need to be super responsive and
    /// smooth", 1 December 2026; FleetCore's FoldFloor.shrinks, the iPhone's rule): Show less, the field of Needs
    /// clarification back to its link, a line under the box that goes, a line that he deletes in the box. The thread at
    /// its end cannot stand past it, so every row over the card moved down by the height that it gave up, in the layout
    /// of his click. The thread sees it in the rows' measure that draws it (the request row's own measure): when the
    /// card's top stands in the view, the thread keeps <paramref name="shown"/>, the height that it showed, as for a
    /// fold, and the rows under the card come up into the room; when it stands out of the view (Show less at the foot
    /// of a long card), the room goes, and the card gets smaller as before, toward the rows under it, so its foot stays
    /// under his pointer. True when <see cref="Least"/> changed.</summary>
    public bool Shrinks(bool topInView, double shown) => topInView ? Hold(shown) : Clear();

    /// <summary>The thread's own height in its last layout: rows that fill the room leave none (half a point less is
    /// full). True when <see cref="Least"/> changed.</summary>
    public bool LaidOut(double natural) => Least > 0 && natural >= Least - 0.5 && Clear();

    /// <summary>The empty room under the thread's last row now.</summary>
    public double Room(double natural) => Least > 0 ? Math.Max(0, Least - natural) : 0;

    /// <summary>The view stands with <paramref name="under"/> points of the thread under it: a room that stands wholly
    /// under the view goes at once, and nothing that shows moves. True when <see cref="Least"/> changed.</summary>
    public bool Scrolled(double under, double natural) =>
        Room(natural) is var room && room > 0 && under >= room - 0.5 && Clear();

    /// <summary>**The thread moves to its newest row by itself** (a row came at its end while it follows): true when
    /// the room closes now. **Not while an answer of his in the thread waits its 5 seconds with Undo** (the Mac's rule
    /// of 1 December 2026): his answer on another card sends the one that waits before it, whose row comes at the end,
    /// and the close moved the card that he had just pressed from under his pointer. The end of that wait closes it
    /// (<see cref="AnswersEnd"/>).</summary>
    public bool Moved(bool answerWaits) => Least > 0 && !answerWaits;

    /// <summary>**The last answer of the thread that waited with Undo leaves the wait**: when it went out (<paramref
    /// name="went"/>), that is the thread's move to its end, and the room closes; when Undo took it back, its card
    /// opens again into the room, which its rows fill (<see cref="LaidOut"/>), and nothing closes. True when the room
    /// closes now.</summary>
    public bool AnswersEnd(bool went) => went && Least > 0;

    /// <summary>The thread's move to its end in a motion: the least height goes to the rows' own height,
    /// <paramref name="natural"/>, in that motion, and then to none (<see cref="Clear"/>). True when there is a room to
    /// close; with none, the least height goes now.</summary>
    public bool Closing(double natural)
    {
        if (Room(natural) <= 0)
        {
            Clear();
            return false;
        }
        Least = natural;
        return true;
    }

    /// <summary>The room goes. True when <see cref="Least"/> changed.</summary>
    public bool Clear()
    {
        if (Least == 0) return false;
        Least = 0;
        return true;
    }

    /// <summary>A new view of the thread (it opened again): no room, and its cards' next look primes.</summary>
    public void Reset()
    {
        Clear();
        open = null;
    }
}

/// <summary>**Each card's own height in the thread's measures** (<see cref="FoldFloor.Shrinks"/>; FleetCore's
/// CardHeights): a card that measures smaller than in its last measure at the same width got smaller in this one, in
/// the measure that draws it, so the thread keeps its height in that layout. Half a point less is the same height.
/// **One record for each card**: a new width (the window, a snap, a monitor) starts the card again, so a height at
/// another width never counts against it; a record kept for each width compared, after the width came back, with a
/// height from before a change seen at the other width, and held a room of every row's reflow. **Not in a card's first
/// moment** (<see cref="Settles"/>): a card that came into the view settles its own measures in its first layouts, and
/// a room kept for that stood at the thread's end under a card that had just come.</summary>
public sealed class CardHeights
{
    /// <summary>A card's first measures settle in this time from its first measure here, or its first at a new width: in
    /// seconds.</summary>
    public const double Settles = 0.25;

    private readonly Dictionary<long, (double Width, double Height, double Since)> cards = new();

    /// <summary>The card <paramref name="id"/> measured <paramref name="height"/> at <paramref name="width"/> in the
    /// measure that runs now, at <paramref name="now"/> (seconds of a steady clock). True when it got smaller than in
    /// its last measure at that width, and its first moment at that width has passed. A new width starts the card
    /// again.</summary>
    public bool Measured(long id, double width, double height, double now)
    {
        if (!cards.TryGetValue(id, out var last) || Math.Abs(last.Width - width) >= 0.5)
        {
            cards[id] = (width, height, now);
            return false;
        }
        cards[id] = (width, height, last.Since);
        return height < last.Height - 0.5 && now - last.Since >= Settles;
    }

    /// <summary>The card <paramref name="id"/> starts again: its view left the thread's views, or holds another card.</summary>
    public void Forget(long id) => cards.Remove(id);
}

/// <summary>**A card that a press makes taller keeps the thread's top** (the owner, 1 December 2026: "ALL cards need to be
/// super responsive and smooth"; FleetCore's TopKeep, the Mac's chat, which keeps its top on a size change). A thread
/// that follows its end goes there after a layout that leaves it short of it, and after each model, so Show all or the
/// field of Needs clarification opened at its end moved the card and every row over it up by all that it opened, under
/// his pointer. **From the press on, the thread keeps its top** (<see cref="Keeps"/>): the card grows toward the
/// composer, and nothing over it moves. **The thread's following stays as it was for the rest**: a smaller room for its
/// rows (the composer grew, the window) and a model that moves it to its newest row bring it to its end, and end the
/// keep; so do his own scroll, "Latest", the thread's opening and a view that comes to its true end.</summary>
public sealed class TopKeep
{
    /// <summary>The thread keeps its top now: no layout or model that only changed the rows' heights takes it to its
    /// end.</summary>
    public bool Keeps { get; private set; }

    /// <summary>A press inside a card makes it taller now: Show all, the field of Needs clarification.</summary>
    public void Grows() => Keeps = true;

    /// <summary>The thread would go to its end now, while it follows it: <paramref name="ends"/> when its own rule takes it
    /// there (a smaller room for its rows; a model that moves it to its newest row, or opens it), which ends the keep;
    /// else for rows that changed their heights, only while nothing keeps its top. True when it goes there. A kept growth
    /// stays under the view for every later change of the rows' heights (a line under a card, a time that shows under
    /// a message), as on the Mac: one that followed it moved the opened card up a moment later, at a change that he did
    /// not make.</summary>
    public bool Follows(bool ends)
    {
        if (ends) Keeps = false;
        return !Keeps;
    }

    /// <summary>He took the view in hand, or it stands at its true end: the keep ends.</summary>
    public void End() => Keeps = false;
}
