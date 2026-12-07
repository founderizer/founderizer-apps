using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Founderizer.Core.Members;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests.Members;

/// <summary>Rules of the member's screens (design 4w). The screens call WinUI, which loads in no test, so their rules are
/// read from their source, which the build copies beside the tests (as <c>WindowRulesTests</c> reads the window's).</summary>
[TestClass]
public sealed class MemberUiRulesTests
{
    private static readonly string Root = Path.Combine(AppContext.BaseDirectory, "sources", "windows");

    private static string Source(string path) => File.ReadAllText(Path.Combine(Root, path)).Replace("\r\n", "\n");

    /// <summary>Each file of the member's side: its pages, its source and its sample.</summary>
    private static (string Name, string Text)[] MemberFiles() =>
        Directory.EnumerateFiles(Path.Combine(Root, "Pages", "Members"), "*.cs")
                 .Select(file => Path.GetRelativePath(Root, file).Replace('\\', '/'))
                 .Concat(["Fleet/MemberSource.cs", "Fleet/MemberSample.cs"])
                 .Select(name => (name, Source(name)))
                 .ToArray();

    /// <summary>**The wait and the check show fixed words only** (a-join-wire.md section 10): no text of the other end
    /// stands beside the number or the 4 digits, so a stranger who made an offer cannot put words of his own (a name that
    /// reads "Say this to Carlos:") next to them. The bug that this catches: the wait drawn as the first picture had it,
    /// "Waiting for Carlos Ruiz" and "Tell Carlos Ruiz this number." (21-wait.png), or a company's name or tile on either
    /// page.</summary>
    [TestMethod]
    public void TheWaitAndTheCheckShowFixedWordsOnly()
    {
        var otherEnd = new Regex(@"\.(From|Company|Person|Role|JoinAgents|Agents|First)\b|\bLogo\w*\(|LogoTile|SharedBy|LeftAlone|CompanyDoesNotAnswer");
        foreach (var page in new[] { "Pages/Members/MemberWaitPage.cs", "Pages/Members/MemberCheckPage.cs" })
        {
            var found = otherEnd.Matches(Source(page)).Select(match => match.Value).ToArray();
            Assert.AreEqual("", string.Join(", ", found), page);
        }
        StringAssert.Contains(Source("Pages/Members/MemberWaitPage.cs"), "words.WaitTitle");
        StringAssert.Contains(Source("Pages/Members/MemberWaitPage.cs"), "words.WaitLine");
        StringAssert.Contains(Source("Pages/Members/MemberCheckPage.cs"), "words.CheckLine(kind)");
        // Nothing else stands beside them: the wait and the check fill the window (no pane of companies), and the Leave
        // notice, which names a company, does not show over them.
        var mode = Source("Pages/Members/MemberMode.cs");
        StringAssert.Contains(mode, "public bool Fills => Place is MemberPlace.Code or MemberPlace.Offer or MemberPlace.Waiting or MemberPlace.Reach;");
        StringAssert.Contains(mode, "shownNotice = Place is MemberPlace.Waiting ? null : snapshot.LeftAlone.FirstOrDefault();");
    }

    /// <summary>**A message's time that no date holds draws no time** (<see cref="SharedLinkTimes"/>):
    /// the other side can send an <c>at</c> up to 2^53 − 1, far past .NET's last date. The bug: the pane's row time and the
    /// chat's stamp threw at every draw, so the app ended at each start while that message was kept.</summary>
    [TestMethod]
    public void AMessagesTimeThatNoDateHoldsDrawsNoTime()
    {
        var zones = new[] { TimeZoneInfo.Utc, TimeZoneInfo.CreateCustomTimeZone("east", TimeSpan.FromHours(14), "east", "east"),
                            TimeZoneInfo.CreateCustomTimeZone("west", TimeSpan.FromHours(-12), "west", "west") };
        foreach (var zone in zones)
        {
            foreach (var at in new[] { 9_007_199_254_740_991L, SharedLinkTimes.Last + 1, SharedLinkTimes.First - 1, long.MinValue })
                Assert.IsNull(SharedLinkTimes.Local(at, zone), $"{at} in {zone.Id}");
            foreach (var at in new[] { SharedLinkTimes.First, 0L, 1_765_000_000L, SharedLinkTimes.Last })
                Assert.IsNotNull(SharedLinkTimes.Local(at, zone), $"{at} in {zone.Id}");
        }
        Assert.AreEqual((DateTimeOffset?)new DateTimeOffset(2025, 12, 6, 6, 26, 40, TimeSpan.Zero), SharedLinkTimes.Local(1_765_002_400L, TimeZoneInfo.Utc));
        // the screens take each message's time through it, and write it in English
        foreach (var file in MemberFiles())
            Assert.IsFalse(file.Text.Contains("FromUnixTimeSeconds", StringComparison.Ordinal), file.Name);
        var parts = Source("Pages/Members/MemberParts.cs");
        Assert.AreEqual(2, Regex.Count(parts, @"SharedLinkTimes\.Local\(at, TimeZoneInfo\.Local\) is not \{ \} time\) return """";"));
        Assert.IsFalse(parts.Contains("CultureInfo.CurrentCulture", StringComparison.Ordinal), "the screens' times in English");
    }

    /// <summary>A C# file's text without its comments: a <c>//</c> comment to its line's end, and a <c>/* */</c> one, never
    /// a part of a string or a character (a link's <c>https://</c> stays).</summary>
    private static string Code(string text)
    {
        var code = new System.Text.StringBuilder(text.Length);
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i], next = i + 1 < text.Length ? text[i + 1] : '\0';
            if (c == '/' && next == '/')
            {
                while (i + 1 < text.Length && text[i + 1] != '\n') i++;
                continue;
            }
            if (c == '/' && next == '*')
            {
                int end = text.IndexOf("*/", i + 2, StringComparison.Ordinal);
                i = end < 0 ? text.Length : end + 1;
                continue;
            }
            code.Append(c);
            if (c is not ('"' or '\'')) continue;
            // a string or a character to its end: a verbatim string doubles its quotes, any other escapes with "\"
            bool verbatim = c == '"' && i > 0 && (text[i - 1] == '@' || i > 1 && text[i - 1] == '$' && text[i - 2] == '@');
            for (i++; i < text.Length; i++)
            {
                code.Append(text[i]);
                if (!verbatim && text[i] == '\\' && i + 1 < text.Length) code.Append(text[++i]);
                else if (text[i] == c && verbatim && i + 1 < text.Length && text[i + 1] == '"') code.Append(text[++i]);
                else if (text[i] == c || text[i] == '\n' && !verbatim) break;
            }
        }
        return code.ToString();
    }
}
