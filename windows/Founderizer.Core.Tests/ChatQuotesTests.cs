using System;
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
}
