using System;
using System.Threading.Tasks;

namespace Founderizer.Windows.Fleet;

/// <summary>**The store's dispose's own end at the window's close** (PC piece E1b): the window's first Closed handler
/// begins the exit, calls the store's dispose and gives its task here. Nothing of it needs the UI thread's queue, which
/// WinUI ends after the close, and it takes no WinUI type, so that a test holds it.</summary>
internal static class DisposeEnd
{
    /// <summary>A fault of <paramref name="ending"/> is its line (<paramref name="failed"/>): before this call returns
    /// when the task is faulted at once (the store's own route, a step of its dispose that threw), or later on the thread
    /// pool when it faults later. It may leave no line: when a step threw, the store gives that fault at once, and its
    /// rest (the wait for the chats' read, the client's end) stays detached, so a fault of the rest writes nothing; and a
    /// later fault is written only while the process still lives.</summary>
    public static async Task Ended(ValueTask ending, Action<Exception> failed)
    {
        try
        {
            await ending.ConfigureAwait(false);
        }
        catch (Exception e)
        {
            failed(e);
        }
    }
}
