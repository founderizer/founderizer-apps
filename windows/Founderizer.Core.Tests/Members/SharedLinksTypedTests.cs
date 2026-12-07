using System;
using System.Linq;
using System.Text;
using System.Text.Json;
using Founderizer.Core.Members;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests.Members;

/// <summary>**The join's typed forms and the rules of its texts are the shared vectors' and the hub's** (join2 of
/// app/vectors/agent-sharing-vectors.json; a-join-wire.md sections 3 and 10; teams_links.py <c>name_ok</c>): a code, a
/// number or 4 digits that a person types give the same result on the PC, the Mac, the iPhone and at the hub, and the PC
/// refuses the offers that they refuse and takes the ones that they take.</summary>
[TestClass]
public sealed class SharedLinksTypedTests
{
    /// <summary>**Each typed or pasted text gives the vectors' result** (steps 0 to 3): the code, <c>fault</c> or
    /// <c>short</c>. Bug: a direction control that is not a fault, a character that a fixed list misses, a letter made upper
    /// case that is not <c>a</c> to <c>z</c> (.NET's <c>ToUpper</c>), a UTF-16 unit read in place of a code point, two
    /// separators taken, or two different right codes of a pasted message read as one.</summary>
    [TestMethod]
    public void EachTypedTextGivesTheResultOfTheVectors()
    {
        var typed = SharingVectors.Join2.GetProperty("typed").EnumerateArray().ToList();
        Assert.IsGreaterThanOrEqualTo(100, typed.Count);
        foreach (var entry in typed)
        {
            var result = entry.GetProperty("result").GetString()!;
            var wanted = result switch { "fault" => TypedCode.Fault, "short" => TypedCode.Short, _ => new TypedCode(TypedCodeKind.Code, result) };
            Assert.AreEqual(wanted, SharedLinkTyped.Code(entry.GetProperty("text").GetString()!), entry.GetProperty("rule").GetString());
        }
    }

    /// <summary>**A typed number and the check's digits are the vectors'**: exactly 10 and 4 ASCII digits after the
    /// characters that do not count; none for a text of another form, which counts no wrong try. Bug: 9 or 11 digits taken,
    /// a digit of another script taken, or the zero at the left lost.</summary>
    [TestMethod]
    public void EachTypedNumberAndCheckIsTheVectors()
    {
        foreach (var (key, value, read) in new (string, string, Func<string, string?>)[] { ("typed_numbers", "number", SharedLinkTyped.Number), ("typed_checks", "check", SharedLinkTyped.Check) })
        {
            var entries = SharingVectors.Join2.GetProperty(key).EnumerateArray().ToList();
            Assert.IsGreaterThanOrEqualTo(8, entries.Count, key);
            foreach (var entry in entries)
            {
                var wanted = entry.GetProperty(value) is { ValueKind: JsonValueKind.String } text ? text.GetString() : null;
                Assert.AreEqual(wanted, read(entry.GetProperty("text").GetString()!), $"{key}: {entry.GetProperty("rule").GetString()}");
            }
        }
        Assert.IsNull(SharedLinkTyped.Number("48291‎37506"), "a direction mark, as in a code, is no number");
    }

    /// <summary>**The fixed lists, the alphabet, the weights, the lengths and the shown forms are the vectors'**, and the
    /// check letter takes each of <c>codes_right</c> and none of <c>codes_with_a_fault</c>. Bug: a list that drifts from
    /// the hub's (a space or a dash that one end removes and the other does not), or the weights of an earlier version.</summary>
    [TestMethod]
    public void TheListsTheCheckLetterAndTheShownFormsAreTheVectors()
    {
        var join2 = SharingVectors.Join2;
        int[] Points(string key) => [.. join2.GetProperty(key).EnumerateArray().Select(point => point.GetInt32()).Order()];
        Assert.IsTrue(SharedLinkTyped.Alphabet == SharingVectors.Text(join2, "alphabet"), "the alphabet");
        CollectionAssert.AreEqual(join2.GetProperty("weights").EnumerateArray().Select(weight => weight.GetInt32()).ToArray(), SharedLinkTyped.Weights.ToArray());
        CollectionAssert.AreEqual(Points("invisible"), SharedLinkTyped.Invisible.Order().ToArray());
        CollectionAssert.AreEqual(Points("spaces"), SharedLinkTyped.Spaces.Order().ToArray());
        CollectionAssert.AreEqual(Points("dashes"), SharedLinkTyped.Dashes.Order().ToArray());
        CollectionAssert.AreEqual(Points("direction"), SharedLinkTyped.Direction.Order().ToArray());
        CollectionAssert.AreEqual(SharingVectors.Text(join2, "separators").Select(c => (int)c).Order().ToArray(), SharedLinkTyped.Separators.Order().ToArray());
        Assert.AreEqual((join2.GetProperty("digits").GetInt32(), join2.GetProperty("check_digits").GetInt32()), (SharedLinkTyped.NumberDigits, SharedLinkTyped.CheckDigits));
        foreach (var code in join2.GetProperty("codes_right").EnumerateArray().Select(code => code.GetString()!))
            Assert.AreEqual(new TypedCode(TypedCodeKind.Code, code), SharedLinkTyped.Code(code), code);
        foreach (var entry in join2.GetProperty("codes_with_a_fault").EnumerateArray())
            Assert.AreNotEqual(TypedCodeKind.Code, SharedLinkTyped.Code(entry.GetProperty("code").GetString()!).Kind, entry.GetProperty("fault").GetString());
        Assert.AreEqual(SharingVectors.Text(join2, "code_shown"), SharedLinkTyped.ShownCode(SharingVectors.Text(join2, "code")));
        Assert.AreEqual(SharingVectors.Text(join2, "number_shown"), SharedLinkTyped.ShownNumber(SharingVectors.Text(join2, "number")));
    }

    /// <summary>**A pasted invitation gives its one code, and never a guess** (section 3, step 3): the code inside a
    /// message, also with its letters in lower case or a no-break space between its groups; a message with two different
    /// right codes, or with a direction mark that could show its letters in another order, is a fault; the same code
    /// twice is one code. Bug: the first candidate taken, or a mark that reorders the screen passed over.</summary>
    [TestMethod]
    public void APastedInvitationGivesItsOneCodeAndNeverAGuess()
    {
        var code = SharingVectors.Text(SharingVectors.Join2, "code");
        var shown = SharedLinkTyped.ShownCode(code);
        Assert.AreEqual(new TypedCode(TypedCodeKind.Code, code), SharedLinkTyped.Code($"Join us on Founderizer. Your code: {shown}. See you!"));
        Assert.AreEqual(new TypedCode(TypedCodeKind.Code, code), SharedLinkTyped.Code($"code {shown.ToLowerInvariant().Replace('-', '\u00A0')} today"));
        Assert.AreEqual(new TypedCode(TypedCodeKind.Code, code), SharedLinkTyped.Code($"{shown} (again: {shown})"));
        Assert.AreEqual(TypedCode.Fault, SharedLinkTyped.Code($"Use {shown} or MHRV-DJZX"), "two different right codes");
        Assert.AreEqual(TypedCode.Fault, SharedLinkTyped.Code($"Your code: \u202E{shown}"), "a direction mark");
        Assert.AreEqual(TypedCode.Fault, SharedLinkTyped.Code($"{shown}\u200F"), "a mark of the text's order at its end");
        Assert.AreEqual(TypedCode.Short, SharedLinkTyped.Code(shown[..6]));
    }

    /// <summary>**A name from the other side is the hub's <c>name_ok</c>**: 1 to 60 code points (an emoji is one), not only
    /// spaces, and no control, format, direction, line or paragraph separator, private or unassigned character. Bug: a
    /// count of UTF-16 units (a name of 31 emoji refused), a name that is a zero-width joiner taken, or a name cleaned in
    /// place of refused.</summary>
    [TestMethod]
    public void ANameFromTheOtherSideIsTheHubsNameOk()
    {
        Assert.IsTrue(SharedLinkNames.Ok(new string('a', 60)));
        Assert.IsFalse(SharedLinkNames.Ok(new string('a', 61)));
        Assert.IsTrue(SharedLinkNames.Ok(string.Concat(Enumerable.Repeat("😀", 60))), "60 code points in 120 UTF-16 units");
        Assert.IsFalse(SharedLinkNames.Ok(string.Concat(Enumerable.Repeat("😀", 61))));
        foreach (var bad in new[] { "", "   ", "\u00A0", "Ana\u0007", "Ana\u200D", "Ana\u202E", "Ana\u2028", "Ana\u2029", "Ana\uE000", "Ana\u0378", "Ana\uD800" })
            Assert.IsFalse(SharedLinkNames.Ok(bad), Convert.ToHexString(Encoding.Unicode.GetBytes(bad)));
        Assert.IsTrue(SharedLinkNames.Ok("José Núñez-García"));
        Assert.IsTrue(SharedLinkNames.RoleOk(""), "an agent with no role");
        Assert.IsTrue(SharedLinkNames.AgentOk(new string('a', 64)));
        Assert.IsFalse(SharedLinkNames.AgentOk(new string('a', 65)));
    }

    /// <summary>**At most 4 digit characters in each text of the join page, and an agent's label is no such text**
    /// (section 10, version 19): "Studio 54", "Level 2", "Studio 2024" pass; 5 digits of any script (ASCII, Arabic-Indic,
    /// a Roman numeral, a superscript) refuse the offer in <c>from</c>, the company's name, the role, the person, an agent's
    /// name or role; a label of 100 characters with 6 digits refuses nothing, and the PC keeps no label. Bug: a number of
    /// the owner's length stands in a name beside the number's page, or an honest offer ("Ops 2024", "Team 12") is refused
    /// for its label.</summary>
    [TestMethod]
    public void TheJoinPageTakesFourDigitsAndNeverReadsALabel()
    {
        foreach (var text in new[] { "Studio 54", "Level 2", "Studio 2024", "3M", "Ⅻ ²³" })
            Assert.IsTrue(SharedLinkNames.PageText(text), text);
        foreach (var text in new[] { "Studio 20245", "Studio ١٢٣٤٥", "Studio 2024Ⅻ", "1²³⁴⁵" })
            Assert.IsFalse(SharedLinkNames.PageText(text), text);
        var join2 = SharingVectors.Join2;
        var (deviceKey, commit) = (SharingVectors.Hex(join2, "device_key"), SharingVectors.Hex(join2, "commit"));
        var json = SharingVectors.Text(join2, "offer_json");
        SharedLinkOffer? Offer(string text) => SharedLinkOffer.Parse(Encoding.UTF8.GetBytes(text), deviceKey, commit);
        Assert.IsNotNull(Offer(json));
        var label = "Ops 2024 (Team 12) " + new string('x', 70) + " 123456";
        var withLabel = Offer(json.Replace("\"label\":\"Atlas (Customer Support)\"", "\"label\":\"" + label + "\"")
                                  .Replace("\"name\":\"Iris\",\"role\":\"Sales\"", "\"name\":\"Ops 2024\",\"role\":\"Team 12\""));
        Assert.IsNotNull(withLabel, "a long label with 6 digits, and an agent Ops 2024 of Team 12");
        Assert.IsFalse(withLabel.Agents.Any(agent => agent.Words.Line.Contains("123456", StringComparison.Ordinal)), "and no label is kept");
        foreach (var (from, to) in new[] { ("\"from\":\"Sam Rivera\"", "\"from\":\"Sam 12345\""), ("\"name\":\"Example Labs\"", "\"name\":\"Labs 12345\""),
                                           ("\"role\":\"Sales\",\"person\"", "\"role\":\"Sales 12345\",\"person\""), ("\"person\":null", "\"person\":\"Ana 12345\""),
                                           ("\"name\":\"Atlas\"", "\"name\":\"Atlas 12345\""), ("\"role\":\"Customer Support\"", "\"role\":\"Support 12345\""),
                                           ("\"from\":\"Sam Rivera\"", "\"from\":\"" + new string('S', 61) + "\""), ("\"digits\":10", "\"digits\":8"),
                                           ("\"digits\":10", "\"digits\":10.0"), ("\"signin\":null,", "") })
        {
            Assert.IsTrue(json.Contains(from, StringComparison.Ordinal), from);
            Assert.IsNull(Offer(json.Replace(from, to)), to);
        }
    }
}
