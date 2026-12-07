using System;
using System.Linq;
using System.Text;
using System.Text.Json;
using Founderizer.Core.Members;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests.Members;

/// <summary>**The PC's member link holds the one file of shared vectors** (app/vectors/agent-sharing-vectors.json), which
/// the hub's teams_links.py and the Mac's SharedLinksVectorsTests hold too: so the three ends derive, seal, open and write
/// the same bytes, and a PC joins and talks to a real hub. As on the Mac, the old file invite's own values (its line, its
/// box and the derivation of its key) are not read: no app speaks that invite. The group <c>member</c> (a phone's ping),
/// member-token-vectors.json (a phone's sealed push token) and join-code.json (the owner's pairing code, which
/// PairingCodeTests holds) are no part of a PC's member side.</summary>
[TestClass]
public sealed class SharedLinksVectorsTests
{
    /// <summary>**The link's keys are the file's** (spec 3.3): the public keys of the fixed private keys, <c>dh</c> from each
    /// end, <c>K</c>, and the five keys and boxes. Bug: a wrong label, salt or order of HKDF, or BouncyCastle's X25519 read
    /// in another byte order.</summary>
    [TestMethod]
    public void TheLinksKeysAreTheFilesValues()
    {
        var v = SharingVectors.All;
        var inputs = v.GetProperty("inputs");
        var (s, hPriv, dPriv) = (SharingVectors.Hex(inputs, "S"), SharingVectors.Hex(inputs, "h_priv"), SharingVectors.Hex(inputs, "d_priv"));
        var (hPub, deviceKey, inv) = (SharingVectors.Hex(v, "h_pub"), SharingVectors.Hex(v, "device_key"), SharingVectors.Hex(v, "inv"));
        CollectionAssert.AreEqual(hPub, SharedLinkWire.PublicKey(hPriv));
        CollectionAssert.AreEqual(deviceKey, SharedLinkWire.PublicKey(dPriv));
        var dh = SharedLinkWire.Shared(dPriv, hPub)!;
        CollectionAssert.AreEqual(SharingVectors.Hex(v, "dh"), dh);
        CollectionAssert.AreEqual(dh, SharedLinkWire.Shared(hPriv, deviceKey));
        var k = SharedLinkWire.LinkKey(s, inv, dh, deviceKey);
        CollectionAssert.AreEqual(SharingVectors.Hex(v, "K"), k);
        var keys = SharedLinkWire.LinkKeys(inv, k);
        CollectionAssert.AreEqual(SharingVectors.Hex(v, "k_up"), keys.Up);
        CollectionAssert.AreEqual(SharingVectors.Hex(v, "k_down"), keys.Down);
        CollectionAssert.AreEqual(SharingVectors.Hex(v, "k_end"), keys.End);
        Assert.AreEqual((SharingVectors.Text(v, "box_up"), SharingVectors.Text(v, "box_down")), (keys.BoxUp, keys.BoxDown));
        Assert.AreEqual(keys.BoxDown, new SharedLinkSecrets(inv, k, deviceKey).Keys.BoxDown);
    }

    /// <summary>**Each message of the file, sealed and opened, and written again**: its JSON padded and sealed with its key
    /// and its nonce is its sealed bytes; those bytes open to its padded JSON; and the wire's writer gives the hub's bytes
    /// for each (the vectors' <c>write_and_compare</c> are two of them). A message past the sealed limit is refused before
    /// the cipher; a text of 4,001 code points seals, and the app refuses it first. Bug: .NET's writer in place of the
    /// hub's (an escaped <c>/</c> or non-ASCII letter), a pad by UTF-16 units, or a count of graphemes.</summary>
    [TestMethod]
    public void EachMessageSealsOpensAndWritesAsTheFile()
    {
        var v = SharingVectors.All;
        var (checkedOnes, refused) = (0, 0);
        var compared = v.GetProperty("write_and_compare").EnumerateArray().Select(name => name.GetString()).ToHashSet();
        foreach (var entry in v.GetProperty("messages").EnumerateArray())
        {
            var name = entry.GetProperty("name").GetString()!;
            var json = entry.GetProperty("json").GetString()!;
            var key = SharingVectors.Hex(v, entry.GetProperty("key").GetString()!);
            Assert.AreEqual(entry.GetProperty("plain_length").GetInt32(), SharedLinkWire.Pad(json).Length, name);
            Assert.AreEqual(entry.GetProperty("sealed_length").GetInt32(), SharedLinkWire.SealedSize(json), name);
            using (var document = JsonDocument.Parse(json)) Assert.AreEqual(json, StandInHub.Rewrite(document.RootElement).Written, name);
            compared.Remove(name);
            if (!entry.TryGetProperty("sealed_base64", out var sealedText))
            {
                Assert.AreEqual("too_long", entry.GetProperty("refused_with").GetString(), name);
                Assert.ThrowsExactly<SharedLinkTooLargeException>(() => SharedLinkWire.Seal(key, json), name);
                refused++;
                continue;
            }
            var sealedBytes = Convert.FromBase64String(sealedText.GetString()!);
            CollectionAssert.AreEqual(sealedBytes, SharedLinkWire.Seal(key, json, SharingVectors.Hex(entry, "nonce")), name);
            CollectionAssert.AreEqual(SharedLinkWire.Pad(json), SharedLinkWire.OpenBytes(key, sealedBytes), name);
            Assert.IsNotNull(SharedLinkWire.Open(key, sealedBytes), name);
            if (entry.TryGetProperty("refused_with", out var refusal) && refusal.GetString() == "too_long")
                Assert.AreEqual("too_long", SharedLinkWire.TextProblem(SharedLinkWire.Open(key, sealedBytes)!.Text("text")!), name);
            checkedOnes++;
        }
        Assert.IsGreaterThanOrEqualTo(35, checkedOnes);
        Assert.AreEqual(1, refused);
        Assert.AreEqual(0, compared.Count, "each name of write_and_compare is a message of the file");
        CollectionAssert.AreEqual(Convert.FromBase64String(SharingVectors.Text(v, "list_sealed_base64")),
                                  SharedLinkWire.Seal(SharingVectors.Hex(v, "k_up"), SharingVectors.Text(v, "list_json"),
                                                      SharingVectors.Hex(v.GetProperty("inputs"), "nonce_for_the_two_seals")));
    }

    /// <summary>**What each end refuses**: a public key that gives a shared secret of zeros (RFC 7748, 6.1), and a message of
    /// 33 levels, also behind a closer that opened nothing; 32 levels with brackets in a string are taken. Bug: a link key
    /// made from public values alone, or a parser that builds each level of a hostile message whose stray closers took
    /// the count below zero.</summary>
    [TestMethod]
    public void EachRefusedValueIsRefused()
    {
        var v = SharingVectors.All;
        var refused = v.GetProperty("refused");
        var privateKey = SharingVectors.Hex(refused, "private_key");
        var zeros = refused.GetProperty("public_keys_of_zeros").EnumerateArray().ToList();
        Assert.IsGreaterThanOrEqualTo(5, zeros.Count);
        foreach (var zero in zeros) Assert.IsNull(SharedLinkWire.Shared(privateKey, Convert.FromHexString(zero.GetString()!)), zero.GetString());
        var kUp = SharingVectors.Hex(v, "k_up");
        var deep = Convert.FromBase64String(refused.GetProperty("too_deep").GetProperty("sealed_base64").GetString()!);
        Assert.IsNotNull(SharedLinkWire.OpenBytes(kUp, deep), "its seal opens");
        Assert.IsNull(SharedLinkWire.Open(kUp, deep), "and its 33 levels are refused");
        Assert.IsNotNull(SharedLinkWire.Open(kUp, Convert.FromBase64String(refused.GetProperty("deep_taken").GetProperty("sealed_base64").GetString()!)));
        Assert.IsTrue(SharedLinkWire.TooDeep(Encoding.ASCII.GetBytes("{}]]" + new string('[', 33) + new string(']', 33))), "stray closers count nothing");
    }

    /// <summary>**The code's values, the device's commit and its hello** (join2; a-join-wire.md sections 3 and 5): the
    /// hello's bytes and its seal are the vectors', with their nonce, and the put's own hello opens with <c>k_code</c>.
    /// Bug: <c>commit</c> of <c>r_d</c> alone, another order of the keys, a name in the hello, or HKDF's salt and key the
    /// other way round.</summary>
    [TestMethod]
    public void TheCodesValuesTheCommitAndTheHelloAreTheVectors()
    {
        var join2 = SharingVectors.Join2;
        var code = SharingVectors.Text(join2, "code");
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "cs"), SharedLinkJoinValues.Cs(code));
        Assert.AreEqual(SharingVectors.Text(join2, "lookup"), SharedLinkJoinValues.Lookup(code));
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "k_code"), SharedLinkJoinValues.CodeKey(code));
        var inputs = join2.GetProperty("inputs");
        var deviceKey = SharedLinkWire.PublicKey(SharingVectors.Hex(inputs, "d_priv"))!;
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "device_key"), deviceKey);
        var commit = SharedLinkJoinValues.Commit(deviceKey, SharingVectors.Hex(inputs, "r_d"));
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "commit"), commit);
        var hello = SharingVectors.Message(join2, "hello");
        var json = SharedLinkJoinValues.HelloJson(deviceKey, commit, "mac");
        Assert.AreEqual(hello.GetProperty("json").GetString(), json);
        Assert.AreEqual(hello.GetProperty("sealed_base64").GetString(),
                        Convert.ToBase64String(SharedLinkWire.Seal(SharedLinkJoinValues.CodeKey(code), json, SharingVectors.Hex(hello, "nonce"))));
        var put = SharedLinkJoinValues.Hello(code, deviceKey, commit, "pc");
        CollectionAssert.AreEqual(SharedLinkWire.Pad(SharedLinkJoinValues.HelloJson(deviceKey, commit, "pc")), SharedLinkWire.OpenBytes(SharedLinkJoinValues.CodeKey(code), put));
        var zero = join2.GetProperty("zero_at_left");
        CollectionAssert.AreEqual(SharingVectors.Hex(zero, "commit"), SharedLinkJoinValues.Commit(deviceKey, SharingVectors.Hex(zero, "r_d")));
    }

    /// <summary>**The reading of the code's box, and the keys of the link** (section 5, step 2): the vectors' sealed offer
    /// is taken only with <c>own</c>, for this device's key and <c>commit</c>; its <c>oh</c>, <c>ts</c>, <c>K</c>, the five
    /// values of the link, the number and the check are the vectors'; one changed byte of the offer gives another
    /// <c>oh</c>, <c>ts</c>, <c>K</c>, number and check; a <c>full</c> says <c>busy</c> to this device only; the device's
    /// <c>accept</c> is the vectors' bytes. Bug: a message with no <c>own</c> taken (the operator's put), a <c>full</c> for
    /// another device read as this one's, the pad in <c>oh</c>, or the offer written again before its hash.</summary>
    [TestMethod]
    public void TheOfferTheLinksKeysAndTheDigitsAreTheVectors()
    {
        var join2 = SharingVectors.Join2;
        var inputs = join2.GetProperty("inputs");
        var code = SharingVectors.Text(join2, "code");
        var codeKey = SharedLinkJoinValues.CodeKey(code);
        var (dPriv, rD) = (SharingVectors.Hex(inputs, "d_priv"), SharingVectors.Hex(inputs, "r_d"));
        var (deviceKey, commit) = (SharingVectors.Hex(join2, "device_key"), SharingVectors.Hex(join2, "commit"));
        var sealedOffer = Convert.FromBase64String(SharingVectors.Message(join2, "offer").GetProperty("sealed_base64").GetString()!);
        Assert.IsNull(SharedLinkJoinValues.Read(sealedOffer, false, codeKey, deviceKey, commit), "no own: no offer");
        Assert.IsNull(SharedLinkJoinValues.Read(sealedOffer, true, codeKey, deviceKey, new byte[32]), "another commit");
        var offer = ((SharedLinkCodeRead.Offered)SharedLinkJoinValues.Read(sealedOffer, true, codeKey, deviceKey, commit)!).Offer;
        Assert.AreEqual(SharingVectors.Text(join2, "offer_json"), Encoding.UTF8.GetString(offer.Bytes));
        Assert.AreEqual(("Sam Rivera", "Sales", (string?)null, SharedLinkPurpose.Join, "0123456789abcdef"), (offer.From, offer.Role, offer.Person, offer.Purpose, offer.Fleet));
        Assert.AreEqual(new SharedLinkCompany("Example Labs", "e0706816cb55d6b6", "2279ea4e8c34a9e4"), offer.Company);
        Assert.AreEqual("Atlas · Customer Support|Iris · Sales", string.Join("|", offer.Agents.Select(agent => agent.Words.Line)));
        Assert.AreEqual(new SharedAgentAI("deepseek", "openrouter"), offer.Agents[1].AI);
        var oh = SharedLinkJoinValues.OfferHash(offer.Bytes);
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "oh"), oh);
        var ts = SharedLinkJoinValues.Ts(SharingVectors.Hex(join2, "cs"), deviceKey, commit, offer.HubKey, offer.Value, oh);
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "ts"), ts);
        var k = SharedLinkJoinValues.LinkKey(ts, dPriv, deviceKey, offer.HubKey)!;
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "K"), k);
        var keys = SharedLinkWire.LinkKeys(ts, k);
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "k_up"), keys.Up);
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "k_down"), keys.Down);
        CollectionAssert.AreEqual(SharingVectors.Hex(join2, "k_end"), keys.End);
        Assert.AreEqual((SharingVectors.Text(join2, "box_up"), SharingVectors.Text(join2, "box_down")), (keys.BoxUp, keys.BoxDown));
        Assert.AreEqual(SharingVectors.Text(join2, "number"), SharedLinkJoinDigits.Number(ts, k, rD));
        Assert.AreEqual(SharingVectors.Text(join2, "check"), SharedLinkJoinDigits.Check(ts, k, rD));
        Assert.AreEqual(SharingVectors.Text(join2, "number_shown"), SharedLinkTyped.ShownNumber(SharedLinkJoinDigits.Number(ts, k, rD)));
        foreach (var name in new[] { "changed_offer", "zero_at_left" })
        {
            var group = join2.GetProperty(name);
            var value = name == "zero_at_left" ? SharingVectors.Hex(group, "r_d") : rD;
            var changedHash = SharedLinkJoinValues.OfferHash(Encoding.UTF8.GetBytes(SharingVectors.Text(group, "offer_json")));
            CollectionAssert.AreEqual(SharingVectors.Hex(group, "oh"), changedHash, name);
            Assert.AreEqual(SharingVectors.Text(group, "number"), SharedLinkJoinDigits.Number(SharingVectors.Hex(group, "ts"), SharingVectors.Hex(group, "K"), value), name);
            Assert.AreEqual(SharingVectors.Text(group, "check"), SharedLinkJoinDigits.Check(SharingVectors.Hex(group, "ts"), SharingVectors.Hex(group, "K"), value), name);
        }
        StringAssert.StartsWith(SharingVectors.Text(join2, "check"), "0", "the vectors hold a zero at the left of the check");
        StringAssert.StartsWith(SharingVectors.Text(join2.GetProperty("zero_at_left"), "number"), "0", "and of a number");
        var full = Convert.FromBase64String(SharingVectors.Message(join2, "full").GetProperty("sealed_base64").GetString()!);
        Assert.AreEqual(new SharedLinkCodeRead.Full(true), SharedLinkJoinValues.Read(full, true, codeKey, deviceKey, commit));
        Assert.IsNull(SharedLinkJoinValues.Read(full, true, codeKey, Enumerable.Repeat((byte)2, 32).ToArray(), commit), "a full for another device");
        var accept = SharingVectors.Message(join2, "accept");
        var acceptJson = SharedLinkJson.Object([("id", SharedLinkJson.Text("e79a6c58-b450-40bf-8aa9-b13903697033")), ("op", SharedLinkJson.Text("accept")),
                                                ("value", SharedLinkJson.Text(SharedLinkWire.B64u(rD))), ("name", SharedLinkJson.Text("Ana García"))]).Written;
        Assert.AreEqual(accept.GetProperty("json").GetString(), acceptJson);
        Assert.AreEqual(accept.GetProperty("sealed_base64").GetString(), Convert.ToBase64String(SharedLinkWire.Seal(keys.Up, acceptJson, SharingVectors.Hex(accept, "nonce"))));
    }
}
