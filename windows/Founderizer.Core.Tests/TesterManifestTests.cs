#if TESTER
using System;
using System.Linq;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>The tester build's manifest (windows-app-plan-v2.md, piece T1, "The tester manifest"), in a tester build only
/// (<c>dotnet test -p:FounderizerTester=true</c>): the channel's file that release-windows-tester.py puts into a tester
/// setup and the web host serves, signed over the ten lines that release_server/sign_tester.py takes
/// (vectors/tester-manifest.json, by a test key that stands for the tester key), and the read of the tester channel.
/// Every address is our site's, which a handler of the test sends to a server on 127.0.0.1.</summary>
[TestClass]
public sealed class TesterManifestTests
{
    private static JsonElement V => Vectors.Read("tester-manifest.json");
    private static string Channel => V.GetProperty("channel").GetString()!;
    private static byte[][] Key => [Convert.FromBase64String(V.GetProperty("public_key").GetString()!)];
    private static byte[] File(string name) => Encoding.UTF8.GetBytes(V.GetProperty(name).GetString()!);
    private static readonly Version Windows11 = new(10, 0, 26100);

    /// <summary>Bug: the PC writes the tester text in another order, with another first line, or with the notes or
    /// the minimum in another form than the tester signer, so that every tester setup refuses its own build and no
    /// tester PC takes an update; or it reads the channel at another address than the folder with no cache.</summary>
    [TestMethod]
    public void ATesterBuildReadsTheTextThatTheTesterSignerSignsAtItsOwnAddress()
    {
        var manifest = TesterManifest.Check(File("manifest"), Key, Channel, "x64");
        Assert.AreEqual(V.GetProperty("signed_text").GetString(), Encoding.UTF8.GetString(TesterManifest.SignedText(manifest)));
        Assert.AreEqual((101L, "x64", false, "10.0.22000"), (manifest.Build, manifest.Arch, manifest.Hold, manifest.MinimumSystem));
        // The move to the signed build: a tester text whose download is the signed build's zip.
        var move = TesterManifest.Check(File("move"), Key, Channel, "x64");
        Assert.AreEqual("https://platform.founderizer.com/downloads/Founderizer-Windows-0.2.1-x64.zip", move.Url);
        Assert.AreEqual("https://platform.founderizer.com/downloads/tester/windows-arm64.json",
                        TesterManifest.ChannelAddress(WindowsUpdate.DefaultChannel, "arm64").ToString());
    }

    /// <summary>Bug: a signature of one kind verifies as the other (a tester manifest taken by a signed build, or a
    /// signed manifest by a tester build), or a field that changed under its signature is still taken: a later build, the
    /// other kind of PC, the hold taken out, another download, another key.</summary>
    [TestMethod]
    public void ATesterManifestVerifiesAsNoOtherKindAndEachChangedOneIsRefused()
    {
        Assert.ThrowsExactly<ReleaseUntrusted>(() => WindowsManifest.Check(File("manifest"), Key, Channel, "x64"),
                                               "a signed build takes no tester manifest");
        Assert.ThrowsExactly<ReleaseUntrusted>(() => TesterManifest.Check(File("manifest"), Key, Channel, "arm64"),
                                               "an arm64 PC takes no x64 build");
        Assert.ThrowsExactly<ReleaseUntrusted>(() => TesterManifest.Check(File("manifest"), [], Channel, "x64"));
        var cases = V.GetProperty("refused").EnumerateArray().ToList();
        Assert.AreEqual(6, cases.Count);
        foreach (var c in cases)
        {
            var refused = Encoding.UTF8.GetBytes(c.GetProperty("manifest").GetString()!);
            var arch = c.GetProperty("name").GetString()!.Contains("other arch") ? "arm64" : "x64";
            Assert.ThrowsExactly<ReleaseUntrusted>(() => TesterManifest.Check(refused, Key, Channel, arch), c.GetProperty("name").GetString());
        }
    }

    /// <summary>The PC's own client, whose requests to our site reach the local server.</summary>
    private sealed class ToTheLocalServer(Uri server) : DelegatingHandler(new SocketsHttpHandler { UseCookies = false })
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            var to = request.RequestUri!;
            if (to.Scheme != "https" || to.Host != new Uri(Channel).Host) throw new HttpRequestException("no route in the test");
            request.RequestUri = new UriBuilder(to) { Scheme = "http", Host = server.Host, Port = server.Port }.Uri;
            return base.SendAsync(request, cancel);
        }
    }

    /// <summary>Bug: a tester build reads the signed channel (/releases/windows) or checks the answer with another key,
    /// or offers a build that is not newer, so that no tester PC updates, or one takes a build that it runs already.</summary>
    [TestMethod]
    public async Task TheTesterChannelIsReadInItsFolderAndOnlyANewerBuildIsOffered()
    {
        using var server = new LoopbackHub(seen => seen.Target == "/downloads/tester/windows-x64.json"
            ? LoopbackHub.Json(200, V.GetProperty("manifest").GetString()!)
            : LoopbackHub.Json(404, """{"error":"no file"}"""));
        using var http = new HttpMessageInvoker(new ToTheLocalServer(server.Address));
        var reading = await TesterManifest.ReadAsync(http, Channel, "x64", Key, new InstalledBuild("0.1.9", 100), Windows11);
        Assert.IsTrue(reading.Offered, reading.Says);
        Assert.AreEqual("/downloads/tester/windows-x64.json", server.Received.Single().Target);
        var same = await TesterManifest.ReadAsync(http, Channel, "x64", Key, new InstalledBuild("0.2.0", 101), Windows11);
        Assert.IsTrue(same is { Offered: false, Current: true }, same.Says);
        var other = await TesterManifest.ReadAsync(http, Channel, "x64", [new byte[32]], new InstalledBuild("0.1.9", 100), Windows11);
        Assert.IsFalse(other.Offered, "a manifest that another key signed is not offered");
        var arm = await TesterManifest.ReadAsync(http, Channel, "arm64", Key, new InstalledBuild("0.1.9", 100), Windows11);
        Assert.AreEqual((404, false), (arm.Status, arm.Offered));
        var none = await TesterManifest.ReadAsync(http, Channel, "x64", [], new InstalledBuild("0.1.9", 100), Windows11);
        Assert.AreEqual((false, 4), (none.Offered, server.Received.Count), "a tester build with no key asks nothing");
    }
}
#endif
