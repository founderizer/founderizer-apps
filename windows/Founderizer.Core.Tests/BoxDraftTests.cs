using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json.Nodes;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>A box of the window and the store's draft of it (<see cref="BoxDraft"/>).</summary>
[TestClass]
public sealed class BoxDraftTests
{
    /// <summary>Bugs that this catches (the readers of win-keep-words): the box empties only when it still holds the words
    /// of the press, so words that he typed while a file went up again go with the message, the store takes the draft,
    /// and the box keeps all of them, and a second Send sends them twice; the same in a box that a new page made during
    /// the Send, which never saw the press; a box that empties at a Send that stopped before it went; and a box that a
    /// state older than his last key empties, so that key is lost. So: the box shows the store's draft when the store
    /// changed it after the box's last give and the box still holds what it gave, and only then.</summary>
    [TestMethod]
    public void TheBoxShowsTheStoresDraftOnlyWhenTheStoreChangedIt()
    {
        // he pressed Send with "Here it is" (version 5), typed ", with the plan" while the file went up again (version 6),
        // and the outbox took "Here it is, with the plan" (version 7): the box empties
        Assert.AreEqual("", BoxDraft.Shows("Here it is, with the plan", "Here it is, with the plan", 6, "", 7));
        // a new page loaded the draft during the Send (its give, version 6), and the outbox took it (version 7)
        Assert.AreEqual("", BoxDraft.Shows("Here it is", "Here it is", 6, "", 7));
        // a Send that stopped before it went: the draft is still what the box gave
        Assert.IsNull(BoxDraft.Shows("Here it is", "Here it is", 6, "Here it is", 7));
        // the outbox took the words (version 7), then he typed "And more" (version 8): the state of version 7, which comes
        // after his key, changes nothing, and neither does the newer one, which holds what the box gave
        Assert.IsNull(BoxDraft.Shows("And more", "And more", 8, "", 7));
        Assert.IsNull(BoxDraft.Shows("And more", "And more", 8, "And more", 9));
        // he typed after the box's last give and before its draw: the box keeps his words
        Assert.IsNull(BoxDraft.Shows("Here it is, and", "Here it is", 6, "", 7));
    }

    /// <summary>Bugs that this catches (the readers' round 2 of win-keep-words): a text that the page put in the box goes
    /// back to the draft as his words at its echo (the box's change event), so each page that opens writes the drafts'
    /// file, and a draft that the outbox took between the page's draw and that echo comes back, so its words go a second
    /// time with his next Send; and a page that left the window that still gives to the draft and shows. So the box gives
    /// only his own texts, each once, and only while its page stands.</summary>
    [TestMethod]
    public void TheBoxGivesOnlyHisOwnTextsAndOnlyWhileItsPageStands()
    {
        var gives = new List<string>();
        var version = 11L;
        long Give(string text)
        {
            gives.Add(text);
            return ++version;
        }
        var box = new BoxDraft();
        // the page opens with his draft "Here it is" (version 10), and the outbox takes it (version 11) before the echo of
        // that draw: the echo gives nothing, and the box empties; the echo of its emptying gives nothing either
        box.Showed("Here it is", 10);
        box.Give("Here it is", Give);
        Assert.AreEqual("", box.Take("Here it is", "", 11));
        box.Give("", Give);
        Assert.AreEqual(0, gives.Count, "the echoes of the page's own texts");
        // he types "ok", and his Send gives the box's words again: one give, and its own state changes nothing
        box.Give("ok", Give);
        box.Give("ok", Give);
        CollectionAssert.AreEqual(new[] { "ok" }, gives);
        Assert.IsNull(box.Take("ok", "ok", 12));
        // the page left the window: it gives and shows nothing; back in the window, it follows the store again
        box.Gone = true;
        box.Give("ok, more", Give);
        Assert.IsNull(box.Take("ok", "", 13));
        Assert.AreEqual(1, gives.Count);
        box.Gone = false;
        Assert.AreEqual("", box.Take("ok", "", 13));
    }

    /// <summary>**His lines reach the store with "\n"** (the readers of the composer's Shift+Enter, 3 December 2026): a
    /// composer of the PC takes new lines, and WinUI's text box gives each one as "\r", a pasted line end as "\r\n". The
    /// bugs that this catches: the store keeps, and the hub gets, "\r" lines, which the hub's own change keeps (it takes
    /// only "\r\n"), so the Mac and the iPhone show his lines as one; and a box whose "\r" lines never equal the store's
    /// "\n" draft, so the box keeps words that went, after a Send or a new database, or gives a page's own text back as
    /// his.</summary>
    [TestMethod]
    public void HisLinesReachTheStoreWithNewLines()
    {
        var gives = new List<string>();
        var version = 2L;
        long Give(string text)
        {
            gives.Add(text);
            return ++version;
        }
        var box = new BoxDraft();
        // the page opens with a draft of two lines (version 2): the echo of its draw, with WinUI's "\r", gives nothing
        box.Showed("Plan\r\nthe week", 2);
        box.Give("Plan\rthe week", Give);
        Assert.AreEqual(0, gives.Count, "the echo of the page's own text");
        // he adds a line (version 3), and the outbox takes his words (version 4): the box, with its "\r" lines, empties
        box.Give("Plan\rthe week\r\nand more", Give);
        CollectionAssert.AreEqual(new[] { "Plan\nthe week\nand more" }, gives, "the store's draft");
        Assert.AreEqual("", box.Take("Plan\rthe week\rand more", "", 4));
        // a new database with a draft of two lines (version 5): the box shows it with "\n"
        Assert.AreEqual("Plan\nthe week", box.Take("", "Plan\r\nthe week", 5));
    }

    /// <summary>**The store keeps his other words with "\n" lines too** (the readers of the composer's Shift+Enter, round
    /// 2): a request's answer, a card's message of Needs clarification and a quote's reply come from boxes that take new
    /// lines, with no BoxDraft between the box and the store. The bugs that this catches: a path to the store that gives
    /// WinUI's "\r" (a view that reads a box's raw text, as the quote chip's editor did), so the hub gets "\r" lines that
    /// the Mac and the iPhone show as one, and the store's draft never equals the box's words.</summary>
    [TestMethod]
    public async Task TheStoreKeepsHisOtherWordsWithNewLines()
    {
        var folder = Directory.CreateTempSubdirectory("founderizer-lines-").FullName;
        using var hub = new FakeHub();
        hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)NeedClarify.Feature);
        foreach (var need in hub.Snapshot["needs"]!.AsArray()) need!["clarify"] = true;
        try
        {
            await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
            await store.ConnectAsync(hub.Address.ToString());
            store.Unlock();
            await store.RefreshAsync();

            store.SetAnswerDraft(2, "Ship it\ron Monday\r\nat ten");
            Assert.AreEqual("Ship it\non Monday\nat ten", store.State.AnswerDrafts[2], "the answer's draft");
            var quote = ChatQuote.Make("run the example check", "Check this\rand the dates")!;
            Assert.AreEqual("Check this\nand the dates", quote.Reply, "a new quote's reply");
            store.AddQuote("agent:manager", quote);
            store.UpdateQuote("agent:manager", quote.Id, "Check this\r\nand the dates\rtoo");
            Assert.AreEqual("Check this\nand the dates\ntoo", store.State.QuotesFor("agent:manager")[0].Reply, "a reply that he changed");
            Assert.IsTrue(store.OpenClarify(1));
            store.SetClarifyDraft(1, "Which customer?\rAnd which month?");
            Assert.AreEqual("Which customer?\nAnd which month?", store.State.ClarifyDrafts[1], "the message under a card");
            await store.TalkAsync(1);
            Assert.AreEqual("Which customer?\nAnd which month?",
                            hub.Writes.Single(w => w.Path == "/ui/needs/1/talk").Body.GetProperty("text").GetString(), "and so the hub gets it");
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }
}
