using System;
using System.IO;
using System.Linq;
using System.Runtime.CompilerServices;
using System.Threading;
using Founderizer.Install;
using Founderizer.Windows.Fleet;
using Founderizer.Windows.Navigation;
using Founderizer.Windows.Update;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;

namespace Founderizer.Windows;

/// <summary>**The process's first work** (PC piece E1): .NET runs a module's initializer before its Main, and so before
/// WinUI starts. This program's file name goes out of Windows Error Reporting's reports for this user, and an exception
/// that nothing caught ends the process with one line of update.log, with no report and no event of Windows' log
/// (CrashReports).</summary>
internal static class FirstWork
{
    [ModuleInitializer]
    internal static void BeforeAnything() => CrashReports.Begin("app");
}

public partial class App : Application
{
    private static readonly string? DebugLog = Proofs.Variable("FOUNDERIZER_DEBUG_LOG");
    private Window? window;
    private Updater? updater;
    private readonly ExitSafeContext context;
    /// <summary>The line of a throw out of the store's dispose at the window's close.</summary>
    private readonly Action<Exception> disposeFailed;

    public App()
    {
        // The UI thread's context, which drops a continuation that the ended queue refuses once the exit has begun
        // (ExitSafeContext), in place of the dispatcher's own, which WinUI's Main installed just before this App.
        var queue = DispatcherQueue.GetForCurrentThread();
        // A callback of the queue that throws, the context's or one that the app gives the queue (UiQueue), ends the app by
        // its own end (CrashReports.Ended): WinUI's queue would end it with a stowed exception and a crash report.
        Action<Exception> end = e =>
        {
            if (DebugLog is not null) Note(e.ToString());
            CrashReports.Ended("app", e, (who, line) => InstallFolder.ForUser().Log(who, line), CrashReports.End);
        };
        // A throw after the exit began is dropped, and is no crash; its line of update.log is its record.
        Action<Exception> dropped = e => CrashReports.Dropped("app", "a continuation", e, (who, line) => InstallFolder.ForUser().Log(who, line));
        disposeFailed = e => CrashReports.Dropped("app", "the store's dispose", e, (who, line) => InstallFolder.ForUser().Log(who, line));
        QueueGuard.Fault = end;
        QueueGuard.Note = Note;
        QueueGuard.Dropped = e => CrashReports.Dropped("app", "a callback of the queue", e, (who, line) => InstallFolder.ForUser().Log(who, line));
        context = new ExitSafeContext(work => queue.TryEnqueue(() => work()), Note, end, dropped);
        SynchronizationContext.SetSynchronizationContext(context);
        queue.ShutdownStarting += (_, _) => { context.BeginExit(); QueueGuard.BeginExit(); };
        InitializeComponent();
#if PROOFS
        // The proofs' line of each exception as it is thrown (FOUNDERIZER_FIRST_CHANCE=1, with FOUNDERIZER_DEBUG_LOG): what
        // threw before an end, for a lane's read.
        if (DebugLog is not null && Proofs.Variable("FOUNDERIZER_FIRST_CHANCE") == "1")
            AppDomain.CurrentDomain.FirstChanceException += (_, e) => FirstChance(e.Exception);
#endif
        // An exception that nothing caught on the UI thread ends the app as on any other thread (CrashReports.Ended).
        // With FOUNDERIZER_DEBUG_LOG set to a file, it is written there first, whole; else nothing.
        UnhandledException += (_, e) =>
        {
            if (DebugLog is not null) Note(e.Exception.ToString());
            CrashReports.Ended("app", e.Exception, (who, line) => InstallFolder.ForUser().Log(who, line), CrashReports.End);
        };
    }

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        // A build of an install (%LOCALAPPDATA%\Programs\Founderizer\builds\<build>) takes updates, and the app's
        // identity of the Start menu entry, so that a pin of its window pins the launcher and not this build's folder.
        var install = Updater.ThisInstall();
        if (install is { } proved && ReleaseChannel.EndsBeforeGoodStart == proved.Build.Build)
        {
            proved.Folder.Log("app", $"build {proved.Build.Build} ends before its first good start, as the proofs ask (the way back)");
            Environment.Exit(3);
        }
        // Every start takes it: Windows' notifications need an explicit identity of an app that is not packaged.
        WindowsEntries.TakeAppId();

        // The library's store, kept in the user's LocalAppData: with no hub it opens on Add this PC. A build with the
        // proofs' switch can show the sample fleet of the Mac and iPhone apps (FOUNDERIZER_SAMPLE=1) or take a hub
        // from the environment (app/windows/vm/README.md); a release build has neither.
        IFleetSource source;
        var store = StoreSource.FromProofs();
        try
        {
            if (Proofs.Variable("FOUNDERIZER_SAMPLE") == "1") source = new SampleSource();
            else if (store is not null) source = store;
            else source = store = StoreSource.Create();
        }
        catch (Exception e)
        {
            // An exception before the window has no window to raise it in: the proofs' log takes it.
            Note(e.ToString());
            throw;
        }
        var arguments = Environment.GetCommandLineArgs();
        var afterUpdate = arguments.FirstOrDefault(a => a.StartsWith("--after-update", StringComparison.Ordinal));
        try
        {
            window = new MainWindow(source, History.Asked(arguments), () => { context.BeginExit(); QueueGuard.BeginExit(); }, disposeFailed);
        }
        catch (Exception e)
        {
            Note(e.ToString());
            throw;
        }
#if PROOFS
        Fault(Proofs.Variable("FOUNDERIZER_FAULT"), window);
#endif
        // a second start of this store's app came to this copy (OneCopyGate): the window to the front (the queue taken
        // here, on the window's thread)
        if (window is MainWindow main && main.DispatcherQueue is { } queue)
            OneCopyGate.Hand(activation => queue.Enqueue(() => main.ActivatedAgain(activation)));
        if (install is { } it) updater = new Updater(it.Folder, it.Build, source, window, afterUpdate);
        if (afterUpdate is not null && updater is not null) Updater.ShowWithoutActivation(window);
        else window.Activate();
        if (store is not null && await store.StartAsync() is { } refused) Note("the store did not start: " + refused);
    }

#if PROOFS
    /// <summary>The proofs' fault on purpose (FOUNDERIZER_FAULT), for the lane's check that an exception that nothing
    /// caught leaves no report and no event of Windows' log: "pool" throws on a pool thread; "ui" in an async void method
    /// of the UI thread, after an await (through the UI thread's context); "queue" in a callback that the app gives the
    /// queue itself (through UiQueue); "xaml" in a handler of a XAML element's event (the window's root, Loaded), which
    /// WinUI gives its UnhandledException. Its words hold an address on purpose: the line of update.log must not.</summary>
    private static void Fault(string? kind, Window window)
    {
        const string words = "a fault of the proofs, https://hub.example.test/";
        if (kind == "pool") ThreadPool.QueueUserWorkItem(_ => throw new InvalidOperationException(words));
        else if (kind == "ui") ThrowAfterAnAwait(words);
        else if (kind == "queue") DispatcherQueue.GetForCurrentThread().Enqueue(() => throw new InvalidOperationException(words));
        else if (kind == "xaml" && window.Content is FrameworkElement root) root.Loaded += (_, _) => throw new InvalidOperationException(words);
    }

    private static async void ThrowAfterAnAwait(string words)
    {
        await System.Threading.Tasks.Task.Yield();
        throw new InvalidOperationException(words);
    }

    [ThreadStatic] private static bool noting;

    private static void FirstChance(Exception e)
    {
        if (noting) return;
        noting = true;
        try
        {
            Note($"first chance on thread {Environment.CurrentManagedThreadId}: {e.GetType().FullName} 0x{e.HResult:X8}: {e.Message}" +
                 Environment.NewLine + Environment.StackTrace);
        }
        catch (Exception)
        {
        }
        finally
        {
            noting = false;
        }
    }
#endif

    /// <summary>A line of the proofs' debug log (FOUNDERIZER_DEBUG_LOG); nothing in a release build.</summary>
    internal static void Note(string line)
    {
        if (DebugLog is null) return;
        try { File.AppendAllText(DebugLog, line + Environment.NewLine); } catch (Exception) { }
    }
}
