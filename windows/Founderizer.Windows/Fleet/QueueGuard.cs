using System;

namespace Founderizer.Windows.Fleet;

/// <summary>**The one wrapper of each callback that the app gives WinUI's queue** (PC piece E1): a work item of the
/// queue and the tick of a queue's timer (<c>UiQueue.Enqueue</c> and <c>UiQueue.OnTick</c> call it). WinUI raises no
/// UnhandledException for a callback of its queue that throws: it ends the process with a stowed exception (0xC000027B)
/// and event 1000 of "Application Error", and Windows Error Reporting takes it (measured on Azure lane 2, 28 November
/// 2026). Here the exception goes to the app's own end (<see cref="Fault"/>: CrashReports.Ended, which writes its line
/// with none of its words, runs the last acts and ends the process with exit code 70). After the app's exit began, a
/// callback does not run, and a throw of one that ran is dropped: the window closed, and nothing is left to draw. The
/// continuations of the UI thread's awaits have the same end through <see cref="ExitSafeContext"/>.</summary>
internal static class QueueGuard
{
    /// <summary>The app's end for a callback that throws: App sets it at its start. While it is null (a test, a process
    /// with no App), the exception goes on to the queue.</summary>
    public static Action<Exception>? Fault { get; set; }

    /// <summary>A line of the proofs' log for a callback that the exit skipped or whose throw it dropped, or null.</summary>
    public static Action<string>? Note { get; set; }

    /// <summary>The line of a throw that the wrapper dropped after the exit began (CrashReports.Dropped: update.log, with
    /// none of its words): App sets it at its start.</summary>
    public static Action<Exception>? Dropped { get; set; }

    private static volatile bool exitBegun;

    /// <summary>The app's exit began (the window closed, or the queue's shutdown started): from now on a callback does
    /// not run, as a closed window has nothing to draw. It is one flag for the whole process, as the app has one window:
    /// a later second window would need a flag of its own.</summary>
    public static void BeginExit() => exitBegun = true;

    /// <summary>Runs one callback of the queue, with <see cref="Fault"/> for an exception that comes out of it.</summary>
    public static void Run(Action work) => Run(work, Fault, () => exitBegun, Note, Dropped);

    /// <summary>**The one wrapper**, with its parts given (a test's): after the exit began, the callback does not run; before
    /// it, a throw goes to <paramref name="fault"/>, and a throw that comes after the exit began is dropped.</summary>
    public static void Run(Action work, Action<Exception>? fault, Func<bool>? exiting = null, Action<string>? note = null,
                           Action<Exception>? dropped = null)
    {
        if (exiting?.Invoke() == true)
        {
            Say(note, "exit: a callback of the queue came after the exit began, and it did not run");
            return;
        }
        if (fault is null)
        {
            work();
            return;
        }
        try
        {
            work();
        }
        catch (Exception e)
        {
            if (exiting?.Invoke() != true)
            {
                fault(e);
                return;
            }
            try { dropped?.Invoke(e); }
            catch (Exception) { }
            Say(note, "exit: a callback of the queue threw after the exit began, and it was dropped");
        }
    }

    private static void Say(Action<string>? note, string line)
    {
        try { note?.Invoke(line); }
        catch (Exception) { }
    }
}
