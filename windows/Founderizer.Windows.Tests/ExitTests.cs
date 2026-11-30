using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Install;
using Founderizer.Windows.Fleet;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using Microsoft.Win32;

namespace Founderizer.Windows.Tests;

/// <summary>The app's end and its crashes (PC piece E1): an await of the UI thread whose work completes after WinUI
/// ended the window's queue ends nothing (<see cref="ExitSafeContext"/>, over a stand-in of the queue); each program of
/// the app's own takes its file name out of Windows Error Reporting's reports for this user before its other work, and
/// its removal takes it back (<see cref="CrashReports"/>); and an exception that nothing caught is one line of the app's
/// log with none of its words.</summary>
[TestClass]
public sealed class ExitTests
{
    private string scratch = "";

    [TestInitialize]
    public void MakeScratch()
    {
        scratch = Path.Combine(Path.GetTempPath(), "founderizer-exit-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(scratch);
    }

    [TestCleanup]
    public void RemoveScratch() => Directory.Delete(scratch, recursive: true);

    // ------------------------------------------------------------------ the UI thread's context

    /// <summary>A read of the hub that the window started answers after the window closed and WinUI ended its queue:
    /// with the dispatcher's own context, the post of its continuation threw on a pool thread, and the process ended
    /// with 0xE0434352 and a crash report (28 November 2026). Here the continuation is dropped and noted, and the
    /// process goes on to its end.</summary>
    [TestMethod]
    public async Task AnAwaitWhoseWorkEndsAfterTheQueueEndedEndsNothingOnceTheExitBegan()
    {
        var notes = new ConcurrentQueue<string>();
        using var queue = new StandInQueue();
        var context = new ExitSafeContext(queue.TryEnqueue, notes.Enqueue);
        queue.Start(context);
        var answer = new TaskCompletionSource<string>();
        var resumed = 0;
        async Task ReadAsync()
        {
            await answer.Task;
            Interlocked.Increment(ref resumed);
        }
        Assert.IsTrue(queue.TryEnqueue(() => _ = ReadAsync()));

        // The window closes: the exit begins, and the queue runs what it took and ends. A post to the ended queue now
        // throws nothing and is dropped.
        context.BeginExit();
        queue.End();
        context.Post(_ => Interlocked.Increment(ref resumed), null);
        Assert.AreEqual(1L, context.Dropped, "a post to the ended queue is dropped, and throws nothing");

        // The answer comes after, on a pool thread, and its continuation goes to the context of the UI thread's await.
        await Task.Run(() => answer.SetResult("the hub's answer"));
        Assert.AreEqual(2L, context.Dropped, "the continuation that the ended queue refused is dropped");
        Assert.AreEqual(0, resumed);
        Assert.AreEqual(2, notes.Count, "the proofs' log notes each drop");
    }

    /// <summary>Before the exit, a queue that refuses a callback is a fault that ends the app, as with the dispatcher's
    /// own context: a context that dropped it would hide a page that never draws again.</summary>
    [TestMethod]
    public void ACallbackThatTheQueueRefusesBeforeTheExitIsStillAFault()
    {
        using var queue = new StandInQueue();
        var context = new ExitSafeContext(queue.TryEnqueue);
        queue.Start(context);
        queue.End();
        var ran = false;
        var refused = Assert.ThrowsExactly<InvalidOperationException>(() => context.Post(_ => ran = true, null));
        Assert.AreEqual(ExitSafeContext.Refused, refused.Message);
        Assert.IsFalse(ran);
        Assert.AreEqual(0L, context.Dropped);
    }

    /// <summary>Between the window's close and the queue's end, the queue still runs what it takes (on WinUI shown only
    /// indirectly, by the lanes' close of the real app while a read waits; here with the stand-in queue) (the store's
    /// dispose, his held answers on their way to the outbox): the exit drops only what the queue refuses.</summary>
    [TestMethod]
    public void ACallbackThatTheQueueTakesAfterTheExitBeganStillRuns()
    {
        using var queue = new StandInQueue();
        var context = new ExitSafeContext(queue.TryEnqueue);
        queue.Start(context);
        context.BeginExit();
        using var ran = new ManualResetEventSlim();
        SynchronizationContext? on = null;
        context.Post(_ =>
        {
            on = SynchronizationContext.Current;
            ran.Set();
        }, null);
        Assert.IsTrue(ran.Wait(TimeSpan.FromSeconds(10)), "the callback ran");
        Assert.AreSame(context, on, "on the queue's thread, with its context");
        Assert.AreEqual(0L, context.Dropped);
    }

    /// <summary>An async void method of the UI thread that throws after an await: .NET posts its exception to the context,
    /// and a callback that throws on WinUI's queue ended the app with a stowed exception and a crash report. Here it goes
    /// to the app's own end (CrashReports.Ended), on the queue's thread, and nothing comes out of the callback.</summary>
    [TestMethod]
    public void AnAsyncVoidMethodThatThrowsGoesToTheAppsOwnEnd()
    {
        using var queue = new StandInQueue();
        var faults = new ConcurrentQueue<(Exception Fault, SynchronizationContext? On)>();
        var context = new ExitSafeContext(queue.TryEnqueue, fault: e => faults.Enqueue((e, SynchronizationContext.Current)));
        queue.Start(context);
        async void Press()
        {
            await Task.Yield();
            throw new InvalidOperationException("a press of a page");
        }
        Assert.IsTrue(queue.TryEnqueue(Press));
        for (var i = 0; i < 400 && faults.IsEmpty; i++) Thread.Sleep(25);
        queue.End();
        Assert.AreEqual(1, faults.Count, "the app's end took the exception");
        Assert.IsTrue(faults.TryPeek(out var taken));
        Assert.IsInstanceOfType<InvalidOperationException>(taken.Fault);
        Assert.AreSame(context, taken.On, "on the queue's thread");
        Assert.IsTrue(queue.Thrown.IsEmpty, "nothing came out of the queue's callback");
    }

    /// <summary>A callback that the app gives WinUI's queue itself (a store's change, a timer's tick) and that throws: WinUI
    /// raises no UnhandledException for it and ends the app with a stowed exception and a crash report, with no last act.
    /// Through the one wrapper it goes to the app's own end: the line, the last acts, then the end with exit code 70, and
    /// nothing comes out of the queue's callback. After the exit began, a callback does not run: the window closed, and its
    /// parts can throw.</summary>
    [TestMethod]
    public void ACallbackOfTheQueueThatThrowsEndsWith70AndAfterTheExitNoneRuns()
    {
        using var queue = new StandInQueue();
        queue.Start(new ExitSafeContext(queue.TryEnqueue));
        var acts = new LastActs();
        var order = new ConcurrentQueue<string>();
        acts.Add(() => order.Enqueue("act"));
        var exiting = false;
        void Fault(Exception e) =>
            CrashReports.Ended("app", e, (_, _) => order.Enqueue("line"), code => order.Enqueue("end " + code), acts, TimeSpan.FromSeconds(10));
        using var done = new ManualResetEventSlim();
        Assert.IsTrue(queue.TryEnqueue(() => QueueGuard.Run(() => throw new InvalidOperationException("a page's change"), Fault, () => exiting)));
        Assert.IsTrue(queue.TryEnqueue(() => { exiting = true; done.Set(); }));
        Assert.IsTrue(done.Wait(TimeSpan.FromSeconds(10)));
        var ran = false;
        Assert.IsTrue(queue.TryEnqueue(() => QueueGuard.Run(() => { ran = true; throw new InvalidOperationException("a closed page"); }, Fault, () => exiting)));
        queue.End();
        CollectionAssert.AreEqual(new[] { "line", "act", "end 70" }, order.ToArray());
        Assert.IsFalse(ran, "after the exit began, the callback did not run");
        Assert.IsTrue(queue.Thrown.IsEmpty, "nothing came out of the queue's callbacks");
    }

    /// <summary>A callback of the queue that throws as the exit begins (the window closed while it ran) is dropped with its
    /// one line of update.log, and ends nothing.</summary>
    [TestMethod]
    public void ACallbackOfTheQueueThatThrowsAsTheExitBeginsIsDroppedWithItsLine()
    {
        var exiting = false;
        var faults = new List<Exception>();
        var lines = new List<string>();
        QueueGuard.Run(() =>
        {
            exiting = true;
            throw new InvalidOperationException("a closed page");
        }, faults.Add, () => exiting, null, e => CrashReports.Dropped("app", "a callback of the queue", e, (_, line) => lines.Add(line), new LineCap(20)));
        Assert.AreEqual(0, faults.Count, "no end of the app");
        Assert.AreEqual(1, lines.Count);
        StringAssert.Contains(lines[0], "a callback of the queue threw");
        StringAssert.Contains(lines[0], "System.InvalidOperationException");
        Assert.IsFalse(lines[0].Contains("a closed page", StringComparison.Ordinal));
    }

    /// <summary>An async void method's throw that comes after the queue ended (such as a page's method whose read failed
    /// after the close): the method throws on a pool thread, .NET posts its throw to the context, the ended queue
    /// refuses the post, and the context writes its line, not nothing.</summary>
    [TestMethod]
    public void AnAsyncVoidThrowThatTheEndedQueueRefusesHasItsLine()
    {
        using var queue = new StandInQueue();
        var dropped = new ConcurrentQueue<Exception>();
        var context = new ExitSafeContext(queue.TryEnqueue, dropped: dropped.Enqueue);
        queue.Start(context);
        var gate = new TaskCompletionSource();
        async void Close()
        {
            await gate.Task.ConfigureAwait(false);
            throw new InvalidOperationException("the outbox");
        }
        Assert.IsTrue(queue.TryEnqueue(Close));
        context.BeginExit();
        queue.End();
        Task.Run(gate.SetResult).Wait();
        for (var i = 0; i < 400 && dropped.IsEmpty; i++) Thread.Sleep(25);
        Assert.AreEqual(1, dropped.Count, "its line");
        Assert.IsTrue(dropped.TryPeek(out var thrown));
        Assert.IsInstanceOfType<InvalidOperationException>(thrown);
        Assert.AreEqual(1L, context.Dropped);
    }

    /// <summary>The lines of drops share the run's cap with the tasks' exceptions that nobody read, and a cancel, which a
    /// normal close makes, writes none: a close never fills the log.</summary>
    [TestMethod]
    public void TheDropsLinesHaveTheRunsCapAndACancelWritesNone()
    {
        var lines = new List<string>();
        var cap = new LineCap(3);
        CrashReports.Unobserved("app", new UnobservedTaskExceptionEventArgs(new AggregateException(new InvalidOperationException())),
                                (_, line) => lines.Add(line), cap);
        for (var i = 0; i < 4; i++) CrashReports.Dropped("app", "a continuation", new InvalidOperationException(), (_, line) => lines.Add(line), cap);
        Assert.AreEqual(4, lines.Count, "one cap for both kinds: three lines, and one that says that the next are not written");
        StringAssert.Contains(lines[3], "not written");
        var none = new List<string>();
        CrashReports.Dropped("app", "a continuation", new TaskCanceledException(), (_, line) => none.Add(line), new LineCap(2));
        CrashReports.Dropped("app", "a continuation", new OperationCanceledException(), (_, line) => none.Add(line), new LineCap(2));
        Assert.AreEqual(0, none.Count);
    }

    /// <summary>The line of an exception stays within its bound also while it is built: a deep stack is cut, not written
    /// whole and then cut.</summary>
    [TestMethod]
    public void TheDescriptionOfADeepStackStaysWithinItsBound()
    {
        Exception? fault = null;
        try { Deep(1200); }
        catch (InvalidOperationException e) { fault = e; }
        Assert.IsNotNull(fault);
        var stack = new System.Diagnostics.StackTrace(fault, false).ToString().Length;
        Assert.IsTrue(stack > CrashReports.LineMost, $"the stack ({stack}) is longer than the bound");
        var length = CrashReports.Describe(fault).Length;
        Assert.IsTrue(length <= CrashReports.LineMost + 200, $"the description is {length} characters");
    }

    private static int Deep(int n) => n == 0 ? throw new InvalidOperationException("deep") : Deep(n - 1) + 1;

    /// <summary>The end comes also when the line cannot be written (an OutOfMemoryException there), and the last acts still
    /// run: else the exception went on, the acts did not run, and event 1026 and a crash report came back.</summary>
    [TestMethod]
    public void TheEndComesAlsoWhenItsLineCannotBeWritten()
    {
        var order = new List<string>();
        var acts = new LastActs();
        acts.Add(() => { lock (order) order.Add("act"); });
        try
        {
            CrashReports.Ended("app", new InvalidOperationException(), (_, _) => throw new OutOfMemoryException(),
                               code => { lock (order) order.Add("end " + code); }, acts, TimeSpan.FromSeconds(10));
        }
        catch (OutOfMemoryException)
        {
        }
        CollectionAssert.AreEqual(new[] { "act", "end " + CrashReports.FaultExit }, order, "the last acts ran, and the end came");
    }

    /// <summary>After the exit began, a continuation can touch the closed window's parts (a page's async void method whose
    /// read ended at the close): its throw is dropped, and does not end a normal close with exit code 70 and a false line
    /// of a crash; its one line of update.log, with none of its words, is its record also in a release build.</summary>
    [TestMethod]
    public void AContinuationThatThrowsAfterTheExitBeganIsDroppedAndEndsNothing()
    {
        using var queue = new StandInQueue();
        var faults = new ConcurrentQueue<Exception>();
        var notes = new ConcurrentQueue<string>();
        var lines = new ConcurrentQueue<string>();
        var context = new ExitSafeContext(queue.TryEnqueue, notes.Enqueue, faults.Enqueue,
                                          e => CrashReports.Dropped("app", "a continuation", e, (_, line) => lines.Enqueue(line), new LineCap(20)));
        queue.Start(context);
        context.BeginExit();
        using var ran = new ManualResetEventSlim();
        context.Post(_ =>
        {
            ran.Set();
            throw new InvalidOperationException("a closed page");
        }, null);
        Assert.IsTrue(ran.Wait(TimeSpan.FromSeconds(10)));
        queue.End();
        Assert.IsTrue(faults.IsEmpty, "no end of the app at a normal close");
        Assert.AreEqual(1, notes.Count, "the proofs' log notes the drop");
        Assert.IsTrue(queue.Thrown.IsEmpty, "nothing came out of the queue's callback");
        Assert.AreEqual(1, lines.Count, "the drop's one line of update.log, its record in a release build");
        Assert.IsTrue(lines.TryPeek(out var line));
        StringAssert.Contains(line, "dropped");
        StringAssert.Contains(line, "System.InvalidOperationException");
        Assert.IsFalse(line.Contains("a closed page", StringComparison.Ordinal), "none of its words");
    }

    /// <summary>**The store's dispose's throw at the window's close is its line** (<see cref="DisposeEnd.Ended"/>, which
    /// the window's first Closed handler gives the dispose's task; the release route): a task that is faulted at once (the
    /// store's own route, a held answer that threw) writes its line before the call returns, while WinUI's queue still
    /// runs; one that faults later on the thread pool writes it then; a clean end writes none. Bugs that this catches:
    /// Ended with no catch (the fault stays in a task that nobody reads, and a held answer's line is lost), or a line that
    /// waits for the queue. The handler's own call of Ended is the source rule's (TheAppsStartAndExitAreWired).</summary>
    [TestMethod]
    public async Task TheDisposesThrowIsItsLineAtOnceOrLater()
    {
        var lines = new ConcurrentQueue<Exception>();
        var once = DisposeEnd.Ended(ValueTask.FromException(new InvalidOperationException("a held answer")), lines.Enqueue);
        Assert.AreEqual(1, lines.Count, "written before the call returned");
        Assert.IsTrue(once.IsCompletedSuccessfully, "nothing left in the task");
        await DisposeEnd.Ended(ValueTask.CompletedTask, lines.Enqueue);
        Assert.AreEqual(1, lines.Count, "a clean end writes none");
        var later = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var waiting = DisposeEnd.Ended(new ValueTask(later.Task), lines.Enqueue);
        Assert.AreEqual(1, lines.Count, "nothing before the fault");
        _ = Task.Run(() => later.SetException(new IOException("the client's end")));
        await waiting.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.AreEqual(2, lines.Count, "the later fault's line");
        Assert.IsInstanceOfType<IOException>(lines.Last());
    }

    // ------------------------------------------------------------------ no crash report leaves the PC

    /// <summary>Each program's file name goes out of Windows Error Reporting's reports before its other work, after the
    /// flag of no heap, so that a crash in that work sends no report; each name whose value the start made is recorded for
    /// the removal. The real start (First of two arguments) runs this same body.</summary>
    [TestMethod]
    public void TheStartTakesItsFileNameOutOfCrashReportsBeforeItsProgramRuns()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "install"));
        var wer = new StandInWer();
        var setup = Path.Combine(scratch, "Downloads", "Founderizer-Setup-0.2.1-x64.exe");
        var code = CrashReports.First("setup", () =>
        {
            wer.Calls.Add("program");
            return 5;
        }, wer, setup, folder);
        Assert.AreEqual(5, code);
        CollectionAssert.AreEqual(new[] { "no heap", "add Founderizer-Setup-0.2.1-x64.exe", "program" }, wer.Calls);
        CollectionAssert.AreEqual(new[] { "Founderizer-Setup-0.2.1-x64.exe" }, CrashReports.Recorded(folder).ToArray());

        CrashReports.First("launcher", () => 0, wer, Path.Combine(folder.Root, InstallFolder.LauncherName), folder);
        Assert.IsTrue(wer.Has(InstallFolder.LauncherName));
        CollectionAssert.AreEqual(new[] { "Founderizer-Setup-0.2.1-x64.exe", InstallFolder.LauncherName }, CrashReports.Recorded(folder).ToArray());
        Assert.IsFalse(File.Exists(folder.LogFile), "a start that Windows took writes no line");
    }

    /// <summary>A refusal of Windows (no right, no wer.dll) stops nothing: the program runs, and the failure is one line of
    /// the app's own log.</summary>
    [TestMethod]
    public void AnExclusionThatWindowsRefusesStopsNothingAndIsOneLineOfTheLog()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "install"));
        var app = Path.Combine(scratch, InstallFolder.AppName);
        var ran = 0;
        var refused = new StandInWer { Answer = unchecked((int)0x80070005) };
        Assert.AreEqual(7, CrashReports.First("app", () => { ran++; return 7; }, refused, app, folder));
        var missing = new StandInWer { Fault = new DllNotFoundException("wer.dll") };
        Assert.AreEqual(7, CrashReports.First("app", () => { ran++; return 7; }, missing, app, folder));
        Assert.AreEqual(2, ran);
        var lines = File.ReadAllLines(folder.LogFile);
        Assert.AreEqual(2, lines.Length);
        StringAssert.Contains(lines[0], InstallFolder.AppName);
        StringAssert.Contains(lines[0], "0x80070005");
        StringAssert.Contains(lines[1], nameof(DllNotFoundException));
        Assert.AreEqual(0, CrashReports.Recorded(folder).Count);
    }

    /// <summary>A read of the value that fails once, before the exclusion, stops nothing: the exclusion still goes, and the
    /// record keeps nothing, as the value may be another program's; one line says that the removal leaves it.</summary>
    [TestMethod]
    public void AReadThatFailsBeforeTheExclusionStopsNothing()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "install"));
        var wer = new StandInWer { FirstHasFault = new UnauthorizedAccessException("the key") };
        Assert.AreEqual(3, CrashReports.First("app", () => 3, wer, Path.Combine(scratch, InstallFolder.AppName), folder));
        CollectionAssert.AreEqual(new[] { "no heap", "add " + InstallFolder.AppName }, wer.Calls);
        Assert.IsTrue(wer.Has(InstallFolder.AppName));
        Assert.AreEqual(0, CrashReports.Recorded(folder).Count);
        var lines = File.ReadAllLines(folder.LogFile);
        Assert.AreEqual(1, lines.Length);
        StringAssert.Contains(lines[0], "could not be read before");
        StringAssert.Contains(lines[0], "the removal leaves its value");
    }

    /// <summary>Windows says S_OK and no value of this user is there (a machine policy that takes it away, a wrong hive): a
    /// line says that a crash can still send a report, and the record keeps nothing.</summary>
    [TestMethod]
    public void AnExclusionWithNoValueAfterItsSOkSaysSo()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "install"));
        var wer = new StandInWer { AddsNoValue = true };
        CrashReports.First("app", () => 0, wer, Path.Combine(scratch, InstallFolder.AppName), folder);
        Assert.AreEqual(0, CrashReports.Recorded(folder).Count);
        var lines = File.ReadAllLines(folder.LogFile);
        Assert.AreEqual(1, lines.Length);
        StringAssert.Contains(lines[0], "no value of this user is there");
    }

    /// <summary>No right to the key (a read that fails each time): the exclusion still goes, and the line says that its read
    /// back failed after Windows' S_OK, not that a crash can still send a report.</summary>
    [TestMethod]
    public void AReadBackThatFailsAfterTheExclusionSaysSo()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "install"));
        var wer = new StandInWer { HasFault = new UnauthorizedAccessException("the key") };
        CrashReports.First("app", () => 0, wer, Path.Combine(scratch, InstallFolder.AppName), folder);
        CollectionAssert.AreEqual(new[] { "no heap", "add " + InstallFolder.AppName }, wer.Calls);
        Assert.AreEqual(0, CrashReports.Recorded(folder).Count);
        var lines = File.ReadAllLines(folder.LogFile);
        Assert.AreEqual(1, lines.Length);
        StringAssert.Contains(lines[0], "the read back failed");
        Assert.IsFalse(lines[0].Contains("can still send a report", StringComparison.Ordinal));
    }

    /// <summary>Windows' own call keeps the exclusion as a value of this user's part of the registry, named by the file
    /// name, with none of the machine's, and takes it back: the read back of each start and the removal read that value.</summary>
    [TestMethod]
    public void WindowsKeepsAnExclusionAsThisUsersValueOfTheFileNameAndTakesItBack()
    {
        var name = "Founderizer.Tests.Probe-" + Guid.NewGuid().ToString("N")[..8] + ".exe";
        try
        {
            Assert.AreEqual(0, CrashReports.Windows.NoHeap(), "WerSetFlags of no heap, for this process");
            Assert.AreEqual(0, CrashReports.Windows.Add(name));
            using (var key = Registry.CurrentUser.OpenSubKey(CrashReports.ExcludedKey))
                Assert.IsNotNull(key?.GetValue(name), "the user's own value, named by the file name");
            using (var machine = Registry.LocalMachine.OpenSubKey(CrashReports.ExcludedKey))
                Assert.IsNull(machine?.GetValue(name), "no value of the machine");
            Assert.IsTrue(CrashReports.Windows.Has(name));
            Assert.AreEqual(0, CrashReports.Windows.Remove(name));
            Assert.IsFalse(CrashReports.Windows.Has(name));
        }
        finally
        {
            using var key = Registry.CurrentUser.OpenSubKey(CrashReports.ExcludedKey, writable: true);
            key?.DeleteValue(name, throwOnMissingValue: false);
        }
    }

    /// <summary>The removal leaves no value that the app's own programs made behind, the setup's recorded name included,
    /// and touches no value of another program, also one of the app's file name that another program set before.</summary>
    [TestMethod]
    public void TheRemovalTakesAwayTheValuesOfTheAppsOwnProgramsAndNoOther()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "install"));
        var wer = new StandInWer();
        wer.Values.Add(InstallFolder.AppName);
        foreach (var exe in new[] { InstallFolder.AppName, InstallFolder.LauncherName, "Founderizer-Setup-0.2.1-x64.exe" })
            CrashReports.First("setup", () => 0, wer, Path.Combine(scratch, exe), folder);
        wer.Values.Add("Other.exe");
        CrashReports.RemoveAll(wer, folder);
        CollectionAssert.AreEquivalent(new[] { InstallFolder.AppName, "Other.exe" }, wer.Values.ToArray());
        Assert.IsFalse(File.Exists(Path.Combine(folder.Root, CrashReports.RecordName)));
    }

    /// <summary>Bug: a setup that installs nothing (a refused build, a manifest of another key) leaves its value in
    /// WER's excluded programs, and with no install there is no removal to take it away; or it takes away a value that
    /// was there before its start (another program's, or a person's), or the record's other lines.</summary>
    [TestMethod]
    public void ASetupThatInstallsNothingTakesBackOnlyTheValueThatItsOwnStartSet()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "install"));
        var wer = new StandInWer();
        CrashReports.First("launcher", () => 0, wer, Path.Combine(scratch, InstallFolder.LauncherName), folder);
        var setup = Path.Combine(scratch, "Downloads", "Founderizer-Tester-Setup-x64.exe");
        CrashReports.First("setup", () => 0, wer, setup, folder);
        Assert.AreEqual("Founderizer-Tester-Setup-x64.exe", CrashReports.AddedByThisStart);
        CrashReports.TakeBack("setup", wer, folder);
        CollectionAssert.AreEquivalent(new[] { InstallFolder.LauncherName }, wer.Values.ToArray());
        CollectionAssert.AreEqual(new[] { InstallFolder.LauncherName }, CrashReports.Recorded(folder).ToArray());
        StringAssert.Contains(File.ReadAllText(folder.LogFile), "this setup installed nothing");

        // A value that was there before the setup's start stays, whoever set it.
        wer.Values.Add("Founderizer-Tester-Setup-arm64.exe");
        CrashReports.First("setup", () => 0, wer, Path.Combine(scratch, "Founderizer-Tester-Setup-arm64.exe"), folder);
        Assert.IsNull(CrashReports.AddedByThisStart);
        CrashReports.TakeBack("setup", wer, folder);
        CollectionAssert.AreEquivalent(new[] { InstallFolder.LauncherName, "Founderizer-Tester-Setup-arm64.exe" }, wer.Values.ToArray());
    }

    // ------------------------------------------------------------------ an exception that nothing caught

    /// <summary>The line of an exception that nothing caught names its types and frames and none of its words (a
    /// message can hold the hub's address, a person's name or a path), and the end comes after the line.</summary>
    [TestMethod]
    public void AnExceptionThatNothingCaughtEndsTheProcessAfterALineWithNoneOfItsWords()
    {
        Exception? fault = null;
        try { Throw(); }
        catch (InvalidOperationException e) { fault = e; }
        var lines = new List<string>();
        var ends = new List<int>();
        CrashReports.Ended("app", fault, (who, line) => lines.Add(who + ": " + line), code =>
        {
            Assert.AreEqual(1, lines.Count, "the line comes before the end");
            ends.Add(code);
        });
        CollectionAssert.AreEqual(new[] { CrashReports.FaultExit }, ends);
        Assert.AreEqual(1, lines.Count);
        StringAssert.Contains(lines[0], "System.InvalidOperationException");
        StringAssert.Contains(lines[0], "System.IO.IOException");
        StringAssert.Contains(lines[0], nameof(Throw));
        foreach (var word in new[] { "hub.example.test", "Ada", "Lovelace", @"C:\Users" })
            Assert.IsFalse(lines[0].Contains(word, StringComparison.Ordinal), word);
    }

    /// <summary>A task's exception that nobody read ends nothing and is a line with none of its words, up to the run's cap
    /// and one line more: a fault that comes again and again does not fill the log.</summary>
    [TestMethod]
    public void TheLinesOfTasksExceptionsThatNobodyReadStopAtTheirCap()
    {
        var lines = new List<string>();
        var cap = new LineCap(3);
        for (var i = 0; i < 6; i++)
        {
            var fault = new UnobservedTaskExceptionEventArgs(new AggregateException(new InvalidOperationException("https://hub.example.test/")));
            CrashReports.Unobserved("app", fault, (_, line) => lines.Add(line), cap);
            Assert.IsTrue(fault.Observed);
        }
        Assert.AreEqual(4, lines.Count);
        StringAssert.Contains(lines[0], "System.InvalidOperationException");
        StringAssert.Contains(lines[3], "not written");
        Assert.IsFalse(lines.Any(l => l.Contains("hub.example.test", StringComparison.Ordinal)));
    }

    /// <summary>The last acts (an artifact page's clipboard, later) run after the line and before the end, each once,
    /// also when the end comes twice, on a thread of their own with no context: no act runs on the UI thread that may
    /// be the one that ends.</summary>
    [TestMethod]
    public void TheLastActsRunOnceEachAfterTheLineAndBeforeTheEnd()
    {
        var acts = new LastActs();
        var order = new ConcurrentQueue<string>();
        var caller = Environment.CurrentManagedThreadId;
        var offTheCaller = false;
        SynchronizationContext? context = new ExitSafeContext(_ => true);
        acts.Add(() =>
        {
            offTheCaller = Environment.CurrentManagedThreadId != caller;
            context = SynchronizationContext.Current;
            order.Enqueue("first act");
        });
        acts.Add(() => order.Enqueue("second act"));
        for (var i = 0; i < 2; i++)
            CrashReports.Ended("app", new InvalidOperationException(), (_, _) => order.Enqueue("line"), _ => order.Enqueue("end"),
                               acts, TimeSpan.FromSeconds(10));
        CollectionAssert.AreEqual(new[] { "line", "first act", "second act", "end", "line", "end" }, order.ToArray());
        Assert.IsTrue(offTheCaller, "the acts run on a thread of their own");
        Assert.IsNull(context, "with no context of the UI");
    }

    /// <summary>An act that throws stops neither the next act nor the end.</summary>
    [TestMethod]
    public void AnActThatThrowsStopsNeitherTheNextActNorTheEnd()
    {
        var acts = new LastActs();
        var order = new ConcurrentQueue<string>();
        acts.Add(() => throw new InvalidOperationException("the clipboard is held"));
        acts.Add(() => order.Enqueue("second act"));
        CrashReports.Ended("app", new InvalidOperationException(), (_, _) => { }, _ => order.Enqueue("end"), acts, TimeSpan.FromSeconds(10));
        CollectionAssert.AreEqual(new[] { "second act", "end" }, order.ToArray());
    }

    /// <summary>An act that does not end holds the end for the list's one bound only: a crash never leaves a process
    /// that hangs.</summary>
    [TestMethod]
    public void TheLastActsHoldTheEndForTheirBoundOnly()
    {
        Assert.AreEqual(TimeSpan.FromSeconds(2), LastActs.Bound);
        var acts = new LastActs();
        using var release = new ManualResetEventSlim();
        acts.Add(() => release.Wait(TimeSpan.FromSeconds(20)));
        var ended = false;
        var clock = System.Diagnostics.Stopwatch.StartNew();
        CrashReports.Ended("app", new InvalidOperationException(), (_, _) => { }, _ => ended = true, acts, TimeSpan.FromMilliseconds(300));
        clock.Stop();
        release.Set();
        Assert.IsTrue(ended);
        Assert.IsTrue(clock.Elapsed < TimeSpan.FromSeconds(10), $"the end came after {clock.Elapsed}");
    }

    private static void Throw()
    {
        try
        {
            throw new IOException(@"C:\Users\ada\Documents\notes.txt");
        }
        catch (IOException inner)
        {
            throw new InvalidOperationException("https://hub.example.test/ for Ada Lovelace", inner);
        }
    }

    // ------------------------------------------------------------------ the stand-ins

    /// <summary>A stand-in of the window's DispatcherQueue: one thread that runs its callbacks in order with the
    /// context, and that refuses each callback after its end, as WinUI's queue does after the app's exit.</summary>
    private sealed class StandInQueue : IDisposable
    {
        private readonly BlockingCollection<Action> work = new();
        private readonly object gate = new();
        private Thread? thread;
        private bool ended;

        /// <summary>The exceptions that came out of a callback: WinUI's queue ends the process at each one (0xC000027B).</summary>
        public readonly ConcurrentQueue<Exception> Thrown = new();

        public void Start(SynchronizationContext context)
        {
            thread = new Thread(() =>
            {
                SynchronizationContext.SetSynchronizationContext(context);
                foreach (var callback in work.GetConsumingEnumerable())
                {
                    try { callback(); }
                    catch (Exception e) { Thrown.Enqueue(e); }
                }
            }) { IsBackground = true };
            thread.Start();
        }

        public bool TryEnqueue(Action callback)
        {
            lock (gate)
            {
                if (ended) return false;
                work.Add(callback);
                return true;
            }
        }

        /// <summary>The queue runs the callbacks that it took, and refuses each later one.</summary>
        public void End()
        {
            lock (gate)
            {
                if (ended) return;
                ended = true;
                work.CompleteAdding();
            }
            thread?.Join(TimeSpan.FromSeconds(10));
        }

        public void Dispose()
        {
            End();
            work.Dispose();
        }
    }

    /// <summary>A stand-in of Windows Error Reporting's list of this user.</summary>
    private sealed class StandInWer : IWerExclusions
    {
        public readonly List<string> Calls = new();
        public readonly HashSet<string> Values = new(StringComparer.OrdinalIgnoreCase);
        public int Answer { get; init; }
        public Exception? Fault { get; init; }
        public Exception? FirstHasFault { get; set; }
        public Exception? HasFault { get; set; }
        public bool AddsNoValue { get; init; }

        public int Add(string name)
        {
            if (Fault is not null) throw Fault;
            Calls.Add("add " + name);
            if (Answer == 0 && !AddsNoValue) Values.Add(name);
            return Answer;
        }

        public int Remove(string name)
        {
            Calls.Add("remove " + name);
            Values.Remove(name);
            return 0;
        }

        public bool Has(string name)
        {
            if (FirstHasFault is { } fault)
            {
                FirstHasFault = null;
                throw fault;
            }
            if (HasFault is { } always) throw always;
            return Values.Contains(name);
        }

        public int NoHeap()
        {
            Calls.Add("no heap");
            return 0;
        }
    }
}
