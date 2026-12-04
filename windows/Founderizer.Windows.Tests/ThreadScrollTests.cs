using Founderizer.Windows.Pages;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>A thread's view (ThreadList) under his hand: what he scrolled stays where he put it.</summary>
[TestClass]
public sealed class ThreadScrollTests
{
    /// <summary>He scrolls up while the opening's jumps to the end are still due: no later layout takes the view back to
    /// the end (a layout jumped whenever a settle stood, also after his scroll).</summary>
    [TestMethod]
    public void HisScrollEndsTheJumpsStillDue()
    {
        var scroll = new ThreadScroll();
        scroll.SettleFor(6);
        Assert.IsTrue(scroll.Layout());
        scroll.Take();
        for (int i = 0; i < 6; i++) Assert.IsFalse(scroll.Layout());
        Assert.AreEqual(ScrollHand.Taken, scroll.Hand);
    }

    /// <summary>His scroll interrupts a jump of the view's own: the rest of his scroll is his, which can stop the following
    /// (a jump that stayed in flight made his rest count as the view's own, which only ever starts it).</summary>
    [TestMethod]
    public void HisScrollRestsAsHisOwnAfterAnInterruptedJump()
    {
        var scroll = new ThreadScroll();
        scroll.Jumped(started: true);
        scroll.Take();
        Assert.AreEqual((true, false), scroll.Rest());
    }

    /// <summary>A jump of the view's own that reaches the end rests as the view's own: the view measures (and stands at its
    /// end) before it reads the rest, and the library's ChatEnd must still hear that its own jump ended.</summary>
    [TestMethod]
    public void AJumpThatReachesTheEndRestsAsTheViewsOwn()
    {
        var scroll = new ThreadScroll();
        scroll.Jumped(started: true);
        scroll.AtEnd();
        Assert.AreEqual((true, true), scroll.Rest());
        Assert.IsFalse(scroll.Jumping);
        Assert.AreEqual((false, false), scroll.Rest());
    }
}
