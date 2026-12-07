using System;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Windows.Fleet;
using Founderizer.Windows.Pages;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>The runs and the paths that a page owns and ends: the manager's setup page (OwnedRun) and a task's child
/// threads (ChildPath).</summary>
[TestClass]
public sealed class OwnedRunTests
{
    /// <summary>The setup page closes after its reads ended by themselves: the close's cancel finds its source whole (the
    /// reads' end disposed it, and the close threw ObjectDisposedException at the end of every setup), and the source goes
    /// after both. The token's WaitHandle shows the source itself (it throws ObjectDisposedException once the source is
    /// disposed), not only OwnedRun's own flags.</summary>
    [TestMethod]
    public void ACloseAfterTheReadsEndedCancelsAndThenDisposes()
    {
        CancellationToken token = default;
        var run = OwnedRun.Start(cancel =>
        {
            token = cancel;
            return Task.CompletedTask;
        });
        Assert.IsFalse(token.WaitHandle.WaitOne(0), "the source is whole and not cancelled before the close");
        Assert.IsFalse(run.IsDisposed, "not before the close's cancel");
        run.End();
        Assert.IsTrue(run.IsDisposed);
        Assert.ThrowsExactly<ObjectDisposedException>(() => token.WaitHandle, "the source went");
        run.End();
    }

    /// <summary>A close while the reads run cancels their token, and the source goes only once they returned (never under
    /// them). The bug that this catches: End disposes the source before the reads returned, so a read that still uses its
    /// token (a registration, its WaitHandle) throws ObjectDisposedException; the token's WaitHandle shows it, where
    /// OwnedRun's own flags do not.</summary>
    [TestMethod]
    public void ACloseWhileTheReadsRunCancelsThemAndDisposesAfterTheirEnd()
    {
        var reads = new TaskCompletionSource();
        CancellationToken token = default;
        var run = OwnedRun.Start(cancel =>
        {
            token = cancel;
            return reads.Task;
        });
        run.End();
        Assert.IsTrue(token.IsCancellationRequested);
        Assert.IsTrue(token.WaitHandle.WaitOne(0), "the reads still run: their source is whole, and cancelled");
        Assert.IsFalse(run.IsDisposed, "the reads still run");
        reads.SetResult();
        Assert.IsTrue(run.IsDisposed);
        Assert.ThrowsExactly<ObjectDisposedException>(() => token.WaitHandle, "the source went after the reads' end");
    }

    /// <summary>A child's thread that is open already opens no second level (Back then had to close it twice), and Back on
    /// the task's own thread stays there.</summary>
    [TestMethod]
    public void AChildPathHoldsEachThreadOnceAndBackStopsAtTheTask()
    {
        var a = new ToolKey(1, "s", null, "a");
        var b = new ToolKey(1, "s", "a", "b");
        var path = ChildPath.Task.Open(a).Open(b).Open(a);
        Assert.AreEqual(b, path.Deepest);
        Assert.AreEqual(a, path.Up().Deepest);
        Assert.AreEqual(0, path.Up().Up().Up().Keys.Count);
        Assert.IsNull(ChildPath.Task.Up().Deepest);
    }
}
