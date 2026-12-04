using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using static Founderizer.Core.Tests.SampleFleet;

namespace Founderizer.Core.Tests;

/// <summary>**Words that look like a key wait for his choice before they go** (UI-API 1.249: the Mac's and a PC's apps
/// hold text that looks like a key before it goes; the Mac's KeyHoldBanner): in a chat's composer, a request's answer box
/// and the field of Needs clarification, such words do not reach the hub until he chooses "Keep it", and the drafts' file
/// never keeps them. The rule is FleetCore's KeyInText, held equal to the Swift by app/vectors/key-in-text.json.
///
/// Every key here is made up, and put together from two parts: no file holds a key's whole shape as one literal, which
/// GitHub's push protection reads as a real key in the public copy of the apps.</summary>
[TestClass]
public sealed class KeyHoldTests
{
    /// <summary>A made-up key with the shape of an OpenAI key.</summary>
    private const string Key = "sk-proj-" + "EXAMPLEexampleEXAMPLE0123456789ab";

    private string folder = "";
    private FakeHub hub = null!;

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-keyhold-").FullName;
        hub = new FakeHub();
        hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)NeedClarify.Feature);
        foreach (var need in hub.Snapshot["needs"]!.AsArray()) need!["clarify"] = true;
    }

    [TestCleanup]
    public async Task Remove()
    {
        hub.Dispose();
        // A store can still end a write in its folder while the folder goes: try again for a second (AnswerHoldTests).
        for (var i = 0; i < 10; i++)
        {
            try { Directory.Delete(folder, recursive: true); break; }
            catch (IOException) { await Task.Delay(100); }
        }
    }

    private async Task<OwnerStore> Store(ManualClock? clock = null)
    {
        var store = new OwnerStore(new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1",
            Clock = clock ?? (IStoreClock)SystemClock.Shared,
        });
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        return store;
    }

    private static async Task Until(Func<bool> condition, string what)
    {
        for (var i = 0; i < 200 && !condition(); i++) await Task.Delay(25);
        Assert.IsTrue(condition(), what);
    }

    private string[] Texts(string path) =>
        hub.Writes.Where(w => w.Path == path).Select(w => w.Body.TryGetProperty("text", out var t) ? t.GetString()!
                                                        : w.Body.GetProperty("answer").GetString()!).ToArray();

    private string DraftsFile() => File.ReadAllText(Path.Combine(folder, "drafts.json"));

    private static RequestCard Card(OwnerStore store, long need) =>
        Screens.Card(store.State, store.State.Fleet!.Needs.First(n => n.Id == need), [], DateTimeOffset.UtcNow, Utc);

    /// <summary>Bug that this catches (the review of round 2): a pattern of the C# rule differs from FleetCore's in an
    /// alternative that no vector names (a service's prefix, a length, a signed token's top of 4,096 letters for each
    /// part), so a key that the Mac and the iPhone hold back goes from a PC, or words that they let go wait here; or a
    /// pattern that the Mac adds and this copy does not have. So each raw literal of KeyInText.swift stands in a
    /// <c>static let</c>, and each <c>static let</c> with literals is in <see cref="KeyInText.Patterns"/> under its name,
    /// with the same literals, word for word (the 13 shapes of a plain search are <c>patterns</c>, in their order). By
    /// name, not by place: a literal that the Mac adds or moves fails only by its own name.</summary>
    [TestMethod]
    public void TheShapesAreFleetCoresLiterals()
    {
        var swift = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", "KeyInText.swift"));
        const string literal = "#\"(.*?)\"#";
        var lets = Regex.Matches(swift, @"static let (\w+)").ToArray();
        var named = new System.Collections.Generic.Dictionary<string, string[]>();
        for (var i = 0; i < lets.Length; i++)
        {
            var end = i + 1 < lets.Length ? lets[i + 1].Index : swift.Length;
            var literals = Regex.Matches(swift[lets[i].Index..end], literal).Select(m => m.Groups[1].Value).ToArray();
            if (literals.Length > 0) named[lets[i].Groups[1].Value] = literals;
        }
        Assert.AreEqual(Regex.Matches(swift, literal).Count, named.Values.Sum(l => l.Length),
                        "each raw literal of KeyInText.swift stands in a static let");
        CollectionAssert.AreEquivalent(named.Keys.ToArray(), KeyInText.Patterns.Keys.ToArray(),
                                       "the names of KeyInText.swift's patterns");
        foreach (var (name, literals) in named)
            CollectionAssert.AreEqual(literals, KeyInText.Patterns[name].ToArray(), $"{name}, as written in KeyInText.swift");
    }

    /// <summary>Bug that this catches: the C# rule differs from FleetCore's on one of its cases (a shape's pattern, a
    /// limit of the random run, the value after `=`, the path of a web address, a place counted in other units than
    /// UTF-16, a word boundary or a space that ICU and Apple read otherwise than .NET, a walk that leaves out a find), so
    /// a key that the Mac and the iPhone hold back goes from a PC, or words that they let go wait here. So each text of
    /// the Swift's vectors gives the place that the Swift found first, and every part that the Swift's <c>all</c> found
    /// (<c>parts</c>: the hub hashes these for "Keep it", and a fault of a later part, such as a private key's bound
    /// counted in code points, the validator's N2, is no fault of the first); and each run the Swift's answer.</summary>
    [TestMethod]
    public void TheRuleFindsWhatFleetCoresRuleFinds()
    {
        var vectors = Vectors.Read("key-in-text.json");
        var (found, none, several) = (0, 0, 0);
        foreach (var vector in vectors.GetProperty("texts").EnumerateArray())
        {
            var what = vector.GetProperty("what").GetString();
            var text = string.Concat(vector.GetProperty("text").EnumerateArray().Select(p => p.GetString()));
            var place = vector.GetProperty("found");
            (int, int)? expected = place.ValueKind == System.Text.Json.JsonValueKind.Null ? null
                : (place[0].GetInt32(), place[1].GetInt32());
            Assert.AreEqual(expected, KeyInText.First(text), what);
            var parts = Parts(vector);
            CollectionAssert.AreEqual(parts, KeyInText.All(text).ToArray(), $"{what}: its parts");
            if (expected is null) none++; else found++;
            if (parts.Length > 1) several++;
        }
        Assert.IsTrue(found >= 25 && none >= 15 && several >= 2, "the file has both kinds, and texts of several parts");
        var (random, plain) = (0, 0);
        foreach (var run in vectors.GetProperty("runs").EnumerateArray())
        {
            var words = run.GetProperty("run").GetString()!;
            var expected = run.GetProperty("random").GetBoolean();
            Assert.AreEqual(expected, KeyInText.LooksRandom(words), words);
            if (expected) random++; else plain++;
        }
        Assert.IsTrue(random >= 100 && plain >= 10, "the runs have both answers");
    }

    /// <summary>The <c>parts</c> of one text of the shared vectors, as <c>(location, length)</c> in UTF-16 units.</summary>
    private static (int Start, int Length)[] Parts(System.Text.Json.JsonElement vector) =>
        vector.GetProperty("parts").EnumerateArray().Select(p => (p[0].GetInt32(), p[1].GetInt32())).ToArray();

    /// <summary>Bug that this catches (FleetCore b9d6aa270, 24 November 2026): ICU's word rule without the circled and
    /// squared Latin letters (U+24B6-24E9, U+1F130-1F149, U+1F150-1F169, U+1F170-1F189), or with the signs next to them that
    /// are no letter (U+1F14A-1F14F, U+1F16A-1F16F), so that a key before or after one is held on the Mac and not here, or
    /// the reverse. Each answer is FleetCore's own, measured with the Swift of b9d6aa270 on that day.
    /// <c>app/vectors/key-in-text.json</c> holds a key after U+24B6, U+1F130 and U+1F14A (<see
    /// cref="TheRuleFindsWhatFleetCoresRuleFinds"/>); these are the other ranges and a key before a letter.</summary>
    [TestMethod]
    public void TheCircledAndSquaredLettersAreLettersAsFleetCoreReadsThem()
    {
        const string aws = "AKIA" + "IOSFODNN7EXAMPLE";
        (string What, string Text, (int, int)? Found)[] cases =
        [
            ("an AWS key before a circled capital A", aws + "\u24B6", null),
            ("an AWS key before a squared capital A", aws + "\U0001F130", null),
            ("an AWS key before a negative circled capital A", aws + "\U0001F150", null),
            ("an AWS key before a negative squared capital A", aws + "\U0001F170", null),
            ("an AWS key before a squared HV, which is no letter", aws + "\U0001F14A", (0, 20)),
            ("an AWS key before U+1F16A, which is no letter", aws + "\U0001F16A", (0, 20)),
            ("a key after a circled small z", "\u24E9" + "sk-" + "abcdefghij0123456789", null),
        ];
        foreach (var (what, text, found) in cases) Assert.AreEqual(found, KeyInText.First(text), what);
    }

    /// <summary>Bugs that this catches (the validator of the three copies and the Door area's reader, 25 November 2026): a
    /// joiner that this copy reads from .NET's own Unicode data or from a list of its own, where the Mac reads another:
    /// a find of <c>://</c> that counts before U+1ACF or U+0897, which .NET's data may lack, so that a run is let through
    /// as an address's path; or a shape's <c>\b</c> that sees a boundary before a spacing mark of Grapheme_Extend
    /// (U+09BE, U+1D165) or one of Apple's private-use joiners (U+F870), so that a key is let through or held where the
    /// Mac does the other. The same for the word characters of that <c>\b</c> and for the whitespace where a run's word
    /// begins (the spec of 28 November 2026, S3): a letter newer than .NET's data (U+A7CE of Unicode 17), or one of
    /// Apple's private-use letters (U+F882), read as no word character, so that a key glued to it is held here and let
    /// through on the Mac; or a space of Apple's that is none of .NET's. <c>KeyTables.cs</c> is written from the shared
    /// vectors' <c>tables</c>, which the Mac measures (<c>make_key_tables.py</c>), and must hold them as they are. The
    /// shared vectors hold a key glued to U+A7CE and to U+F882, with the Mac's answers (.NET 10's own data reads U+A7CB of
    /// Unicode 16 as a letter already).</summary>
    [TestMethod]
    public void TheRuleReadsTheTablesThatTheMacMeasured()
    {
        var tables = Vectors.Read("key-in-text.json").GetProperty("tables");
        (int, int)[] Of(string name) =>
            tables.GetProperty(name).EnumerateArray().Select(r => (r[0].GetInt32(), r[1].GetInt32())).ToArray();
        CollectionAssert.AreEqual(Of("address_marks"), KeyInText.AddressMarks.Select(r => (r.First, r.Last)).ToArray(),
                                  "the address's joiners: run make_key_tables.py");
        CollectionAssert.AreEqual(Of("boundary_skips"), KeyInText.BoundarySkips.Select(r => (r.First, r.Last)).ToArray(),
                                  "the boundary's joiners: run make_key_tables.py");
        CollectionAssert.AreEqual(Of("word"), KeyInText.WordCharacters.Select(r => (r.First, r.Last)).ToArray(),
                                  "the boundary's word characters: run make_key_tables.py");
        CollectionAssert.AreEqual(Of("breaks"), KeyInText.Breaks.Select(r => (r.First, r.Last)).ToArray(),
                                  "Apple's whitespace: run make_key_tables.py");
        var joining = 0;
        for (var code = 0x20; code <= 0xFFFF; code++)
            if (KeyInText.Words.ExtendsFind((char)code)) joining++;
        Assert.AreEqual(1141, joining, "the units of the first plane before which a find does not count");

        // The validator's words, with the Mac's answers: a mark of the first plane after "://" makes no address, and a
        // shape's boundary looks past a spacing mark of Grapheme_Extend before the key, as ICU's does.
        const string random = "Xk7Qp2Lm9Rt4Vb8Nc3Wz6Hd1Jf5Gs0Ya";
        Assert.AreEqual((9, 34), KeyInText.First("https://" + "\u0898" + "x/" + random), "a run after the marks of an address and U+0898");
        Assert.AreEqual((4, 20), KeyInText.First("id " + "\uFF9E" + "AKIA" + "IOSFODNN7EXAMPLE"), "an AWS key after a space and U+FF9E");
    }

    /// <summary>Bugs that this catches (the Door area's reader, 25 November 2026; FleetCore's <c>savedForm</c>): a knowledge
    /// file checked in its raw text where the hub checks the form that it saves, so that a private key whose lines end in
    /// CR LF is kept as a part that the hub does not have, or a run after U+001F is let through here and refused there.
    /// Each case of the shared vectors' <c>saved</c>: the text, its saved form, and the first find and every part in
    /// that form (the parts that "Keep it" hashes for the hub).</summary>
    [TestMethod]
    public void AKnowledgeFilesTextIsCheckedAsTheHubSavesIt()
    {
        var cases = Vectors.Read("key-in-text.json").GetProperty("saved").EnumerateArray().ToArray();
        Assert.IsTrue(cases.Length >= 7, "the file's saved cases");
        foreach (var vector in cases)
        {
            var what = vector.GetProperty("what").GetString();
            string Joined(string name) => string.Concat(vector.GetProperty(name).EnumerateArray().Select(p => p.GetString()));
            var saved = KeyInText.SavedForm(Joined("text"));
            Assert.AreEqual(Joined("saved"), saved, what);
            var place = vector.GetProperty("found");
            (int, int)? expected = place.ValueKind == System.Text.Json.JsonValueKind.Null ? null : (place[0].GetInt32(), place[1].GetInt32());
            Assert.AreEqual(expected, KeyInText.First(saved), what);
            CollectionAssert.AreEqual(Parts(vector), KeyInText.All(saved).ToArray(), $"{what}: its parts");
        }
    }

    /// <summary>Bugs that this catches (the Door area's read through the Vault, 25 November 2026; the hub's c75f493ae): a
    /// shape search that runs a shape's tail over the whole run at each start, so that <c>" " + "eyJ-"</c> repeated (each
    /// "eyJ" after "-" has a word boundary, and each try of the signed token scans the run for a ".") or <c>"ask-"</c>
    /// repeated (no boundary at any "sk-", which a search reached through its tail) takes minutes for a text of a few
    /// hundred kilobytes, which he pastes or a file holds. And a lazy search of a private key's END line, which reads up
    /// to 20,000 units after each header (the spec of 28 November 2026, S2: a megabyte of headers with no END line took
    /// about 10 s on the Mac). Each must be read in one pass, its first find and all its parts: under two seconds for
    /// 400 KB (1.4 MB of headers), many times what one pass takes on the lane. And a failed try of a signed token whose
    /// first part has exactly 4,096 letters (Reader B, 28 November 2026): a skip rule with "&lt;" for "&lt;=" goes on at
    /// e - 4,099, the start itself, and finds that start again for ever, on the PC alone.</summary>
    [TestMethod, Timeout(30_000)]
    public void ALongWordOfShapeStartsIsReadInOnePass()
    {
        const string header = "-----BEGIN " + "PRIVATE KEY-----\n";
        foreach (var (what, text, first, parts) in new (string, string, (int, int)?, int)[]
                 {
                     ("eyJ- repeated after a space", " " + string.Concat(Enumerable.Repeat("eyJ-", 100_000)), null, 0),
                     ("ask- repeated", string.Concat(Enumerable.Repeat("ask-", 100_000)), null, 0),
                     ("a private key's header with no END line", string.Concat(Enumerable.Repeat(header, 50_000)), (0, 27), 50_000),
                     ("a failed signed token whose first part has 4,096 letters",
                      " eyJ" + string.Concat(Enumerable.Repeat("aB3x", 1_024)) + ".x", null, 0),
                 })
        {
            var clock = Stopwatch.StartNew();
            Assert.AreEqual(first, KeyInText.First(text), what);
            Assert.AreEqual(parts, KeyInText.All(text).Count, what);
            Assert.IsTrue(clock.Elapsed < TimeSpan.FromSeconds(2), $"{what}, many times: {clock.Elapsed.TotalSeconds:F2} s");
        }
    }

    /// <summary>Bug that this catches (the spec of 28 November 2026, S1): a long run after "eyJ" with no "." hides a
    /// signed token later in the text. On the Mac, ICU's backtrack stack overflowed at about 100,000 letters, and then no
    /// find of the shape was given for the whole text; a walk that ends at a failed try, or that skips past the end of
    /// its run, does the same. So " eyJ" + 400,000 letters, a space and a token give the token, as the text's one part,
    /// in under two seconds. Too large for the shared vectors, so each copy of the rule holds it in its own test.</summary>
    [TestMethod, Timeout(30_000)]
    public void ASignedTokenAfterAVeryLongRunIsFound()
    {
        const string token = "eyJ" + "hbGciOiJIUzI1NiJ9" + ".eyJ" + "zdWIiOiJleGFtcGxlIn0" + ".c2lnbmF0dXJl" + "LWV4YW1wbGU";
        var text = " eyJ" + string.Concat(Enumerable.Repeat("aB3x", 100_000)) + " " + token;
        var clock = Stopwatch.StartNew();
        var first = KeyInText.First(text);
        var all = KeyInText.All(text);
        var time = clock.Elapsed;
        Console.WriteLine($"the token after 400,000 letters: {time.TotalMilliseconds:F0} ms");
        (int, int)? place = (text.Length - token.Length, token.Length);
        Assert.AreEqual(place, first, "the token is the first find");
        CollectionAssert.AreEqual(new[] { place.Value }, all.ToArray(), "and the one part");
        Assert.IsTrue(time < TimeSpan.FromSeconds(2), $"{time.TotalSeconds:F2} s");
    }

    /// <summary>Bug that this catches (the validator's S1 and point 2; the Mac's 93e76f7cd): a picture's run with "=" inside
    /// it read as base64, so that a caller that passes a raw run, not the value after its last "=", lets
    /// <c>data:image/png;base64,iVBORw0KGgo=token=RUN</c> through. A run holds "=" only at its end.</summary>
    [TestMethod]
    public void APicturesRunHoldsItsEqualsSignsOnlyAtItsEnd()
    {
        const string picture = "data:image/png;base64,";
        const string random = "Xk7Qp2Lm9Rt4Vb8Nc3Wz6Hd1Jf5Gs0Ya";
        bool InPicture(string run) => new KeyInText.Words(picture + run).InPicture(picture.Length, run.Length);
        Assert.IsTrue(InPicture(random), "the picture's letters");
        Assert.IsTrue(InPicture(random + "=="), "padding at the end");
        Assert.IsFalse(InPicture("iVBORw0KGgo=" + random), "letters after an equals sign");
        Assert.IsFalse(InPicture("iVBORw0KGgo=token=" + random), "a value after a picture's padding");
        Assert.IsFalse(InPicture(random + "-"), "a hyphen is no base64");
    }

    /// <summary>Bug that this catches (the review of round 4): the look for a web address's marks made a list and a
    /// string for each character of the word before each run of 32. On a pasted JSON line of 16,000 characters with no
    /// space, one look took 300 ms and 85 MiB, and each key that he types makes at least three looks on the window's
    /// thread, so typing stopped for about a second at each key. So one look at such a line allocates little: a measure
    /// that a busy Mac does not change, as it changes a time.</summary>
    [TestMethod]
    public void ALookAtALongLineWithNoSpaceAllocatesLittle()
    {
        var random = new Random(7);
        string Hex(int count) => string.Concat(Enumerable.Range(0, count).Select(_ => "0123456789abcdef"[random.Next(16)]));
        var json = new StringBuilder("{\"items\":[");
        while (json.Length < 15_800)
            json.Append("{\"id\":\"").Append(Hex(40)).Append("\",\"sha256\":\"").Append(Hex(64)).Append("\",\"ok\":true},");
        var text = json.ToString();
        Assert.IsFalse(KeyInText.Contains(text), "hashes in hex are no key");     // and the patterns are made once
        var before = GC.GetAllocatedBytesForCurrentThread();
        KeyInText.Contains(text);
        var bytes = GC.GetAllocatedBytesForCurrentThread() - before;
        Assert.IsTrue(bytes < 8 * 1024 * 1024, $"one look allocated {bytes / 1048576.0:F1} MiB");
    }

    /// <summary>Bug that this catches: the hold holds words that are no key (a hold that asks of every message, or a rule
    /// that reads a sentence about a key, an order's number, a hash or a document's address as one), so his everyday
    /// messages stop and wait for "Keep it", and their drafts leave the file. So such messages show no hold, go at once,
    /// and their draft is in the file.</summary>
    [TestMethod]
    public async Task ANormalMessageGoesAndItsDraftIsKept()
    {
        await using var store = await Store();
        string[] messages =
        [
            "Please save the OpenAI key for the studio agent today.",
            "Refund order 10452 and tell the customer it goes out on Tuesday.",
            "The fix is commit 3f786850e387550fdab836ed7e6dc881de23001b, see https://docs.google.com/document/d/1aBcD3fGhIjKlMnOpQrStUvWxYz0123456789/edit",
        ];
        foreach (var words in messages)
        {
            store.SetDraft("wren", words);
            Assert.IsNull(Screens.Chat(store.State, "wren", Clock, Utc).Composer.KeyHold, words);
            StringAssert.Contains(DraftsFile(), words.Split(' ')[1], "its draft is kept");
            Assert.IsNull(await store.SendMessageAsync("wren"), words);
        }
        CollectionAssert.AreEqual(messages, Texts("/ui/messages"), "each went as he wrote it");
    }

    /// <summary>Bugs that this catches: a key in a chat's message reaches the hub, and with it the agent's conversation, its
    /// runtime's transcript and the hub's records, before anything can mask it; or "Keep it" once lets every later key of
    /// that chat go with no question. So the composer shows the hold and no Send, the store sends nothing, "Keep it" lets
    /// those words go, and the next key in that box waits again.</summary>
    [TestMethod]
    public async Task AKeyInAMessageDoesNotGoUntilHeKeepsIt()
    {
        await using var store = await Store();
        store.SetDraft("wren", "the key is " + Key);
        var composer = Screens.Chat(store.State, "wren", Clock, Utc).Composer;
        // the agent as the apps name it (AgentBook.Label, FleetCore's agentLabel): "Wren", by its name since F16
        Assert.AreEqual(("This message holds what looks like a key.", $"In a message, {store.State.Names.Label("wren")} and its transcripts would have it.",
                         "Keep it", false),
                        (composer.KeyHold?.Words, composer.KeyHold?.Line, composer.KeyHold?.KeepWords, composer.CanSend));
        Assert.IsNull(await store.SendMessageAsync("wren"));
        Assert.IsNull(await store.SendMessageAsync("manager", "and " + Key));
        Assert.AreEqual(0, hub.Writes.Count, "nothing reached the hub");
        Assert.AreEqual("the key is " + Key, store.State.Drafts["wren"], "the words stay in the box");

        store.KeepKey(KeyHold.Chat("wren"));
        composer = Screens.Chat(store.State, "wren", Clock, Utc).Composer;
        Assert.AreEqual((null, true), (composer.KeyHold, composer.CanSend), "his choice: Send stands again");
        Assert.IsNull(await store.SendMessageAsync("wren"));
        CollectionAssert.AreEqual(new[] { "the key is " + Key }, Texts("/ui/messages"), "it went as he chose");

        store.SetDraft("wren", "one more: " + Key);
        Assert.IsNotNull(Screens.Chat(store.State, "wren", Clock, Utc).Composer.KeyHold, "a new key in the box asks again");
        Assert.IsNull(await store.SendMessageAsync("wren"));
        Assert.AreEqual(1, Texts("/ui/messages").Length);
    }

    /// <summary>Bugs that this catches: his typed answer with a key reaches the hub, or folds the card for 5 seconds with
    /// Undo as if it were going. So the card's box shows the hold and no Send, his Send holds nothing and the hub gets
    /// nothing after the 5 seconds, and "Keep it" lets it go as every answer goes.</summary>
    [TestMethod]
    public async Task AKeyInATypedAnswerDoesNotGo()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.SetAnswerDraft(2, "use this key: " + Key);
        var box = Card(store, 2).Answer;
        Assert.IsNotNull(box.KeyHold);
        Assert.AreEqual("In a message, Fleet Manager and its transcripts would have it.", box.KeyHold.Line);
        Assert.IsFalse(AnswerBoxModel.CanSend(store.State, clock.Now, 2, box.Draft, 0, held: box.KeyHold is not null));
        store.Hold(2, CardAnswer.Typed);
        Assert.IsTrue(store.State.HeldAnswers.IsEmpty, "the card does not fold");
        Assert.IsNull(await store.AnswerAsync(2));
        clock.Advance(TimeSpan.FromSeconds(6));
        await Task.Delay(300);
        Assert.AreEqual(0, hub.Writes.Count, "nothing reached the hub");

        store.KeepKey(KeyHold.Answer(2));
        Assert.IsNull(Card(store, 2).Answer.KeyHold);
        store.Hold(2, CardAnswer.Typed);
        Assert.IsFalse(store.State.HeldAnswers.IsEmpty, "his choice waits 5 seconds with Undo, as every answer");
        clock.Advance(TimeSpan.FromSeconds(6));
        await Until(() => Texts("/ui/needs/2").Length == 1, "and then goes");
        Assert.AreEqual("use this key: " + Key, Texts("/ui/needs/2").Single());
    }

    /// <summary>Bug that this catches: his message under a card (Needs clarification) with a key reaches the hub: the
    /// field's words are in memory only, and still they go to the agent. So the field shows the hold and no Send, and
    /// the hub gets nothing until "Keep it".</summary>
    [TestMethod]
    public async Task AKeyInAMessageUnderACardDoesNotGo()
    {
        await using var store = await Store();
        Assert.IsTrue(store.OpenClarify(1));
        store.SetClarifyDraft(1, "is it " + Key + "?");
        var field = Card(store, 1).Clarify!;
        Assert.AreEqual((true, false), (field.KeyHold is not null, field.CanSend));
        Assert.IsNull(await store.TalkAsync(1));
        Assert.AreEqual(0, hub.Writes.Count, "nothing reached the hub");
        Assert.IsTrue(store.State.ClarifyDrafts.ContainsKey(1), "the words stay in the field");

        store.KeepKey(KeyHold.Talk(1));
        Assert.IsTrue(Card(store, 1).Clarify!.CanSend);
        await store.TalkAsync(1);
        CollectionAssert.AreEqual(new[] { "is it " + Key + "?" }, Texts("/ui/needs/1/talk"));
    }

    /// <summary>Bug that this catches (the review of round 2): the hold was asked again at each turn of a write that
    /// waited behind another write, with that turn's state, after the field had emptied at his Send: the empty draft ended
    /// his "Keep it", and the write that waited then found a key that he had not kept: it went nowhere, and his words were
    /// gone from the field and the draft. A chat's field keeps his words now until the outbox has them (the message's
    /// words and their hold are read in the turn that puts it there: SendMessageAsync), so his "Keep it" lasts while the
    /// write waits. A typed answer that goes at his press, with no 5-second wait (AnswerAsync), takes his words at the
    /// press, and its box empties then. So a kept message and a kept answer reach the hub behind a write that the hub
    /// holds. (A key request took that answer before PC piece U5d; it takes no answer by its route now, KeyCardStoreTests.)</summary>
    [TestMethod]
    public async Task AKeptKeyGoesAlsoBehindAWriteThatWaits()
    {
        await using var store = await Store();
        hub.Hold = new ManualResetEventSlim(false);
        var first = store.SendMessageAsync("manager", "Is the banner ready?");
        await Until(() => hub.Writes.Count == 1, "the first write is at the hub, which holds it");

        store.SetDraft("wren", "the key is " + Key);
        store.KeepKey(KeyHold.Chat("wren"));
        var message = store.SendMessageAsync("wren");      // the field keeps his words until the outbox has them
        store.SetAnswerDraft(2, "use " + Key);
        store.KeepKey(KeyHold.Answer(2));
        var answer = store.AnswerAsync(2);                  // a typed answer that goes at his press, with no wait
        store.SetAnswerDraft(2, "");                        // and its box empties at his Send
        await Task.Delay(600);
        hub.Hold.Set();
        await first;
        await message;
        await answer;
        await Until(() => Texts("/ui/needs/2").Length == 1, "the kept answer reached the hub");
        CollectionAssert.AreEqual(new[] { "Is the banner ready?", "the key is " + Key }, Texts("/ui/messages"));
        Assert.AreEqual("use " + Key, Texts("/ui/needs/2").Single());
    }

    /// <summary>Bugs that this catches (the review of round 3, and R23's round 2): a refusal of registered login text
    /// (422) empties the drafts, and the mark that keeps a box that held a key out of the drafts' file, while his typed
    /// answer waits its 5 seconds with Undo; Undo then gave his words back into the box, so words with a key came back
    /// with no mark and one Backspace put 31 of their 32 characters into the file, and login text that no key pattern
    /// of this PC knows went into the file at once. So the refusal takes his typed answer that waits too: Undo has no
    /// words to give back, the box stays empty, nothing of the words reaches the file, and the answer never
    /// goes.</summary>
    [TestMethod]
    public async Task ARefusalOfLoginTextLeavesNoWordsForUndo()
    {
        const string run = "Xk7Qp2Lm9Rt4Vb8Nc3Wz6Hd1Jf5Gs0Ya";
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.SetAnswerDraft(2, "token " + run);
        store.KeepKey(KeyHold.Answer(2));
        store.Hold(2, CardAnswer.Typed);
        Assert.IsFalse(store.State.HeldAnswers.IsEmpty, "his kept answer waits 5 seconds");
        hub.Refuse = (422, """{"error":"text matches a registered login"}""");
        await store.SendMessageAsync("manager", "the password is hunter2");
        Assert.IsTrue(store.State.AnswerDrafts.IsEmpty, "the refusal took the drafts off this PC");
        Assert.IsTrue(store.State.HeldAnswers.IsEmpty, "his typed answer still waits with its words");
        Assert.IsFalse(store.Undo(2), "Undo gave the refused words back");
        Assert.IsFalse(store.State.AnswerDrafts.ContainsKey(2));
        Assert.IsFalse(DraftsFile().Contains(run[..31], StringComparison.Ordinal), "the key reached the drafts' file");
        hub.Refuse = null;
        clock.Advance(TimeSpan.FromSeconds(10));
        await Task.Delay(300);
        Assert.IsFalse(hub.Writes.Any(w => w.Path == "/ui/needs/2"), "the answer went after the refusal");
    }

    /// <summary>**A refusal of login text takes the drafts' file off the disk before it scrubs the outbox** (R23's readers
    /// of round 4): the write of the drafts' file after the scrub failed (or the app stopped before it), and the next start
    /// brought back his answer's draft of before the refusal. So the next start has no draft of before it, and the
    /// outbox's refused request has no words.</summary>
    [TestMethod]
    public async Task ARefusalOfLoginTextLeavesNoDraftForTheNextStart()
    {
        await using (var store = await Store())
        {
            store.SetAnswerDraft(2, "Ship it on Friday.");
            StringAssert.Contains(DraftsFile(), "Ship it on Friday.");
            Directory.CreateDirectory(Path.Combine(folder, "drafts.json.new"));    // each later write of the file fails
            hub.Refuse = (422, """{"error":"text matches a registered login"}""");
            await store.SendMessageAsync("manager", "the password is hunter2");
            Assert.IsTrue(store.State.AnswerDrafts.IsEmpty && store.State.StorageError is null);
        }
        Directory.Delete(Path.Combine(folder, "drafts.json.new"));
        await using var next = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
        Assert.IsFalse(next.State.AnswerDrafts.ContainsKey(2), "the next start brought back a draft of before the refusal");
        Assert.AreEqual("", next.State.OutboxRequests.Single().Text);
    }

    /// <summary>Bugs that this catches: a key that he typed or pasted stays on this PC's disk in the drafts' file, where it
    /// outlives the box, the app and his choice; a write of the file after "Keep it" puts the kept key in; and one
    /// Backspace in a pasted key puts the rest of it in, because those words no longer match (the review of round 2). So
    /// neither a chat's draft nor an answer's draft with a key is in the file, also at a write after "Keep it", a box that
    /// held a key stays out until it is empty, the drafts without one are in, and the next start has those only.</summary>
    [TestMethod]
    public async Task AKeyIsNeverKeptInTheDraftsFile()
    {
        await using (var store = await Store())
        {
            store.SetDraft("manager", "Start the spring sale.");
            store.SetDraft("wren", "the key is " + Key);
            store.SetAnswerDraft(1, "and " + Key);
            store.SetAnswerDraft(2, "Show me the email first.");
            store.KeepKey(KeyHold.Chat("wren"));
            store.KeepKey(KeyHold.Answer(1));
            store.SetDraft("theo", "Fix the checkout first.");         // a write of the file after "Keep it"
            var file = DraftsFile();
            StringAssert.Contains(file, "Fix the checkout first.");
            Assert.IsFalse(file.Contains(Key[8..], StringComparison.Ordinal), "no key in the file");
            StringAssert.Contains(file, "Start the spring sale.");
            StringAssert.Contains(file, "Show me the email first.");
            Assert.AreEqual("the key is " + Key, store.State.Drafts["wren"], "the box keeps it while the app runs");

            // a pasted run of 32 that reads as random, then one Backspace: 31 of them match no more, and stay out
            const string run = "Xk7Qp2Lm9Rt4Vb8Nc3Wz6Hd1Jf5Gs0Ya";
            store.SetDraft("pax", "token " + run);
            store.SetDraft("pax", "token " + run[..31]);
            Assert.IsFalse(KeyInText.Contains("token " + run[..31]));
            Assert.IsFalse(DraftsFile().Contains(run[..31], StringComparison.Ordinal), "the rest of the key stays out");
            store.SetDraft("pax", "");
            store.SetDraft("pax", "The backup ran.");
            StringAssert.Contains(DraftsFile(), "The backup ran.", "an emptied box is kept again");
        }
        await using var next = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
        Assert.AreEqual(("Start the spring sale.", false, false),
                        (next.State.Drafts["manager"], next.State.Drafts.ContainsKey("wren"), next.State.AnswerDrafts.ContainsKey(1)));
    }
}
