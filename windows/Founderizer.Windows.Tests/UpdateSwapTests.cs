using System;
using Founderizer.Windows.Update;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>When a downloaded build takes over (UpdateSwap, the swap state of Updater): the owner relies on an update that
/// waits until he is away, and that is never lost for the rest of the run.</summary>
[TestClass]
public sealed class UpdateSwapTests
{
    private static readonly TimeSpan Away = TimeSpan.FromMinutes(2);
    private static readonly DateTimeOffset T0 = new(2026, 12, 3, 12, 0, 0, TimeSpan.Zero);

    /// <summary>A launcher that did not start leaves the build waiting, and the next away time tries the swap again (it was
    /// a flag that stayed set, and the build never took over in that run, also a newer one).</summary>
    [TestMethod]
    public void ASwapWhoseLauncherDidNotStartIsTriedAgainAfterTheNextAwayTime()
    {
        var swap = new UpdateSwap();
        swap.Away(T0);
        Assert.IsTrue(swap.BuildReady(7));
        Assert.IsInstanceOfType<UpdateSwap.Step.Swap>(swap.Check(T0 + Away, Away, () => false));
        // a second check while the launcher starts begins no second swap
        Assert.IsInstanceOfType<UpdateSwap.Step.Nothing>(swap.Check(T0 + Away, Away, () => false));

        swap.SwapFailed(T0 + Away);
        Assert.AreEqual(new UpdateSwap.Phase.Waiting(7, Noted: true, Failures: 1), swap.Now);
        // not at once (each store change would start the launcher again), but after another away time
        Assert.IsInstanceOfType<UpdateSwap.Step.WaitFor>(swap.Check(T0 + Away + TimeSpan.FromSeconds(1), Away, () => false));
        Assert.IsTrue(swap.BuildReady(8));
        var again = swap.Check(T0 + Away + Away, Away, () => false);
        Assert.AreEqual(8, (again as UpdateSwap.Step.Swap)?.Build);
    }

    /// <summary>A launcher that never starts stops the build's swap after three tries in the run (it tried, and wrote a line
    /// of update.log, after every away time for good), and a newer build gets tries of its own.</summary>
    [TestMethod]
    public void ALauncherThatNeverStartsStopsTheBuildsSwapAfterThreeTries()
    {
        var swap = new UpdateSwap();
        swap.BuildReady(7);
        var at = T0;
        for (int i = 1; i <= UpdateSwap.MostLauncherFailures; i++)
        {
            swap.Away(at);
            at += Away;
            Assert.IsInstanceOfType<UpdateSwap.Step.Swap>(swap.Check(at, Away, () => false), "try " + i);
            Assert.AreEqual(i < UpdateSwap.MostLauncherFailures, swap.SwapFailed(at), "try " + i);
        }
        Assert.AreEqual(new UpdateSwap.Phase.Stopped(7), swap.Now);
        Assert.IsInstanceOfType<UpdateSwap.Step.Nothing>(swap.Check(at + Away + Away, Away, () => false));
        Assert.IsFalse(swap.BuildReady(7), "the same build stays stopped in this run");
        Assert.IsTrue(swap.BuildReady(8));
        swap.Away(at);
        Assert.AreEqual(8, (swap.Check(at + Away, Away, () => false) as UpdateSwap.Step.Swap)?.Build);
    }

    /// <summary>The swap waits for the owner's away time and for a write on its way, and the owner's return stops the count;
    /// after the window's close nothing waits, and a build that a late download gives is refused.</summary>
    [TestMethod]
    public void TheSwapWaitsForTheOwnersAwayTimeAndEndsAtTheClose()
    {
        var swap = new UpdateSwap();
        Assert.IsTrue(swap.BuildReady(7));
        var watch = swap.Check(T0, Away, () => false) as UpdateSwap.Step.WatchAway;
        Assert.IsTrue(watch?.FirstTime);
        Assert.IsFalse((swap.Check(T0, Away, () => false) as UpdateSwap.Step.WatchAway)?.FirstTime);

        swap.Away(T0);
        swap.Away(T0 + TimeSpan.FromSeconds(30));
        Assert.AreEqual(Away - TimeSpan.FromSeconds(10), (swap.Check(T0 + TimeSpan.FromSeconds(10), Away, () => false) as UpdateSwap.Step.WaitFor)?.Left);
        Assert.IsInstanceOfType<UpdateSwap.Step.HoldForWrite>(swap.Check(T0 + Away, Away, () => true));
        swap.Here();
        Assert.IsInstanceOfType<UpdateSwap.Step.WatchAway>(swap.Check(T0 + Away, Away, () => false));

        swap.Close();
        Assert.IsFalse(swap.BuildReady(8));
        swap.Away(T0);
        Assert.IsInstanceOfType<UpdateSwap.Step.Nothing>(swap.Check(T0 + Away + Away, Away, () => false));
    }
}
