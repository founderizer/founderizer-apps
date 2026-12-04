using System;

namespace Founderizer.Windows.Pages;

/// <summary>Whose the view of a thread is now: its own, or his since he took it in hand (the wheel, a touch, the keys,
/// the scroll bar) after its own last jump.</summary>
internal enum ScrollHand
{
    /// <summary>The view's own: it follows its end by itself while the library's ChatEnd says so.</summary>
    Own,

    /// <summary>He took it in hand: only a model that brings a new row at its end, a smaller room or "Latest" moves it;
    /// its true end gives it back (<see cref="ThreadScroll.AtEnd"/>).</summary>
    Taken,
}

/// <summary>**Who moves a thread's view, and what of its own moves is still due** (<see cref="ThreadList"/>): the hand,
/// the layouts that still jump to the end after a model (the opening's 6, a followed row's 2), and a scroll that the
/// view started itself and that has not come to rest. Every change goes through one of its transitions, so his hand
/// always ends what the view had still due: a jump due in a later layout yanked a view that he had just scrolled back to
/// the end, and a jump of its own that his scroll interrupted (or one that came to no rest) made the rest of his scroll
/// count as the view's own.</summary>
internal sealed class ThreadScroll
{
    public ScrollHand Hand { get; private set; } = ScrollHand.Own;

    /// <summary>The layouts that still jump to the end, one each (<see cref="Layout"/>).</summary>
    public int Settle { get; private set; }

    /// <summary>A scroll that the view started itself (a jump to its end) has not come to rest.</summary>
    public bool Jumping { get; private set; }

    public bool Taken => Hand == ScrollHand.Taken;

    /// <summary>He took the view in hand: no jump of its own is due any more, and none is in flight, so the rest of his
    /// scroll is his.</summary>
    public void Take()
    {
        Hand = ScrollHand.Taken;
        Settle = 0;
        Jumping = false;
    }

    /// <summary>The view is its own again: it opens, or "Latest" took it to its end.</summary>
    public void Release() => Hand = ScrollHand.Own;

    /// <summary>The view stands at its true end: it is its own again. A jump of its own stays in flight until its rest
    /// (the view measures before it reads the rest, and the library's ChatEnd hears that its own jump ended); one that
    /// comes to no rest ends at his next hand (<see cref="Take"/>).</summary>
    public void AtEnd() => Hand = ScrollHand.Own;

    /// <summary>A model that the view follows: the next <paramref name="layouts"/> layouts jump to its end, as its rows
    /// get their height.</summary>
    public void SettleFor(int layouts) => Settle = Math.Max(0, layouts);

    /// <summary>No layout jumps any more (a card that a press made taller keeps the thread's top).</summary>
    public void StopSettling() => Settle = 0;

    /// <summary>A layout ended: true when it jumps to the end.</summary>
    public bool Layout()
    {
        if (Settle <= 0) return false;
        Settle--;
        return true;
    }

    /// <summary>The view asked for a scroll of its own: <paramref name="started"/> when the scroll view took it.</summary>
    public void Jumped(bool started)
    {
        if (started) Jumping = true;
    }

    /// <summary>The scroll came to rest. <c>Counts</c>: the library's ChatEnd hears of the rest (after his scroll or the
    /// view's own jump; a rest after a correction of the layout is neither); <c>Own</c>: the rest ended the view's own
    /// jump.</summary>
    public (bool Counts, bool Own) Rest()
    {
        var rest = (Jumping || Taken, Jumping);
        Jumping = false;
        return rest;
    }
}
