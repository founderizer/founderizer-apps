using System;
using Microsoft.UI.Composition;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml.Media.Animation;

namespace Founderizer.Windows.Fleet;

/// <summary>The app's only ways to give WinUI's queue a callback, a timer a tick, the AppWindow a change handler, and a
/// composition batch or a storyboard an end (PC piece E1): each one runs inside <see cref="QueueGuard"/>, so that a callback that throws
/// ends the app by its own end and not by WinUI's stowed exception. <c>WindowRulesTests</c> holds that no other file of
/// the window adds one.</summary>
internal static class UiQueue
{
    /// <summary>The queue's TryEnqueue of <paramref name="work"/>, inside the wrapper: false when the queue refused it.</summary>
    public static bool Enqueue(this DispatcherQueue queue, Action work) => queue.TryEnqueue(() => QueueGuard.Run(work));

    /// <summary>The same at a priority of the queue.</summary>
    public static bool Enqueue(this DispatcherQueue queue, DispatcherQueuePriority priority, Action work) =>
        queue.TryEnqueue(priority, () => QueueGuard.Run(work));

    /// <summary>Each tick of the timer runs <paramref name="work"/> inside the wrapper.</summary>
    public static void OnTick(this DispatcherQueueTimer timer, Action work) => timer.Tick += (_, _) => QueueGuard.Run(work);

    /// <summary>Each change of the window's AppWindow runs <paramref name="work"/> inside the wrapper: the windowing layer
    /// raises it from the window's own messages, where a throw ends the app as in a callback of the queue.</summary>
    public static void OnChanged(this AppWindow window, Action<AppWindowChangedEventArgs> work) =>
        window.Changed += (_, e) => QueueGuard.Run(() => work(e));

    /// <summary>The end of a composition batch runs <paramref name="work"/> inside the wrapper.</summary>
    public static void OnCompleted(this CompositionScopedBatch batch, Action work) => batch.Completed += (_, _) => QueueGuard.Run(work);

    /// <summary>The end of a storyboard runs <paramref name="work"/> inside the wrapper.</summary>
    public static void OnCompleted(this Storyboard board, Action work) => board.Completed += (_, _) => QueueGuard.Run(work);
}
