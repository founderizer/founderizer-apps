using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Founderizer.Core;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>Protects Windows <see cref="ChatQuote"/> parity with FleetCore's <c>ChatQuote</c>.</summary>
[TestClass]
public sealed class ChatQuotesTests
{
    [TestMethod]
    public void EmptyOrWhitespaceExcerptMakesNoQuote()
    {
        Assert.IsNull(ChatQuote.Make(""));
        Assert.IsNull(ChatQuote.Make("   \n\t  "));
        var built = ChatQuote.Make("  Line one\n\n  line\ttwo  ", "  Keep it short  ");
        Assert.IsNotNull(built);
        Assert.AreEqual("Line one line two", built.Quote);
        Assert.AreEqual("Keep it short", built.Reply);
    }

    [TestMethod]
    public void ComposePairsSingleQuoteOnlyWithMainMessage()
    {
        var q = ChatQuote.Make("default to annual billing")!;
        Assert.AreEqual("> default to annual billing\nKeep monthly as default",
                        ChatQuote.Compose([q], "  Keep monthly as default  "));
    }

    [TestMethod]
    public void ComposeStacksMultipleQuotesWithRepliesAndOverallMessage()
    {
        var q1 = ChatQuote.Make("default to annual billing", "Keep monthly as default.")!;
        var q2 = ChatQuote.Make("send on Thursday at 10:00", "Move to Tuesday morning.")!;
        var composed = ChatQuote.Compose([q1, q2], "Point 3 looks good.");
        Assert.AreEqual(
            "> default to annual billing\nKeep monthly as default.\n\n> send on Thursday at 10:00\nMove to Tuesday morning.\n\nPoint 3 looks good.",
            composed);
        var blocks = MessageBlock.Parse(composed);
        CollectionAssert.AreEqual(
            new[] { MessageBlock.Kinds.Quote, MessageBlock.Kinds.Paragraph, MessageBlock.Kinds.Quote, MessageBlock.Kinds.Paragraph, MessageBlock.Kinds.Paragraph },
            blocks.Select(b => b.Kind).ToList());
    }

    [TestMethod]
    public void OwnerTypedTextChecksInlineRepliesAndIgnoresQuotedAgentWords()
    {
        const string secret = "sk-ant-api03-1234567890abcdef1234567890abcdef";
        var fromAgent = ChatQuote.Make($"Example key {secret}", "Looks good")!;
        Assert.IsFalse(KeyInText.Contains(ChatQuote.OwnerTypedText([fromAgent], "")));

        var typedInInline = ChatQuote.Make("Paste the key", $"Use {secret}")!;
        Assert.IsTrue(KeyInText.Contains(ChatQuote.OwnerTypedText([typedInInline], "")));
    }

    [TestMethod]
    public async Task StoreComposesAndClearsStagedQuotesOnSend()
    {
        var folder = Directory.CreateTempSubdirectory("founderizer-quotes-").FullName;
        using var hub = new FakeHub();
        try
        {
            await using var store = new OwnerStore(new StoreSettings
            {
                Folder = folder,
                Keys = new MemoryKeyStore("device-key-1"),
                ClientLabel = "founderizer-windows/1",
                Client = new HubClientOptions(),
            });
            await store.ConnectAsync(hub.Address.ToString());
            store.Unlock();
            await store.RefreshAsync();

            var q1 = ChatQuote.Make("default to annual billing", "Keep monthly")!;
            var q2 = ChatQuote.Make("send on Thursday", "Move to Tuesday")!;
            store.AddQuote("agent:manager", q1);
            store.AddQuote("agent:manager", q2);
            store.UpdateQuote("agent:manager", q1.Id, "  Keep monthly as default  ");
            store.RemoveQuote("agent:manager", q2.Id);
            store.SetDraft("manager", "Ship it.");

            Assert.AreEqual(1, store.State.QuotesFor("agent:manager").Count);
            Assert.AreEqual("Keep monthly as default", store.State.QuotesFor("agent:manager")[0].Reply);

            Assert.IsNull(await store.SendMessageAsync("manager"));
            Assert.AreEqual(0, store.State.QuotesFor("agent:manager").Count);
            Assert.IsFalse(store.State.Drafts.ContainsKey("manager"));
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    /// <summary>**A task's guidance box keeps its words and its quotes until the outbox has his guidance** (the Mac's
    /// guidanceDrafts and takeWords of a steer). The bugs that this catches: the quotes cleared at his press, and the words
    /// gone with the box that emptied at the press, so a guidance that does not go (here a hub that takes no guidance now)
    /// loses both with no line; a guidance that went that leaves its words and quotes for a second Send, also one of quotes
    /// only (the readers' round 2); and words and quotes that stay for the task of that number in a new database, where
    /// they would steer another task (the Mac keys them task:&lt;db&gt;:&lt;id&gt;).</summary>
    [TestMethod]
    public async Task TheGuidanceBoxKeepsItsWordsAndQuotesUntilTheOutboxHasThem()
    {
        var folder = Directory.CreateTempSubdirectory("founderizer-guidance-").FullName;
        using var hub = new FakeHub();
        var features = hub.Snapshot["ui_features"]!.AsArray();
        features.Remove(features.First(f => f!.GetValue<string>() == "task_steering"));
        try
        {
            await using var store = new OwnerStore(new StoreSettings
            {
                Folder = folder,
                Keys = new MemoryKeyStore("device-key-1"),
                ClientLabel = "founderizer-windows/1",
                Client = new HubClientOptions(),
            });
            await store.ConnectAsync(hub.Address.ToString());
            store.Unlock();
            await store.RefreshAsync();

            var quote = ChatQuote.Make("run the example check", "Run it on Windows too")!;
            store.AddQuote("task:12", quote);
            store.SetGuidanceDraft(12, "And on Windows.");
            Assert.IsNull(await store.GuideAsync(12), "a hub that takes no guidance now: nothing goes");
            Assert.IsFalse(hub.Writes.Any(w => w.Path == "/ui/tasks/12/steer"));
            Assert.AreEqual("And on Windows.", store.State.GuidanceDrafts.GetValueOrDefault(12), "his words stay");
            Assert.AreEqual(1, store.State.QuotesFor("task:12").Count, "and so does his quote");

            features.Add((System.Text.Json.Nodes.JsonNode)"task_steering");
            await store.RefreshAsync();
            Assert.IsNull(await store.GuideAsync(12));
            Assert.AreEqual(ChatQuote.Compose([quote], "And on Windows."),
                            hub.Writes.Single(w => w.Path == "/ui/tasks/12/steer").Body.GetProperty("text").GetString());
            Assert.IsFalse(store.State.GuidanceDrafts.ContainsKey(12), "the outbox has his words: the box's draft is empty");
            Assert.AreEqual(0, store.State.QuotesFor("task:12").Count, "and its quotes went with them");

            // a guidance of a quote only, with an empty box: the quote leaves the box with it too
            store.AddQuote("task:12", quote);
            Assert.IsNull(await store.GuideAsync(12));
            Assert.AreEqual(ChatQuote.Compose([quote], ""), hub.Writes.Last(w => w.Path == "/ui/tasks/12/steer").Body.GetProperty("text").GetString());
            Assert.AreEqual(0, store.State.QuotesFor("task:12").Count, "a quote that went does not go again with the next Send");

            // words and a quote for task 12, then a new database, where task 12 is another task: they are not that task's
            store.AddQuote("task:12", quote);
            store.SetGuidanceDraft(12, "And on Windows.");
            hub.Snapshot["db"] = "gen2";
            await store.RefreshAsync();
            Assert.AreEqual((0, 0), (store.State.GuidanceDrafts.Count, store.State.QuotesFor("task:12").Count),
                            "the box of another database's task 12 is empty");
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }
}
