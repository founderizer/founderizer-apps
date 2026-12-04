using System;
using System.Threading;
using System.Threading.Tasks;

namespace Founderizer.Windows.Fleet;

/// <summary>**A run that its owner ends** (the setup page's reads while it shows): one token source from the run's start to
/// its end. <see cref="End"/> cancels it once, and the source is disposed only after both that cancel and the run's own end,
/// whichever comes last; so a run that ended by itself never has its source disposed under a later cancel (which threw
/// ObjectDisposedException at the page's close), and a source is never left undisposed. It calls no WinUI, so the tests run
/// it.</summary>
internal sealed class OwnedRun
{
    private readonly CancellationTokenSource source = new();
    private readonly object gate = new();
    /// <summary>The owner ended it; its cancel returned; the run returned. The source goes when the last two are both true,
    /// once (each side sets its own under the gate and reads the other's).</summary>
    private bool ended, cancelled, ran;

    private OwnedRun()
    {
    }

    /// <summary>Starts <paramref name="run"/> with the token of a source of its own.</summary>
    public static OwnedRun Start(Func<CancellationToken, Task> run)
    {
        var owned = new OwnedRun();
        Task task;
        try
        {
            task = run(owned.source.Token);
        }
        catch (Exception e)
        {
            task = Task.FromException(e);
        }
        _ = task.ContinueWith(_ => owned.RunEnded(), CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously,
                              TaskScheduler.Default);
        return owned;
    }

    /// <summary>The owner ends the run: its token is cancelled (once), and its source goes once the run returned.</summary>
    public void End()
    {
        lock (gate)
        {
            if (ended) return;
            ended = true;
        }
        // outside the gate: a run that ends inline in its cancel's callbacks does not dispose the source under the cancel
        source.Cancel();
        bool dispose;
        lock (gate)
        {
            cancelled = true;
            dispose = ran;
        }
        if (dispose) source.Dispose();
    }

    public bool IsEnded
    {
        get { lock (gate) return ended; }
    }

    /// <summary>The source is disposed (the cancel returned and the run returned).</summary>
    public bool IsDisposed
    {
        get { lock (gate) return cancelled && ran; }
    }

    private void RunEnded()
    {
        bool dispose;
        lock (gate)
        {
            ran = true;
            dispose = cancelled;
        }
        if (dispose) source.Dispose();
    }
}
