using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
#if TESTER
using Founderizer.Core;
#endif
using Founderizer.Install;
using Microsoft.Win32.SafeHandles;

namespace Founderizer.Launcher;

/// <summary>The launcher of the Start menu, its removal, and the setup (the project file says which is which).</summary>
internal static class Program
{
    /// <summary>Before any other work, this program's file name goes out of Windows Error Reporting's reports for this
    /// user, and an exception that nothing caught ends it with a line of update.log only (CrashReports).</summary>
    [STAThread]
    private static int Main(string[] args) =>
        CrashReports.First(typeof(Program).Assembly.GetManifestResourceInfo("build.zip") is null ? "launcher" : "setup", () => Run(args));

    private static int Run(string[] args)
    {
        using var carried = typeof(Program).Assembly.GetManifestResourceStream("build.zip");
        if (carried is not null) return Setup.Run(carried, args);
        var folder = new InstallFolder(Path.GetDirectoryName(Environment.ProcessPath!)!);
        if (args is ["--uninstall"]) return Removal.Run(folder);
        return Start.Run(folder, args, "launcher");
    }

    /// <summary>Takes the launcher's gate; a gate whose holder died is taken as it is.</summary>
    internal static void Take(Mutex gate)
    {
        try
        {
            gate.WaitOne();
        }
        catch (AbandonedMutexException)
        {
        }
    }

    /// <summary>Set while the gate's holder waits for a new build's first good start, and reset before it does anything
    /// else: a start from Start (or a setup) that meets it passes the gate (<see cref="TakeOrPass"/>).</summary>
    internal const string HolderWaits = @"Local\Founderizer.Launcher.WaitsForAFirstStart";

    /// <summary>**A start takes the launcher's gate, or passes a launcher that waits for a new build** (the hazard of a new
    /// build that neither draws nor ends: its launcher holds the gate while it waits, and every later start from Start
    /// would wait behind it with no end). Two events end this wait, and no clock: the gate, which a start then holds (one
    /// whose holder died is taken as it is, and that holder's mark of a wait goes with it), or the holder's mark that it
    /// waits for a new build's first good start (<paramref name="holderWaits"/>), when the start holds nothing.</summary>
    internal static Gate TakeOrPass(Mutex gate, EventWaitHandle holderWaits)
    {
        int which;
        try
        {
            which = WaitHandle.WaitAny([gate, holderWaits]);
        }
        catch (AbandonedMutexException e) when (e.MutexIndex == 0)
        {
            which = 0;
        }
        if (which != 0) return Gate.BehindANewBuild;
        // A holder that died while it waited left its mark: the gate's new holder waits for no build yet.
        holderWaits.Reset();
        return Gate.Held;
    }

    /// <summary>The app's processes that run a build of this install.</summary>
    internal static List<Process> Apps(InstallFolder folder) => AppsIn(folder.Builds);

    /// <summary>The app's processes that run from this folder.</summary>
    internal static List<Process> AppsIn(string root)
    {
        var apps = new List<Process>();
        foreach (var process in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(InstallFolder.AppName)))
        {
            string? path;
            try
            {
                path = process.MainModule?.FileName;
            }
            catch (Exception e) when (e is Win32Exception or InvalidOperationException)
            {
                path = null;
            }
            // A process whose file cannot be read is counted as this install's: nothing of it is removed under it.
            if (path is null || path.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase)) apps.Add(process);
            else process.Dispose();
        }
        return apps;
    }

    internal static void RemoveFolder(string path)
    {
        try
        {
            if (Directory.Exists(path)) Directory.Delete(path, recursive: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
        }
    }

    internal static void RemoveFile(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
        }
    }
}

/// <summary>How a start came by the launcher's gate (<see cref="Program.TakeOrPass"/>).</summary>
internal enum Gate
{
    /// <summary>The start holds the gate: it cleans up, chooses a build, and may write the pointers.</summary>
    Held,
    /// <summary>Another launcher holds the gate while it waits for a new build's first good start: the start holds
    /// nothing, writes nothing, and goes to the current build, which hands it to the copy of the app that runs.</summary>
    BehindANewBuild,
}

/// <summary>Where a new build's try ended (<see cref="Start"/>'s TryNew).</summary>
internal enum Tried
{
    /// <summary>It had its first good start: it is current.</summary>
    GoodStart,
    /// <summary>It gave the start to the copy of the app that runs and ended: no failure, and it waits.</summary>
    HandedOver,
    /// <summary>Windows did not start it, or it ended before its first good start: it is kept as failed.</summary>
    Failed,
}

/// <summary>A wait for a process's end, beside a wait for an event.</summary>
internal sealed class ProcessEnd : WaitHandle
{
    public ProcessEnd(Process process) => SafeWaitHandle = new SafeWaitHandle(process.Handle, ownsHandle: false);
}

/// <summary>The start from the Start menu, the start that ends an update (<c>--after &lt;pid&gt;</c>, when the app
/// that started it has ended), and the setup's start of its own build (in the setup's process: <see cref="Setup"/>). It
/// removes what an earlier update left, starts a checked new build when one waits and waits for its first good start,
/// and starts the current build again when the new one ended before it (section 5, step 6): an event ends each wait,
/// never a clock. Its lines in update.log carry the name of the program that runs it (<c>who</c> of
/// <see cref="Run"/>).</summary>
internal static class Start
{
    public static int Run(InstallFolder folder, string[] args, string who)
    {
        var passOn = new List<string>();
        int? after = null;
        for (var i = 0; i < args.Length; i++)
        {
            if (args[i] == "--after" && i + 1 < args.Length &&
                int.TryParse(args[i + 1], NumberStyles.None, CultureInfo.InvariantCulture, out var id))
            {
                after = id;
                i++;
            }
            else
            {
                passOn.Add(args[i]);
            }
        }
        if (after is { } pid) WaitForEnd(pid);
        using var gate = new Mutex(false, InstallFolder.LauncherGate);
        using var holderWaits = new EventWaitHandle(false, EventResetMode.ManualReset, Program.HolderWaits);
        if (Program.TakeOrPass(gate, holderWaits) == Gate.BehindANewBuild)
        {
            var to = LaunchPlan.PassesTo(folder);
            folder.Log(who, "another launcher waits for a new build's first good start: this start goes to build " +
                            (to is { } c ? InstallFolder.Number(c) : "(none)") + " (the one that it waits for, not an older one), " +
                            "and changes nothing");
            return StartCurrent(folder, to, passOn, who);
        }
        try
        {
            return Choose(folder, passOn, restart: after is not null, who);
        }
        finally
        {
            gate.ReleaseMutex();
        }
    }

    private static void WaitForEnd(int pid)
    {
        try
        {
            using var process = Process.GetProcessById(pid);
            process.WaitForExit();
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or Win32Exception)
        {
            // It has ended already.
        }
    }

    private static int Choose(InstallFolder folder, List<string> passOn, bool restart, string who)
    {
        CleanUp(folder, who);
        var current = folder.Current;
        // An app runs: a copy of this user's session that holds the store's gate (OneCopy), also one that ends: a copy
        // that went on without the gate can run behind it, and a new build cannot see its key. An app from before the one
        // copy holds none, and does not stop the new build. The update's restart (--after) never asks: it always tries
        // the new build, which gives its start to a copy that came first and ends with OneCopy.HandedOver, no failure.
        var appRuns = !restart && OneCopy.GateHeld(OneCopy.UserStore);
        if (LaunchPlan.TriesNext(folder, appRuns) is { } next)
        {
            if (TryNew(folder, next, current, passOn, who) != Tried.Failed) return 0;
        }
        else if (appRuns && folder.Next is { } waits && waits != current && !folder.Failed.Contains(waits))
        {
            // The app runs as one copy for each store (OneCopy): this start goes to the current build, which hands it to
            // the copy that runs, and the waiting build waits for the update's own restart.
            folder.Log(who, $"build {waits} waits for the update's own restart: an app runs on this user's store, so " +
                            $"this start goes to build {current}, which hands it to that app");
        }
        return StartCurrent(folder, current, passOn, who);
    }

    /// <summary>Starts the current build (or the build that a passed start goes to), and waits for nothing.</summary>
    private static int StartCurrent(InstallFolder folder, long? current, List<string> passOn, string who)
    {
        if (current is { } build && File.Exists(folder.AppOf(build)))
        {
            try
            {
                Launch(folder, build, passOn, who).Dispose();
                folder.Log(who, $"started build {build}");
                return 0;
            }
            catch (Exception e) when (e is Win32Exception or InvalidOperationException)
            {
                folder.Log(who, $"Windows did not start build {build}: {e.Message}");
                return 1;
            }
        }
        folder.Log(who, "no build to start: \"current\" names none, or its folder is gone");
        return 1;
    }

    /// <summary>Starts a checked new build and waits for its first good start or its end: an event ends the wait, never
    /// a clock, since a slow first start is no failure. While it waits, the mark <see cref="Program.HolderWaits"/> is set, so that
    /// a start from Start passes the gate instead of waiting behind it. <see cref="Tried.Failed"/> when it ended before its
    /// first good start: it is kept as failed, so it is not taken again. A build that gave the start to the copy of the app
    /// that runs (<see cref="OneCopy.HandedOver"/>) is not failed, and it waits.</summary>
    private static Tried TryNew(InstallFolder folder, long next, long? current, List<string> passOn, string who)
    {
        using var holderWaits = new EventWaitHandle(false, EventResetMode.ManualReset, Program.HolderWaits);
        using var goodStart = new EventWaitHandle(false, EventResetMode.ManualReset, InstallFolder.GoodStartSignal(next));
        Process process;
        try
        {
            process = Launch(folder, next, passOn, who);
        }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException)
        {
            folder.Log(who, $"Windows did not start build {next} ({e.Message}): it is kept as failed and not taken again");
            KeepFailed(folder, next, who);
            return Tried.Failed;
        }
        using (process)
        {
            folder.Log(who, $"started build {next}, which waits for its first good start" +
                            (current is { } c ? $"; build {c} is current" : ""));
            using var ended = new ProcessEnd(process);
            int which;
            holderWaits.Set();
            try
            {
                which = WaitHandle.WaitAny([ended, goodStart]);
            }
            finally
            {
                holderWaits.Reset();
            }
            if (which == 1 || folder.Current == next)
            {
                folder.Log(who, $"build {next} had its first good start");
                return Tried.GoodStart;
            }
            process.WaitForExit();
            if (!LaunchPlan.Failed(goodStart: false, process.ExitCode))
            {
                folder.Log(who, $"build {next} gave this start to the copy of the app that runs and ended (exit code " +
                                $"{process.ExitCode}): it is not failed, and it waits for the update's own restart");
                return Tried.HandedOver;
            }
            folder.Log(who, $"build {next} ended before its first good start (exit code {process.ExitCode}): it is kept as " +
                            "failed and not taken again" + (current is { } back ? $", and build {back} starts again" : ""));
            KeepFailed(folder, next, who);
            return Tried.Failed;
        }
    }

    /// <summary>Keeps a build that ended before its first good start as failed. A write that fails (a disk error, or a
    /// reader from outside the pointers' gate that holds a pointer open) ends no start: its line says so, the current build
    /// starts, and the next start tries the build again.</summary>
    private static void KeepFailed(InstallFolder folder, long build, string who)
    {
        try
        {
            folder.MarkFailed(build);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            folder.Log(who, $"build {build} could not be kept as failed: {e.Message}");
        }
    }

    private static Process Launch(InstallFolder folder, long build, List<string> passOn, string who)
    {
        var start = new ProcessStartInfo(folder.AppOf(build))
        {
            UseShellExecute = false,
            WorkingDirectory = folder.BuildFolder(build),
        };
        foreach (var argument in passOn) start.ArgumentList.Add(argument);
        var process = Process.Start(start) ?? throw new InvalidOperationException("no process");
        // A build that starts after an update does not ask for the front (--after-update); any other start does.
        Front(folder, process.Id, $"build {build}", who,
              asks: !passOn.Any(a => a.StartsWith("--after-update", StringComparison.Ordinal)));
        return process;
    }

    /// <summary>Passes Windows' right to come to the front, which this process has for the press that started it, to
    /// the process that it started (<see cref="WindowsEntries.LetComeToFront"/>). Windows refuses when this process has
    /// no such right, also when a click or a key went to another window since that press: then the window opens behind,
    /// as Windows decides, and a start that asks for the front (<paramref name="asks"/>) writes one line of update.log
    /// with Windows' error. Nothing goes on the screen.</summary>
    internal static void Front(InstallFolder folder, int processId, string what, string who, bool asks = true)
    {
        if (!WindowsEntries.LetComeToFront(processId, out var error) && asks)
            folder.Log(who, $"Windows did not give {what} the right to come to the front (error {error}): its window opens " +
                            "behind the window in front");
    }

    /// <summary>Removes what an update left: half-written files, a launcher that a newer one replaced while it ran, and,
    /// while no build of this install runs, every download folder and every build folder that "current" and "next" do
    /// not name (the build before the current one goes at the start after its successor's first good start).</summary>
    private static void CleanUp(InstallFolder folder, string who)
    {
        folder.TrimLog();
        if (!Directory.Exists(folder.Root)) return;
        // under the pointers' gate: a ".new" can be a pointer that the app moves into place at its first good start now
        folder.RemoveHalfWritten();
        var apps = Program.Apps(folder);
        var running = apps.Count > 0;
        foreach (var app in apps) app.Dispose();
        if (running) return;
        if (Directory.Exists(folder.Updates))
            foreach (var download in Directory.EnumerateDirectories(folder.Updates)) Program.RemoveFolder(download);
        if (!Directory.Exists(folder.Builds)) return;
        var keep = new HashSet<long>();
        if (folder.Current is { } current) keep.Add(current);
        if (folder.Next is { } next) keep.Add(next);
        if (keep.Count == 0) return;
        foreach (var build in Directory.EnumerateDirectories(folder.Builds))
        {
            var name = Path.GetFileName(build);
            if (long.TryParse(name, NumberStyles.None, CultureInfo.InvariantCulture, out var number) && keep.Contains(number)) continue;
            Program.RemoveFolder(build);
            if (!Directory.Exists(build)) folder.Log(who, $"removed the folder of build {name}");
        }
    }
}

/// <summary>The removal from Windows' list of installed apps (<c>--uninstall</c>): it ends the app of this install,
/// removes the Start menu entry, the entry of the list, every build, every download and the launcher's files, and
/// then, after this process ended, the launcher itself and the folder. It keeps %LOCALAPPDATA%\Founderizer, the store
/// and the device key: a setup run later reads with the same key and no new code, as the iPhone keeps its key in its
/// keychain when the app is deleted, and Remove on the owner's Mac is what ends this PC's access.</summary>
internal static class Removal
{
    public static int Run(InstallFolder folder)
    {
        // Only this user's install, or the one that Windows' list names: a launcher copied elsewhere removes nothing.
        if (!folder.Root.Equals(InstallFolder.ForUser().Root, StringComparison.OrdinalIgnoreCase) &&
            !WindowsEntries.UninstallEntryIsOurs(folder))
            return 2;
        // The apps end before the gate: a launcher that holds it while it waits for a new build's first good start waits for
        // that build's end too, so its wait ends here (it marks the build failed and starts the current one, which the
        // second end below ends). So this plain take waits for no build that neither draws nor ends.
        EndApps(folder);
        using var gate = new Mutex(false, InstallFolder.LauncherGate);
        Program.Take(gate);
        try
        {
            // A launcher that waited for a new build's first good start may have started the current build again.
            EndApps(folder);
            WindowsEntries.Remove(folder);
            // The values that took the app's own programs out of Windows Error Reporting's reports go too.
            CrashReports.RemoveAll(CrashReports.Windows, folder);
            Program.RemoveFolder(folder.Builds);
            Program.RemoveFolder(folder.Updates);
            foreach (var name in new[] { "current", "previous", "next", "failed", "update.log" })
                Program.RemoveFile(Path.Combine(folder.Root, name));
            folder.RemoveHalfWritten();
        }
        finally
        {
            gate.ReleaseMutex();
        }
        // This file runs, so Windows keeps it until this process ends: Windows PowerShell waits for that end, then
        // removes the launcher's file and the folder, only if nothing else is left in it.
        var script = $"Wait-Process -Id {Environment.ProcessId} -ErrorAction SilentlyContinue; " +
                     $"Remove-Item -LiteralPath '{Quoted(folder.Launcher)}' -Force -ErrorAction SilentlyContinue; " +
                     $"Remove-Item -LiteralPath '{Quoted(folder.Root)}' -ErrorAction SilentlyContinue";
        var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"))
        {
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        foreach (var argument in new[] { "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-EncodedCommand",
                                         Convert.ToBase64String(Encoding.Unicode.GetBytes(script)) })
            start.ArgumentList.Add(argument);
        try
        {
            Process.Start(start)?.Dispose();
        }
        catch (Win32Exception)
        {
            return 1;
        }
        return 0;
    }

    private static void EndApps(InstallFolder folder)
    {
        foreach (var app in Program.Apps(folder))
        {
            using (app)
            {
                try
                {
                    app.Kill();
                    app.WaitForExit();
                }
                catch (Exception e) when (e is Win32Exception or InvalidOperationException)
                {
                }
            }
        }
    }

    private static string Quoted(string path) => path.Replace("'", "''", StringComparison.Ordinal);
}

/// <summary>The setup: this program with one build inside. It checks the build as an update is checked (the path
/// rules, one app, its build.json, and every .exe and .dll signed by the setup's own signer), puts it in place for this
/// user, writes the launcher, the Start menu entry and the entry of Windows' list of installed apps, and starts the
/// app (not with <c>--no-start</c>): its own build, when it is the one that a start goes to, as the launcher does, in
/// this process (<see cref="Start"/>), and any other build with the launcher at the top of the folder. A build that is
/// not newer than the installed one and the one that waits for its first start changes nothing but the launcher and the
/// two entries (LaunchPlan.SetupKeeps), and a setup that meets a launcher which waits for a new build's first good start
/// writes nothing and only starts the launcher. A refusal leaves the PC as it was, with its line in update.log.
///
/// A tester setup (TESTER; windows-app-plan-v2.md, piece T1, "What a tester build checks", point 2) has no signature to
/// check. It carries its build's signed tester manifest beside the zip (<c>manifest.json</c>, which build-release.ps1
/// -Tester -Manifests puts in), and installs only that build: the manifest's signature is the tester key's, it names
/// this kind of PC and no hold, the zip has its size and SHA-256, the unpack finds its version, build and kind of PC,
/// and the build says <c>"tester": true</c>. A tester setup with no manifest installs nothing, and so does one beside a
/// build that is no tester build (TesterMark.SetupRefusal).</summary>
internal static class Setup
{
    private const string Who = "setup";

    public static int Run(Stream zip, string[] args)
    {
        var folder = InstallFolder.ForUser();
        using var gate = new Mutex(false, InstallFolder.LauncherGate);
        // A setup that meets a launcher waiting for a new build's first good start (the gate is held, and may stay held behind
        // a build that neither draws nor ends) passes it as a start does, with no wait, and writes nothing: no build folder
        // (the waiting build's own can be the one that it would replace), no pointer and no launcher. The launcher that it
        // starts passes to the build that the holder waits for (LaunchPlan.PassesTo), never to an older "current".
        using var holderWaits = new EventWaitHandle(false, EventResetMode.ManualReset, Program.HolderWaits);
        var held = Program.TakeOrPass(gate, holderWaits) == Gate.Held;
        // The build to start (none when the build that a start goes to has no program), and this setup's own build.
        long? launch;
        long own;
        try
        {
            folder.Log(Who, $"starts: {Environment.ProcessPath}" +
                            (held ? "" : "; a launcher waits for a new build's first good start, and this setup passes it"));
#if TESTER
            WindowsManifest manifest;
            try
            {
                manifest = SignedManifest(zip);
            }
            catch (ReleaseUntrusted e)
            {
                folder.Log(Who, $"refused: {e.Message} This tester setup installs nothing, and nothing on this PC changed");
                CrashReports.TakeBack(Who, CrashReports.Windows, folder);
                return 2;
            }
#else
            using var signature = Publisher.ValidSignature(Environment.ProcessPath!);
            if (signature is null)
            {
                folder.Log(Who, "this setup carries no signature that Windows finds valid, so it installs nothing");
                CrashReports.TakeBack(Who, CrashReports.Windows, folder);
                return 2;
            }
#endif
            if (!held)
            {
                folder.Log(Who, "this setup installs nothing while that launcher waits, and only starts the launcher; a setup " +
                                "run after that build's first good start or end installs this build");
                return StartLauncher(folder, args);
            }
            Directory.CreateDirectory(folder.Builds);
            Directory.CreateDirectory(folder.Updates);
            var work = Path.Combine(folder.Updates, "setup-" + Guid.NewGuid().ToString("N"));
            // what this setup changed so far, for the line of a refusal
            string? changed = null;
            try
            {
                var unpacked = Path.Combine(work, "build");
                Directory.CreateDirectory(work);
#if TESTER
                if (TesterMark.SetupRefusal(folder) is { } other) throw new BuildRefused(other);
                var info = BuildUnpack.Unpack(zip, unpacked, new BuildInfo(manifest.Version, manifest.Build, manifest.Arch));
                if (info.Arch != BuildInfo.ThisArch)
                    throw new BuildRefused($"it is a build for {info.Arch}, and this setup runs as {BuildInfo.ThisArch}");
                if (TesterMark.Read(unpacked) is not true)
                    throw new BuildRefused($"its {BuildInfo.FileName} does not say \"tester\": true");
                folder.Log(Who, $"build {info.Line}: unpacked; its size and SHA-256 are the ones of its manifest, which the " +
                                "tester key signed, and its build.json names that build and says \"tester\": true");
#else
                var info = BuildUnpack.Unpack(zip, unpacked, expected: null);
                if (info.Arch != BuildInfo.ThisArch)
                    throw new BuildRefused($"it is a build for {info.Arch}, and this setup runs as {BuildInfo.ThisArch}");
                if (Publisher.Refusal(unpacked, signature, out var count) is { } why) throw new BuildRefused(why);
                folder.Log(Who, $"build {info.Line}: unpacked, and its {count} .exe and .dll files carry the signature of " +
                                $"this setup's signer (\"{signature.Leaf.Subject}\", {signature.Leaf.Thumbprint})");
#endif
                own = info.Build;
                if (LaunchPlan.SetupKeeps(folder, info.Build) is { } keep)
                {
                    folder.Log(Who, $"build {info.Build} is not newer than the installed build or the one that waits for its first " +
                                    "start, or it failed here: no build folder and no pointer changes");
                    launch = keep.Launcher;
                }
                else
                {
#if TESTER
                    // Again just before a pointer is written: a build of another kind may have come in the meantime.
                    if (TesterMark.SetupRefusal(folder) is { } came) throw new BuildRefused(came);
#endif
                    var target = folder.BuildFolder(info.Build);
                    if (Directory.Exists(target))
                    {
                        // Never under a process that runs from it, which a part of it would leave: a build that had its first
                        // good start but could not write "current" runs from a folder that no pointer may name.
                        var apps = Program.AppsIn(target);
                        foreach (var app in apps) app.Dispose();
                        if (apps.Count > 0)
                            throw new BuildRefused($"build {info.Build} runs from its folder, or a process whose file this setup " +
                                                   "cannot read runs, and this setup does not replace that folder under it");
                        changed = $"the old builds\\{info.Build} is gone, or a part of it";
                        Directory.Delete(target, recursive: true);
                    }
                    Directory.Move(unpacked, target);
                    changed = $"builds\\{info.Build} holds this build, and no pointer names it";
                    var state = folder.ReadState();
                    var current = state.Pointers.Current;
                    if ((current is null || !File.Exists(folder.AppOf(current.Value))) && !state.Failed.Contains(info.Build))
                    {
                        folder.SetCurrent(info.Build);
                        folder.Log(Who, $"build {info.Build} is in builds\\{info.Build}, and it is current");
                    }
                    else
                    {
                        folder.SetNext(info.Build);
                        folder.Log(Who, state.Failed.Contains(info.Build)
                            ? $"build {info.Build} is in builds\\{info.Build}, and \"next\" names it, but it failed on this PC " +
                              $"before, so no start takes it; build {current} stays current"
                            : $"build {info.Build} is in builds\\{info.Build}, and it starts at the next start; " +
                              $"build {current} is current until its first good start");
                    }
                    // Never overwrite a working launcher with a failed build (CLI-07, Z3 INV-19A).
                    launch = LaunchPlan.InstalledLauncher(folder);
                }
            }
            catch (Exception e) when (e is BuildRefused or IOException or UnauthorizedAccessException)
            {
                folder.Log(Who, $"refused: {e.Message}; " + (changed ?? "nothing on this PC changed"));
                CrashReports.TakeBack(Who, CrashReports.Windows, folder);
                return 3;
            }
            finally
            {
                Program.RemoveFolder(work);
            }
            if (launch is { } top && folder.PlaceLauncher(top)) folder.Log(Who, $"the launcher of build {top} is at the top of the folder");
            WindowsEntries.WriteStartMenuEntry(folder);
            var running = (folder.Current ?? launch) is { } shown ? BuildInfo.Read(folder.BuildFolder(shown)) : null;
            if (running is not null) WindowsEntries.WriteUninstallEntry(folder, running);
            folder.Log(Who, $"the Start menu entry ({WindowsEntries.StartMenuEntry}) and the entry of Windows' list of " +
                            "installed apps are written; no step asked for an administrator");
        }
        finally
        {
            if (held) gate.ReleaseMutex();
        }
        if (args.Contains("--no-start")) return 0;
        // **The start of the app** (the clean install of build 102, 3 December 2026): the press that started this setup
        // (Run anyway) gave it Windows' right to come to the front, which goes on only to a process that it names, and
        // only while no click or key goes to another window (Start.Front). Its own build, when it is the build to start:
        // the launcher's start runs in this process, and its Launch passes that right to the app. (The setup started the
        // launcher's own program before, which had no such right to pass on, so the app's first window opened behind the
        // browser; and that program's own start came before the app's.) Any other build (a newer one that stays, after an
        // older setup run after an update; or the waiting build that a keep names): the launcher at the top of the folder
        // chooses and starts, as before, and gets the right at once; a setup never changes after its release, and its code
        // does not decide for a newer install.
        if (launch == own) return Start.Run(folder, [], Who);
        if (launch is null)
            folder.Log(Who, "no build that a start goes to has its program, so no launcher was placed: this setup starts the " +
                            "launcher that is at the top of the folder");
        return StartLauncher(folder, args, launch);
    }

    /// <summary>Starts the launcher at the top of the folder (not with <c>--no-start</c>), the one of build
    /// <paramref name="build"/> when the setup names one, and passes it the right to come to the front at once.</summary>
    private static int StartLauncher(InstallFolder folder, string[] args, long? build = null)
    {
        if (args.Contains("--no-start")) return 0;
        Process launcher;
        try
        {
            launcher = Process.Start(new ProcessStartInfo(folder.Launcher) { UseShellExecute = false, WorkingDirectory = folder.Root })
                       ?? throw new InvalidOperationException("no process");
        }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException)
        {
            folder.Log(Who, $"Windows did not start the launcher: {e.Message}");
            return 1;
        }
        using (launcher) Start.Front(folder, launcher.Id, build is { } b ? $"the launcher of build {b}" : "the launcher", Who);
        return 0;
    }
#if TESTER

    /// <summary>The name of the carried manifest (Founderizer.Launcher.csproj, BuildManifest).</summary>
    private const string ManifestName = "manifest.json";

    /// <summary>The tester manifest that this setup carries, checked with the tester key for this kind of PC, with no
    /// hold, and with the size and the SHA-256 of the carried zip; else <see cref="ReleaseUntrusted"/>, with the words
    /// for the log.</summary>
    private static WindowsManifest SignedManifest(Stream zip)
    {
        using var carried = typeof(Program).Assembly.GetManifestResourceStream(ManifestName);
        if (carried is null) throw new ReleaseUntrusted("This tester setup carries no signed manifest of its build.");
        if (carried.Length > AppManifest.AnswerLimit) throw new ReleaseUntrusted("This tester setup's manifest is too long to be one.");
        var data = new byte[carried.Length];
        carried.ReadExactly(data);
        var manifest = TesterManifest.Check(data, TesterManifest.Keys, WindowsUpdate.DefaultChannel, BuildInfo.ThisArch);
        if (manifest.Hold)
            throw new ReleaseUntrusted($"Its manifest says that build {manifest.Build} is held by us, and no PC takes a held build.");
        if (TesterMark.ZipRefusal(zip, manifest.Size, manifest.Sha256) is { } why)
            throw new ReleaseUntrusted($"Its build is not the one that its signed manifest names: {why}.");
        return manifest;
    }
#endif
}
