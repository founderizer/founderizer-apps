using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>The owner, 1 December 2026: his press of Done on a card "did not respond at all"; the card folded and the
/// rows over it slid down under his pointer, so his next click went to another card. <see cref="FoldFloor"/> is the
/// least height that a thread keeps so that nothing over a folding card moves (FleetCore's FoldFloorTests, case for
/// case, and the room's place under the view, which only Windows measures here).</summary>
[TestClass]
public sealed class FoldFloorTests
{
    /// <summary>A thread whose cards 1 and 2 stand open, looked at once.</summary>
    private static FoldFloor Thread(double natural = 900)
    {
        var floor = new FoldFloor();
        floor.Look([1, 2], [], natural, _ => true);
        return floor;
    }

    /// <summary>Bug that this catches: the thread at its end pulls the rows over a folding card down by the 300 points
    /// that the card gave up. His press folds card 2, whose top shows: the thread keeps its height; the same look again
    /// changes nothing; a second fold keeps the larger height, not the rows' own.</summary>
    [TestMethod]
    public void ACardThatFoldsInTheViewKeepsTheThreadsHeight()
    {
        var floor = Thread();
        Assert.IsTrue(floor.Look([1], [2], 900, _ => true));
        Assert.AreEqual(900.0, floor.Least);
        Assert.AreEqual(300.0, floor.Room(600));
        Assert.IsFalse(floor.Look([1], [2], 600, _ => true), "the same model again");
        floor.Look([], [1, 2], 600, _ => true);
        Assert.AreEqual(900.0, floor.Least, "card 1 folds in the room of card 2");
    }

    /// <summary>Bug that this catches: a card whose top stands over the view (an option at the foot of a long card)
    /// folds with the thread's height kept, and stands over the view while he sees an empty room. It folds as before,
    /// and the room of an earlier fold goes with it; so also when two cards fold in one model and one stands out of the
    /// view.</summary>
    [TestMethod]
    public void ACardWhoseTopIsOutOfTheViewFoldsAsBefore()
    {
        var floor = Thread();
        floor.Look([1], [2], 900, _ => true);
        floor.Look([], [1, 2], 600, id => id != 1);
        Assert.AreEqual(0.0, floor.Least);
        var both = Thread();
        both.Look([], [1, 2], 900, id => id == 2);
        Assert.AreEqual(0.0, both.Least, "two folds, one out of the view");
    }

    /// <summary>Bugs that this catches (the owner, 1 December 2026: "ALL cards need to be super responsive and
    /// smooth"): Show less at the thread's end pulls every row over the card down by the height that it gave up; a
    /// second shrink in the room keeps the smaller height and the rows drop by the first; Show less at the foot of a
    /// long card keeps the height, and the card's foot leaves his pointer. Its top in the view keeps the height that
    /// showed, the larger one; out of the view the room goes; a shrink during the room's close keeps the height that
    /// the close shows.</summary>
    [TestMethod]
    public void ACardThatGetsSmallerKeepsItsTopAsAFoldDoes()
    {
        var floor = Thread();
        Assert.IsTrue(floor.Shrinks(true, 900));
        Assert.AreEqual(900.0, floor.Least);
        Assert.AreEqual(30.0, floor.Room(870));
        Assert.IsFalse(floor.Shrinks(true, 870), "a second shrink in the room");
        Assert.AreEqual(900.0, floor.Least);
        Assert.IsTrue(floor.Shrinks(false, 900));
        Assert.AreEqual(0.0, floor.Least, "its top out of the view");
        var closing = Thread();
        closing.Look([1], [2], 900, _ => true);
        closing.Closing(650);
        closing.Shrinks(true, 780);
        Assert.AreEqual(780.0, closing.Least, "the height that the close shows");
    }

    /// <summary>Bugs that this catches (<see cref="CardHeights"/>): a card that had just come into the view settles its
    /// measures and leaves a room at the thread's end; a measure of the card that restarts its first moment blocks the
    /// shrink 0.1 s after it; a measure at another width counts as a shrink, also after the width came back (a maximized
    /// window after a snap compared with a height from before Show less); half a point counts as one; a card that got
    /// smaller twice is seen once; a card whose view held another card compares with that card's height.</summary>
    [TestMethod]
    public void ACardThatGotSmallerIsKnownOnceItSettled()
    {
        var heights = new CardHeights();
        (long Card, double Width, double Height, double Time, bool Shrinks, string Why)[] steps =
        [
            (2, 692, 400, 10, false, "its first measure"),
            (2, 692, 300, 10.01, false, "its first moment"),
            (2, 692, 300, 11, false, "a measure at the same height"),
            (2, 692, 270, 11.1, true, "Show less, 0.1 s after that measure"),
            (2, 692, 269.6, 12.5, false, "half a point"),
            (2, 692, 240, 13, true, "a line under the box goes"),
            (2, 420, 380, 14, false, "the window snapped to half"),
            (2, 420, 350, 14.1, false, "the new width's first moment"),
            (2, 420, 300, 15, true, "Show less at the new width"),
            (2, 692, 150, 16, false, "maximized again: it starts again"),
            (3, 692, 100, 16, false, "another card"),
        ];
        foreach (var step in steps)
            Assert.AreEqual(step.Shrinks, heights.Measured(step.Card, step.Width, step.Height, step.Time), step.Why);
        heights.Forget(2);
        Assert.IsFalse(heights.Measured(2, 692, 50, 17), "its view held another card");
    }

    /// <summary>Bug that this catches: the thread's end grows under cards that never stood open in this view. Cards
    /// that come folded fold nothing: answered before the thread came, after it opened again, or brought folded
    /// later.</summary>
    [TestMethod]
    public void CardsThatComeFoldedKeepNoHeight()
    {
        var fresh = new FoldFloor();
        fresh.Look([], [1, 2], 900, _ => true);
        Assert.AreEqual(0.0, fresh.Least, "answered before the thread came");
        var opened = Thread();
        opened.Reset();
        opened.Look([1], [2], 900, _ => true);
        Assert.AreEqual(0.0, opened.Least, "the first look of a new view");
        var brought = Thread();
        brought.Look([1, 2], [3], 900, _ => true);
        Assert.AreEqual(0.0, brought.Least, "a card that a reading brings folded");
    }

    /// <summary>Bugs that this catches: a least height that outlives its room absorbs every later shrink and leaves a
    /// blank at the end; a room under the view that stays keeps a blank that he scrolls into later; the fold that made
    /// a room makes a new one when a later model shows it again. Rows that fill the room (a reply, Undo; half a point
    /// short is full) and a room that stands wholly under the view leave none.</summary>
    [TestMethod]
    public void TheRoomGoesWhenRowsFillItOrItStandsUnderTheView()
    {
        var floor = Thread();
        floor.Look([1], [2], 900, _ => true);
        Assert.IsFalse(floor.LaidOut(700));
        Assert.IsTrue(floor.LaidOut(899.6));
        Assert.AreEqual(0.0, floor.Least);
        floor.Look([1], [2], 700, _ => true);
        Assert.AreEqual(0.0, floor.Least, "the same fold in a later model");
        var scrolled = Thread();
        scrolled.Look([1], [2], 900, _ => true);
        Assert.IsFalse(scrolled.Scrolled(299, 600), "the room's top still shows");
        Assert.IsTrue(scrolled.Scrolled(300, 600));
        Assert.AreEqual(0.0, scrolled.Least);
    }

    /// <summary>Bug that this catches (both reviews of 1 December 2026): a card that he presses while the room closes
    /// loses its room when the close ends, and every row over it drops by its fold. The close goes to the rows' height;
    /// a fold during it is counted, and the thread keeps the height that shows; with no room nothing closes.</summary>
    [TestMethod]
    public void TheMoveToTheEndClosesTheRoomAndANewFoldStopsIt()
    {
        var floor = Thread();
        floor.Look([1], [2], 900, _ => true);
        Assert.IsTrue(floor.Closing(650));
        Assert.AreEqual(650.0, floor.Least);
        var folds = floor.Folds;
        floor.Look([], [1, 2], 650, _ => true);
        Assert.AreEqual(folds + 1, floor.Folds, "the fold during the close is seen");
        var filled = Thread();
        filled.Look([1], [2], 900, _ => true);
        Assert.IsFalse(filled.Closing(950));
        Assert.AreEqual(0.0, filled.Least);
    }

    /// <summary>Bugs that this catches (the Mac's, 1 December 2026): his answer on another card sends the one that
    /// waits before it, whose row comes at the thread's end, and that move closed the room under the card that he had
    /// just pressed; and a close after Undo went down while the card came up. No move closes the room while an answer
    /// waits; the end of the wait closes it when the answer went, and not after Undo.</summary>
    [TestMethod]
    public void NoCloseWhileAnAnswerWaitsAndNoneAfterUndo()
    {
        var floor = Thread();
        floor.Look([1], [2], 900, _ => true);
        Assert.IsFalse(floor.Moved(answerWaits: true));
        Assert.IsTrue(floor.Moved(answerWaits: false));
        Assert.IsFalse(floor.AnswersEnd(went: false));
        Assert.IsTrue(floor.AnswersEnd(went: true));
        Assert.IsFalse(Thread().Moved(answerWaits: false), "no room, nothing to close");
        Assert.IsFalse(Thread().AnswersEnd(went: true));
    }

    /// <summary>Bugs that this catches (<see cref="TopKeep"/>; FleetCore's aCardThatGrowsByAPressKeepsTheChatsTop): the
    /// thread at its end followed it after Show all, and the card and every row over it went up under his pointer; the
    /// keep ended at the first layout, so the next model or a time that showed under a message took the opened card up a
    /// moment later; a smaller room (the composer grew) or a new row no longer brought the thread to its end; a change
    /// of the rows after that stayed under the view.</summary>
    [TestMethod]
    public void ACardThatGrowsByAPressKeepsTheThreadsTop()
    {
        var keep = new TopKeep();
        Assert.IsTrue(keep.Follows(ends: false), "nothing kept: rows that grew are followed");
        keep.Grows();
        Assert.IsFalse(keep.Follows(ends: false), "the press's own growth");
        Assert.IsFalse(keep.Follows(ends: false), "a later change of the rows' heights");
        Assert.IsTrue(keep.Follows(ends: true), "a smaller room, or a new row at the end");
        Assert.IsFalse(keep.Keeps);
        Assert.IsTrue(keep.Follows(ends: false));
        keep.Grows();
        keep.End();
        Assert.IsTrue(keep.Follows(ends: false), "his scroll or the true end ended it");
    }
}
