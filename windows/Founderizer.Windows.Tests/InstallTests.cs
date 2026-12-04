using System;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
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
