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
    /// column's foot, far from where he answered. Its margin under it is 56, the Mac's NeedsBoard padding (6d14a904e9).</summary>
    [TestMethod]
    public void TheBadgeUnderTheRequestAtHandReadsItsOwnHeight()
    {
        var page = Source("Pages/NeedsPage.cs");
        Assert.Contains("step = new RequestStepView(this) { Margin = new Thickness(0, 66, 0, 56), VerticalAlignment = VerticalAlignment.Top };", page);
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

    /// <summary>**A second start of the app on the same store ends before the app is made, and the launcher counts its end
    /// as no failure** (AppStart, OneCopyGate, LaunchPlan; one copy for each store folder, as the Mac app runs once). The
    /// bugs that this catches: the decision after Application.Start, so a second copy makes its App, its store and its
    /// outbox on the same folder before it ends; WinUI's generated Main in the place of the app's own
    /// (DISABLE_XAML_GENERATED_MAIN gone, or a command line that replaces the defines), so no decision runs at all; a start
    /// that ends with 0, which the launcher keeps as a failed update; a notification's press whose activation is read
    /// before this process registered its activator (the SDK ends the process at once, and the press is lost with no
    /// line); the update's restart that goes on beside a copy with a window (a second writer of the store); a start that
    /// goes on after a wait that ran out, beside the copy that took the gate first or that holds the key (two starts at
    /// a slow close); a start on a free gate beside a copy that went on without it; a later start that ends with no
    /// window to the front; the copy's close that says "it ends" after a handler of the close pumped; and a launcher that
    /// tries the waiting build while a copy of the one copy runs, counts an app from before it, asks at the update's own
    /// restart, or counts a hand-over as a failure.</summary>
    [TestMethod]
    public void ASecondStartEndsBeforeTheAppIsMade()
    {
        int At(string text, string part) => text.IndexOf(part, StringComparison.Ordinal);
        var start = Source("AppStart.cs");
        var main = Method(start, "private static int Main(string[] args)");
        Assert.IsGreaterThanOrEqualTo(0, At(main, "one = OneCopyGate.Decide(args);"), "Main decides");
        Assert.IsGreaterThan(At(main, "one = OneCopyGate.Decide(args);"), At(main, "if (!one) return OneCopy.HandedOver;"), "and ends with the hand-over's code");
        Assert.IsGreaterThan(At(main, "if (!one) return OneCopy.HandedOver;"), At(main, "Microsoft.UI.Xaml.Application.Start("), "before Application.Start");
        var project = Source("Founderizer.Windows.csproj");
        Assert.Contains("<StartupObject>Founderizer.Windows.AppStart</StartupObject>", project);
        Assert.Contains("DISABLE_XAML_GENERATED_MAIN", project);
        var gate = Method(start, "public static bool Decide(string[] args)");
        // the one go-on: this process holds the key (or the SDK gives none); a live copy that holds it has the start (a press:
        // only its front), and the gate goes back
        Assert.AreEqual(1, System.Text.RegularExpressions.Regex.Count(start, @"return Go\("), "one place where a start goes on");
        var take = Method(start, "private static bool TakeKeyOrHandOver(string keyName, bool press, bool tookGate, string why)");
        Assert.Contains("if (found is null || found.IsCurrent) return Go(why);", take);
        Assert.Contains("if (press) FrontOf((int)found.ProcessId);\n        else Redirect(found);\n        if (tookGate) gate!.ReleaseMutex();", take,
                        "a live copy that holds the key has the start, a press is not read, and the gate goes back");
        Assert.AreEqual(0, System.Text.RegularExpressions.Regex.Count(gate, @"Register\("), "no start registers its key apart from it");
        var waits = gate[At(gate, "bool ends = Ends(name);")..At(gate, "var holder = Holder(keyName);")];
        Assert.Contains("if (ends || press)", waits, "a copy that ends, and a press, wait first");
        Assert.DoesNotContain("Redirect(", waits, "and read no press");
        var hands = Method(start, "private static bool HandOverOrGo(string keyName, bool press, string why)");
        Assert.Contains("if (press) FrontOf((int)holder.ProcessId);\n            else Redirect(holder);", hands, "a press after the wait: only the front");
        // after a wait that ran out, the copy that holds the key, then a window, and only then a go-on
        Assert.IsTrue(At(hands, "if (Holder(keyName) is { } holder)") is var key and >= 0 && key < At(hands, "if (FrontOfAnother()) return End(") &&
                      At(hands, "if (FrontOfAnother()) return End(") < At(hands, "return TakeKeyOrHandOver("), "no go-on beside a copy that holds the key or shows a window");
        var front = At(gate, "var front = holder is not null ? Redirect(holder) : FrontOfAnother();");
        Assert.IsGreaterThanOrEqualTo(0, front, "every start that meets a copy, the update's restart too, gives it the start");
        Assert.IsGreaterThan(front, At(gate, "if (Wait(afterUpdate ? UpdateWait : EndWait, keyName, stopAtKey: holder is null))"), "before it waits");
        Assert.Contains("FrontOfAnother();\n        return End(\"the copy that holds the gate shows no window yet\");", gate, "a window to the front at the end");
        // the close says "it ends" in the window's first Closed handler, after the exit began and before the dispose
        var window = Source("MainWindow.xaml.cs");
        var close = window[At(window, "Closed += ")..];
        Assert.IsTrue(At(close, "beginExit();") is var begun and >= 0 && begun < At(close, "OneCopyGate.Leave();") &&
                      At(close, "OneCopyGate.Leave();") < At(close, "ending = source.DisposeAsync();"), "Leave in the first Closed handler");
        var launcher = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", "launcher", "Program.cs")).Replace("\r\n", "\n");
        Assert.Contains("var appRuns = !restart && OneCopy.GateHeld(OneCopy.UserStore);", launcher, "an app runs: a copy that holds the store's gate, also one that ends");
        Assert.Contains("return Choose(folder, passOn, restart: after is not null);", launcher, "the update's restart never asks");
        Assert.Contains("if (LaunchPlan.TriesNext(folder, appRuns) is { } next)", launcher, "no waiting build while the app runs");
        Assert.IsGreaterThanOrEqualTo(0, At(launcher, "if (!LaunchPlan.Failed(goodStart: false, process.ExitCode))"));
        Assert.IsGreaterThan(At(launcher, "if (!LaunchPlan.Failed(goodStart: false, process.ExitCode))"),
                             launcher.LastIndexOf("folder.MarkFailed(next);", StringComparison.Ordinal), "a hand-over is not marked failed");
        Assert.Contains("public static string Store => OneCopy.UserStore;", Source("Fleet/WindowsParts.cs"), "the launcher reads the window's own store");
    }

    /// <summary>**The chat's box keeps his words until the store took them** (the store's part: FilePlaceTests'
    /// AStoppedSendKeepsHisWordsAndASentOneTakesThem; the box's rule: BoxDraftTests). The bugs that this catches: the box
    /// empties at his Send, and its empty text goes to the draft, so a Send that stops before it goes loses his words with
    /// no line; a page that does not follow the store's draft (<see cref="BoxDraft"/>), so the box keeps the words that
    /// went; a box whose texts do not all reach the draft; a page that gives its own shown text back as his words; a press
    /// that a Send before stops with no line until the hub's receipt (the readers' round 2); and a page that left the
    /// window that still gives.</summary>
    [TestMethod]
    public void TheChatsBoxKeepsHisWordsUntilTheStoreTookThem()
    {
        var page = Source("Pages/ChatPage.cs");
        Assert.Contains("composer.Sent += () => _ = SendAsync();", page, "his Send sends, and empties nothing");
        Assert.Contains("composer.Typed += Give;", page, "each text of the box goes to the draft");
        Assert.Contains("boxDraft.Give(text, words => source.SetDraft(agent, words));", page, "by the box's rule, from its own version");
        var send = Method(page, "private async Task SendAsync()");
        Assert.DoesNotContain("composer.Clear()", send);
        Assert.DoesNotContain("return;", send, "a press while a Send runs sends too: the store reads the draft in its turn");
        Assert.Contains("boxDraft.Take(composer.Box.Text, s.Drafts.GetValueOrDefault(agent, \"\"), s.Version)",
                        Method(page, "private void Sync(StoreState s)"), "the box follows the store's draft by its rule");
        var show = Method(page, "public void Show(StoreState next, DateTimeOffset at, bool reduceMotion)");
        Assert.Contains("boxDraft.Showed(model.Composer.Draft, next.Version);", show, "the page's own text is none of his");
        Assert.Contains("else Sync(next);", show, "at each change of the store");
        Assert.Contains("boxDraft.Gone = true;", page, "a page that left the window gives nothing more");
        Assert.Contains("Loaded += (_, _) => boxDraft.Gone = false;", page);
    }

    /// <summary>**A task's guidance box keeps its words until the store took them**, as the chat's box (the Mac's
    /// guidanceDrafts and takeWords of a steer; ChatQuotesTests.TheGuidanceBoxKeepsItsWordsAndQuotesUntilTheOutboxHasThem
    /// holds the store's part). The bugs that this catches: the box empties at his Send, so a guidance that does not go
    /// loses his words; a box whose words never reach the store's draft, so nothing tells it that they went; a box that
    /// empties before the store took them, or never; and the chat's faults of the readers' round 2.</summary>
    [TestMethod]
    public void TheTasksGuidanceBoxKeepsItsWordsUntilTheStoreTookThem()
    {
        var page = Source("Pages/TasksPages.cs");
        Assert.Contains("guidance.Sent += () => _ = GuideAsync();", page, "his Send sends, and empties nothing");
        Assert.Contains("boxDraft.Give(text, words => source.SetGuidanceDraft(id, words));", page, "each text of the box goes to the draft");
        Assert.Contains("            Give(text);", page, "as he types");
        var guide = Method(page, "private async Task GuideAsync()");
        Assert.DoesNotContain("guidance.Clear()", guide);
        Assert.DoesNotContain("return;", guide, "a press while a guidance runs sends too");
        Assert.Contains("await source.GuideAsync(id);", guide, "the store reads the draft in its turn");
        Assert.Contains("boxDraft.Take(guidance.Box.Text, s.GuidanceDrafts.GetValueOrDefault(id, \"\"), s.Version)",
                        Method(page, "private void Sync(StoreState s)"), "the box follows the store's draft by its rule");
        var show = Method(page, "public void Show(StoreState next, DateTimeOffset at, bool reduceMotion)");
        Assert.Contains("boxDraft.Showed(next.GuidanceDrafts.GetValueOrDefault(id, \"\"), next.Version);", show, "the page's own text is none of his");
        Assert.Contains("else Sync(next);", show, "at each change of the store");
        Assert.Contains("boxDraft.Gone = true;", page, "a page that left the window gives nothing more");
        Assert.Contains("Loaded += (_, _) => boxDraft.Gone = false;", page);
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

    /// <summary>**Each doc summary stands right above its own declaration.** The bug that this catches: a declaration put
    /// between a summary and the one that it describes (5a7c677066, 618d13d28f), so that two summaries stand one above the
    /// other: the upper one describes nothing, the declaration under them has the lower one's words, and the first cref
    /// that a later change writes in the upper one breaks the build (CS1574, with warnings as errors).</summary>
    [TestMethod]
    public void EachDocSummaryStandsAboveItsOwnDeclaration()
    {
        var found = new List<string>();
        foreach (var (name, text) in AppSources())
        {
            var lines = text.Split('\n').Select(line => line.Trim()).ToArray();
            for (int i = 1; i < lines.Length; i++)
                if (lines[i - 1].StartsWith("///", StringComparison.Ordinal) && lines[i - 1].EndsWith("</summary>", StringComparison.Ordinal) &&
                    lines[i].StartsWith("/// <summary>", StringComparison.Ordinal))
                    found.Add($"{name}:{i + 1}");
        }
        Assert.AreEqual("", string.Join(", ", found));
    }

    /// <summary>**Each feature of the hub that the app's code names has its line in PARITY.md, in one of parity.py's
    /// states**, and each feature that the app names in <c>X-Fleet-Draws</c> is built there. The code names a feature in
    /// five forms: "owner feature `name`" in a comment; a value of a name that holds <c>Feature</c>
    /// (<c>OfficeFeature = "office_files"</c>); a check with a literal (<c>s.Offers("x")</c>, <c>features.Contains("x")</c>);
    /// a check with a string constant, read by the constant's last name (<c>s.Offers(StateStreamFeature)</c>,
    /// <c>features.Contains(FleetShapeHub.Kept)</c>); and a list of names (<c>Features = ["servers", …]</c>).
    /// <c>parity.py</c> lists a feature with no line as one that the PC does not have, and a state that is none of its three
    /// ("built", "waits", "not planned", each alone or with its piece in brackets) as no known state. The bugs that this
    /// catches: a port that gives the PC a feature and no line (618d13d28f gave it need_proposal and need_question_fold;
    /// office_files, ui_state_stream, key_table, fleet_shape and hub_shared_later had none either), so the next builder or
    /// reader takes a built feature for missing; a line whose state is a typing error ("buit"), which no count of a state
    /// takes; and a feature that the PC tells the hub it draws, so the hub gives the agents its parameter, while PARITY.md
    /// says that it waits.</summary>
    [TestMethod]
    public void EachFeatureThatTheAppNamesHasItsLineInParity()
    {
        var lines = File.ReadLines(Path.Combine(AppContext.BaseDirectory, "PARITY.md"))
            .Select(line => System.Text.RegularExpressions.Regex.Match(line, @"^\|\s*`([a-z0-9_]+)`\s*\|\s*([^|]+?)\s*\|"))
            .Where(match => match.Success)
            .ToDictionary(match => match.Groups[1].Value, match => match.Groups[2].Value, StringComparer.Ordinal);
        Assert.AreEqual("", string.Join(", ", lines.Where(line => !System.Text.RegularExpressions.Regex.IsMatch(line.Value, @"^(built|waits|not planned)( \(.*\))?$"))
                                                   .Select(line => $"{line.Key} ({line.Value})")),
                        "a state that is none of parity.py's");
        var sources = AppSources().ToList();
        // The app's string constants by their names: a check through a constant names the constant's value.
        var constants = sources
            .SelectMany(file => System.Text.RegularExpressions.Regex.Matches(file.Text, @"\bconst string\b([^;]*);"))
            .SelectMany(declaration => System.Text.RegularExpressions.Regex.Matches(declaration.Groups[1].Value, @"(\w+)\s*=\s*""([a-z0-9_]+)"""))
            .ToLookup(constant => constant.Groups[1].Value, constant => constant.Groups[2].Value, StringComparer.Ordinal);
        var named = new System.Text.RegularExpressions.Regex(
            @"owner feature `(?<f>[a-z0-9_]+)`" +
            @"|\b\w*Feature\w*\s*=\s*""(?<f>[a-z0-9_]+)""" +
            @"|\b(?:Offers|\w*[Ff]eatures\??\.Contains)\(\s*(?:""(?<f>[a-z0-9_]+)""|(?:\w+\.)*(?<c>\w+))\s*\)" +
            @"|\b\w*Features\w*\s*=\s*\[(?<a>[^\]]*)\]");
        IEnumerable<string> Names(System.Text.RegularExpressions.Match m) =>
            m.Groups["f"].Success ? new[] { m.Groups["f"].Value }
            : m.Groups["c"].Success ? constants[m.Groups["c"].Value]
            : System.Text.RegularExpressions.Regex.Matches(m.Groups["a"].Value, @"""([a-z0-9_]+)""").Select(item => item.Groups[1].Value);
        var missing = sources
            .SelectMany(file => named.Matches(file.Text).SelectMany(m => Names(m)).Select(feature => (Feature: feature, file.Name)))
            .Where(use => !lines.ContainsKey(use.Feature))
            .GroupBy(use => use.Feature)
            .Select(use => $"{use.Key} ({use.First().Name})");
        Assert.AreEqual("", string.Join(", ", missing));
        Assert.AreEqual("", string.Join(", ", HubClient.Draws.Where(feature => !lines.TryGetValue(feature, out var state) || !state.StartsWith("built", StringComparison.Ordinal))),
                        "a feature that the app names in X-Fleet-Draws");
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

    /// <summary>**The key card's probe is the proofs' alone, and it writes no key** (PC piece U5d; the area session's
    /// condition of 30 November 2026): every line of the probe of the key's field (FOUNDERIZER_KEY_PROBE) stands between
    /// <c>#if PROOFS</c> and its <c>#endif</c>, so a release build has none of it, also when the variable is set; and its
    /// line writes lengths, never the box's or the form's words; and each <c>#if PROOFS</c> block holds whole members, so the
    /// file without them has as many <c>{</c> as <c>}</c>. The bugs that this catches: a probe that a customer's build
    /// compiles and runs on a variable, a line that carries the key into a file, and an <c>#endif</c> before the end of
    /// the probe's method, which left a release build with one <c>}</c> too many (the Vault area, 30 November 2026).</summary>
    [TestMethod]
    public void TheKeyCardsProbeIsTheProofsAloneAndWritesNoKey()
    {
        var source = Source("Pages/Cards/KeyCard.cs");
        var outside = System.Text.RegularExpressions.Regex.Replace(source, @"#if PROOFS\n.*?#endif\n", "", System.Text.RegularExpressions.RegexOptions.Singleline);
        foreach (var word in new[] { "FOUNDERIZER_KEY_PROBE", "Probe(", "AppendAllText", ".Mode" })
            Assert.DoesNotContain(word, outside, $"{word} outside #if PROOFS");
        Assert.AreEqual(outside.Count(c => c == '{'), outside.Count(c => c == '}'), "a release build has as many { as }");
        var probe = Method(source, "private void Probe(");
        Assert.Contains("FOUNDERIZER_KEY_PROBE", probe);
        Assert.Contains("Password.Length", probe, "a length of the key");
        Assert.DoesNotContain("{field?.Secret?.Password}", probe);
        foreach (var value in new[] { "Password}", "Text.Text}", "Login.Password}", "Password ", "Login.Password," })
            Assert.DoesNotContain(value, probe.Replace("Password.Length", "LENGTH").Replace("Text.Length", "LENGTH"), "no words of the key, only lengths");
    }

    /// <summary>**No box of the key card keeps a key that its form let go** (the readers of PC piece U5d, MUST 2): each draw
    /// sets every kept field from the form's words in every phase, at the draw's own level and not in the branch of the
    /// form's phase; a new form's boxes are made only after the old ones are emptied; and the sheet's close and a card that
    /// lets its form go empty the view's boxes. The bugs that this catches: the whole key kept in a collapsed PasswordBox for
    /// the card's life after a save, after "Answer with it", after the sheet closed, or after another request took the
    /// card.</summary>
    [TestMethod]
    public void NoBoxOfTheKeyCardKeepsAKeyThatItsFormLetGo()
    {
        var card = Source("Pages/Cards/KeyCard.cs");
        var draw = Method(card, "private void Draw()");
        const string every = "if (presence.OnScreen) field.Take(ValueOf(id, h.Form));";
        var at = draw.IndexOf(every, StringComparison.Ordinal);
        Assert.IsGreaterThanOrEqualTo(0, at, "each draw sets every box from the form");
        Assert.AreEqual(2, draw[..at].Count(c => c == '{') - draw[..at].Count(c => c == '}'), "at the draw's own level, in every phase");
        Assert.DoesNotContain("field.Set(", Method(card, "private void DrawRows("), "not only for the rows of the form's phase");
        var show = Method(card, "public void Show(KeyFormShelf.Hold next");
        Before(show, "old.LetGo();", "fields.Clear();", "the old boxes empty before they go");
        Assert.Contains("field.LetGo();", Method(card, "public void Release()"));
        Assert.Contains("form.Release();", Method(card, "public void Find(IKeyForms? forms"));
        Assert.Contains("view.Release();", Method(Source("Pages/Cards/PasteGuard.cs"), "void Close()"));
    }

    /// <summary><paramref name="first"/> and then <paramref name="second"/>, both in <paramref name="text"/>.</summary>
    private static void Before(string text, string first, string second, string why)
    {
        var a = text.IndexOf(first, StringComparison.Ordinal);
        var b = text.IndexOf(second, StringComparison.Ordinal);
        Assert.IsTrue(a >= 0 && b > a, $"{why}: \"{first}\" before \"{second}\"");
    }

    /// <summary>**A box that the key card lets go empties no open form** (the readers of PC piece U5d, round 2, MUST 1): a
    /// field's changes stop before its box empties (a TextBox raises TextChanged after the call that set it), the box is the
    /// form's again only once it holds the form's words, and every way that the view lets a box go is that one way. The bug
    /// that this catches: on Needs you, a user name and a password typed in one login request, another request opened, and
    /// the first one back with its user name emptied by the late change of its emptied box.</summary>
    [TestMethod]
    public void ABoxThatTheKeyCardLetsGoEmptiesNoOpenForm()
    {
        var card = Source("Pages/Cards/KeyCard.cs");
        foreach (var handler in new[] { "Secret.PasswordChanged += (_, _) => { if (!setting && !letGo) Changed?.Invoke(given = Secret.Password); };",
                                        "Text.TextChanged += (_, _) => { if (!setting && !letGo) Changed?.Invoke(given = Text.Text); };" })
            Assert.Contains(handler, card);
        Before(Method(card, "public void LetGo()"), "letGo = true;", "Set(\"\");", "the changes stop before the box empties");
        Before(Method(card, "public void Take(string words)"), "Set(words);", "letGo = false;", "the box is the form's again only once it holds the form's words");
        Assert.DoesNotContain(".Blank()", card, "one way to let a box go");
    }

    /// <summary>**A key press that a draw meets is not lost** (the readers of PC piece U5d, round 2, CHECK 2): a draw sets a box
    /// from the form only when the form's words are not the ones that this box gave it last, so the box keeps its own newer
    /// words. The bug that this catches: fast typing that loses its last character, when a draw comes between a key press
    /// and its change event and puts the form's older words back in the box.</summary>
    [TestMethod]
    public void AKeyPressThatADrawMeetsIsNotLost()
    {
        var card = Source("Pages/Cards/KeyCard.cs");
        Assert.Contains("if (letGo || words != given) Set(words);", Method(card, "public void Take(string words)"));
        foreach (var handler in new[] { "Changed?.Invoke(given = Secret.Password);", "Changed?.Invoke(given = Text.Text);" })
            Assert.Contains(handler, card, "each change keeps the words that the box gave");
    }

    /// <summary>**A field's memory of its words keeps no key that the field let go** (the coordinator's read of PC piece U5d,
    /// after round 2): LetGo forgets the words that the box gave, and Take keeps the form's words that it drew. The bugs that
    /// this catches: the typed key kept in the field's memory for the view's whole life after a save (a PasswordBox raises
    /// its change inside the call that empties it, so no change reports the empty box); and a memory that goes stale, so
    /// that a form that goes to "" and back to the same words is never drawn in the box.</summary>
    [TestMethod]
    public void AFieldsMemoryOfItsWordsKeepsNoKeyThatItLetGo()
    {
        var card = Source("Pages/Cards/KeyCard.cs");
        Before(Method(card, "public void LetGo()"), "given = null;", "Set(\"\");", "the memory goes with the words");
        Before(Method(card, "public void Take(string words)"), "if (letGo || words != given) Set(words);", "given = words;", "the memory is the form's drawn words");
    }

    /// <summary>**The window's grant of a key again is the library's read grant, held to its place** (PC piece U5f; the
    /// readers of round 2 and the Vault area): the setup of an agent on a key gives its key again through
    /// <c>ModelKeyGrant.GiveAsync</c> (Read, signed first; VaultSaveTests holds it), with the store's calls held to the hub
    /// and generation of now, as each form's are. The bugs that this catches: a grant of its own in the window, of another
    /// level or order; and a grant that goes to another hub or generation that the store moved to between the press and
    /// the send.</summary>
    [TestMethod]
    public void TheKeysGrantAgainIsAReadGrantHeldToItsPlace()
    {
        var grant = Method(Source("Fleet/KeyForms.cs"), "public Task<bool> GrantReadAsync(");
        Assert.Contains("var calls = VaultCalls.Of(store).Held();", grant);
        Assert.Contains("return ModelKeyGrant.GiveAsync(calls, new VaultSigning(calls, OwnerKey, clock), reference, agent,", grant);
        Assert.DoesNotContain("SecretGrant.", grant);
    }

    /// <summary>**A key card off the window keeps no key** (the readers of PC piece U5d, round 2, SHOULD 2): the view's last
    /// Unloaded lets its boxes go, while its form keeps the words for its next Loaded. The bug that this catches: a page that
    /// the window left, or a card scrolled away, whose PasswordBox keeps the whole key until its next Loaded or the GC, and
    /// never hears the form's close or its save.</summary>
    [TestMethod]
    public void AKeyCardOffTheWindowKeepsNoKey()
    {
        var card = Source("Pages/Cards/KeyCard.cs");
        var unloaded = card[card.IndexOf("Unloaded += (_, _) =>", card.IndexOf("internal sealed class KeyFormView", StringComparison.Ordinal), StringComparison.Ordinal)..];
        unloaded = unloaded[..unloaded.IndexOf("};", StringComparison.Ordinal)];
        Before(unloaded, "if (!presence.Unloaded()) return;", "foreach (var field in fields.Values) field.LetGo();", "a view off the window lets its boxes go");
    }

    /// <summary>**"Paste it anyway" pastes the whole text** (the readers of PC piece U5d, round 2, SHOULD 3): its read of the
    /// clipboard has no cap but the block's own size and its first NUL, while the guard's own read keeps one character over
    /// the Mac's 100,000. The bug that this catches: a clipboard that took a text over 100,000 characters before the press,
    /// pasted cut with no sign.</summary>
    [TestMethod]
    public void PasteItAnywayPastesTheWholeText()
    {
        var guard = Source("Pages/Cards/PasteGuard.cs");
        Assert.Contains("if (Clipboard(int.MaxValue) is { } text) Insert(box, text);", Method(guard, "public void PasteAnyway()"));
        Assert.Contains("internal static string? Clipboard(int most = KeyCut.Most + 1)", guard, "the guard's own read keeps its cap");
    }

    /// <summary>**A new set of the key card's rows moves no field** (the readers of PC piece U5d, SHOULD 6; the 960 fault of
    /// run 3): the rows of a set are placed with no panel emptied, and only the rows with no field leave the grid. The bug
    /// that this catches: Details that open the note's row, or a key found in the note at Save, make the rows again and move
    /// the live PasswordBox to a new parent, which ended the app with 0xc000027b.</summary>
    [TestMethod]
    public void ANewSetOfTheKeyCardsRowsMovesNoField()
    {
        var card = Source("Pages/Cards/KeyCard.cs");
        foreach (var head in new[] { "private void DrawRows(", "private void PlaceRows(", "private void PlaceAlone(" })
            Assert.DoesNotContain("Children.Clear()", Method(card, head), head);
        var rows = Method(card, "private void PlaceRows(");
        Assert.Contains("foreach (var made in rowViews.Where(v => !v.HoldsField)) rowsPanel.Children.Remove(made);", rows);
        Assert.AreEqual(1, System.Text.RegularExpressions.Regex.Count(rows, @"Children\.Remove\("), "no other row leaves the grid");
        Assert.DoesNotContain("Children.Remove(", Method(card, "private void PlaceAlone("));
    }

    /// <summary>**A held key goes only where the owner chose** (the readers of PC piece U5d, SHOULDs 5, 7 and 8): "Save it as a
    /// secret" takes the key out of his words only once the card opened with it, then the box forgets its undo; "Paste it
    /// anyway" gives the store the words with the key before his choice; and the clipboard is read within its block. The
    /// bugs that this catches: a key cut out of his words for a card that never opened, and brought back by Ctrl+Z; the
    /// hold that asks a second time after "Paste it anyway"; and a read past the clipboard's block that ends the app.</summary>
    [TestMethod]
    public void AHeldKeyGoesOnlyWhereTheOwnerChose()
    {
        var field = Source("Pages/Field.cs");
        var saved = Method(field, "private void Saved()");
        Before(saved, "if (SaveKey?.Invoke(cut.Key) != true) return;", "box.Text = cut.Words;", "the card opened first");
        Before(saved, "box.Text = cut.Words;", "box.ClearUndoRedoHistory();", "then the undo forgets the key");
        Assert.Contains("pasteGuard.TakeKey(key => SaveKey?.Invoke(key) == true);", saved);
        var guard = Source("Pages/Cards/PasteGuard.cs");
        var take = Method(guard, "public bool TakeKey(");
        Before(take, "if (!save(", "Held = null;", "the hold stays for a card that did not open");
        var kept = Method(field, "private void Kept()");
        Before(kept, "Typed?.Invoke(box.Text);", "KeepPressed?.Invoke();", "the store has the words before his choice");
        var clipboard = Method(guard, "internal static string? Clipboard(");
        Assert.Contains("GlobalSize(data)", clipboard);
        Assert.Contains("Marshal.PtrToStringUni(at, length)", clipboard);
        Assert.DoesNotContain("Marshal.PtrToStringUni(at)", clipboard);
    }

    /// <summary>**A press on an asking agent's fold keeps the focus** (the Mac's NeedQuestionFolds keeps its button): the
    /// press draws the folds again, with a new press for each fold, and the new press of the pressed fold takes the focus
    /// that the old one had, once it stands in the window. A Show with no change of the folds (the window's clock shows the
    /// page every 30 s, and each change of the store shows it too) draws them not again, on the chat's card and on the
    /// request at hand. The bugs that this catches: a press by the keyboard takes the focus away from the fold, so the
    /// keyboard starts again from the top of the window, and Narrator does not read whether the fold is open now; a fold
    /// that got the focus back loses it at the next tick; and a fold that the key does not tell apart from its other
    /// state, which a press then does not open.</summary>
    [TestMethod]
    public void APressOnAnAskedQuestionsFoldKeepsTheFocus()
    {
        var source = Source("Pages/Requests.cs");
        var fill = Method(source, "internal static void FillAskedQuestions(");
        var kept = fill.IndexOf("refocus = toggle.FocusState == FocusState.Unfocused ? null : (needId, key, toggle.FocusState);", StringComparison.Ordinal);
        Assert.IsTrue(kept > 0 && kept < fill.IndexOf("onToggle();", StringComparison.Ordinal), "the press keeps its focus before it draws the folds again");
        Assert.Contains("if (refocus is { } again && again.Need == needId && again.Key == key)", fill);
        Assert.Contains("toggle.Loaded += Take;", fill);
        Assert.Contains("toggle.Focus(again.How);", fill);
        var key = source[source.IndexOf("internal static string FoldsKey(", StringComparison.Ordinal)..];
        Assert.Contains("q.Label + \"\\u001d\" + q.Text + \"\\u001d\" + (answers.IsOpen(needId, $\"question-{i}\") ? \"open\" : \"closed\")", key,
                        "the key holds each fold's name, words and open state");
        var card = Method(source, "public void Show(RequestCard next, bool sendable)");
        var cardCheck = card.IndexOf("if (foldsKey != shownFolds)", StringComparison.Ordinal);
        Assert.IsTrue(cardCheck > 0 && cardCheck < card.IndexOf("askedQuestions.Children.Clear();", StringComparison.Ordinal) &&
                      card.IndexOf("askedQuestions.Children.Clear();", StringComparison.Ordinal) == card.LastIndexOf("askedQuestions.Children.Clear();", StringComparison.Ordinal),
                      "the chat's card draws its folds again only when their key changes");
        var step = Method(source, "public void Show(RequestStep next, bool sendable)");
        Assert.Contains("open ? RequestCardView.FoldsKey(next.Id, b.AskedQuestions, answers) : \"\");", step);
        var stepCheck = step.IndexOf("if (!drawn.Equals(shownMore))", StringComparison.Ordinal);
        Assert.IsTrue(stepCheck > 0 && stepCheck < step.IndexOf("more.Children.Clear();", StringComparison.Ordinal) &&
                      step.IndexOf("more.Children.Clear();", StringComparison.Ordinal) == step.LastIndexOf("more.Children.Clear();", StringComparison.Ordinal),
                      "the request at hand draws what stands behind its link again only when it changes");
    }
}
