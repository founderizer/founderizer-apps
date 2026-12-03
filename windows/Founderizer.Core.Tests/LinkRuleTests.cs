using System;
using System.Linq;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>**A link in a message, a card or a request's text opens only when it is https with no user info**
/// (<see cref="LinkRule"/>, the Mac's shared check of Needs you; Door's finding of 1 December 2026). Example addresses
/// only (203.0.113.5 is a documentation address).</summary>
[TestClass]
public sealed class LinkRuleTests
{
    /// <summary>The bugs that this catches: a link of an agent's or a stranger's text that opens a remote screen
    /// (<c>vnc:</c>), starts a program (<c>file:</c>, <c>ms-msdt:</c>, <c>ms-appinstaller:</c>, <c>search-ms:</c>), or
    /// sends the owner's Windows credentials to a host that the text chose (a UNC path, which reads as <c>file:</c>,
    /// and <c>search-ms:</c> with a UNC place); an http or mailto link, or an https link with a user and a password in
    /// it; a relative link; <c>https:\\host\x</c>, with backslashes (.NET refuses a backslash just after an https
    /// host). Each opens nothing, and its words stay as plain text with no link (so a code in them is a card's value);
    /// an https link stays a link, and the press gets its canonical address in ASCII (an IDNA host), which Windows
    /// parses as .NET did; an address with no such form opens nothing, and none throws. And an https link whose host is no
    /// public DNS name (Door's ruling of 2 December 2026, the Mac's <c>CardNames.publicName</c>), where a GET from the
    /// owner's computer can act on a service of the owner's LAN or tailnet: an IP literal (IPv4, IPv6), a name of a
    /// network's own (<c>.local</c>, <c>.localdomain</c>, <c>.intranet</c>, <c>.corp</c>, <c>.ts.net</c> and the rest of
    /// <see cref="LinkRule.OwnNetwork"/>), a single label (<c>nas</c>, which no list names), a label of other
    /// characters; a public page opens, also with a port, a final dot or an IDNA host.</summary>
    [TestMethod]
    public void OnlyAnHttpsLinkWithNoUserInfoOpens()
    {
        string?[] discarded =
        [
            "vnc://203.0.113.5",
            "file:///C:/Windows/System32/cmd.exe",
            @"\\203.0.113.5\share",
            "//203.0.113.5/share",
            @"https:\\example.com\x",
            @"search-ms:query=report&crumb=location:\\203.0.113.5\share",
            "search:query=report",
            "ms-msdt:/id PCWDiagnostic",
            "ms-settings:privacy",
            "ms-appinstaller:?source=https://example.com/app.appinstaller",
            "javascript:alert(1)",
            "data:text/html,<b>words</b>",
            "http://example.com/x",
            "mailto:help@example.com",
            "https://user:secret@example.com/x",
            "https://user@example.com/x",
            "https://192.168.1.1/admin",
            "https://100.64.1.1/",
            "https://203.0.113.5/x",
            "https://[fe80::1]/",
            "https://router.local/",
            "https://hub.tail1234.ts.net/ui",
            "https://localhost/",
            "https://intranet/x",
            "https://nas/x",
            "https://printer.localdomain/",
            "https://wiki.intranet/x",
            "https://mail.corp/",
            "docs/page",
            "/docs/page",
            "",
            null,
        ];
        CollectionAssert.AreEqual(new[] { "https" }, LinkRule.Schemes.ToArray(), "Door's ruling: https alone");
        // The host's rule itself: each name of a network's own, with a label before it or alone, an IP literal in each
        // form, a single label and a label of other characters are no public name; a public one is, with a final dot.
        foreach (var own in LinkRule.OwnNetwork)
            Assert.IsFalse(LinkRule.PublicName("box." + own) || LinkRule.PublicName(own), own);
        foreach (var host in new[] { "192.168.1.1", "100.64.1.1", "0x7f.1", "[fe80::1]", "fe80::1", "localhost", "intranet", "nas", "my_host.example.com", "example..com", "" })
            Assert.IsFalse(LinkRule.PublicName(host), host);
        foreach (var host in new[] { "example.com", "docs.example.com.", "Example.COM", "xn--mnchen-3ya.example", "a-b.example.org" })
            Assert.IsTrue(LinkRule.PublicName(host), host);
        foreach (var address in discarded) Assert.IsNull(LinkRule.Opens(address), address ?? "null");
        foreach (var scheme in LinkRule.Schemes)
        {
            Assert.AreEqual(new Uri($"{scheme}://example.com/x"), LinkRule.Opens($"{scheme}://example.com/x"), scheme);
            Assert.AreEqual(new Uri($"{scheme}://example.com/x"), LinkRule.Opens($"{scheme.ToUpperInvariant()}://example.com/x"), scheme);
            Assert.IsNull(LinkRule.Opens($"{scheme}://user:secret@example.com/x"), scheme + " with user info");
            Assert.IsNull(LinkRule.Opens($"{scheme}://user@example.com/x"), scheme + " with a user");
            Assert.IsNull(LinkRule.Opens($"{scheme}:example.com/x"), scheme + " with no //");
            var opened = LinkRule.Opens($"{scheme.ToUpperInvariant()}://Example.COM/a b?q=1")!;
            Assert.AreEqual($"{scheme}://example.com/a%20b?q=1", opened.OriginalString, scheme + ": the press gets the canonical address");
            // A host in letters that are not ASCII goes to Windows in its IDNA form. One that IDNA refuses (a sign that maps
            // to "a/c", a full-width @), a host that .NET reads in its UNC form (a first "_", a label longer than IDNA
            // allows), an empty user before the host, and a path whose escaped form is past MaxLength: none throws, and
            // what opens is ASCII with no user info and no "@".
            Assert.AreEqual($"{scheme}://xn--mnchen-3ya.example/x", LinkRule.Opens($"{scheme}://m\u00FCnchen.example/x")?.OriginalString, scheme + ": an IDNA host");
            Assert.AreEqual($"{scheme}://docs.example.com:8443/x", LinkRule.Opens($"{scheme}://docs.example.com:8443/x")?.OriginalString, scheme + ": a port");
            Assert.IsNotNull(LinkRule.Opens($"{scheme}://example.com./x"), scheme + ": a final dot");
            foreach (var odd in new[] { $"{scheme}://a\u2100b.example/x", $"{scheme}://x\uFF20evil.example/", $"{scheme}://_m\u00FCnchen.example/x", $"{scheme}://" + new string('\u0436', 40) + ".example/", $"{scheme}://example.com/" + new string('\u20AC', 8000), $"{scheme}://@example.com/x" })
                Assert.IsTrue(LinkRule.Opens(odd) is not { } o || (o.OriginalString.All(char.IsAscii) && o.UserInfo.Length == 0 && !o.OriginalString.Contains('@')),
                              scheme + ": " + odd[..Math.Min(40, odd.Length)]);
            // The longest address that opens: one at the limit opens; one past it is plain words.
            var path = new string('a', LinkRule.MaxLength - $"{scheme}://example.com/".Length);
            Assert.AreEqual(LinkRule.MaxLength, LinkRule.Opens($"{scheme}://example.com/{path}")?.OriginalString.Length, scheme + ": at the limit");
            Assert.IsNull(LinkRule.Opens($"{scheme}://example.com/{path}b"), scheme + ": past the limit");
        }

        // In a text: a discarded link is its words only; an https link keeps its address for the press.
        foreach (var address in discarded.OfType<string>().Where(a => a.Length > 0 && !a.Contains(')') && !a.Contains(' ')))
        {
            var runs = InlineMarks.Runs($"Open [the screen]({address}) now");
            Assert.AreEqual("Open the screen now", string.Concat(runs.Select(r => r.Text)), address);
            Assert.IsTrue(runs.All(r => r.Link is null), address);
        }
        var page = InlineMarks.Runs("Open [the page](https://example.com/x) now");
        Assert.AreEqual("https://example.com/x", page.Single(r => r.Link is not null).Link);
        Assert.IsTrue(InlineMarks.Runs("See www.example.com and help@example.com").All(r => r.Link is null),
                      "a bare http address and an email address are plain words");
    }
}
