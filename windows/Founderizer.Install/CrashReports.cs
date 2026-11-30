using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32;

namespace Founderizer.Install;

/// <summary>**No crash report leaves the PC** (PC piece E1). A crash report of Windows Error Reporting (WER) can hold
/// parts of the process's memory (a key in use, a chat's words), and WER sends it to Microsoft
/// (watson.events.data.microsoft.com). So each program of the app's own (Founderizer.App.exe, the launcher
/// Founderizer.exe, and the setup, which is the launcher with a build inside) takes its own file name out of WER's
/// reports at each start, before any other work: <c>WerAddExcludedApplication(name, bAllUsers: false)</c>, a value of
/// this user only (HKCU\<see cref="ExcludedKey"/>), with no administrator, no value of the machine and no change of a
/// service. The start reads the value back; a failure stops nothing and is one line of the app's own log
/// (update.log in the user's install folder). The removal takes each such value away again (<see cref="RemoveAll"/>).
///
/// **WER matches by the file name only**: each other program with the same file name is out of WER's reports for this
/// user too, and a copy of the app under another name is not. The names are the app's own (Founderizer.App.exe,
/// Founderizer.exe, Founderizer-Setup-&lt;version&gt;-&lt;arch&gt;.exe), which no other program is likely to have.
///
/// **And no crash text in Windows' event log** (<see cref="Watch"/>): an exception that nothing caught would end the
/// process with event 1026 of ".NET Runtime" in the Application log, which each user of the PC can read, with the
/// exception's words and stack. The app's top-level handlers write one line to its own log, with the exception's types
/// and frames and none of its words (a message can hold a hub's address or a person's name), and end the process with
/// TerminateProcess: no event 1026, no event 1025 (which Environment.FailFast writes), and no report.</summary>
public static partial class CrashReports
{
    /// <summary>The key of WER's excluded programs, under HKEY_CURRENT_USER.</summary>
    public const string ExcludedKey = @"Software\Microsoft\Windows\Windows Error Reporting\ExcludedApplications";

    /// <summary>The file in the install folder with each other name that a start took out of WER's reports (the setup's
    /// own name, which has its version, and a copy of a program under another name): the removal takes their values
    /// away too, and only those.</summary>
    public const string RecordName = "crash-reports-off";

    /// <summary>The exit code of a process that an exception that nothing caught ended.</summary>
    public const int FaultExit = 70;

    /// <summary>Windows' own WER and the user's part of the registry.</summary>
    public static IWerExclusions Windows { get; } = new WindowsExclusions();

    /// <summary>The start of a program with a Main of its own: the one body of each start (the next <c>First</c>) with
    /// Windows' own WER, this process's file, the user's install folder and the real handlers.</summary>
    public static int First(string who, Func<int> program)
    {
        var folder = InstallFolder.ForUser();
        return First(who, program, Windows, Environment.ProcessPath, folder, () => Watch(who, folder));
    }

    /// <summary>The start of this process's program with no Main of its own (the app's module initializer): the same
    /// start, with nothing after it.</summary>
    public static void Begin(string who) => First(who, () => 0);

    /// <summary>**The one body of each start**, before any other work: no heap in a report that WER still makes
    /// (<see cref="KeepHeapOut"/>), this program's file name out of WER's reports for this user
    /// (<see cref="Exclude"/>), then the handlers (<paramref name="watch"/>: the real start's <see cref="Watch"/>; a test
    /// gives none), then the program.</summary>
    public static int First(string who, Func<int> program, IWerExclusions wer, string? exe, InstallFolder folder, Action? watch = null)
    {
        KeepHeapOut(who, wer, folder);
        Exclude(who, wer, exe, folder);
        watch?.Invoke();
        return program();
    }

    /// <summary>**A second layer** (Door, 28 November 2026): WerSetFlags(WER_FAULT_REPORTING_FLAG_NOHEAP) for this process,
    /// with no registry value and no right: by Windows' rule for the flag (not measured), a report that WER still makes
    /// of a crash that no handler of the app takes (a native fast fail, an access violation in native code) carries no
    /// heap dump; the memory that the stacks point to can still hold small parts of data. A failure is one line of the
    /// log.</summary>
    public static void KeepHeapOut(string who, IWerExclusions wer, InstallFolder folder)
    {
        try
        {
            var result = wer.NoHeap();
            if (result != 0)
                folder.Log(who, $"Windows Error Reporting did not take the flag of no heap (0x{result.ToString("X8", CultureInfo.InvariantCulture)})");
        }
        catch (Exception e)
        {
            folder.Log(who, $"Windows Error Reporting did not take the flag of no heap ({e.GetType().Name})");
        }
    }

    /// <summary>Takes the file name of <paramref name="exe"/> out of WER's reports for this user, and reads it back. A
    /// name whose value was not there before goes into the folder's record, so that the removal takes away only the
    /// values that the app's own programs made; a value that another program set stays. When the value cannot be read
    /// before or after, the record keeps nothing, and a line says that the removal leaves the value. Nothing here throws:
    /// a failure is one line of the log.</summary>
    public static void Exclude(string who, IWerExclusions wer, string? exe, InstallFolder folder)
    {
        AddedByThisStart = null;
        var name = Path.GetFileName(exe ?? "");
        if (name.Length == 0)
        {
            folder.Log(who, "Windows did not say this program's file, so Windows Error Reporting can still send a report of its crash");
            return;
        }
        // A name that an earlier start recorded: the removal takes it whatever this start reads.
        var recorded = Recorded(folder).Contains(name, StringComparer.OrdinalIgnoreCase);
        // The value of before: a read that fails counts as there, so that the record keeps nothing, and the exclusion
        // still goes on.
        bool before;
        var unread = false;
        try
        {
            before = wer.Has(name);
        }
        catch (Exception)
        {
            before = true;
            unread = true;
        }
        int result;
        try
        {
            result = wer.Add(name);
        }
        catch (Exception e)
        {
            folder.Log(who, $"Windows Error Reporting did not take {name} out of its reports for this user ({e.GetType().Name}): " +
                            "a crash of it can still send a report");
            return;
        }
        if (result != 0)
        {
            folder.Log(who, $"Windows Error Reporting did not take {name} out of its reports for this user " +
                            $"(0x{result.ToString("X8", CultureInfo.InvariantCulture)}): a crash of it can still send a report");
            return;
        }
        bool back;
        try
        {
            back = wer.Has(name);
        }
        catch (Exception e)
        {
            folder.Log(who, $"Windows Error Reporting took {name} out of its reports for this user (S_OK), but the read back " +
                            $"failed ({e.GetType().Name})" + (recorded ? "" : "; the record of it for the removal was not written: the removal leaves its value"));
            return;
        }
        if (!back)
        {
            folder.Log(who, $"Windows Error Reporting said S_OK for {name}, but no value of this user is there: a crash of it " +
                            "can still send a report");
            return;
        }
        if (unread)
        {
            if (!recorded)
                folder.Log(who, $"{name} is out of Windows Error Reporting's reports for this user, but its value could not be read " +
                                "before, so the record of it for the removal was not written: the removal leaves its value");
            return;
        }
        if (before) return;
        AddedByThisStart = name;
        try
        {
            var kept = Recorded(folder);
            if (!kept.Contains(name, StringComparer.OrdinalIgnoreCase))
                InstallFolder.WriteBytes(Path.Combine(folder.Root, RecordName),
                                         Encoding.UTF8.GetBytes(string.Concat(kept.Append(name).Select(n => n + "\n"))));
        }
        catch (Exception e)
        {
            folder.Log(who, $"{name} is out of Windows Error Reporting's reports for this user, but the record of it for the " +
                            $"removal was not written ({e.GetType().Name}): the removal leaves its value");
        }
    }

    /// <summary>The name whose value this process's start set (it was not there before), or null: only a setup that
    /// refuses gives it back (<see cref="TakeBack"/>).</summary>
    public static string? AddedByThisStart { get; private set; }

    /// <summary>**A setup that installs nothing takes back the value that its own start set** (T1, the Windows
    /// coordinator's readers, 30 November 2026): no install, and so no removal, would ever take it away. Only that one
    /// value goes, and its line of the record; a value that was there before the start stays, whoever set it. Nothing here
    /// throws: a failure is one line of the log.</summary>
    public static void TakeBack(string who, IWerExclusions wer, InstallFolder folder)
    {
        if (AddedByThisStart is not { } name) return;
        AddedByThisStart = null;
        try
        {
            var result = wer.Remove(name);
            if (result != 0)
            {
                folder.Log(who, $"Windows Error Reporting did not take back {name} (0x{result.ToString("X8", CultureInfo.InvariantCulture)}): " +
                                "its value of this user stays");
                return;
            }
        }
        catch (Exception e)
        {
            folder.Log(who, $"Windows Error Reporting did not take back {name} ({e.GetType().Name}): its value of this user stays");
            return;
        }
        try
        {
            var path = Path.Combine(folder.Root, RecordName);
            var kept = Recorded(folder).Where(n => !n.Equals(name, StringComparison.OrdinalIgnoreCase)).ToList();
            if (kept.Count > 0) InstallFolder.WriteBytes(path, Encoding.UTF8.GetBytes(string.Concat(kept.Select(n => n + "\n"))));
            else if (File.Exists(path)) File.Delete(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
        }
        folder.Log(who, $"this setup installed nothing, so {name} is in Windows Error Reporting's reports for this user again, as " +
                        "before its start");
    }

    /// <summary>**The removal's part** (the launcher's <c>--uninstall</c>): the value of each name of the record (the
    /// values that the app's own programs made) goes, and then the record; a value of any other name stays. Nothing here
    /// throws.</summary>
    public static void RemoveAll(IWerExclusions wer, InstallFolder folder)
    {
        foreach (var name in Recorded(folder))
        {
            try
            {
                if (wer.Has(name)) wer.Remove(name);
            }
            catch (Exception)
            {
            }
        }
        try
        {
            File.Delete(Path.Combine(folder.Root, RecordName));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
        }
    }

    /// <summary>The names of the folder's record, one each line.</summary>
    public static IReadOnlyList<string> Recorded(InstallFolder folder)
    {
        try
        {
            var path = Path.Combine(folder.Root, RecordName);
            if (!File.Exists(path)) return [];
            return File.ReadAllLines(path, Encoding.UTF8).Select(l => l.Trim()).Where(l => l.Length > 0 && Path.GetFileName(l) == l)
                       .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return [];
        }
    }

    // ------------------------------------------------------------------ an exception that nothing caught

    /// <summary>The handlers of the process's top level: an exception that nothing caught on any thread
    /// (<see cref="AppDomain.UnhandledException"/>) ends the process after its line (<see cref="Ended"/>); a task's
    /// exception that nobody read (<see cref="TaskScheduler.UnobservedTaskException"/>) ends nothing, as before, and is a
    /// line too. The window adds WinUI's own (<c>Application.UnhandledException</c>), which calls <see cref="Ended"/>.</summary>
    public static void Watch(string who, InstallFolder folder)
    {
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Ended(who, e.ExceptionObject, folder.Log, End);
        TaskScheduler.UnobservedTaskException += (_, e) => Unobserved(who, e, folder.Log, Lines);
    }

    /// <summary>The most lines of exceptions that end nothing (tasks' exceptions that nobody read, throws dropped after the
    /// exit began), in one run of a process: a fault that comes again and again does not fill the log.</summary>
    public const int UnobservedLines = 20;

    /// <summary>The run's one cap of those lines.</summary>
    public static LineCap Lines { get; } = new(UnobservedLines);

    /// <summary>**The end of a process that an exception that nothing caught stops**: one line of the log, with the
    /// exception's types, codes and frames and none of its words; then the process's last acts
    /// (<see cref="LastActs.Process"/>, at most <see cref="LastActs.Bound"/>); then <paramref name="end"/>
    /// (<see cref="End"/>).</summary>
    public static void Ended(string who, object? fault, Action<string, string> log, Action<int> end) =>
        Ended(who, fault, log, end, LastActs.Process, LastActs.Bound);

    /// <summary>The same end with its own list of last acts and its own bound (a test's).</summary>
    public static void Ended(string who, object? fault, Action<string, string> log, Action<int> end, LastActs acts, TimeSpan bound)
    {
        try
        {
            try
            {
                log(who, Cut("an exception that nothing caught ended it, with no crash report and no event of Windows' log: " +
                             (fault is Exception e ? Describe(e) : "a fault that is no exception")));
            }
            catch (Exception)
            {
            }
            try
            {
                acts.Run(bound);
            }
            catch (Exception)
            {
            }
        }
        finally
        {
            end(FaultExit);
        }
    }

    /// <summary>The most characters (UTF-16, so 32 KB for ASCII) of one line of an exception; it bounds a line, not the
    /// log (the launcher trims the log to its newest half megabyte at its own start, when it is over one megabyte:
    /// InstallFolder.TrimLog).</summary>
    public const int LineMost = 32 * 1024;

    private static string Cut(string line) => line.Length <= LineMost ? line : line[..LineMost] + " (cut)";

    /// <summary>A task's exception that nobody read: its line, while <paramref name="lines"/> has room, and then one line
    /// that says that the next ones are not written; and it is read, so that nothing else takes it. The process goes on,
    /// as .NET's own rule has it.</summary>
    public static void Unobserved(string who, UnobservedTaskExceptionEventArgs fault, Action<string, string> log, LineCap lines)
    {
        try
        {
            var room = lines.Take();
            if (room > 0) log(who, Cut("a task's exception that nobody read: " + Describe(fault.Exception)));
            else if (room == 0) log(who, "more lines of exceptions: they are not written while this run lasts");
        }
        catch (Exception)
        {
        }
        fault.SetObserved();
    }

    /// <summary>**A throw that the app dropped after its exit began** (<paramref name="what"/>: a continuation of the UI
    /// thread's context, a callback of the queue's wrapper, or the store's dispose, whose throw the window's first Closed
    /// handler takes itself): no crash and no end, but its record, one line of the log with its types and frames and none
    /// of its words. A cancel (an OperationCanceledException, which a
    /// normal close makes; also a TaskCanceledException of an HttpClient's timeout) writes no line; an AggregateException
    /// of cancels only still writes one. The lines share the run's cap with the tasks' exceptions that nobody read
    /// (<see cref="Lines"/>: 20 lines, and then one line that says that the next ones are not written).</summary>
    public static void Dropped(string who, string what, Exception fault, Action<string, string> log) => Dropped(who, what, fault, log, Lines);

    /// <summary>The same with its own cap (a test's).</summary>
    public static void Dropped(string who, string what, Exception fault, Action<string, string> log, LineCap lines)
    {
        if (fault is OperationCanceledException) return;
        try
        {
            var room = lines.Take();
            if (room > 0) log(who, Cut($"after the exit began, {what} threw, and it was dropped: " + Describe(fault)));
            else if (room == 0) log(who, "more lines of exceptions: they are not written while this run lasts");
        }
        catch (Exception)
        {
        }
    }

    /// <summary>An exception's types, HRESULTs and frames, with its inner exceptions, and none of its words: no message,
    /// no data, no file of a frame. Built with the bound of a line (<see cref="LineMost"/>).</summary>
    public static string Describe(Exception fault)
    {
        var text = new StringBuilder();
        Add(text, fault, 0);
        return text.ToString();
    }

    private static void Add(StringBuilder text, Exception e, int depth)
    {
        if (text.Length > LineMost) return;
        if (depth > 0) text.Append(" | inner: ");
        text.Append(e.GetType().FullName).Append(" (0x").Append(e.HResult.ToString("X8", CultureInfo.InvariantCulture)).Append(')');
        var frames = new StackTrace(e, fNeedFileInfo: false).ToString().Trim();
        var room = LineMost - text.Length;
        if (frames.Length > room) frames = frames[..Math.Max(0, room)];
        if (frames.Length > 0) text.Append(": ").Append(frames);
        if (depth >= 4)
        {
            if (e.InnerException is not null) text.Append(" | (inner exceptions past four levels left out)");
            return;
        }
        if (e is AggregateException many)
        {
            foreach (var inner in many.InnerExceptions.Take(4)) Add(text, inner, depth + 1);
            if (many.InnerExceptions.Count > 4) text.Append(" | (").Append(many.InnerExceptions.Count - 4).Append(" more inner exceptions left out)");
        }
        else if (e.InnerException is { } inner)
            Add(text, inner, depth + 1);
    }

    /// <summary>Ends this process at once with <paramref name="code"/>: nothing of .NET runs after it, so it writes no
    /// event and starts no report.</summary>
    public static void End(int code)
    {
        if (TerminateProcess(GetCurrentProcess(), unchecked((uint)code))) Thread.Sleep(Timeout.Infinite);
        Environment.Exit(code);
    }

    [LibraryImport("kernel32.dll")]
    private static partial IntPtr GetCurrentProcess();

    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool TerminateProcess(IntPtr process, uint code);

    [LibraryImport("wer.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int WerAddExcludedApplication(string name, [MarshalAs(UnmanagedType.Bool)] bool allUsers);

    /// <summary>WER_FAULT_REPORTING_FLAG_NOHEAP: a report of this process carries no heap.</summary>
    private const uint NoHeapFlag = 1;

    [LibraryImport("kernel32.dll")]
    private static partial int WerSetFlags(uint flags);

    [LibraryImport("wer.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int WerRemoveExcludedApplication(string name, [MarshalAs(UnmanagedType.Bool)] bool allUsers);

    private sealed class WindowsExclusions : IWerExclusions
    {
        public int Add(string name) => WerAddExcludedApplication(name, allUsers: false);

        public int Remove(string name) => WerRemoveExcludedApplication(name, allUsers: false);

        public int NoHeap() => WerSetFlags(NoHeapFlag);

        public bool Has(string name)
        {
            using var key = Registry.CurrentUser.OpenSubKey(ExcludedKey);
            return key?.GetValue(name) is { } value && (value is not int number || number != 0);
        }
    }
}

/// <summary>**The last acts before the end** of a process that an exception that nothing caught stops
/// (<see cref="CrashReports.Ended"/>): a part of the app that leaves something outside the process for a while (a text
/// on the clipboard that its page wrote, for one) adds one act at its start (<see cref="Add"/>), and the end runs the
/// list after its line of the log and before it ends the process. The rules: each act runs at most once, also when two
/// threads end the process at once; each act is wrapped, so an act that throws stops neither the next act nor the end;
/// the whole list has one bound (<see cref="Bound"/>, 2 seconds), after which the end goes on; and the acts run on a
/// thread of their own with no context, so an act makes no call of the UI (the UI thread may be the one that ends, and
/// waits for the acts), and works with Windows' own calls only. On main no part adds an act yet: the list is empty.</summary>
public sealed class LastActs
{
    /// <summary>The process's one list.</summary>
    public static LastActs Process { get; } = new();

    /// <summary>The time that the whole list may take; the end goes on after it.</summary>
    public static readonly TimeSpan Bound = TimeSpan.FromSeconds(2);

    private readonly List<Once> acts = new();
    private Thread? running;

    /// <summary>Adds one act. An act added after the end began does not run.</summary>
    public void Add(Action act)
    {
        ArgumentNullException.ThrowIfNull(act);
        lock (acts) acts.Add(new Once(act));
    }

    /// <summary>Runs the list once, on a thread of its own, and waits for it at most <paramref name="bound"/>. A second
    /// call waits for the same run.</summary>
    public void Run(TimeSpan bound)
    {
        Thread thread;
        lock (acts)
        {
            if (running is null)
            {
                if (acts.Count == 0) return;
                var now = acts.ToArray();
                running = new Thread(() =>
                {
                    // Each act is wrapped (Once.Run); this one is for a fault outside an act, so that the thread never
                    // ends the process with an exception of its own.
                    try
                    {
                        foreach (var act in now) act.Run();
                    }
                    catch (Exception)
                    {
                    }
                }) { IsBackground = true, Name = "Founderizer: the last acts" };
                running.Start();
            }
            thread = running;
        }
        if (thread != Thread.CurrentThread) thread.Join(bound);
    }

    private sealed class Once(Action act)
    {
        private int ran;

        public void Run()
        {
            if (Interlocked.Exchange(ref ran, 1) != 0) return;
            try
            {
                act();
            }
            catch (Exception)
            {
            }
        }
    }
}

/// <summary>A count of lines that a run may still write: <see cref="Take"/> gives a number above 0 while it has room, 0
/// once, at the first line past it, and below 0 after.</summary>
public sealed class LineCap(int most)
{
    private int taken;

    public int Take() => most - Interlocked.Increment(ref taken) + 1;
}

/// <summary>WER's list of excluded programs of this user: Windows' own, or a test's stand-in.</summary>
public interface IWerExclusions
{
    /// <summary>WerAddExcludedApplication for this user: 0 (S_OK), or Windows' HRESULT.</summary>
    int Add(string name);

    /// <summary>WerRemoveExcludedApplication for this user: 0 (S_OK), or Windows' HRESULT.</summary>
    int Remove(string name);

    /// <summary>The user's value of the name is there (the read back).</summary>
    bool Has(string name);

    /// <summary>WerSetFlags(WER_FAULT_REPORTING_FLAG_NOHEAP) for this process: 0 (S_OK), or Windows' HRESULT.</summary>
    int NoHeap();
}
