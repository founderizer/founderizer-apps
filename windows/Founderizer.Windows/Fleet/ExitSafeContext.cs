using System;
using System.Threading;

namespace Founderizer.Windows.Fleet;

/// <summary>**The UI thread's SynchronizationContext, safe at the app's exit** (PC piece E1). The dispatcher's own
/// context (<c>DispatcherQueueSynchronizationContext</c>, which WinUI's Main installs) posts each continuation of an
/// await on the UI thread to the window's DispatcherQueue, and throws "Failed to enqueue callback on DispatcherQueue" on
/// the thread that completed the awaited work when the queue refuses it. After the window closes, WinUI ends that queue,
/// and work that the app started on the UI thread can still complete: a read of the hub, the live wait, a send, an
/// upload, a picture, a delay of the store. Nearly every await of the libraries resumes on the UI thread (they use no
/// ConfigureAwait), so such a continuation then came to an ended queue, the throw on a pool thread ended the process
/// with 0xE0434352, and Windows Error Reporting could send a crash report (four test runs of 28 November 2026).
///
/// This context posts as the dispatcher's own does. Only once the exit has begun (<see cref="BeginExit"/>: the window
/// closed, or the queue's own ShutdownStarting) does it drop a callback that the ended queue refuses, and it notes each
/// drop in the proofs' log. Before the exit, a refused callback is still a fault that ends the app, as before; a callback
/// that the queue takes after the exit began still runs (shown with the tests' stand-in queue; on WinUI only
/// indirectly, by the lanes' close of the real app while a read waits, which ends 0). A dropped continuation stops the rest of its method only, at
/// the process's end: each file of the store and its libraries is written whole to a new file and then moved over the
/// old one, with no await between (<c>OwnerStore.Keep</c>, <c>Outbox</c>, <c>FileChoices</c>, the key and secret
/// files), and the drafts are kept at each key press, so no drop leaves a part of a file or loses a draft.
///
/// **A callback that throws on the queue goes to the app's own end** (<c>fault</c>: CrashReports.Ended), such as the
/// exception of an async void method, which .NET posts to this context. WinUI's queue raises no UnhandledException for a
/// callback that throws: it ends the process with a stowed exception (0xC000027B, event 1000 of "Application Error"), and
/// Windows Error Reporting takes it (measured on Azure lane 2, 28 November 2026). A callback that the app gives the queue
/// itself has the same end through <see cref="QueueGuard"/>.</summary>
internal sealed class ExitSafeContext : SynchronizationContext
{
    /// <summary>The words of the dispatcher's own context when its queue refuses a callback.</summary>
    public const string Refused = "Failed to enqueue callback on DispatcherQueue";

    private readonly Func<Action, bool> enqueue;
    private readonly Exit exit;

    /// <param name="enqueue">The queue's TryEnqueue: false when the queue refused the callback.</param>
    /// <param name="note">A line for each callback that the context dropped (the proofs' log), or null.</param>
    /// <param name="fault">The app's end for a callback that throws on the queue, or null: the exception then goes to the
    /// queue, as with the dispatcher's own context.</param>
    /// <param name="dropped">The line of a throw that the context dropped after the exit began (CrashReports.Dropped:
    /// update.log, with none of its words), or null.</param>
    public ExitSafeContext(Func<Action, bool> enqueue, Action<string>? note = null, Action<Exception>? fault = null,
                           Action<Exception>? dropped = null)
        : this(enqueue, new Exit(note, fault, dropped))
    {
    }

    private ExitSafeContext(Func<Action, bool> enqueue, Exit exit)
    {
        this.enqueue = enqueue;
        this.exit = exit;
    }

    /// <summary>The app's exit began: from now on, a callback that the queue refuses is dropped. Any thread may call it,
    /// more than once.</summary>
    public void BeginExit() => exit.Begun = true;

    /// <summary>How many callbacks the context dropped since the exit began.</summary>
    public long Dropped => Interlocked.Read(ref exit.Count);

    public override void Post(SendOrPostCallback d, object? state)
    {
        ArgumentNullException.ThrowIfNull(d);
        if (enqueue(() => Run(d, state))) return;
        if (!exit.Begun) throw new InvalidOperationException(Refused);
        var count = Interlocked.Increment(ref exit.Count);
        // An async void method's throw that came after the queue ended (its state is the exception's capture): its line.
        if (state is System.Runtime.ExceptionServices.ExceptionDispatchInfo thrown)
        {
            try { exit.Dropped?.Invoke(thrown.SourceException); }
            catch (Exception) { }
        }
        try { exit.Note?.Invoke($"exit: the ended queue refused a callback, and it was dropped ({count})"); }
        catch (Exception) { }
    }

    private void Run(SendOrPostCallback d, object? state)
    {
        if (exit.Fault is not { } fault)
        {
            d(state);
            return;
        }
        try
        {
            d(state);
        }
        catch (Exception e)
        {
            // After the exit began, a continuation can touch the closed window's parts (a page's async method whose read
            // ended at the close): its throw is dropped, as the queue's wrapper does, and is no crash of the app.
            if (!exit.Begun)
            {
                fault(e);
                return;
            }
            // Its record: one line of update.log with its types and frames (so a throw out of the store's dispose, which comes
            // in the window's Closed, leaves its types and frames there), and the proofs' note.
            try { exit.Dropped?.Invoke(e); }
            catch (Exception) { }
            try { exit.Note?.Invoke("exit: a continuation threw after the exit began, and it was dropped"); }
            catch (Exception) { }
        }
    }

    /// <summary>The UI thread takes no callback that waits for its end, as with the dispatcher's own context.</summary>
    public override void Send(SendOrPostCallback d, object? state) => throw new NotSupportedException("Send not supported");

    /// <summary>A copy shares the queue and the exit.</summary>
    public override SynchronizationContext CreateCopy() => new ExitSafeContext(enqueue, exit);

    private sealed class Exit(Action<string>? note, Action<Exception>? fault, Action<Exception>? dropped)
    {
        public volatile bool Begun;
        public long Count;
        public readonly Action<string>? Note = note;
        public readonly Action<Exception>? Fault = fault;
        public readonly Action<Exception>? Dropped = dropped;
    }
}
