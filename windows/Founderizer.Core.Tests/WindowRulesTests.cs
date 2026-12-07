using System;
using System.Collections.Generic;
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

    /// <summary>**Every address that the window opens comes from the link rule or from a fixed or host-checked source**
    /// (<see cref="LinkRule"/>; Door's finding of 1 December 2026). A link of a message, a card or a request's text (an
    /// agent's, or a stranger's through a chat app) opens only what <c>LinkRule.Opens</c> gives; each other open takes a
    /// fixed address (a provider's guide, the privacy page, the credit) or one that its own model checked for its host
    /// (<c>NetworkSignIn.Found</c>, <c>SignInLinks.Of</c>; Tailscale's <c>LoginLink</c> goes to the shell, which
    /// <see cref="AChatsFileGoesToTheShellOnlyThroughItsMarkedCopy"/> counts). So each <c>LaunchUri</c> and
    /// <c>NavigateUri</c> of the window is one of the lines below, and the line that gives its address stands a few lines
    /// before it, with no other binding of that name between. The bugs that this catches: the old line of Blocks.cs, which
    /// opened any absolute address of the text (<c>vnc:</c>, <c>search-ms:</c>, a UNC path); a check of the rule after the
    /// launch, or a launch of another address than the rule's; a new open of an address that no rule checks, also in a
    /// XAML file; a press whose address Windows' own Uri refuses, which would end the app.</summary>
    [TestMethod]
    public void EveryAddressThatTheWindowOpensComesFromTheLinkRuleOrAFixedSource()
    {
        (string File, string Open, string Source, string Name)[] opens =
        [
            ("Pages/Blocks.cs", "try { _ = global::Windows.System.Launcher.LaunchUriAsync(address); }",
             "if (run.Link is { } link && LinkRule.Opens(link) is { } address)", "address"),
            ("Pages/FirstRun/SetupParts.cs", "hyperlink.NavigateUri = address;",
             "else if (global::Founderizer.Core.LinkRule.Opens(link.Groups[2].Value) is { } address)", "address"),
            ("Pages/FirstRun/SetupParts.cs", "link.Click += (_, _) => _ = global::Windows.System.Launcher.LaunchUriAsync(page);",
             "var page = provider.Guide();", "page"),
            ("Pages/FirstRun/InstallPage.cs", "_ = global::Windows.System.Launcher.LaunchUriAsync(link);",
             "if ((now.Install.NetworkSignIn ?? now.ManagerInstall.NetworkSignIn)?.Url is { } link)", "link"),
            ("Pages/Agents/Setup/ManagerSetupPage.cs", "_ = global::Windows.System.Launcher.LaunchUriAsync(link);",
             "private static void OpenSignIn(Uri link, string? code)", "link"),
            ("Pages/FirstRun/ReportsPage.cs", "var privacy = new Hyperlink { NavigateUri = SetupScreens.PrivacyPage, Foreground = Look.Link };",
             "var privacy = new Hyperlink { NavigateUri = SetupScreens.PrivacyPage, Foreground = Look.Link };", "privacy"),
            ("Pages/SettingsPages.cs", "creditLink.NavigateUri = c.Profile;", "if (model.Credit is { } c)", "c"),
        ];
        var found = new[] { "*.cs", "*.xaml" }.SelectMany(kind => Directory.EnumerateFiles(Root, kind, SearchOption.AllDirectories))
            .Select(f => Path.GetRelativePath(Root, f).Replace('\\', '/'))
            .SelectMany(file => Source(file).Split('\n').Select(line => (File: file, Line: line.Trim())))
            .Where(l => !l.Line.StartsWith("//", StringComparison.Ordinal) &&
                        System.Text.RegularExpressions.Regex.IsMatch(l.Line, @"\bLaunchUri|\bNavigateUri\b"))
            .Select(l => l.File + ": " + l.Line).ToArray();
        CollectionAssert.AreEquivalent(opens.Select(o => o.File + ": " + o.Open).ToArray(), found, string.Join(" | ", found));
        foreach (var (file, open, source, name) in opens)
        {
            var lines = Source(file).Split('\n').Select(l => l.Trim()).ToList();
            var at = lines.IndexOf(open);
            Assert.IsGreaterThanOrEqualTo(0, at, $"{file}: {open}");
            var from = lines.LastIndexOf(source, at);
            Assert.IsGreaterThanOrEqualTo(0, from, $"{file}: {open} takes its address from {source}");
            // At most 6 lines apart: Blocks.cs's press is exactly 6 lines after its rule (its comment stands above the rule's
            // line for that), so a longer press handler moves its words out, and never this limit up.
            Assert.IsGreaterThanOrEqualTo(at - 6, from, $"{file}: {source} stands just before {open}");
            for (var i = from + 1; i < at; i++)
                Assert.IsFalse(!lines[i].StartsWith("//", StringComparison.Ordinal) && System.Text.RegularExpressions.Regex.IsMatch(
                                   lines[i], $@"(\bvar|\bout var|\{{ \}}|[(,]\s*\w+\??)\s+{name}\b|\b{name}\s*=[^=>]"),
                               $"{file}: {lines[i]} binds {name} again");
        }
        // A press of a text's link that Windows' own Uri refuses opens nothing, and does not end the app.
        var blocks = Source("Pages/Blocks.cs").Split('\n').Select(l => l.Trim()).ToList();
        Assert.AreEqual("catch (Exception) { }", blocks[blocks.IndexOf(opens[0].Open) + 1], "the press's launch is in its own try");
        // The sign-in's own link (SignInLinks.Of, only ever of the provider's own hosts): the two-argument OpenSignIn is
        // declared once and called from these two places.
        var setup = Source("Pages/Agents/Setup/ManagerSetupPage.cs");
        Assert.AreEqual(3, System.Text.RegularExpressions.Regex.Count(setup, @"\bOpenSignIn\([^)]"), "its declaration and its two calls");
        Assert.Contains("if (setup.TakeOpening() is { } opening) OpenSignIn(opening.Link, opening.Code);", setup);
        Assert.Contains("if (setup.View.SignIn is not { Link: { } link } page) return;", setup);
        Assert.Contains("OpenSignIn(link, page.ShownCode);", setup);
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

    /// <summary>The C# files of every program and library of the app, as the build copies them beside the tests.</summary>
    private static IEnumerable<(string Name, string Text)> AppSources()
    {
        var sources = Path.Combine(AppContext.BaseDirectory, "sources");
        return new[] { "windows", "launcher", "install", "core", "owner", "remote", "setup" }
            .SelectMany(part => Directory.EnumerateFiles(Path.Combine(sources, part), "*.cs", SearchOption.AllDirectories))
            .Select(file => (Path.GetRelativePath(sources, file).Replace('\\', '/'), File.ReadAllText(file).Replace("\r\n", "\n")))
            .OrderBy(file => file.Item1, StringComparer.Ordinal);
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
        Assert.AreEqual("Fleet/UiQueue.cs 2", Counts(@"\.Completed\s*\+="));
        Assert.AreEqual("", Counts(@"\bAppWindow\.Changed\s*\+="));
        Assert.Contains("context = new ExitSafeContext(work => queue.TryEnqueue(() => work()), Note, end, dropped);",
                        sources.Single(s => s.Name == "App.xaml.cs").Text);
        Assert.Contains("QueueGuard.Fault = end;", sources.Single(s => s.Name == "App.xaml.cs").Text);
        // The wrapper's own wrap: each of the six ways runs its work inside QueueGuard, and the one-argument run takes the
        // app's end, its exit and its note.
        var ways = sources.Single(s => s.Name == "Fleet/UiQueue.cs").Text;
        foreach (var head in new[] { "public static bool Enqueue(this DispatcherQueue queue, Action work)",
                                     "public static bool Enqueue(this DispatcherQueue queue, DispatcherQueuePriority priority, Action work)",
                                     "public static void OnTick(this DispatcherQueueTimer timer, Action work)",
                                     "public static void OnChanged(this AppWindow window, Action<AppWindowChangedEventArgs> work)",
                                     "public static void OnCompleted(this CompositionScopedBatch batch, Action work)",
                                     "public static void OnCompleted(this Storyboard board, Action work)" })
        {
            var at = ways.IndexOf(head, StringComparison.Ordinal);
            Assert.IsGreaterThanOrEqualTo(0, at, head);
            var body = ways[at..ways.IndexOf(';', at)];
            Assert.Contains("QueueGuard.Run(", body, head);
        }
        Assert.Contains("public static void Run(Action work) => Run(work, Fault, () => exitBegun, Note, Dropped);",
                        sources.Single(s => s.Name == "Fleet/QueueGuard.cs").Text);
    }

    /// <summary><paramref name="first"/> and then <paramref name="second"/>, both in <paramref name="text"/>.</summary>
    private static void Before(string text, string first, string second, string why)
    {
        var a = text.IndexOf(first, StringComparison.Ordinal);
        var b = text.IndexOf(second, StringComparison.Ordinal);
        Assert.IsTrue(a >= 0 && b > a, $"{why}: \"{first}\" before \"{second}\"");
    }
}
