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

    /// <summary>**Each answer of a page names that page** (the Mac's AnswerHolds.Place, F12): its one Undo stands where he
    /// gave it, on the card's line in that chat or under the request at hand on Needs you, and the pane's badge on every
    /// other page. The bugs that this catches: an answer path of a page (a tick, a quick reply, his words, a card with
    /// steps) that names no page or another one, so its Undo stands in the pane on the page where he answered, or nowhere
    /// near his press.</summary>
    [TestMethod]
    public void EachAnswerOfAPageNamesThatPage()
    {
        foreach (var (file, here) in new[] { ("Pages/ChatPage.cs", "Here"), ("Pages/NeedsPage.cs", "Page.Needs") })
        {
            var source = Source(file);
            var holds = System.Text.RegularExpressions.Regex.Matches(source, @"source\.(Hold|PressQuestion)\(([^;]*)\);").ToList();
            Assert.AreEqual(5, holds.Count, $"{file}: a press, a quick reply, his words, ticks and a card with steps");
            foreach (var hold in holds)
                Assert.IsTrue(hold.Groups[2].Value.EndsWith(", " + here + ")", StringComparison.Ordinal) ||
                              hold.Groups[2].Value.EndsWith(", " + here, StringComparison.Ordinal), $"{file}: {hold.Value}");
        }
        Assert.Contains("private Founderizer.Core.Page Here => Founderizer.Core.Page.Chat(agent);", Source("Pages/ChatPage.cs"));
    }

    /// <summary>**The badge under the request at hand reads the request's own height** (the Mac's NeedsBoard.answerBadge:
    /// 20 under its end). The bug that this catches (lane run 1 of U5a): the request at hand and "Nothing needs you"
    /// stretch to the height of their column, which a scroll gives to what stretches in it, so the badge stands at the
    /// column's foot, far from where he answered.</summary>
    [TestMethod]
    public void TheBadgeUnderTheRequestAtHandReadsItsOwnHeight()
    {
        var page = Source("Pages/NeedsPage.cs");
        Assert.Contains("step = new RequestStepView(this) { Margin = new Thickness(0, 66, 0, 24), VerticalAlignment = VerticalAlignment.Top };", page);
        Assert.Contains("HorizontalAlignment = HorizontalAlignment.Center,\n        VerticalAlignment = VerticalAlignment.Top,\n    };", page);
        Assert.Contains("double end = step.Visibility == Visibility.Visible ? top + step.ActualHeight + gap", Method(page, "private void PlaceBadge("));
    }

    /// <summary>**Ctrl+Z takes his held answer back only where the focus is in no text box** (the Mac's Edit › Undo of the
    /// badge): a text box keeps its own Undo of what he typed. The bugs that this catches: Ctrl+Z in the answer box or the
    /// composer takes the held answer back while he edits his words, or the window takes every Ctrl+Z and the box's own
    /// Undo is lost; a Ctrl+Z that undoes in another way than the pane's badge, so its page does not come back; and the
    /// pane's badge that still shows an answer that went (his next answer sent it) takes back the newer answer, which it
    /// does not show; and the page that the Undo opens after the window closed.</summary>
    [TestMethod]
    public void CtrlZTakesTheHeldAnswerBackOnlyOutsideATextBox()
    {
        var window = Source("MainWindow.xaml.cs");
        var start = window.IndexOf("var undoHeld = new KeyboardAccelerator { Key = VirtualKey.Z, Modifiers = VirtualKeyModifiers.Control };", StringComparison.Ordinal);
        Assert.IsGreaterThanOrEqualTo(0, start, "the accelerator");
        var handler = window[start..window.IndexOf("Root.KeyboardAccelerators.Add(undoHeld);", start, StringComparison.Ordinal)];
        Assert.Contains("FocusManager.GetFocusedElement(root) is TextBox or RichEditBox or PasswordBox) return;", handler);
        Assert.Contains("e.Handled = UndoHeld();", handler);
        Assert.Contains("paneBadge.Undone += badge => UndoHeld(badge.Need);", window, "the pane's badge takes the same path, for its own answer");
        var undo = Method(window, "private bool UndoHeld(long? need = null)");
        Assert.IsGreaterThan(undo.IndexOf("if (need is { } shown && source.State.HeldOnAPage()?.Need != shown) return false;", StringComparison.Ordinal),
                             undo.IndexOf("if (source.UndoOnAPage() is not { Place: { } place } held) return false;", StringComparison.Ordinal),
                             "only the answer that the badge names");
        Assert.IsGreaterThanOrEqualTo(0, undo.IndexOf("if (need is { } shown && source.State.HeldOnAPage()?.Need != shown) return false;", StringComparison.Ordinal));
        Assert.Contains("if (closed) return;", undo, "and no page opens after the close");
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

    /// <summary>**Each program of a build takes the brand** (Founderizer.Windows/Brand.props: the product's icon, and
    /// "Founderizer" as its product, description and company), and sets none of it over the props: the window's project
    /// and the launcher's, whose program the setup, the Start menu's entry and the list of installed apps show.
    /// BrandTests reads the brand in an assembly that the props built; this holds that these two take the same props. The
    /// window shows the same icon (<c>AppWindow.SetIcon</c>, from the file that its project puts beside the program).
    /// The bugs that this catches: a program that drops the props, or names an icon or a product of its own, and shows
    /// Windows' default icon or "Founderizer.App" again (the owner's test PC, 28 November 2026); a window that shows
    /// another icon.</summary>
    [TestMethod]
    public void EachProgramTakesTheBrandAndTheWindowShowsItsIcon()
    {
        var props = File.ReadAllText(Path.Combine(Root, "Brand.props"));
        Assert.Contains("<ApplicationIcon>$(FounderizerIcon)</ApplicationIcon>", props);
        Assert.Contains("<FounderizerIcon>$(MSBuildThisFileDirectory)Assets/Founderizer.ico</FounderizerIcon>", props);
        foreach (var name in new[] { "Product", "Company", "AssemblyTitle" }) Assert.Contains($"<{name}>Founderizer</{name}>", props, name);
        foreach (var (project, import) in new[] { (Path.Combine(Root, "Founderizer.Windows.csproj"), "Brand.props"),
                                                  (Path.Combine(AppContext.BaseDirectory, "sources", "launcher", "Founderizer.Launcher.csproj"), "../Founderizer.Windows/Brand.props") })
        {
            var text = File.ReadAllText(project);
            Assert.Contains($"<Import Project=\"{import}\" />", text, project);
            foreach (var own in new[] { "<ApplicationIcon", "<Win32Resource", "<Product>", "<Company>", "<AssemblyTitle>", "<FileDescription" })
                Assert.DoesNotContain(own, text, project);
        }
        var content = File.ReadAllText(Path.Combine(Root, "Founderizer.Windows.csproj")).Split('\n').Single(l => l.Contains("<Content Include=\"Assets/Founderizer.ico\"", StringComparison.Ordinal));
        foreach (var part in new[] { "Link=\"Founderizer.ico\"", "CopyToPublishDirectory=\"PreserveNewest\"" }) Assert.Contains(part, content);
        var window = Source("MainWindow.xaml.cs");
        Assert.Contains("ShowIcon();", Method(window, "public MainWindow("));
        var icon = Method(window, "private void ShowIcon(");
        Assert.Contains("System.IO.Path.Combine(AppContext.BaseDirectory, \"Founderizer.ico\")", icon);
        Assert.Contains("AppWindow.SetIcon(icon);", icon);
    }

    /// <summary>**A field's placeholder stands in its look's colour**, muted (white at 40 % for Add this PC's code), as
    /// the pictures draw it, never in WinUI's own near white, which reads as typed words. WinUI's TextBox takes that
    /// colour from its <c>PlaceholderForeground</c>, and from its theme resource only while the property is empty; a
    /// resource of the box alone did not take (measured on 28 November 2026: the code's "XXXX-XXXX" and Settings'
    /// address at #D0D0D0, where set 1 draws #8A8A8A). A PasswordBox (the VPS page's password and passphrase) has no such
    /// property: its template reads the resource of each state. The bugs that this catches: a text box whose placeholder
    /// colour is a resource only, and a password box with no resource of it.</summary>
    [TestMethod]
    public void AFieldsPlaceholderHasItsColourOnTheBox()
    {
        var boxes = 0;
        foreach (var file in Directory.EnumerateFiles(Root, "*.cs", SearchOption.AllDirectories))
        {
            var text = File.ReadAllText(file);
            if (!text.Contains("PlaceholderText", StringComparison.Ordinal)) continue;
            // A TextBox, or a box of a class of its own over TextBox (the first run's PlainTextBox): the property.
            if (System.Text.RegularExpressions.Regex.IsMatch(text, @"new\s+\w*TextBox\b"))
            {
                boxes++;
                Assert.Contains("PlaceholderForeground =", text, Path.GetRelativePath(Root, file));
            }
            // A PasswordBox has no such property in WinUI 3, and its template reads the theme resource itself: the
            // resource of each state (measured on the lane, 29 November 2026).
            if (System.Text.RegularExpressions.Regex.IsMatch(text, @"new\s+\w*PasswordBox\b"))
            {
                boxes++;
                Assert.Contains("Resources[\"TextControlPlaceholderForeground\" + state] = Look.Muted;", text, Path.GetRelativePath(Root, file));
            }
        }
        Assert.IsGreaterThanOrEqualTo(4, boxes, "the boxes with a placeholder: Field, SearchCard, the first run's StepField and SecretField");
    }

    /// <summary>**The dots of a server's box are the Mac's** (FleetShapeViews: <c>ShapeMetrics.line</c> and its width, round
    /// caps, the ring of <c>.next</c> with <c>dash: [0.1, 5.2]</c> and the dotted edge of a box with
    /// <c>ShapeMetrics.dots</c>), in WinUI's units: a dash counts in widths of the stroke, so each of the Mac's points is
    /// divided by the width. The PC's rule is "match the Mac" (29 November 2026), and one box shows one spacing. The bugs
    /// that this catches: a ring or an edge whose dots drift from the Mac's, as the PC's did toward set 8's denser
    /// dots.</summary>
    [TestMethod]
    public void TheServersBoxesHaveTheMacsDots()
    {
        var mac = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", "FleetShapeViews.swift"));
        var line = System.Text.RegularExpressions.Regex.Match(mac, @"static let line = Color\.white\.opacity\(([0-9.]+)\), lineWidth: CGFloat = ([0-9.]+)");
        var dots = System.Text.RegularExpressions.Regex.Match(mac, @"static let dots: \[CGFloat\] = \[([0-9.]+), ([0-9.]+)\]");
        var ring = System.Text.RegularExpressions.Regex.Match(mac, @"case \.next:\s*Circle\(\)\.strokeBorder\(ShapeMetrics\.line, style: StrokeStyle\(lineWidth: ShapeMetrics\.lineWidth, lineCap: \.round, dash: \[([0-9.]+), ([0-9.]+)\]\)\)");
        Assert.IsTrue(line.Success && dots.Success && ring.Success, "the Mac's dots are not where this test reads them");
        Assert.Contains("style: StrokeStyle(lineWidth: ShapeMetrics.lineWidth, lineCap: .round, dash: ShapeMetrics.dots)", mac, "the Mac's dotted edge");
        var (alpha, width) = (line.Groups[1].Value, line.Groups[2].Value);
        foreach (var (what, mark, on, off) in new[]
        {
            ("the ring", Method(Source("Pages/FirstRun/StepParts.cs"), "public static Ellipse NextRing("), ring.Groups[1].Value, ring.Groups[2].Value),
            ("the box's edge", Method(Source("Pages/FirstRun/SetupParts.cs"), "private static Grid Box("), dots.Groups[1].Value, dots.Groups[2].Value),
        })
        {
            Assert.Contains($"Stroke = Look.Brush(Look.White({alpha}))", mark, what);
            Assert.Contains($"StrokeThickness = {width},", mark, what);
            Assert.Contains($"StrokeDashArray = new DoubleCollection {{ {on} / {width}, {off} / {width} }},", mark, what);
            Assert.Contains("StrokeDashCap = PenLineCap.Round,", mark, what);
        }
    }

    /// <summary>**Each field of a provider's token has its provider's guide under it** (the Mac's <c>GuideLink</c> under the
    /// hub's provider's token and under the manager's own provider's token, on its page and on the build page): in each
    /// file, one <c>SetupParts.Guide</c> for each field that sends a token. The bug that this catches: a token field
    /// with no guide, as the build page's had until 29 November 2026.</summary>
    [TestMethod]
    public void EachTokenFieldHasItsProvidersGuide()
    {
        var fields = 0;
        foreach (var file in Directory.EnumerateFiles(Root, "*.cs", SearchOption.AllDirectories))
        {
            var text = File.ReadAllText(file);
            var sends = System.Text.RegularExpressions.Regex.Count(text, @"new PasteField\([^;]*Send(Managers)?TokenAsync");
            if (sends == 0) continue;
            fields += sends;
            Assert.AreEqual(sends, System.Text.RegularExpressions.Regex.Count(text, @"SetupParts\.Guide\("), Path.GetRelativePath(Root, file));
        }
        Assert.IsGreaterThanOrEqualTo(2, fields, "the token fields: the token page's and the build page's");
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

    /// <summary>**The wiring of the app's end** (PC piece E1): the app's module initializer makes its start (the exclusion,
    /// the flag of no heap and the handlers) before Main; App installs the UI thread's context and gives the context and
    /// the queue's wrapper the exit at the queue's shutdown and at the window's close; the window's first Closed handler
    /// begins the exit, then calls the store's dispose, then gives its task to DisposeEnd.Ended (exact statements, in this
    /// order); the launcher and the setup start through the same start. The bugs that this catches: one of these lines
    /// goes or changes (a dispose's throw that only the proofs' note keeps, a task that nobody reads, an exit that begins
    /// after the dispose or in a later handler of the close), and its part stops with no test to say so (the parts' own
    /// tests run with stand-ins).</summary>
    [TestMethod]
    public void TheAppsStartAndExitAreWired()
    {
        var app = Source("App.xaml.cs");
        foreach (var line in new[] { "[ModuleInitializer]\n    internal static void BeforeAnything() => CrashReports.Begin(\"app\");",
                                     "SynchronizationContext.SetSynchronizationContext(context);",
                                     "queue.ShutdownStarting += (_, _) => { context.BeginExit(); QueueGuard.BeginExit(); };",
                                     "window = new MainWindow(source, History.Asked(arguments), () => { context.BeginExit(); QueueGuard.BeginExit(); }, disposeFailed);",
                                     "QueueGuard.Fault = end;",
                                     "disposeFailed = e => CrashReports.Dropped(\"app\", \"the store's dispose\", e, (who, line) => InstallFolder.ForUser().Log(who, line));",
                                     "Action<Exception> dropped = e => CrashReports.Dropped(\"app\", \"a continuation\", e, (who, line) => InstallFolder.ForUser().Log(who, line));",
                                     "QueueGuard.Dropped = e => CrashReports.Dropped(\"app\", \"a callback of the queue\", e, (who, line) => InstallFolder.ForUser().Log(who, line));",
                                     "context = new ExitSafeContext(work => queue.TryEnqueue(() => work()), Note, end, dropped);" })
            Assert.Contains(line, app);
        // The window's first Closed handler starts the exit, before any other handler of the close: its statements, each
        // a whole line, in this order.
        var window = Source("MainWindow.xaml.cs");
        var first = window.IndexOf("Closed += ", StringComparison.Ordinal);
        Assert.IsGreaterThanOrEqualTo(0, first);
        var handler = window[first..window.IndexOf("        };", first, StringComparison.Ordinal)].Split('\n').Select(l => l.Trim()).ToList();
        var steps = new[] { "beginExit();", "ending = source.DisposeAsync();", "_ = DisposeEnd.Ended(ending, disposeFailed);" }
            .Select(step => handler.IndexOf(step)).ToArray();
        Assert.IsTrue(steps[0] >= 0 && steps[0] < steps[1] && steps[1] < steps[2],
                      $"the first Closed handler begins the exit, then disposes, then reads the dispose's task: lines {string.Join(", ", steps)}");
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

    /// <summary>**Each setup that the window's store makes reads only while the window is in front** (the readers of piece
    /// U6a, 29 November 2026): the manager's first setup and an agent's setup in its chat's place take
    /// <c>ManagerSetupSettings.InFront</c>, never the freshness of the reading alone. A minimized window keeps its page
    /// loaded, and the store's wait keeps its reading current behind. The bug: a setup's page that reads the hub's servers
    /// and machines every 2 or 5 seconds for days behind.</summary>
    [TestMethod]
    public void EachSetupOfTheWindowsStoreReadsOnlyInFront()
    {
        var store = Source("Fleet/StoreSource.cs");
        var fresh = System.Text.RegularExpressions.Regex.Matches(store, @"\bFresh = [^\n]*").Select(m => m.Value.Trim()).ToList();
        Assert.AreEqual(1, fresh.Count, "the manager's first setup (U3)");
        foreach (var line in fresh)
            StringAssert.StartsWith(line, "Fresh = ManagerSetupSettings.InFront(() => store.State, () => DateTimeOffset.UtcNow)", line);
        // The setup of another agent (U6a, U5c) takes the library's own rule, which AgentSignInTests holds.
        StringAssert.Contains(Source("Fleet/StoreSource.cs"), "new AgentSignIn(");
    }

    /// <summary>**The window's place in front goes to the reads of an agent's sign-in at once** (piece U6a; the Windows
    /// coordinator's yes of 29 November 2026): the store raises no change for its place in front alone, so the window's
    /// store gives each change of it to <c>AgentSignIn.Note</c> itself, after the store took it. <c>AgentSignInTests</c>
    /// holds what Note does with it: the reads stop behind, and the read of the open chat goes at once in front. The bug:
    /// the first read after the window comes to the front waits for a turn of 30 seconds, and a chat's reads run their
    /// turns behind.</summary>
    [TestMethod]
    public void TheWindowsPlaceInFrontGoesToTheSignInsReadsAtOnce()
    {
        var front = Method(Source("Fleet/StoreSource.cs"), "public void SetFront(bool front)");
        var took = front.IndexOf("store.SetFront(front);", StringComparison.Ordinal);
        Assert.IsGreaterThanOrEqualTo(0, took, "the store takes it first");
        Assert.IsGreaterThan(took, front.IndexOf("signIns?.Note(store.State);", StringComparison.Ordinal), "then the sign-in's reads");
    }

    /// <summary>**The window keeps the newer state of two changes** (piece U6a; the readers' rule of 29 November 2026):
    /// StoreSource's own change of an agent's setup comes from another thread, so it can come after a newer change of the
    /// store. <c>Apply</c> keeps the state with the higher <c>StoreState.Version</c> before it takes it, and still looks
    /// again at what the change is about. The bug: the window draws an older state of the fleet until the next change.</summary>
    [TestMethod]
    public void TheWindowKeepsTheNewerStateOfTwoChanges()
    {
        var apply = Method(Source("MainWindow.xaml.cs"), "private void Apply(StoreState next, long arrived)");
        var keeps = apply.IndexOf("if (next.Version < state.Version) next = state;", StringComparison.Ordinal);
        Assert.IsGreaterThanOrEqualTo(0, keeps, "the version's compare");
        Assert.IsGreaterThan(keeps, apply.IndexOf("state = next;", StringComparison.Ordinal), "before the window takes the state");
    }
}
