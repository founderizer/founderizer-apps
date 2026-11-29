using System;
using System.IO;
using System.Linq;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>Rules of the window's pages. The pages call WinUI, which loads in no test, so their rules are read from their
/// source, which the build copies beside the tests.</summary>
[TestClass]
public sealed class WindowRulesTests
{
    private static readonly string Root = Path.Combine(AppContext.BaseDirectory, "sources", "windows");

    private static string Source(string path) => File.ReadAllText(Path.Combine(Root, path)).Replace("\r\n", "\n");

    /// <summary>The method that starts with these words, to the first line that closes it at its own indent.</summary>
    private static string Method(string source, string head)
    {
        var at = source.IndexOf(head, StringComparison.Ordinal);
        Assert.IsGreaterThanOrEqualTo(0, at, head);
        var indent = new string(source[..at].Reverse().TakeWhile(c => c == ' ').ToArray());
        var end = source.IndexOf("\n" + indent + "}\n", at, StringComparison.Ordinal);
        Assert.IsGreaterThan(at, end, head);
        return source[at..end];
    }

    /// <summary>An icon button has no grey ground at rest, as on the Mac (the owner, 23 November 2026: "dont add the grey
    /// backgroundto the icon buttons unless on hover"); Windows' subtle fill comes under the pointer. The bug that this
    /// catches: the button's face, its fill and its edge, comes back.</summary>
    [TestMethod]
    public void AnIconButtonHasNoGroundAtRest()
    {
        foreach (var (file, head) in new[] { ("Pages/States.cs", "public static Button IconOnly("),
                                             ("Pages/TasksPages.cs", "private Button IconButton(") })
        {
            var method = Method(Source(file), head);
            Assert.Contains("QuietButtonStyle", method, file);
            Assert.DoesNotContain("Background", method, file);
            Assert.DoesNotContain("BorderBrush", method, file);
            Assert.DoesNotContain("Face(", method, file);
        }
    }

    /// <summary>An icon button that cannot be pressed has its mark dimmed, as on the Mac: with no ground at rest, the dim is
    /// its one sign. A mark has a brush of its own, which the style's disabled colour does not reach. The bug that this
    /// catches: a disabled Pause or Stop looks as one that acts.</summary>
    [TestMethod]
    public void AnIconButtonThatCannotBePressedIsDimmed()
    {
        foreach (var (file, head, mark) in new[] { ("Pages/States.cs", "public static Button IconOnly(", "glyph"),
                                                   ("Pages/TasksPages.cs", "private Button IconButton(", "mark") })
            Assert.Contains($"button.IsEnabledChanged += (_, _) => {mark}.Opacity = button.IsEnabled ? 1 : 0.45;",
                            Method(Source(file), head), file);
    }

    /// <summary>A chat's file goes to the shell only through its marked copy (<c>Fleet/ChatFileCopy.cs</c>), which opens
    /// an inert kind in its own app and shows each other kind selected in File Explorer. The starts of a program in the
    /// window and in the launcher are these, counted in each file, and each other start is not of a chat's file: the
    /// shell's open of a web link of Tailscale's setup, Tailscale's own program, the launcher and PowerShell. The bugs
    /// that this catches: a page that starts a file itself, through the shell (<c>UseShellExecute = true</c>), through
    /// <c>Process.Start(copy)</c> (CreateProcess runs a <c>.bat</c> through cmd), through a second start in a file that
    /// has one, through Windows' launcher (<c>LaunchFileAsync</c>), through <c>new Process</c> or <c>ShellExecute</c>, or
    /// through Explorer with the copy and no <c>/select,</c>, as <c>Files.Open</c> did before 26 November 2026; and a
    /// start of the marked copy that is not the whole start of its way.</summary>
    [TestMethod]
    public void AChatsFileGoesToTheShellOnlyThroughItsMarkedCopy()
    {
        var launcher = Path.Combine(AppContext.BaseDirectory, "sources", "launcher");
        var sources = Directory.EnumerateFiles(Root, "*.cs", SearchOption.AllDirectories)
            .Select(f => (Name: Path.GetRelativePath(Root, f), Text: File.ReadAllText(f)))
            .Concat(Directory.EnumerateFiles(launcher, "*.cs", SearchOption.AllDirectories)
                .Select(f => (Name: "launcher/" + Path.GetRelativePath(launcher, f), Text: File.ReadAllText(f))))
            .Select(s => (Name: s.Name.Replace('\\', '/'), Text: s.Text.Replace("\r\n", "\n")))
            .ToList();
        // Each file with its count of the pattern, in the order of the files' names; and the files alone.
        (string Name, int Count)[] Found(string pattern) => sources
            .Select(s => (s.Name, Count: System.Text.RegularExpressions.Regex.Count(s.Text, pattern, System.Text.RegularExpressions.RegexOptions.IgnoreCase)))
            .Where(s => s.Count > 0).OrderBy(s => s.Name, StringComparer.Ordinal).ToArray();
        string Counts(string pattern) => string.Join(", ", Found(pattern).Select(s => $"{s.Name} {s.Count}"));
        string Files(string pattern) => string.Join(", ", Found(pattern).Select(s => s.Name));
        Assert.AreEqual("Fleet/ChatFileCopy.cs 1, Fleet/TailscaleSetup.cs 3, Fleet/WindowsParts.cs 1, Update/Updater.cs 1, launcher/Program.cs 3",
                        Counts(@"Process\s*\.\s*Start\s*\("));
        Assert.AreEqual("Fleet/ChatFileCopy.cs 1, Fleet/TailscaleSetup.cs 1", Counts(@"UseShellExecute\s*=\s*true"));
        foreach (var pattern in new[] { @"\bShellStarts\b", @"\bOpenStart\b", @"\bShowStart\b", @"\bexplorer\.exe\b" })
            Assert.AreEqual("Fleet/ChatFileCopy.cs", Files(pattern), pattern);
        foreach (var pattern in new[] { @"\bLaunchFileAsync\b", @"\bLaunchFolder", @"\bCreateProcess", @"\bShellExecute(Ex)?[AW]?\b",
                                        @"\bSHOpenFolderAndSelectItems\b", @"\bWinExec\b", @"\bnew\s+(System\s*\.\s*Diagnostics\s*\.\s*)?Process\s*[({]" })
            Assert.AreEqual("", Files(pattern), pattern);

        // The marked copy: one start, of the whole start of each way, and the shell's open only in OpenStart.
        var copy = sources.Single(s => s.Name == "Fleet/ChatFileCopy.cs").Text;
        Assert.Contains("public static readonly ShellStarts Shared = new(info => Process.Start(info)?.Dispose());", copy);
        Assert.Contains("public static ProcessStartInfo OpenStart(string copy) => new(copy) { UseShellExecute = true };", copy);
        Assert.Contains("ProcessStartInfo(link.AbsoluteUri) { UseShellExecute = true }",
                        sources.Single(s => s.Name == "Fleet/TailscaleSetup.cs").Text);
        Assert.Contains("public static void Open(MessageAttachment file, byte[] bytes) => ChatFileCopy.Open(file, bytes);",
                        sources.Single(s => s.Name == "Pages/States.cs").Text);
    }

    /// <summary>No program of the app, and no library that runs in its process, turns on a crash dump of its own process or
    /// of the program that it starts: no .NET
    /// dump variable (the DOTNET_ or COMPlus_ forms of DbgEnableMiniDump, DbgMiniDumpName and DbgMiniDumpType,
    /// EnableCrashReport, the createdump diagnostics) and no key of WER's LocalDumps or of a just-in-time debugger
    /// (AeDebug). A dump holds the process's memory: a key in use, a chat's words. The bug that this catches: a start
    /// that turns one on for a diagnosis, and stays so.</summary>
    [TestMethod]
    public void NoProgramOfTheAppTurnsOnACrashDump()
    {
        var sources = Path.Combine(AppContext.BaseDirectory, "sources");
        var parts = new[] { "windows", "launcher", "install", "core", "owner", "remote", "setup" };
        foreach (var known in new[] { "windows/App.xaml.cs", "launcher/Program.cs", "install/CrashReports.cs", "core/OwnerStore.cs",
                                      "owner/Founderizer.Owner.csproj", "remote/SshRemote.cs", "setup/Founderizer.Setup.csproj" })
            Assert.IsTrue(File.Exists(Path.Combine(sources, known)), known);
        var dump = new System.Text.RegularExpressions.Regex(
            @"DbgEnableMiniDump|DbgMiniDump|EnableCrashReport|CreateDump|EnableDumpOnSigTerm|\bAeDebug\b|\bLocalDumps\b",
            System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        var found = parts
            .SelectMany(part => Directory.EnumerateFiles(Path.Combine(sources, part), "*", SearchOption.AllDirectories))
            .Where(file => dump.IsMatch(File.ReadAllText(file)))
            .Select(file => Path.GetRelativePath(sources, file).Replace('\\', '/'))
            .OrderBy(name => name, StringComparer.Ordinal);
        Assert.AreEqual("", string.Join(", ", found));
    }

    /// <summary>Every callback that the window gives WinUI's queue, every tick of a queue's timer, every change handler of
    /// the AppWindow and every end of a composition batch goes through its one wrapper (<c>Fleet/UiQueue.cs</c>, <c>QueueGuard</c>), which takes a throw to the app's own end; the one other
    /// TryEnqueue is the UI thread's context's own, whose callbacks it wraps itself. The bug that this catches: a new
    /// callback given to the queue around the wrapper, whose throw ends the app with WinUI's stowed exception, a crash
    /// report and no last act.</summary>
    [TestMethod]
    public void EveryCallbackThatTheWindowGivesTheQueueGoesThroughItsOneWrapper()
    {
        var sources = Directory.EnumerateFiles(Root, "*.cs", SearchOption.AllDirectories)
            .Select(f => (Name: Path.GetRelativePath(Root, f).Replace('\\', '/'), Text: File.ReadAllText(f).Replace("\r\n", "\n")))
            .ToList();
        string Counts(string pattern) => string.Join(", ", sources
            .Select(s => (s.Name, Count: System.Text.RegularExpressions.Regex.Count(s.Text, pattern)))
            .Where(s => s.Count > 0).OrderBy(s => s.Name, StringComparer.Ordinal).Select(s => $"{s.Name} {s.Count}"));
        Assert.AreEqual("App.xaml.cs 1, Fleet/UiQueue.cs 2", Counts(@"\.TryEnqueue\s*\("));
        Assert.AreEqual("Fleet/UiQueue.cs 1", Counts(@"\.Tick\s*\+="));
        Assert.AreEqual("Fleet/UiQueue.cs 1", Counts(@"\.Completed\s*\+="));
        Assert.AreEqual("", Counts(@"\bAppWindow\.Changed\s*\+="));
        Assert.Contains("context = new ExitSafeContext(work => queue.TryEnqueue(() => work()), Note, end, dropped);",
                        sources.Single(s => s.Name == "App.xaml.cs").Text);
        Assert.Contains("QueueGuard.Fault = end;", sources.Single(s => s.Name == "App.xaml.cs").Text);
        // The wrapper's own wrap: each of the five ways runs its work inside QueueGuard, and the one-argument run takes the
        // app's end, its exit and its note.
        var ways = sources.Single(s => s.Name == "Fleet/UiQueue.cs").Text;
        foreach (var head in new[] { "public static bool Enqueue(this DispatcherQueue queue, Action work)",
                                     "public static bool Enqueue(this DispatcherQueue queue, DispatcherQueuePriority priority, Action work)",
                                     "public static void OnTick(this DispatcherQueueTimer timer, Action work)",
                                     "public static void OnChanged(this AppWindow window, Action<AppWindowChangedEventArgs> work)",
                                     "public static void OnCompleted(this CompositionScopedBatch batch, Action work)" })
        {
            var at = ways.IndexOf(head, StringComparison.Ordinal);
            Assert.IsGreaterThanOrEqualTo(0, at, head);
            var body = ways[at..ways.IndexOf(';', at)];
            Assert.Contains("QueueGuard.Run(", body, head);
        }
        Assert.Contains("public static void Run(Action work) => Run(work, Fault, () => exitBegun, Note, Dropped);",
                        sources.Single(s => s.Name == "Fleet/QueueGuard.cs").Text);
    }

    /// <summary>**The wiring of the app's end** (PC piece E1): the app's module initializer makes its start (the exclusion,
    /// the flag of no heap and the handlers) before Main; App installs the UI thread's context and gives the context and
    /// the queue's wrapper the exit at the queue's shutdown and at the window's close; the launcher and the setup start
    /// through the same start. The bug that this catches: one of these lines goes, and its part stops with no test to
    /// say so (the parts' own tests run with stand-ins).</summary>
    [TestMethod]
    public void TheAppsStartAndExitAreWired()
    {
        var app = Source("App.xaml.cs");
        foreach (var line in new[] { "[ModuleInitializer]\n    internal static void BeforeAnything() => CrashReports.Begin(\"app\");",
                                     "SynchronizationContext.SetSynchronizationContext(context);",
                                     "queue.ShutdownStarting += (_, _) => { context.BeginExit(); QueueGuard.BeginExit(); };",
                                     "window.Closed += (_, _) => { context.BeginExit(); QueueGuard.BeginExit(); };",
                                     "QueueGuard.Fault = end;",
                                     "Action<Exception> dropped = e => CrashReports.Dropped(\"app\", \"a continuation\", e, (who, line) => InstallFolder.ForUser().Log(who, line));",
                                     "QueueGuard.Dropped = e => CrashReports.Dropped(\"app\", \"a callback of the queue\", e, (who, line) => InstallFolder.ForUser().Log(who, line));",
                                     "context = new ExitSafeContext(work => queue.TryEnqueue(() => work()), Note, end, dropped);" })
            Assert.Contains(line, app);
        var launcher = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", "launcher", "Program.cs")).Replace("\r\n", "\n");
        Assert.Contains("private static int Main(string[] args) =>\n        CrashReports.First(", launcher);
        Assert.Contains("CrashReports.RemoveAll(CrashReports.Windows, folder);", launcher);
    }

    /// <summary>**The welcome page's scale reads nothing that it sets, and the window's least size does not set itself
    /// again from inside its own set** (the PC fixes of 28 November 2026). The bugs that this catches: Fit measures the
    /// words' panel, whose height holds the two gaps that Fit sets (the layout then need not settle: a restore of the
    /// window ended the app with a LayoutCycleException); the gap over the card is the card's own margin again, so that
    /// the card's height holds the scale; LeastSize sets the least size from inside its own set, or sets equal values
    /// again (after a change of the screen's scale to 150 %, the window stopped answering); and a call that came inside
    /// the set is dropped (a set that moves the window to a screen of another scale keeps the old least size).</summary>
    [TestMethod]
    public void TheWelcomeScaleReadsNothingThatItSetsAndTheLeastSizeDoesNotSetItselfAgain()
    {
        var page = Source("Pages/FirstRun/WelcomePage.cs");
        var fit = Method(page, "private void Fit()");
        Assert.Contains("fixedWords = title.DesiredSize.Height + way.DesiredSize.Height + addThisPc.DesiredSize.Height;", fit);
        Assert.Contains("double next = WelcomePlan.Scale(column.ActualWidth, room, fixedWords);", fit);
        Assert.DoesNotContain("words.DesiredSize", fit);
        Assert.Contains("wayRoom.Padding = new Thickness(0, WelcomePlan.TitleGap * scale - Look.TitleNudge, 0, 0);", fit);
        Assert.DoesNotContain("way.Margin", page);
        Assert.Contains("wayRoom.Child = way;", page);
        Assert.Contains("words.Children.Add(wayRoom);", page);
        Assert.DoesNotContain("words.Children.Add(way);", page);

        var window = Source("MainWindow.xaml.cs");
        Assert.AreEqual(2, System.Text.RegularExpressions.Regex.Count(window, @"PreferredMinimum(Width|Height)\s*=(?!=)"), "the least size is set in LeastSize alone");
        var least = Method(window, "private void LeastSize()");
        string[] parts =
        [
            "if (settingLeast)\n        {\n            leastAgain = true;\n            return;\n        }",
            "if (presenter.PreferredMinimumWidth == width && presenter.PreferredMinimumHeight == height) return;",
            "settingLeast = true;",
            "presenter.PreferredMinimumWidth = width;",
            "presenter.PreferredMinimumHeight = height;",
            "finally\n        {\n            settingLeast = false;\n        }",
            "if (leastAgain)\n        {\n            leastAgain = false;\n            LeastSize();\n        }",
        ];
        int before = -1;
        foreach (var part in parts)
        {
            int at = least.IndexOf(part, StringComparison.Ordinal);
            Assert.IsGreaterThan(before, at, part);
            before = at;
        }
    }
}
