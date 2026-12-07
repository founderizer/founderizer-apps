using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Install;
using Founderizer.Windows.Fleet;
using Microsoft.UI.Dispatching;
using Microsoft.Windows.AppLifecycle;

namespace Founderizer.Windows;

/// <summary>**The app's Main** (the project's StartupObject; WinUI's own generated Main is off, DISABLE_XAML_GENERATED_MAIN):
/// WinUI's own steps, with one decision before Application.Start (<see cref="OneCopyGate.Decide"/>): a second start of the
/// app on the same store ends here, before it makes the App, a window, a store or any file of the store, with the exit code
/// <see cref="OneCopy.HandedOver"/>, which the launcher counts as no failure (<see cref="LaunchPlan.Failed"/>). A decision
/// that throws stops no start: this process goes on, and its line says why.</summary>
public static class AppStart
{
    [DllImport("Microsoft.ui.xaml.dll")]
    [DefaultDllImportSearchPaths(DllImportSearchPath.SafeDirectories)]
    private static extern void XamlCheckProcessRequirements();

    [STAThread]
    private static int Main(string[] args)
    {
        XamlCheckProcessRequirements();
        WinRT.ComWrappersSupport.InitializeComWrappers();
        bool one;
        try
        {
            one = OneCopyGate.Decide(args);
        }
        catch (Exception e)
        {
            OneCopyGate.Say("the decision stopped at an error, and this start goes on: " + e.GetType().Name + ": " + e.Message);
            one = true;
        }
        if (!one) return OneCopy.HandedOver;
        Microsoft.UI.Xaml.Application.Start(started =>
        {
            var context = new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread());
            SynchronizationContext.SetSynchronizationContext(context);
            _ = new App();
        });
        return 0;
    }
}

/// <summary>**One copy of the app for each store folder** (<see cref="OneCopy"/>; the Mac app runs once): before
/// Application.Start, this process takes the store's gate, a mutex of this session, and the app's key of its store from
/// the Windows App SDK (AppInstance), which carries a start to the copy that runs.
///
/// - The gate is free: this process is the one copy. It takes the key, and each start that comes to it later goes to its
///   window (<see cref="Hand"/>); a copy that went on without the gate and still holds the key has this start instead.
/// - Another copy holds the gate and the key (the same build; AppInstance scopes its keys by the program's own path): this
///   process lets it take the foreground, gives it this start (RedirectActivationToAsync, waited for as Microsoft's sample
///   waits, at most <see cref="RedirectWait"/>), and ends. That copy's window comes to the front (MainWindow.ActivatedAgain).
/// - Another copy holds the gate and no key of this build (the launcher started a new build while the old one ran): that
///   copy's window comes to the front, and this process ends.
/// - The copy that holds the gate shows no window, or its window closed (<see cref="Leave"/>: it ends): this process waits
///   for the gate at most <see cref="EndWait"/> (a copy that ends: <see cref="UpdateWait"/>) and goes on as the one copy
///   when it comes, so that a start just after a close opens the app. A start that came first and took the key ends the
///   wait: this one gives it its start. After a wait that runs out, a start goes on only when no copy holds the key and
///   no copy shows a window (<see cref="HandOverOrGo"/>).
/// - A notification's press for which Windows started this process (<c>----AppNotificationActivated:</c>): the copy that
///   holds the gate has no activator (it starts, or it ends), and the SDK reads a press only after this process
///   registered its own, so its activation is never read or carried here. This process waits for the gate at most
///   <see cref="EndWait"/> and then opens the press itself; when the gate does not come, the holder's window comes to the
///   front and the press is lost (a known limit, PARITY.md).
/// - The update's restart (<c>--after-update</c>, which the launcher starts after the old process ended): as any other
///   start when a copy with a window holds the gate (a start from Start in the old copy's last moment); it goes on only
///   when no copy of the store shows a window after <see cref="UpdateWait"/>, so that an update never leaves the PC with
///   no app.
/// - A gate that this process cannot open: the key alone keeps one copy of this build.
///
/// A start goes on only in one place (<see cref="TakeKeyOrHandOver"/>): when it holds the store's key, or the SDK gives
/// none. Each end and each go-on is a line of the install's update.log (<see cref="Say"/>). A process that ends here has
/// made no App, window or store, and holds no key.</summary>
internal static class OneCopyGate
{
    /// <summary>The longest that the update's restart, or a start after a copy that ends, waits for the gate.</summary>
    public static readonly TimeSpan UpdateWait = TimeSpan.FromSeconds(60);
    /// <summary>The longest that a second start waits for a copy with no window to end.</summary>
    public static readonly TimeSpan EndWait = TimeSpan.FromSeconds(10);
    /// <summary>The longest that a second start waits for the copy that runs to take its start.</summary>
    public static readonly TimeSpan RedirectWait = TimeSpan.FromSeconds(5);
    /// <summary>A wait for the gate looks this often whether another start took the key meanwhile.</summary>
    private static readonly TimeSpan WaitSlice = TimeSpan.FromMilliseconds(500);
    /// <summary>The argument with which Windows starts the app for a notification's press (the SDK's own).</summary>
    private const string PressArgument = "----AppNotificationActivated:";

    private static readonly object sync = new();
    private static readonly List<AppActivationArguments> waiting = new();
    private static Action<AppActivationArguments>? sink;
    /// <summary>The key, the gate and the gate's name of this copy, held for the process's life.</summary>
    private static AppInstance? key;
    private static Mutex? gate;
    private static string? gateName;
    /// <summary>Set once this copy's window closed (<see cref="Leave"/>), held to the process's end.</summary>
    private static EventWaitHandle? ending;
    /// <summary>The install that holds this build, whose update.log takes each decision's line; null outside an install.</summary>
    private static readonly InstallFolder? install = InstallFolder.Holding(AppContext.BaseDirectory);

    /// <summary>True: this process is the one copy of its store, and goes on to Application.Start. False: another copy has
    /// this start now, and this process ends.</summary>
    public static bool Decide(string[] args)
    {
        var (keyName, name) = Names();
        gateName = name;
        bool afterUpdate = args.Any(a => a.StartsWith("--after-update", StringComparison.Ordinal));
        bool press = args.Any(a => a.StartsWith(PressArgument, StringComparison.Ordinal));
        try
        {
            gate = new Mutex(false, name);
        }
        catch (Exception e)
        {
            Say("no gate (" + e.GetType().Name + ": " + e.Message + "): the key alone keeps one copy of this build");
        }
        if (gate is null)
        {
            return TakeKeyOrHandOver(keyName, press, tookGate: false, "this start is the one copy of its build (no gate)");
        }
        if (Take(gate, TimeSpan.Zero))
        {
            // a free gate: a copy that went on without it (after a wait that ran out) can still hold the key
            return TakeKeyOrHandOver(keyName, press, tookGate: true,
                                     "this start is the one copy of its store" + (afterUpdate ? " (the update's restart)" : press ? " (a notification's press)" : ""));
        }
        // another copy of this store holds the gate
        bool ends = Ends(name);
        if (ends || press)
        {
            // its window closed and it ends, or a press for which the holder has no activator (it starts, or it ends): this
            // start waits for its end, unless another start takes the key in the meantime
            if (Wait(ends ? UpdateWait : EndWait, keyName, stopAtKey: true))
                return TakeKeyOrHandOver(keyName, press, tookGate: true,
                                         ends ? "the copy whose window closed ended: this start is the one copy"
                                              : "a notification's press: the copy that held the gate ended, and the press opens here");
            return HandOverOrGo(keyName, press, ends ? "the copy whose window closed did not end within the wait, or another start came first"
                                                     : "a notification's press while another copy starts");
        }
        var holder = Holder(keyName);
        var front = holder is not null ? Redirect(holder) : FrontOfAnother();
        if (front)
            return End(holder is not null
                ? "this start went to the copy that runs" + (afterUpdate ? " (the update's restart met a copy with a window)" : "")
                : "another build holds the store's gate: its window comes to the front" + (afterUpdate ? " (the update's restart)" : ""));
        // the copy that holds the gate shows no window: it starts, or it hangs
        if (Wait(afterUpdate ? UpdateWait : EndWait, keyName, stopAtKey: holder is null))
            return TakeKeyOrHandOver(keyName, press: false, tookGate: true, "the copy that held the gate ended: this start is the one copy");
        if (afterUpdate || holder is null && Holder(keyName) is not null)
            return HandOverOrGo(keyName, press: false, "the copy that holds the gate shows no window after the wait");
        // a copy that went on without the gate can show a window while the gate's holder shows none
        FrontOfAnother();
        return End("the copy that holds the gate shows no window yet");
    }

    /// <summary>After a wait that did not take the gate: the copy that holds the key gets this start (for a press, only
    /// the front: the press is lost), else another copy's window comes to the front, and this start ends. It goes on only
    /// when no copy holds the key and no copy shows a window.</summary>
    private static bool HandOverOrGo(string keyName, bool press, string why)
    {
        if (Holder(keyName) is { } holder)
        {
            if (press) FrontOf((int)holder.ProcessId);
            else Redirect(holder);
            return End(why + ": the copy that holds the key has this start" + (press ? "'s front; the press is lost" : ""));
        }
        if (FrontOfAnother()) return End(why + ": another copy's window comes to the front");
        return TakeKeyOrHandOver(keyName, press, tookGate: false, why + ": no copy holds the key or shows a window, so this start goes on");
    }

    /// <summary>**The one place where a start goes on**: this process takes the store's key, and goes on when it holds it
    /// (or the SDK gives no key). A process that the SDK names as the key's holder and that is not this one is a live copy
    /// (<see cref="Leave"/> drops a closing copy's key, and the SDK frees a dead holder's): it has this start (only its
    /// front for a press), the gate goes back when this process took it, and this start ends, also when that copy shows
    /// no window yet (two starts less than one slice of <see cref="Wait"/> apart).</summary>
    private static bool TakeKeyOrHandOver(string keyName, bool press, bool tookGate, string why)
    {
        var found = Register(keyName);
        if (found is null || found.IsCurrent) return Go(why);
        if (press) FrontOf((int)found.ProcessId);
        else Redirect(found);
        if (tookGate) gate!.ReleaseMutex();
        return End(why + ", but a copy that runs holds the key: it has this start" + (press ? "'s front; the press is lost" : ""));
    }

    /// <summary>Waits for the gate at most <paramref name="most"/>; with <paramref name="stopAtKey"/>, it stops as soon as a
    /// copy holds the store's key (another start that came first and took the gate). True when the gate was taken.</summary>
    private static bool Wait(TimeSpan most, string keyName, bool stopAtKey)
    {
        var time = Stopwatch.StartNew();
        while (time.Elapsed < most)
        {
            var left = most - time.Elapsed;
            if (Take(gate!, left < WaitSlice ? left : WaitSlice)) return true;
            if (stopAtKey && Holder(keyName) is not null) return false;
        }
        return false;
    }

    /// <summary>This copy's window closed (MainWindow's first Closed handler, with the app's exit): starts that come later no longer come to this copy, which ends
    /// (its key goes), and they wait for its end in place of a front of its window that closes.</summary>
    public static void Leave()
    {
        try
        {
            if (gateName is { } name) ending ??= new EventWaitHandle(true, EventResetMode.ManualReset, OneCopy.Ending(name));
            key?.UnregisterKey();
        }
        catch (Exception e)
        {
            Readings.Note("one copy: the close's release: " + e.Message);
        }
    }

    /// <summary>The window's sink of the activations that come to this copy: each one that waited goes now, in its order.</summary>
    public static void Hand(Action<AppActivationArguments> to)
    {
        List<AppActivationArguments> early;
        Readings.Note("one copy: the window takes the starts that come to this copy (" + key?.Key + ")");
        lock (sync)
        {
            sink = to;
            early = waiting.ToList();
            waiting.Clear();
        }
        foreach (var activation in early) to(activation);
    }

    /// <summary>A line of the decision: the proofs' log and, for a build of an install, its update.log (outside the
    /// store's folder), so that a start that ended, or a holder that hung, leaves its record.</summary>
    public static void Say(string line)
    {
        Readings.Note("one copy: " + line);
        install?.Log("app", "one copy: " + line + " (process " + Environment.ProcessId + ")");
    }

    private static bool Go(string line)
    {
        Say(line);
        return true;
    }

    private static bool End(string line)
    {
        Say(line + ", and this start ends");
        return false;
    }

    private static void Arrive(AppActivationArguments activation)
    {
        Action<AppActivationArguments>? to;
        lock (sync)
        {
            to = sink;
            if (to is null) waiting.Add(activation);
        }
        Readings.Note("one copy: another start came to this copy: " + activation.Kind);
        to?.Invoke(activation);
    }

    /// <summary>The key and the gate of the store that this process would open, as App.OnLaunched chooses it: the
    /// proofs' sample (none), a hub of the proofs (FOUNDERIZER_STORE, else the app's store), else the app's store.</summary>
    private static (string Key, string Gate) Names()
    {
        if (Proofs.Variable("FOUNDERIZER_SAMPLE") == "1") return (OneCopy.SampleKey, OneCopy.SampleGate);
        var folder = Proofs.Variable("FOUNDERIZER_HUB") is { Length: > 0 } ? Proofs.Variable("FOUNDERIZER_STORE") ?? AppFolders.Store : AppFolders.Store;
        return (OneCopy.Key(folder), OneCopy.Gate(folder));
    }

    /// <summary>The gate taken within <paramref name="wait"/>; a gate whose holder ended without its release is taken as
    /// it is.</summary>
    private static bool Take(Mutex mutex, TimeSpan wait)
    {
        try
        {
            return mutex.WaitOne(wait);
        }
        catch (AbandonedMutexException)
        {
            return true;
        }
    }

    /// <summary>Whether the copy that holds the gate <paramref name="name"/> said that its window closed (<see cref="Leave"/>).</summary>
    private static bool Ends(string name)
    {
        try
        {
            if (!EventWaitHandle.TryOpenExisting(OneCopy.Ending(name), out var closed)) return false;
            using (closed) return closed.WaitOne(0);
        }
        catch (Exception e)
        {
            Readings.Note("one copy: the close's mark was not read: " + e.Message);
            return false;
        }
    }

    /// <summary>This copy takes the store's key, and the starts that come with it later. The instance that holds the key,
    /// or null when the SDK gives none.</summary>
    private static AppInstance? Register(string keyName)
    {
        try
        {
            var found = AppInstance.FindOrRegisterForKey(keyName);
            if (!found.IsCurrent)
            {
                Readings.Note("one copy: another process holds the key: this copy takes no other start");
                return found;
            }
            key = found;
            found.Activated += (_, activation) => Arrive(activation);
            return found;
        }
        catch (Exception e)
        {
            Say("no key (" + e.GetType().Name + ": " + e.Message + ")");
            return null;
        }
    }

    /// <summary>The copy of this build that holds the store's key, read without taking the key.</summary>
    private static AppInstance? Holder(string keyName)
    {
        try
        {
            return AppInstance.GetInstances().FirstOrDefault(instance => !instance.IsCurrent && instance.Key == keyName);
        }
        catch (Exception e)
        {
            Readings.Note("one copy: no list of the copies: " + e.Message);
            return null;
        }
    }

    /// <summary>Gives the copy that holds the key this start (a launch, never a press: <see cref="Decide"/>) and the
    /// foreground. True when that copy's window came to the front.</summary>
    private static bool Redirect(AppInstance other)
    {
        AppActivationArguments activation;
        try
        {
            activation = AppInstance.GetCurrent().GetActivatedEventArgs();
        }
        catch (Exception e)
        {
            Readings.Note("one copy: this start's activation was not read: " + e.Message);
            return FrontOf((int)other.ProcessId);
        }
        // the copy that runs may take the foreground itself, as its window comes to the front
        if (!WindowsEntries.LetComeToFront((int)other.ProcessId, out var refused))
            Readings.Note($"one copy: Windows did not give the copy that runs the right to come to the front (error {refused})");
        // not disposed: a call that outlives the wait sets it after this process went on
        var done = new EventWaitHandle(false, EventResetMode.ManualReset);
        _ = Task.Run(() =>
        {
            try
            {
                other.RedirectActivationToAsync(activation).AsTask().Wait();
            }
            catch (Exception e)
            {
                Readings.Note("one copy: the start did not reach the copy that runs: " + e.Message);
            }
            finally
            {
                done.Set();
            }
        });
        // the wait of Microsoft's sample: COM's own work goes on while it waits (this is the process's one STA thread)
        var waited = CoWaitForMultipleObjects(0, (uint)RedirectWait.TotalMilliseconds, 1, [done.SafeWaitHandle.DangerousGetHandle()], out _);
        Readings.Note(waited == 0
            ? "one copy: this start went to the copy that runs (" + activation.Kind + ")"
            : "one copy: the copy that runs did not take this start within the wait (" + waited.ToString("x8") + ")");
        return FrontOf((int)other.ProcessId);
    }

    /// <summary>The window of another copy of this app in this session to the front (another build's, whose key this
    /// process cannot see). True when one was found.</summary>
    private static bool FrontOfAnother()
    {
        var self = Environment.ProcessId;
        var session = Process.GetCurrentProcess().SessionId;
        foreach (var process in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(InstallFolder.AppName)))
        {
            using (process)
            {
                if (process.Id == self || process.SessionId != session) continue;
                if (FrontOf(process.Id)) return true;
            }
        }
        return false;
    }

    /// <summary>The main window of process <paramref name="id"/> to the front, restored when it was minimized.</summary>
    private static bool FrontOf(int id)
    {
        try
        {
            using var process = Process.GetProcessById(id);
            var window = process.MainWindowHandle;
            if (window == IntPtr.Zero) return false;
            if (IsIconic(window)) _ = ShowWindow(window, 9 /* SW_RESTORE */);
            _ = SetForegroundWindow(window);
            return true;
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            return false;
        }
    }

    [DllImport("ole32.dll")]
    private static extern int CoWaitForMultipleObjects(uint flags, uint timeout, uint count, IntPtr[] handles, out uint index);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetForegroundWindow(IntPtr window);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ShowWindow(IntPtr window, int command);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsIconic(IntPtr window);
}
