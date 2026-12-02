using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Vault;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>**The key card, as the PC draws it** (PC piece U5d, the Mac's <c>SecretEntryView</c> in a request's card and at
/// hand): its rows and where their values stand, Who can use it, its buttons and its wait, what came of a save, his words of
/// Needs clarification in memory, and the forms that the cards keep. Over the stand-in hub of the save's own tests.</summary>
public sealed partial class VaultSaveTests
{
    private const long Asked = 9;

    private static OwnerNeed KeyRequest(string secret) => Request(Asked, secret);

    private static (SecretForm Form, Hub Hub) Card(string secret)
    {
        var need = KeyRequest(secret);
        var hub = new Hub { Needs = [need] };
        var (form, _, _, _) = Make(SecretPreset.Of(need), hub);
        return (form, hub);
    }

    private static KeyFormLook LookOf(SecretForm form, KeyFormState? state = null, KeyFormAt place = KeyFormAt.Card,
                                      bool details = false, string words = "") =>
        KeyFormLook.Of(form, state ?? new KeyFormState(), place, details, words, a => a == "atlas" ? "Atlas" : a);

    private static List<string> Titles(KeyFormLook look) => look.Rows.Select(r => r.Title).ToList();

    /// <summary>**A request's card has one right edge, and its values start at one place** (the owner, 26 November 2026:
    /// "also on a card, alignment is very important and this does not look good at all"; the Mac's <c>4a7e69f47</c> and
    /// <c>fcd608e2c</c>): in a card the values stand after one column of the rows' titles while the widest value (the
    /// variable name's words, or a field's 200) fits beside it, and else every row under its title; at hand on Needs you a
    /// request that names all but the value is its Key field alone, and no column. Bug: the variable name at the row's end
    /// and the Key field at another place (the card of his feedback), or a long name that breaks inside itself in a narrow
    /// card because the column stayed.</summary>
    [TestMethod]
    public void A_key_cards_values_start_after_one_column_while_the_widest_value_fits()
    {
        var (form, _) = Card("""{"kind": "api_key", "env": "EXAMPLE_KEY", "site": "https://api.example.com", "give": {"atlas": "use"}}""");
        var look = LookOf(form);
        CollectionAssert.AreEqual(new[] { "Variable name", "Key" }, Titles(look));
        Assert.AreEqual((KeyRowValue.Code, "EXAMPLE_KEY"), (look.Rows[0].Value, look.Rows[0].Words), "the request's name, as words");
        Assert.AreEqual(KeyRowValue.Secret, look.Rows[1].Value);
        Assert.IsTrue(look.InCard);
        CollectionAssert.AreEqual(Titles(look), look.ColumnTitles.ToList(), "the column takes every title of the card");
        Assert.AreEqual("EXAMPLE_KEY", look.WidestWords);
        // the room of a row: its two insets, the column, 16, and the widest value or a field's 200
        Assert.IsTrue(KeyFormLook.ColumnFits(358, 110, 120));
        Assert.IsFalse(KeyFormLook.ColumnFits(357, 110, 120), "a field needs its 200");
        Assert.IsTrue(KeyFormLook.ColumnFits(458, 110, 300));
        Assert.IsFalse(KeyFormLook.ColumnFits(457, 110, 300), "a long name puts the rows under their titles");

        var step = LookOf(form, place: KeyFormAt.Step);
        Assert.IsTrue(step.FieldsAlone);
        CollectionAssert.AreEqual(new[] { "Key" }, Titles(step));
        Assert.IsFalse(step.InCard, "Needs you keeps no column");
        Assert.AreEqual(0, step.ColumnTitles.Count);
    }

    /// <summary>**Each kind of request has the Mac's rows** (<c>SecretEntryView.rowsCard</c> and its one place of the rows'
    /// conditions): a login whose site the request names asks for the user name and the password; a login with no site also
    /// for its address; a key with no site has the variable name, the key and the service address; a new value of a key of
    /// the list is its Key alone; the note shows only with Details open, or after its line; and Save a secret has the Kind,
    /// Add 2FA code and the footer. Bug: an address row on a request whose card names the site, so the key goes with an
    /// address that takes the place of the site's; or a note that shows a request's words that he did not open.</summary>
    [TestMethod]
    public void Each_kind_of_request_has_the_Macs_rows()
    {
        CollectionAssert.AreEqual(new[] { "User name", "Password" },
                                  Titles(LookOf(Card("""{"kind": "login", "site": "https://shop.example.com/login"}""").Form)));
        CollectionAssert.AreEqual(new[] { "Address", "User name", "Password" }, Titles(LookOf(Card("""{"kind": "login"}""").Form)));
        CollectionAssert.AreEqual(new[] { "Variable name", "Key", "Service address" },
                                  Titles(LookOf(Card("""{"kind": "api_key", "env": "EXAMPLE_KEY"}""").Form)));
        CollectionAssert.AreEqual(new[] { "Key" },
                                  Titles(LookOf(Card($$"""{"kind": "api_key", "env": "EXAMPLE_KEY", "replaces": "{{Held}}"}""").Form)));

        var (noted, _) = Card("""{"kind": "api_key", "env": "EXAMPLE_KEY", "site": "https://api.example.com", "note": "the shop's account"}""");
        CollectionAssert.AreEqual(new[] { "Variable name", "Key" }, Titles(LookOf(noted)), "the note hides while Details are closed");
        CollectionAssert.AreEqual(new[] { "Variable name", "Key", "Note" }, Titles(LookOf(noted, details: true)));

        var (sheet, _, _, _) = Make(new SecretPreset { Tell = "nova" });
        var add = LookOf(sheet, place: KeyFormAt.Sheet);
        CollectionAssert.AreEqual(new[] { "Kind", "Variable name", "Key", "Service address" }, Titles(add), "an API key first, as the Mac's");
        Assert.AreEqual(KeyRowValue.CodeText, add.Rows[1].Value);
        Assert.IsTrue(add.Headings);
        Assert.AreEqual(KeyCardWords.Keeps, add.Footer, "a key with no name has no title yet");
        Assert.IsFalse(add.InCard);
        sheet.SetKind(SecretKind.Login);
        var login = LookOf(sheet, place: KeyFormAt.Sheet);
        CollectionAssert.AreEqual(new[] { "Kind", "Address", "User name", "Password", "2FA code" }, Titles(login));
        Assert.AreEqual(KeyRowValue.AddSeed, login.Rows[^1].Value);
        Assert.AreEqual(KeyRowValue.Secret, LookOf(sheet, new KeyFormState { WithSeed = true }, KeyFormAt.Sheet).Rows[^1].Value);
    }

    /// <summary>**Who can use it is a line for each level that has agents** (the owner, 21 November 2026: "do not show all
    /// agents, show the agent icons ... for every group of agents with the same access level", "No, no access does not need
    /// to show at all"): Uses it, then Reads it, in the hub's order of the agents, each agent once, eight faces and "+N", a
    /// login's every grant as Uses it, and no line for the door, which is no agent. A request for one agent, and a new value
    /// of a key of the list, show none. Bug: a row for each of eleven agents (the card of his feedback), a face twice, or a
    /// line that says Reads it for a login, which is never read.</summary>
    [TestMethod]
    public void Who_can_use_it_is_a_line_for_each_level_with_its_faces()
    {
        var access = new Dictionary<string, SecretGrant> { ["atlas"] = SecretGrant.Read, ["nova"] = SecretGrant.Use, ["door"] = SecretGrant.Use };
        var lines = KeyAccessLine.Of(access, ["nova", "atlas", "nova", "juno"], login: false);
        Assert.AreEqual(2, lines.Count);
        Assert.AreEqual((SecretGrant.Use, "Uses it", "nova"), (lines[0].Level, lines[0].Word, string.Join(",", lines[0].Agents)));
        Assert.AreEqual((SecretGrant.Read, "Reads it", "atlas"), (lines[1].Level, lines[1].Word, string.Join(",", lines[1].Agents)));
        var login = KeyAccessLine.Of(access, ["nova", "atlas"], login: true);
        Assert.AreEqual("Uses it: nova,atlas", string.Join(";", login.Select(l => l.Word + ": " + string.Join(",", l.Agents))));
        var many = Enumerable.Range(1, 10).Select(n => "agent" + n).ToList();
        var full = KeyAccessLine.Of(many.ToDictionary(a => a, _ => SecretGrant.Use), many, login: false).Single();
        Assert.AreEqual((8, 2, "+2"), (full.Shown.Count, full.Rest.Count, KeyCardWords.More(full.Rest.Count)));

        Assert.IsFalse(LookOf(Card("""{"kind": "api_key", "env": "EXAMPLE_KEY", "give": {"atlas": "use"}}""").Form).ShowsAccess,
                       "a request for one agent gives it what it asked for, with no list");
        var two = LookOf(Card("""{"kind": "api_key", "env": "EXAMPLE_KEY", "give": {"atlas": "use", "nova": "read"}}""").Form);
        Assert.IsTrue(two.ShowsAccess);
        Assert.AreEqual("Uses it: atlas; Reads it: nova", string.Join("; ", two.AccessLines.Select(l => l.Word + ": " + string.Join(",", l.Agents))));
        Assert.IsFalse(LookOf(Card($$"""{"kind": "api_key", "env": "EXAMPLE_KEY", "replaces": "{{Held}}", "give": {"atlas": "use", "nova": "use"} }""").Form).ShowsAccess,
                       "a new value: the same agents keep the key");
    }

    /// <summary>**The buttons are the Mac's, and Save waits for the vault's key and a key** (<c>SecretEntryView.actions</c>):
    /// Needs clarification at the leading edge with its hover words, Decline and Save; Save only once the form read the key
    /// that this PC pinned and he typed a key; Needs clarification's field in its place, whose Send goes only with words; a
    /// vault that does not answer has its row with Try again and no Save; Replace for a new value, "Save and tell" with
    /// Cancel for Save a secret; and the wait's words of each step. Bug: a Save that goes before the form knows where to seal,
    /// so a key is sealed to nothing or to a key the hub named; or a Send of empty words that closes his request.</summary>
    [TestMethod]
    public async Task The_buttons_are_the_Macs_and_Save_waits_for_the_vaults_key_and_a_key()
    {
        var (form, hub) = Card("""{"kind": "api_key", "env": "EXAMPLE_KEY", "site": "https://api.example.com", "give": {"atlas": "use", "nova": "use"}}""");
        string Buttons(KeyFormLook l) => string.Join(",", l.Buttons.Select(b => $"{b.Words}{(b.Enabled ? "" : "(off)")}"));
        var before = LookOf(form);
        Assert.AreEqual("Needs clarification,Decline,Save(off)", Buttons(before));
        Assert.AreEqual("Write to Atlas about this request", before.Buttons[0].Hover, "the asker by the app's name");
        Assert.AreEqual(KeyCardWords.ReadingVault, before.Wait);
        form.Edit(l => l.Password = Key);
        Assert.AreEqual("Needs clarification,Decline,Save(off)", Buttons(LookOf(form)), "a key, and the vault's key not read yet");
        form.Edit(l => l.Password = "");
        await form.StartAsync();
        Assert.AreEqual("Needs clarification,Decline,Save(off)", Buttons(LookOf(form)), "the vault's key, and no key typed yet");
        Assert.IsNull(LookOf(form).Wait);
        form.Edit(l => l.Password = Key);
        Assert.AreEqual("Needs clarification,Decline,Save", Buttons(LookOf(form)));
        Assert.IsTrue(LookOf(form).Buttons.Single(b => b.Is == KeyButton.Save).Primary);

        var clarifying = new KeyFormState { Clarifying = true };
        var open = LookOf(form, clarifying);
        Assert.AreEqual(("Decline,Save", true, false), (Buttons(open), open.ClarifyBox, open.CanClarify));
        Assert.AreEqual("Message to Atlas", open.ClarifyPlaceholder);
        Assert.IsTrue(LookOf(form, clarifying, words: "  which report?  ").CanClarify);
        Assert.IsFalse(LookOf(form, clarifying, words: new string('a', SecretRequest.ClarifyMost + 1)).CanClarify);

        string? waited = null;
        hub.Before = route => { if (route == "POST ui/vault/intake") waited = LookOf(form).Wait; };
        await form.SaveAsync();
        Assert.AreEqual(KeyCardWords.Saving, waited, "the wait of a save");
        var (asking, askHub) = Card("""{"kind": "api_key", "env": "EXAMPLE_KEY"}""");
        askHub.Before = route => { if (route == $"POST ui/needs/{Asked}/secret") waited = LookOf(asking, new KeyFormState { SendingWords = true }).Wait; };
        Assert.IsTrue(await asking.ClarifyAsync("which report?"));
        Assert.AreEqual(KeyCardWords.Sending, waited, "the wait of his words");

        var (blind, _, _, pins) = Make(SecretPreset.Of(KeyRequest("""{"kind": "api_key", "env": "EXAMPLE_KEY"}""")), new Hub { Needs = [KeyRequest("""{"kind": "api_key", "env": "EXAMPLE_KEY"}""")] });
        pins.Kept = null;
        await blind.StartAsync();
        var none = LookOf(blind);
        Assert.AreEqual((SecretFormPhase.NoVault, true, "Needs clarification,Decline", (string?)null), (none.Phase, none.NoVaultRetry, Buttons(none), none.Wait));

        var (replace, _) = Card($$"""{"kind": "api_key", "env": "EXAMPLE_KEY", "replaces": "{{Held}}"}""");
        Assert.AreEqual(KeyCardWords.Replace, LookOf(replace).Buttons.Last().Words);
        var (sheet, _, _, _) = Make(new SecretPreset { Tell = "atlas" });
        Assert.AreEqual("Cancel,Save and tell Atlas(off)", Buttons(LookOf(sheet, place: KeyFormAt.Sheet)));
    }

    /// <summary>**What came of a save is the Mac's rows, and the card's look follows them** (<c>SecretEntryView.saved</c>,
    /// <c>KeySaveLook</c>): every step done is the check, with Done; a step that failed is its row with its words, the card
    /// whole again, Try again and Done. Bug: a check over a grant that did not happen, so he believes that the agent has the
    /// key; or a failed step under the folded card, where he never reads it.</summary>
    [TestMethod]
    public async Task What_came_of_a_save_is_the_Macs_rows()
    {
        foreach (var refused in new[] { false, true })
        {
            var (form, hub) = Card("""{"kind": "api_key", "env": "EXAMPLE_KEY", "site": "https://api.example.com", "give": {"atlas": "use"}}""");
            if (refused) hub.Refuse["POST ui/secrets/grant"] = _ => HubException.Refusal(503, null, "the agent's server does not answer now");
            await form.StartAsync();
            form.Edit(l => l.Password = Key);
            await form.SaveAsync();
            var look = LookOf(form);
            Assert.AreEqual(SecretFormPhase.Saved, look.Phase);
            var rows = look.Saved.Select(r => (r.Words, r.Done)).ToList();
            Assert.AreEqual(("“EXAMPLE_KEY” is in the vault", true), rows[0]);
            Assert.AreEqual(form.Progress!.Login, look.Saved[0].Detail, "the reference, never a value");
            Assert.AreEqual(refused ? ("Atlas does not have it yet", false) : ("Atlas can use it", true), rows[1]);
            Assert.AreEqual(("The request has its answer", true), rows[2]);
            Assert.AreEqual(refused ? KeySaveLook.Failed : KeySaveLook.Saved, look.CardLook);
            Assert.AreEqual(refused ? "Try again,Done" : "Done", string.Join(",", look.Buttons.Select(b => b.Words)));
            if (refused) StringAssert.StartsWith(look.Saved[1].Warning, VaultWords.NotGiven);
        }
    }

    /// <summary>**His words of Needs clarification stay in memory for their request, but never a key** (the Mac's
    /// <c>clarifyDrafts</c>): kept by the hub, its generation and the request; words that look like a key, or that hold the
    /// form's own value, and blank words are not kept; the words of a request that is no longer open go; a typed character
    /// over the hub's most does not go in, and a paste over it is cut. Bug: a key that he pasted there by mistake stays in the
    /// app's memory and comes back on the next card; or his long words gone when the card scrolled away.</summary>
    [TestMethod]
    public void His_words_of_Needs_clarification_stay_in_memory_but_never_a_key()
    {
        var hub = new Uri("http://100.64.0.1:8765/");
        var drafts = new KeyClarifyDrafts();
        drafts.Keep(hub, "db-1", Asked, "Which report?", holdsKey: false);
        Assert.AreEqual("Which report?", drafts.Of(hub, "db-1", Asked));
        Assert.AreEqual("", drafts.Of(hub, "db-2", Asked), "another generation has its own");
        drafts.Keep(hub, "db-1", Asked, "the key is " + Key, holdsKey: true);
        Assert.AreEqual("", drafts.Of(hub, "db-1", Asked), "words with a key are not kept, and the words before them go too");
        drafts.Keep(hub, "db-1", Asked, "Which report?", holdsKey: false);
        drafts.Keep(hub, "db-1", Asked, "   ", holdsKey: false);
        Assert.AreEqual("", drafts.Of(hub, "db-1", Asked));
        drafts.Keep(hub, "db-1", Asked, "Which report?", holdsKey: false);
        drafts.Keep(hub, "db-2", Asked, "Kept elsewhere", holdsKey: false);
        drafts.KeepOnly(hub, "db-1", [Asked + 1]);
        Assert.AreEqual(("", "Kept elsewhere"), (drafts.Of(hub, "db-1", Asked), drafts.Of(hub, "db-2", Asked)));

        var most = new string('a', SecretRequest.ClarifyMost);
        Assert.AreEqual(most, KeyClarifyDrafts.Limited(most, most + "b"), "a typed character over the most");
        Assert.AreEqual(most, KeyClarifyDrafts.Limited("", most + "bcd"), "a paste over the most is cut");
        Assert.AreEqual("ab", KeyClarifyDrafts.Limited("a", "ab"));
    }

    /// <summary>**A key card's form stays with its request, and goes with it** (the Mac's <c>SecretValueKept</c>): one form for
    /// each request of a hub and its generation, kept while the window draws the chat's cards again; a reading in which the
    /// request is no longer open ends it and empties its fields, but not while a save holds the card (its ring, its failed
    /// step, its check that still draws); another generation ends every form. Bug: his typed key, his save's ring or its
    /// line gone when the chat scrolled; or a key left in memory under a card that went.</summary>
    [TestMethod]
    public void A_key_cards_form_stays_with_its_request_and_goes_with_it()
    {
        var address = new Uri("http://100.64.0.1:8765/");
        var shelf = new KeyFormShelf();
        var made = 0;
        SecretForm New() { made++; return Card("""{"kind": "api_key", "env": "EXAMPLE_KEY"}""").Form; }
        var hold = shelf.Of(address, "db-1", Asked, New)!;
        Assert.AreSame(hold, shelf.Of(address, "db-1", Asked, New));
        Assert.AreEqual(1, made);
        Assert.IsNull(shelf.Of(address, "db-1", Asked + 1, () => null), "a request that gives no form");
        hold.Form.Edit(l => l.Password = Key);
        shelf.Keep(address, "db-1", [Asked]);
        Assert.AreSame(hold, shelf.Holds[Asked], "still open");

        hold.Card.Take(KeySaveLook.Saved);
        shelf.Keep(address, "db-1", []);
        Assert.IsTrue(shelf.Holds.ContainsKey(Asked), "the check still draws");
        hold.Card.Settle();
        shelf.Keep(address, "db-1", []);
        Assert.IsFalse(shelf.Holds.ContainsKey(Asked));
        Assert.AreEqual("", hold.Form.Login.Password, "its fields are empty");

        var other = shelf.Of(address, "db-1", Asked, New)!;
        other.Form.Edit(l => l.Password = Key);
        Assert.AreNotSame(other, shelf.Of(address, "db-2", Asked, New), "another generation: a new form");
        Assert.AreEqual("", other.Form.Login.Password);
    }

    /// <summary>**Each sentence of the key card and of the hold of a key is a sentence of the Mac's catalog today**, with
    /// <c>%@</c> for a slot. Bug: a Mac lane that changes a line of the key card, and the PC that keeps the old words, unseen;
    /// or a sentence of the PC's own that has no yes of the owner.</summary>
    [TestMethod]
    public void Each_sentence_of_the_key_card_is_in_the_Macs_catalog()
    {
        using var document = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "catalog", "Localizable.xcstrings")));
        var keys = document.RootElement.GetProperty("strings").EnumerateObject().Select(p => Regex.Replace(p.Name, "%lld|%@", "%@"))
                           .ToHashSet(StringComparer.Ordinal);
        var texts = typeof(KeyCardWords).GetFields().Where(f => f is { IsLiteral: true, FieldType.Name: "String" })
                                        .Select(f => (string)f.GetRawConstantValue()!).ToList();
        foreach (var method in typeof(KeyCardWords).GetMethods().Where(m => m is { IsStatic: true, Name: not "More" } && m.ReturnType == typeof(string)))
            texts.Add((string)method.Invoke(null, method.GetParameters().Select(_ => (object)"%@").ToArray())!);
        var paste = new KeyHoldModel { Paste = true, Saves = true };
        var words = new KeyHoldModel { Saves = true };
        texts.AddRange([paste.Words, paste.KeepWords, paste.SaveWords!, words.Words, words.KeepWords, KeyHoldModel.LineOf("%@", true)]);
        Assert.IsTrue(texts.Count >= 70, "the test reads the texts: " + texts.Count);
        var missing = texts.Where(t => !keys.Contains(t)).ToList();
        Assert.AreEqual(0, missing.Count, "not in the Mac's catalog:\n" + string.Join("\n", missing));
    }

    /// <summary>**A key card's view stands in the window after two Unloaded and one Loaded** (the readers of PC piece U5d,
    /// round 2): its count never goes below zero, because WinUI can raise an Unloaded twice, or before its Loaded, in the
    /// chat's virtualized list. The bug that this catches: a count at -1, then 0 after the next Loaded, so that each draw
    /// lets the boxes go, his keys reach no form, the next draw empties the box, and Save stays dim.</summary>
    [TestMethod]
    public void A_key_cards_view_stands_in_the_window_after_two_Unloaded_and_one_Loaded()
    {
        var presence = new KeyViewPresence();
        presence.Loaded();
        Assert.IsTrue(presence.Unloaded(), "it left the window");
        Assert.IsTrue(presence.Unloaded(), "a second Unloaded: still off it");
        presence.Loaded();
        Assert.IsTrue(presence.OnScreen, "one Loaded puts it back");
        presence.Loaded();
        Assert.IsFalse(presence.Unloaded(), "a new place's Loaded before the old place's Unloaded: still on it");
        Assert.IsTrue(presence.OnScreen);
    }

    /// <summary>**A form that goes away is empty, and says so** (the readers of PC piece U5d, MUST 2): Close empties the key
    /// and raises Changed, so a view that still draws the form empties its boxes too. The bug that this catches: a request
    /// answered elsewhere, whose shelf closes its form, leaves the typed key in the box of a view that never draws
    /// again.</summary>
    [TestMethod]
    public void A_form_that_goes_away_is_empty_and_says_so()
    {
        var (form, _, _, _) = Make();
        form.Edit(login => login.Password = Key);
        var changes = 0;
        form.Changed += () => changes++;
        form.Close();
        Assert.AreEqual(("", 1), (form.Login.Password, changes));
    }
}
