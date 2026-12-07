using System;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Install;
using Founderizer.Windows.Update;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>The install's own rules, with no install: the names a build's zip may hold, the unpack, the build's
/// build.json, the folder's pointers, and the keys that a release build trusts.</summary>
[TestClass]
public sealed class InstallTests
{
    private string scratch = "";

    [TestInitialize]
    public void MakeScratch()
    {
        scratch = Path.Combine(Path.GetTempPath(), "founderizer-install-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(scratch);
    }

    [TestCleanup]
    public void RemoveScratch() => Directory.Delete(scratch, recursive: true);

    [TestMethod]
    public void AnEntryStaysInItsFolder()
    {
        foreach (var good in new[] { "Founderizer.App.exe", "runtimes/win-arm64/native/a.dll", "Assets/", "a b.txt", "x.y.z",
                                     "COM10.txt", "console.dll", "lpt.txt" })
            Assert.IsNull(BuildUnpack.PathRefusal(good), good);
        foreach (var bad in new[] { "", "/", "../outside.txt", "a/../../b", "a\\..\\b", "/top.dll", "\\top.dll", "C:x.dll",
                                    "a/b:stream", "x/./y", "a//b", "a.", "a ", "a/b./c", "CON", "con.txt", "a/NUL.dll",
                                    "COM1", "Lpt9.log", "COM¹.txt", "CONOUT$", "a<b", "a|b", "a\u0001b",
                                    new string('a', 261) })
            Assert.IsNotNull(BuildUnpack.PathRefusal(bad), bad);
    }

    [TestMethod]
    public void AZipWithAnEntryThatLeavesItsFolderWritesNothing()
    {
        var zip = Zip(("Founderizer.App.exe", "app"), ("build.json", Json(7)), ("../outside.txt", "out"));
        var target = Path.Combine(scratch, "unpacked");
        var refused = Assert.ThrowsExactly<BuildRefused>(() => BuildUnpack.Unpack(zip, target, null));
        StringAssert.Contains(refused.Message, "leaves its folder");
        Assert.IsFalse(Directory.Exists(target));
        Assert.IsFalse(File.Exists(Path.Combine(scratch, "outside.txt")));
    }

    [TestMethod]
    public void ABuildHoldsOneAppAtItsTopAndNamesTheSignedBuild()
    {
        var good = BuildUnpack.Unpack(Zip(("Founderizer.App.exe", "app"), ("build.json", Json(7)), ("sub/a.dll", "a")),
                                      Path.Combine(scratch, "good"), new BuildInfo("0.2.3", 7, "arm64"));
        Assert.AreEqual(new BuildInfo("0.2.3", 7, "arm64"), good);
        Assert.AreEqual("a", File.ReadAllText(Path.Combine(scratch, "good", "sub", "a.dll")));

        var two = Zip(("Founderizer.App.exe", "app"), ("build.json", Json(7)), ("sub/founderizer.app.exe", "other"));
        StringAssert.Contains(Assert.ThrowsExactly<BuildRefused>(() => BuildUnpack.Unpack(two, Path.Combine(scratch, "two"), null)).Message,
                              "holds 2");
        var deep = Zip(("sub/Founderizer.App.exe", "app"), ("build.json", Json(7)));
        Assert.ThrowsExactly<BuildRefused>(() => BuildUnpack.Unpack(deep, Path.Combine(scratch, "deep"), null));
        var none = Zip(("Founderizer.App.exe", "app"));
        Assert.ThrowsExactly<BuildRefused>(() => BuildUnpack.Unpack(none, Path.Combine(scratch, "none"), null));

        var other = Zip(("Founderizer.App.exe", "app"), ("build.json", Json(8)));
        var words = Assert.ThrowsExactly<BuildRefused>(() =>
            BuildUnpack.Unpack(other, Path.Combine(scratch, "other"), new BuildInfo("0.2.3", 7, "arm64"))).Message;
        StringAssert.Contains(words, "names 0.2.3 (build 8, arm64), where the signed manifest names 0.2.3 (build 7, arm64)");

        var twice = Zip(("Founderizer.App.exe", "app"), ("build.json", Json(7)), ("a.dll", "1"), ("A.DLL", "2"));
        StringAssert.Contains(Assert.ThrowsExactly<BuildRefused>(() => BuildUnpack.Unpack(twice, Path.Combine(scratch, "twice"), null)).Message,
                              "twice");
    }

    [TestMethod]
    public void BuildJsonTakesItsThreeFieldsAndLeavesOthers()
    {
        Assert.AreEqual(new BuildInfo("0.2.3", 23, "x64"),
                        BuildInfo.Parse(Encoding.UTF8.GetBytes("{\"version\":\"0.2.3\",\"build\":23,\"arch\":\"x64\",\"later\":1}")));
        Assert.AreEqual(new BuildInfo("0.2.3", 23, "arm64"), BuildInfo.Parse(new BuildInfo("0.2.3", 23, "arm64").Json()));
        foreach (var bad in new[] { "{\"version\":\"0.2.3\",\"build\":23.0,\"arch\":\"x64\"}", "{\"version\":\"0.2.3\",\"build\":\"23\",\"arch\":\"x64\"}",
                                    "{\"version\":\"0.2.3\",\"build\":23,\"arch\":\"x86\"}", "{\"version\":\"\",\"build\":23,\"arch\":\"x64\"}",
                                    "{\"version\":\"0.2.3\",\"build\":0,\"arch\":\"x64\"}", "[]", "not json" })
            Assert.ThrowsExactly<BuildRefused>(() => BuildInfo.Parse(Encoding.UTF8.GetBytes(bad)), bad);
    }

    [TestMethod]
    public void ThePointersAreWrittenWholeAndFailedBuildsStay()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "Founderizer"));
        Assert.IsNull(folder.Current);
        folder.SetCurrent(1);
        folder.SetNext(2);
        Assert.AreEqual(1L, folder.Current);
        Assert.AreEqual(2L, folder.Next);
        folder.SetCurrent(2);
        Assert.AreEqual(2L, folder.Current);
        Assert.AreEqual(1L, folder.Previous);
        Assert.IsNull(folder.Next);
        folder.SetNext(3);
        folder.MarkFailed(3);
        folder.MarkFailed(5);
        CollectionAssert.AreEqual(new long[] { 3, 5 }, folder.Failed.ToArray());
        Assert.IsNull(folder.Next);
        Assert.AreEqual(0, Directory.EnumerateFiles(folder.Root, "*.new").Count());

        var held = InstallFolder.Holding(folder.BuildFolder(2) + "\\");
        Assert.AreEqual(folder.Root, held?.Root);
        Assert.IsNull(InstallFolder.Holding(Path.Combine(scratch, "out", "arm64")));
        Assert.IsNull(InstallFolder.Holding(Path.Combine(folder.Root, "updates", "2")));
    }

    /// <summary>**The pointers' steps** (InstallFolder.Pointers, which the one writer under the pointers' gate writes): a
    /// first good start makes its build current and the one before it previous, and takes "next" only when "next" names
    /// that build. The bugs: a newer waiting build lost when an older one becomes current, a second good start of the
    /// current build that makes it its own previous, or a failure of another build that clears the waiting one.</summary>
    [TestMethod]
    public void APromotionKeepsANewerWaitingBuildAndItsPrevious()
    {
        var waiting = new InstallFolder.Pointers(Current: 1, Previous: null, Next: 2);
        Assert.AreEqual(new InstallFolder.Pointers(2, 1, null), waiting.Promoted(2));
        Assert.AreEqual(new InstallFolder.Pointers(2, 1, null), waiting.Promoted(2).Promoted(2), "a second good start");
        Assert.AreEqual(new InstallFolder.Pointers(2, 1, 3), (waiting with { Next = 3 }).Promoted(2), "a newer build waits");
        Assert.AreEqual(new InstallFolder.Pointers(1, null, null), waiting.Failed(2));
        Assert.AreEqual(waiting, waiting.Failed(5), "another build failed");

        var folder = new InstallFolder(Path.Combine(scratch, "Founderizer"));
        folder.SetCurrent(1);
        folder.SetNext(3);
        folder.SetCurrent(2);
        Assert.AreEqual(new InstallFolder.Pointers(2, 1, 3), folder.Read(), "the files hold the step");
        Assert.AreEqual(0, Directory.EnumerateFiles(folder.Root, "*.new").Count());
    }

    /// <summary>**A start while an update waits leaves the update waiting** (the launcher's Choose, LaunchPlan; the app runs
    /// as one copy for each store). The bugs that this catches: a start from Start while the app runs tries the waiting
    /// build, which meets the running copy's gate, hands the start over and ends before its first good start, so the
    /// launcher keeps it as failed and the updater never offers it again; and a hand-over counted as a failure, also in the
    /// update's own restart that met a copy started from Start. So: no waiting build is tried while an app of the install
    /// runs, one is tried while none runs (and not once it failed or its program is gone), a hand-over is no failure, and
    /// every other end before the first good start still is (0, the proofs' way back 3, a crash's end). And a start that
    /// passes a launcher waiting for the new build's first good start goes to that build, not to the older current one,
    /// which would take the store's gate during a slow first start and leave the owner on the older build.</summary>
    [TestMethod]
    public void AStartWhileAnUpdateWaitsLeavesTheUpdateWaiting()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "Founderizer"));
        folder.SetCurrent(101);
        folder.SetNext(102);
        Assert.IsNull(LaunchPlan.TriesNext(folder, appRuns: false), "no program of build 102 yet");
        Directory.CreateDirectory(folder.BuildFolder(102));
        File.WriteAllText(folder.AppOf(102), "");
        Assert.IsNull(LaunchPlan.TriesNext(folder, appRuns: true), "the app runs: build 102 waits for the update's restart");
        Assert.AreEqual(102L, LaunchPlan.TriesNext(folder, appRuns: false));
        Assert.AreEqual(102L, LaunchPlan.PassesTo(folder), "a passed start goes to the build that the launcher waits for");
        folder.MarkFailed(102);
        folder.SetNext(102);
        Assert.IsNull(LaunchPlan.TriesNext(folder, appRuns: false), "a failed build is not tried again");
        Assert.AreEqual(101L, LaunchPlan.PassesTo(folder), "a failed build gets no passed start either");

        Assert.IsFalse(LaunchPlan.Failed(goodStart: false, OneCopy.HandedOver), "a hand-over");
        foreach (var code in new[] { 0, 1, 3, CrashReports.FaultExit })
            Assert.IsTrue(LaunchPlan.Failed(goodStart: false, code), "an end with " + code);
        Assert.IsFalse(LaunchPlan.Failed(goodStart: true, 0));
    }

    /// <summary>**A second held setup of the waiting build keeps that build's folder, and its launcher at the top**
    /// (LaunchPlan.SetupKeeps, which the setup reads while it holds the launcher's gate, and the launcher that it places).
    /// The bugs that this catches: the setup counts only "current" as installed, so it removes the folder of the waiting
    /// build and moves its own copy there, while the launcher starts that build, or while a build that had its first good
    /// start but could not write "current" runs from it (a part of the folder went under it); a keep that puts the older
    /// current build's launcher back at the top in the place of the waiting build's (until that build's first good start,
    /// a tester PC ran a launcher with no rule to pass a launcher that waits); and a keep that puts a failed build's
    /// launcher there.</summary>
    [TestMethod]
    public void ASecondHeldSetupOfTheWaitingBuildKeepsItsFolderAndItsLauncherAtTheTop()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "Founderizer"));
        folder.SetCurrent(101);
        folder.SetNext(102);
        WithPrograms(folder, 101, 102);
        Assert.IsTrue(folder.PlaceLauncher(102), "the first setup of build 102 put its launcher at the top");
        var keep = LaunchPlan.SetupKeeps(folder, 102);
        Assert.AreEqual(102L, keep?.Launcher, "build 102 waits with its program: it is installed, and a start goes to it");
        PlaceKept(folder, keep);
        Assert.AreEqual(LauncherOf(102), File.ReadAllText(folder.Launcher), "build 102's launcher stays at the top");
        Assert.IsNull(LaunchPlan.SetupKeeps(folder, 103), "a newer build is installed");
        folder.MarkFailed(102);
        folder.SetNext(102);
        Assert.AreEqual<LaunchPlan.SetupKeep?>(new LaunchPlan.SetupKeep(101), LaunchPlan.SetupKeeps(folder, 102),
                                               "build 102 failed here: its folder stays, and build 101's launcher goes to the top");
        Assert.AreEqual(101L, LaunchPlan.InstalledLauncher(folder),
                        "CLI-07 (Z3 INV-19A): Setup never places failed build 102's launcher over working build 101");
        File.Delete(folder.AppOf(101));
        Assert.AreEqual<LaunchPlan.SetupKeep?>(new LaunchPlan.SetupKeep(null), LaunchPlan.SetupKeeps(folder, 102),
                                               "never the launcher of a failed build, also when \"current\" has no program");
        Assert.IsNull(LaunchPlan.InstalledLauncher(folder),
                      "never the launcher of a failed build when current has no program");

        // CLI-07 (Z3 INV-19B): Pointers.Promoted clears stale older Next <= build while keeping newer Next > build,
        // and InstalledLauncher refuses current when current itself is marked failed.
        Assert.IsNull(new InstallFolder.Pointers(101, null, 102).Promoted(103).Next, "stale older next is cleared on promotion");
        Assert.AreEqual(104L, new InstallFolder.Pointers(101, null, 104).Promoted(103).Next, "newer waiting next stays");
        var failedCurrent = new InstallFolder(Path.Combine(scratch, "FailedCurrent"));
        failedCurrent.SetCurrent(200);
        WithPrograms(failedCurrent, 200);
        failedCurrent.MarkFailed(200);
        Assert.IsNull(LaunchPlan.InstalledLauncher(failedCurrent), "InstalledLauncher refuses a failed current build");
    }

    /// <summary>**A setup of a build between "current" and the waiting "next" changes no pointer, and keeps the waiting
    /// build's launcher at the top** (LaunchPlan.SetupKeeps). The bugs that this catches: the setup compares its build only
    /// with "current", so it makes the older build "next", and the newer waiting build is lost; and a keep that puts the
    /// current build's launcher back at the top.</summary>
    [TestMethod]
    public void ASetupOfABuildBetweenCurrentAndNextKeepsTheNewerNextAndItsLauncher()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "Founderizer"));
        folder.SetCurrent(100);
        folder.SetNext(102);
        WithPrograms(folder, 100, 102);
        Assert.IsTrue(folder.PlaceLauncher(102), "the setup of build 102 put its launcher at the top");
        var keep = LaunchPlan.SetupKeeps(folder, 101);
        Assert.AreEqual(102L, keep?.Launcher, "build 102 waits: build 101 does not take its place, and a start goes to build 102");
        PlaceKept(folder, keep);
        Assert.AreEqual(LauncherOf(102), File.ReadAllText(folder.Launcher), "build 102's launcher stays at the top");
        Assert.AreEqual(102L, LaunchPlan.SetupKeeps(folder, 99)?.Launcher, "a build older than \"current\" keeps that launcher too");
        folder.MarkFailed(102);
        folder.SetNext(102);
        Assert.IsNull(LaunchPlan.SetupKeeps(folder, 101), "the waiting build failed here: build 101 is the newest that can start");
        folder.ClearNext();
        Assert.IsNull(LaunchPlan.SetupKeeps(folder, 101), "no build waits");
        Assert.IsNull(LaunchPlan.SetupKeeps(new InstallFolder(Path.Combine(scratch, "Empty")), 101), "no build is installed");
    }

    /// <summary>**Every read and write of the pointers, and the removal of half-written files, waits for the pointers' one
    /// gate** (InstallFolder's Current, Next, Failed and Read, its one writer Move, and RemoveHalfWritten, each under
    /// PointersGate), so a write never meets a reader of InstallFolder that holds a pointer open: such a reader holds the
    /// gate until it closed its file. Windows refuses to move a new file over one that a reader holds open, also a reader
    /// that shares it for a delete: on Windows Server 2025, SetCurrent threw UnauthorizedAccessException ("Access to the
    /// path is denied.") from File.Move with overwrite while a reader held "current". The test holds the gate, and
    /// "current" open under it, as a read does. The bugs that this catches: a read that takes no gate (a write while the
    /// launcher reads a pointer fails), a write that takes none (it fails under the reader here), and a removal that takes
    /// none (it removes the ".new" file that a write is about to move into place).</summary>
    [TestMethod]
    public void EveryReadAndWriteOfThePointersWaitsForTheirOneGate()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "Founderizer"));
        folder.SetCurrent(1);
        var halfWritten = Path.Combine(folder.Root, "current." + Guid.NewGuid().ToString("N") + ".new");
        File.WriteAllText(halfWritten, "2\n");
        // another process can see the folder by another path: the gate has one name for this user's session
        var other = new InstallFolder(@"\\?\" + folder.Root);
        Task[] steps;
        using (var gate = new Mutex(false, InstallFolder.PointersGate))
        {
            gate.WaitOne();
            try
            {
                using var reader = new FileStream(Path.Combine(folder.Root, "current"), FileMode.Open, FileAccess.Read,
                                                  FileShare.ReadWrite | FileShare.Delete);
                Assert.AreEqual((int)'1', reader.ReadByte(), "the reader holds build 1");
                steps =
                [
                    Task.Run(() => other.SetCurrent(2)),
                    Task.Run(() => other.Current),
                    Task.Run(() => other.Next),
                    Task.Run(() => other.Failed),
                    Task.Run(() => other.Read()),
                    Task.Run(() => other.ReadState()),
                    Task.Run(other.RemoveHalfWritten),
                ];
                var ended = Task.WaitAny(steps, TimeSpan.FromMilliseconds(500));
                Assert.AreEqual(-1, ended, $"no step on the pointers' files ends while another holds their gate (step {ended} ended)");
                Assert.IsTrue(File.Exists(halfWritten), "the removal waits too");
            }
            finally
            {
                gate.ReleaseMutex();
            }
        }
        Task.WaitAll(steps);
        Assert.AreEqual(2L, folder.Current, "the write waited for the reader, and then replaced \"current\"");
        Assert.AreEqual(1L, folder.Previous);
        Assert.AreEqual(0, Directory.EnumerateFiles(folder.Root, "*.new").Count(), "no half-written file stays");
    }

    /// <summary>**A first good start tells the waiting launcher also when "current" cannot be written**
    /// (InstallFolder.FirstGoodStart, which the app's Updater calls when its window drew). The bug that this catches: the
    /// signal only after a written "current", so the launcher that waits for this build's first good start or its end
    /// waits on while the build runs, and holds the launcher's gate.</summary>
    [TestMethod]
    public void AFirstGoodStartTellsTheLauncherAlsoWhenCurrentCannotBeWritten()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "Founderizer"));
        folder.SetCurrent(1);
        // a build number of this test alone: the signal's name is one for this user's session
        var build = 900_000_000L + Random.Shared.Next(1_000_000);
        var running = new BuildInfo("0.0.1", build, BuildInfo.ThisArch);
        using var signal = new EventWaitHandle(false, EventResetMode.ManualReset, InstallFolder.GoodStartSignal(build));
        using (new FileStream(Path.Combine(folder.Root, "current"), FileMode.Open, FileAccess.Read, FileShare.None))
            Assert.IsFalse(folder.FirstGoodStart(running, "test"), "another program holds \"current\" and shares it with none");
        Assert.IsTrue(signal.WaitOne(0), "the launcher's wait ends");
        Assert.AreEqual(1L, folder.Current);
        signal.Reset();
        Assert.IsTrue(folder.FirstGoodStart(running, "test"));
        Assert.AreEqual(build, folder.Current);
        Assert.IsTrue(signal.WaitOne(0));
    }

    /// <summary>Gives each build its folder, its program and a launcher of its own, as an install does.</summary>
    private static void WithPrograms(InstallFolder folder, params long[] builds)
    {
        foreach (var build in builds)
        {
            Directory.CreateDirectory(folder.BuildFolder(build));
            File.WriteAllText(folder.AppOf(build), "");
            File.WriteAllText(Path.Combine(folder.BuildFolder(build), InstallFolder.LauncherName), LauncherOf(build));
        }
    }

    private static string LauncherOf(long build) => "the launcher of build " + build;

    /// <summary>Places the launcher of a keep, as the setup does.</summary>
    private static void PlaceKept(InstallFolder folder, LaunchPlan.SetupKeep? keep)
    {
        if (keep?.Launcher is { } top) folder.PlaceLauncher(top);
    }

    [TestMethod]
    public void AReleaseBuildTrustsTheLinesOfTheTwoKeyFiles()
    {
        // The lines of release-key.pub and the first key line of early-key.pub (the Mac's early key) of the fleet
        // repository, as the Mac's AppUpdateTests holds them.
        foreach (var name in new[] { "KEY", "CHANNEL", "PIN", "EVERY", "AWAY" })
            Environment.SetEnvironmentVariable("FOUNDERIZER_UPDATE_" + name, null);
        string[] shipped = ["8Gc80zgZcWqA7nX3+lChW09v2cOSi0lfjf4OzFiY2Ao=", "pQ2RwJ1nL5KXI7dv6Pt71GHMqk61hMA0NQmPUwlSFiY="];
        const string early = "VxNkV9MNGrcPp62dGE9/mQjXsfgq7WAfWfnNzWSGZe4=";
        CollectionAssert.AreEqual(shipped, ReleaseChannel.Keys(early: false).Select(Convert.ToBase64String).ToArray());
        CollectionAssert.AreEqual(shipped.Append(early).ToArray(), ReleaseChannel.Keys(early: true).Select(Convert.ToBase64String).ToArray());
        Assert.AreEqual("https://platform.founderizer.com", ReleaseChannel.Channel);
        Assert.AreEqual(TimeSpan.FromSeconds(120), ReleaseChannel.Away);
        Assert.AreEqual(TimeSpan.FromSeconds(60), ReleaseChannel.Retry(1));
        Assert.AreEqual(TimeSpan.FromSeconds(3600), ReleaseChannel.Every);
    }

    private static string Json(long build) => $"{{\"version\":\"0.2.3\",\"build\":{build},\"arch\":\"arm64\"}}";

    private static MemoryStream Zip(params (string Name, string Text)[] entries)
    {
        var stream = new MemoryStream();
        using (var archive = new ZipArchive(stream, ZipArchiveMode.Create, leaveOpen: true))
            foreach (var (name, text) in entries)
            {
                using var writer = new StreamWriter(archive.CreateEntry(name).Open());
                writer.Write(text);
            }
        stream.Position = 0;
        return stream;
    }
}
