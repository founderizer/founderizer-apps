#if TESTER
using System;
using System.IO;
using System.Security.Cryptography;
using Founderizer.Install;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>**What a tester build installs and takes** (windows-app-plan-v2.md, piece T1, "What a tester build checks",
/// points 2 and 3, and check 1), in a tester build only (<c>dotnet test -p:FounderizerTester=true</c>): the mark
/// <c>"tester": true</c> in build.json, the setup's rule that it installs only beside tester builds and only the zip
/// that its signed manifest names, and the update's rule that a build with no mark is taken only as the move to the
/// signed build. They run on Windows: the move's check is Windows' own signature check.</summary>
[TestClass]
public sealed class TesterMarkTests
{
    private string scratch = "";

    [TestInitialize]
    public void MakeScratch() => scratch = Directory.CreateTempSubdirectory("founderizer-tester-mark-").FullName;

    [TestCleanup]
    public void RemoveScratch() => Directory.Delete(scratch, recursive: true);

    private string Build(string name, string? json)
    {
        var folder = Path.Combine(scratch, name);
        Directory.CreateDirectory(folder);
        if (json is not null) File.WriteAllText(Path.Combine(folder, BuildInfo.FileName), json);
        return folder;
    }

    /// <summary>Bug: a tester setup installs beside a signed build, or beside a build whose build.json it cannot read,
    /// and makes itself current: an old link then takes a friend back from the signed build, and the signed build's
    /// updates stop. A mark in another form ("true" as a text) is no mark.</summary>
    [TestMethod]
    public void ATesterSetupInstallsOnlyWhereEachBuildIsATesterBuild()
    {
        var folder = new InstallFolder(Path.Combine(scratch, "install"));
        Assert.IsNull(TesterMark.SetupRefusal(folder), "with no builds folder, the setup installs");
        Directory.CreateDirectory(folder.Builds);
        Assert.IsNull(TesterMark.SetupRefusal(folder), "with no build, the setup installs");
        Build(@"install\builds\101", """{"version":"0.2.0","build":101,"arch":"x64","tester":true}""");
        Assert.IsNull(TesterMark.SetupRefusal(folder));
        foreach (var (json, says) in new (string?, string)[]
                 {
                     ("""{"version":"0.2.1","build":102,"arch":"x64"}""", "does not say \"tester\": true"),
                     ("""{"version":"0.2.1","build":102,"arch":"x64","tester":"true"}""", "does not say \"tester\": true"),
                     ("""{"version":"0.2.1","build":102,"arch":"x64","tester":false}""", "does not say \"tester\": true"),
                     ("""{"version":""", "cannot be read"),
                     (null, "cannot be read"),
                 })
        {
            var other = Build(@"install\builds\102", json);
            StringAssert.Contains(TesterMark.SetupRefusal(folder), @"builds\102 is no tester build");
            StringAssert.Contains(TesterMark.SetupRefusal(folder), says);
            Directory.Delete(other, recursive: true);
        }
        Assert.IsNull(TesterMark.SetupRefusal(folder));
    }

    /// <summary>Bug: the setup installs a zip that is not the one its signed manifest names (another build put beside
    /// the manifest, or a zip cut short), or leaves the stream at its end so that the unpack reads nothing.</summary>
    [TestMethod]
    public void ASetupInstallsOnlyTheZipOfItsSignedManifest()
    {
        var bytes = RandomNumberGenerator.GetBytes(10_000);
        var sha256 = Convert.ToHexStringLower(SHA256.HashData(bytes));
        using var zip = new MemoryStream(bytes);
        zip.Position = 5;
        Assert.IsNull(TesterMark.ZipRefusal(zip, bytes.Length, sha256));
        Assert.AreEqual(0, zip.Position, "the unpack reads the zip from its start");
        StringAssert.Contains(TesterMark.ZipRefusal(zip, bytes.Length + 1, sha256), "its signed manifest says 10001");
        var other = (byte[])bytes.Clone();
        other[^1] ^= 1;
        using var changed = new MemoryStream(other);
        Assert.AreEqual("its build does not have the SHA-256 of its signed manifest", TesterMark.ZipRefusal(changed, bytes.Length, sha256));
    }

    /// <summary>A file that Microsoft signed (.NET's own library, which runs these tests).</summary>
    private static string Microsofts => typeof(object).Assembly.Location;

    /// <summary>Bug: a tester build takes an update with no mark and no signature (a signed kind with no signature then
    /// takes no update ever again), one whose files have two signers, or one whose build.json it cannot read; or it
    /// refuses the move to the signed build, whose files all carry its own app's signature.</summary>
    [TestMethod]
    public void AnUpdateIsATesterBuildOrTheMoveToABuildThatOneSignerSigned()
    {
        var tester = Build("tester", """{"version":"0.2.1","build":102,"arch":"x64","tester":true}""");
        File.WriteAllBytes(Path.Combine(tester, InstallFolder.AppName), RandomNumberGenerator.GetBytes(4096));
        Assert.IsNull(TesterMark.UpdateRefusal(tester, out var none));
        Assert.AreEqual(0, none, "a tester build has no signature to check");

        var move = Build("move", """{"version":"0.3.0","build":200,"arch":"x64"}""");
        File.Copy(Microsofts, Path.Combine(move, InstallFolder.AppName));
        File.Copy(Microsofts, Path.Combine(move, "Founderizer.Core.dll"));
        Assert.IsNull(TesterMark.UpdateRefusal(move, out var count));
        Assert.AreEqual(2, count, "each .exe and .dll of the move is checked");
        File.WriteAllBytes(Path.Combine(move, "Founderizer.Install.dll"), RandomNumberGenerator.GetBytes(4096));
        StringAssert.Contains(TesterMark.UpdateRefusal(move, out _), "Founderizer.Install.dll carries no signature");

        var unsigned = Build("unsigned", """{"version":"0.3.0","build":200,"arch":"x64"}""");
        File.WriteAllBytes(Path.Combine(unsigned, InstallFolder.AppName), RandomNumberGenerator.GetBytes(4096));
        StringAssert.Contains(TesterMark.UpdateRefusal(unsigned, out _), "it is no tester build, and its Founderizer.App.exe carries no signature");

        var unread = Build("unread", null);
        File.Copy(Microsofts, Path.Combine(unread, InstallFolder.AppName));
        Assert.AreEqual("its build.json cannot be read", TesterMark.UpdateRefusal(unread, out _));
    }
}
#endif
