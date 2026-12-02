using System;
using System.IO;
using System.Linq;
using System.Text.Json.Nodes;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using static Founderizer.Core.Tests.SampleFleet;

namespace Founderizer.Core.Tests;

/// <summary>**The store's parts of the key card** (PC piece U5d): a key request takes no answer by its route, the secure
/// form's message to a chat goes through the outbox, and the hold of a key offers "Save it as a secret" and holds a paste
/// where the hub keeps secrets. Every key here is made up, from two parts, as in KeyHoldTests.</summary>
[TestClass]
public sealed class KeyCardStoreTests
{
    private const string Key = "sk-proj-" + "EXAMPLEexampleEXAMPLE0123456789ab";

    private string folder = "";
    private FakeHub hub = null!;

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-keycard-").FullName;
        hub = new FakeHub();
    }

    [TestCleanup]
    public async Task Remove()
    {
        hub.Dispose();
        for (var i = 0; i < 10; i++)
        {
            try { Directory.Delete(folder, recursive: true); break; }
            catch (IOException) { await Task.Delay(100); }
        }
    }

    private async Task<OwnerStore> Store(HubClientOptions? options = null)
    {
        var store = new OwnerStore(new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1",
            Client = options ?? new HubClientOptions(),
        });
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        return store;
    }

    private void KeysKept()
    {
        foreach (var feature in new[] { "secrets", "secret_grants" }) hub.Snapshot["ui_features"]!.AsArray().Add((JsonNode)feature);
    }

    /// <summary>**A key request takes no answer by its route** (owner feature <c>secret_requests</c>; the hub's
    /// SECRET_NO_WORDS, 409): no typed answer, no press, no quick reply and no ticks of it reach the hub, on every route of
    /// the store, nothing of it waits 5 seconds on its card, and nothing waits refused in the outbox. Its secure form answers it. Bug: his words for a key request go
    /// to the hub (a key typed there would be in the asking agent's conversation before anything masks it), and the refusal
    /// then stands as a refused write that blocks the next one.</summary>
    [TestMethod]
    public async Task A_key_request_takes_no_answer_by_its_route()
    {
        var key = Need(4, "The API key of the example shop", "For the price import.", "manager", Now - 500, "Done");
        key["kind"] = "secret";
        key["secret"] = new JsonObject { ["kind"] = "api_key", ["env"] = "SHOP_KEY" };
        hub.Snapshot["needs"]!.AsArray().Add(key);
        await using var store = await Store();
        store.SetAnswerDraft(4, "the key is " + Key);
        store.KeepKey(KeyHold.Answer(4));
        Assert.IsNull(await store.AnswerAsync(4));
        Assert.IsNull(await store.TickAsync(4, [0]));
        store.Press(4, 0);
        Assert.IsNull(store.Hold(4, CardAnswer.Reply("Not now")), "nothing waits");
        Assert.IsNull(store.Hold(4, CardAnswer.Typed));
        Assert.IsNull(store.Hold(4, CardAnswer.Option(0)));
        Assert.IsNull(store.State.HeldOn(4));
        Assert.AreEqual("the key is " + Key, store.State.AnswerDrafts[4], "his box keeps what he wrote: no reply took its place");
        store.Reply(4, "Not now");
        await Task.Delay(400);
        Assert.AreEqual(0, hub.Writes.Count(w => w.Path.StartsWith("/ui/needs/4", StringComparison.Ordinal)), "nothing of it reached the hub");
        Assert.IsNull(store.State.Pending, "and nothing waits in the outbox");
        Assert.IsNull(await store.AnswerAsync(2, "Send it on Monday"));
        Assert.AreEqual(1, hub.Writes.Count(w => w.Path == "/ui/needs/2"), "another request's answer goes as before");
    }

    /// <summary>**The secure form's message to its chat goes through the outbox** (the Mac's <c>FleetStore.say</c>): the words
    /// go as a message of the owner's to that agent, with no file of the chat's box and with the chat's draft as he left it;
    /// true once the hub took it; false for an agent with no chat, and for a message that the hub refused. Bug: the form says
    /// "Nova has its name and who holds it" for a message that the hub refused, or it sends his draft in place of its
    /// line.</summary>
    [TestMethod]
    public async Task The_forms_message_goes_through_the_outbox_and_only_its_receipt_tells()
    {
        await using var store = await Store();
        store.SetDraft("wren", "my own words");
        Assert.IsTrue(await store.SayAsync("wren", "I saved the API key SHOP_KEY in the vault, as bws://0000."));
        var sent = hub.Writes.Single(w => w.Path == "/ui/messages").Body;
        Assert.AreEqual(("I saved the API key SHOP_KEY in the vault, as bws://0000.", "wren"),
                        (sent.GetProperty("text").GetString(), sent.GetProperty("recipient").GetString()));
        Assert.AreEqual("my own words", store.State.Drafts["wren"], "his draft stays");
        Assert.IsFalse(await store.SayAsync("nobody", "words"), "no chat");
        hub.Refuse = (409, """{"error": "the hub refused it"}""");
        Assert.IsFalse(await store.SayAsync("wren", "I saved the login."), "refused");
    }

    /// <summary>**A line that waits in the outbox is told once** (the readers of PC piece U5d, NIT 9): with no answer from the
    /// hub, the line waits in the outbox with its request number, the outbox sends it again by itself, and the form takes it
    /// as told, so no Try again sends it a second time. Bug: the form's line "I saved ... as bws://..." in the agent's chat
    /// twice, once from the outbox and once from Try again.</summary>
    [TestMethod]
    public async Task A_line_that_waits_in_the_outbox_is_told_once()
    {
        await using var store = await Store(new HubClientOptions { RequestTimeout = TimeSpan.FromMilliseconds(300) });
        hub.Silent = true;
        const string line = "I saved the login SHOP_LOGIN in the vault, as bws://0001.";
        Assert.IsTrue(await store.SayAsync("wren", line), "it waits in the outbox, which sends it by itself");
        Assert.AreEqual((line, null as string), (store.State.Pending!.Text, store.State.Pending.Refusal));
        hub.Silent = false;
        await store.RefreshAsync();
        await store.RetryAsync();
        Assert.IsNull(store.State.Pending);
        var numbers = hub.Writes.Where(w => w.Path == "/ui/messages").Select(w => w.Body.GetProperty("request_id").GetString()).Distinct().ToList();
        Assert.AreEqual(1, numbers.Count, "one line, under one request number");
    }

    /// <summary>**"Save it as a secret" and the guard of a paste come where the hub keeps secrets** (the Mac's
    /// <c>KeyHoldBanner</c> and <c>KeyPasteGuard</c>): there the hold of a key has the second button and the whole line of
    /// the Mac, a held paste says the Mac's words with "Paste it anyway", and the key is cut out of his words with the rest
    /// left in his box; on a hub without the form the hold keeps its one button and holds no paste. Bug: a button that opens
    /// a form that the hub does not take, or a key left in his words after he saved it.</summary>
    [TestMethod]
    public async Task Save_it_as_a_secret_and_the_guard_of_a_paste_come_where_the_hub_keeps_secrets()
    {
        await using (var plain = await Store())
        {
            Assert.IsNull(KeyHold.Pasted(plain.State, "wren"));
            plain.SetDraft("wren", "the key is " + Key);
            var held = Screens.Chat(plain.State, "wren", Clock, Utc).Composer.KeyHold!;
            Assert.AreEqual((false, (string?)null), (held.Saves, held.SaveWords));
        }
        KeysKept();
        await using var store = await Store();
        var label = store.State.Names.Label("wren");
        var paste = KeyHold.Pasted(store.State, "wren")!;
        Assert.AreEqual(("That looks like a key, so it was not pasted.", "Paste it anyway", "Save it as a secret"),
                        (paste.Words, paste.KeepWords, paste.SaveWords));
        Assert.AreEqual($"In a message, {label} and its transcripts would have it. Saved as a secret, it goes straight into the vault, and {label} gets only its name.",
                        paste.Line);
        store.SetDraft("wren", "the key is " + Key);
        var words = Screens.Chat(store.State, "wren", Clock, Utc).Composer.KeyHold!;
        Assert.AreEqual(("Keep it", "Save it as a secret", paste.Line), (words.KeepWords, words.SaveWords, words.Line));

        Assert.AreEqual(("use it now", Key), KeyCut.Split("use " + Key + " it now"), "two spaces made one");
        Assert.IsNull(KeyCut.Split("no key here"));
        Assert.AreEqual(Key, KeyCut.Of("  " + Key + "\n"));
        Assert.IsNull(KeyCut.Of(Key + new string(' ', 100_000)), "over the Mac's 100,000 characters");
        Assert.IsFalse(KeyCut.Holds(null));
    }

    /// <summary>**The folded card of a saved key is its title and the check** (the Mac's <c>answeredWithKey</c> and
    /// <c>keyHead</c>): a key request that a saved key answered says so to the card; one that he answered in his own words
    /// (Needs clarification) and an open one do not, so their cards keep his words. Bug: a check over his words, which said
    /// that he saved nothing; or a folded key card that says "Answered" and the hub's reference, a code that he never reads.</summary>
    [TestMethod]
    public void The_folded_card_of_a_saved_key_is_its_title_and_the_check()
    {
        var snapshot = Snapshot();
        JsonObject Key(long id, JsonObject secret, bool answered)
        {
            var need = Need(id, "The API key of the example shop", "For the price import.", "manager", Now - 500);
            need["kind"] = "secret";
            need["secret"] = secret;
            if (answered)
            {
                need["answer"] = "x";
                need["answered"] = Now - 10;
                snapshot["answered_needs"]!.AsArray().Add(need);
            }
            else snapshot["needs"]!.AsArray().Add(need);
            return need;
        }
        Key(5, new JsonObject { ["kind"] = "api_key", ["env"] = "SHOP_KEY", ["saved"] = "bws://0f8fad5b-d9cb-469f-a165-70867728950e" }, true);
        Key(6, new JsonObject { ["kind"] = "api_key", ["env"] = "SHOP_KEY", ["clarified"] = Now - 20 }, true);
        Key(7, new JsonObject { ["kind"] = "api_key", ["env"] = "SHOP_KEY" }, false);
        var s = State(Decode(snapshot), Clock);
        bool Saved(long id) =>
            Screens.Card(s, s.Fleet!.Needs.Concat(s.Fleet.AnsweredNeeds ?? []).Single(n => n.Id == id), [], Clock, Utc).SavedKey;
        Assert.AreEqual((true, false, false), (Saved(5), Saved(6), Saved(7)));
    }
}
