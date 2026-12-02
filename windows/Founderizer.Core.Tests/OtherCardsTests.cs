using System;
using System.IO;
using System.Linq;
using System.Text.Json.Nodes;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using static Founderizer.Core.Tests.SampleFleet;

namespace Founderizer.Core.Tests;

/// <summary>**The other cards on the PC** (windows-app-plan-v2.md, piece U5, its part U5b): a Give card and a team card
/// have their whole answer here, a key card shows its words and no action until its form (U5d), the agent's recommended
/// answer wears its badge on every card, and no card of the PC shows a control that does nothing. Example names only.</summary>
[TestClass]
public sealed class OtherCardsTests
{
    private string folder = "";
    private FakeHub hub = null!;

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-cards-").FullName;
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

    private async Task<OwnerStore> Store(ManualClock clock)
    {
        var store = new OwnerStore(new StoreSettings
        {
            Folder = folder, Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1", Clock = clock,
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

    private System.Text.Json.JsonElement[] Answers(long need) =>
        hub.Writes.Where(w => w.Path == $"/ui/needs/{need}").Select(w => w.Body).ToArray();

    /// <summary>A state of the sample with <paramref name="needs"/> as its open requests, on a hub that names
    /// <paramref name="features"/> too.</summary>
    private static StoreState With(JsonObject[] needs, params string[] features)
    {
        var snapshot = Snapshot();
        // copies: one request can stand in two states of a test, and a JSON node has one parent
        snapshot["needs"] = new JsonArray(needs.Select(n => (JsonNode?)n.DeepClone()).ToArray());
        foreach (var feature in features) snapshot["ui_features"]!.AsArray().Add((JsonNode?)feature);
        return State(Decode(snapshot), Clock);
    }

    private static OwnerNeed Item(StoreState s, long id) => s.Fleet!.Needs.Single(n => n.Id == id);
    private static RequestCard Card(StoreState s, long id) => Screens.Card(s, Item(s, id), [], Clock, Utc);
    private static RequestStep Step(StoreState s, long id) => Screens.Step(s, Item(s, id), [], Clock, Utc);

    private static JsonObject Give(long id)
    {
        var need = Need(id, "Give Developer write on example-org/shop?", "It fixes the checkout error there.", "manager",
                        Now - 300, "Give Developer write", "No");
        need["todo"] = "Press Give, and the hub gives Developer write on example-org/shop.";
        need["give"] = new JsonObject { ["agent"] = "theo", ["level"] = "write", ["repos"] = new JsonArray("example-org/shop") };
        return need;
    }

    private static JsonObject Team(long id)
    {
        var need = Need(id, "Add a designer to the team?", "Marketing needs pictures each week.", "manager", Now - 200,
                        "Yes: add Nova, Designer, on worker-1", "No");
        need["team"] = true;
        need["details"] = "**Access this change gives**\n\n- None.\n\n**Designer**\n\n*Expertise*\n\nBefore:\n\n> (none)\n\nAfter:\n\n> Pictures for the shop.";
        return need;
    }

    private static JsonObject Key(long id)
    {
        var need = Need(id, "The API key of the example shop", "For the price import.", "manager", Now - 100);
        need["kind"] = "secret";
        need["options"] = new JsonArray();
        need["secret"] = new JsonObject { ["kind"] = "api_key", ["env"] = "EXAMPLE_SHOP_KEY" };
        return need;
    }

    private static JsonObject Door(long id)
    {
        var need = Need(id, "Run one root script on worker-1?", "It turns on the firewall.", "manager", Now - 50,
                        "Run it once", "Full access on worker-1", "No");
        need["door_call"] = new string('a', 64);
        need["door_host"] = "worker-1";
        need["details"] = "```\nufw enable\n```";
        return need;
    }

    /// <summary>Bugs that this catches (the lane "Give on a card", the Mac's NeedOptionButtonStyle.gives and its card's
    /// todo): Give is drawn as one more plain row, so the card's one main action does not stand out; the hub's sentence
    /// about the press stands on the card, in front or behind Details, as if it were a step of his; and the PC drops or
    /// refuses Give's press, so the card has no whole answer here. So: in a chat and on Needs you the first option is
    /// Give's white row and the card has no task of words; his press waits its 5 seconds and reaches the hub as choice 0,
    /// the hub's own route of the grant.</summary>
    [TestMethod]
    public async Task AGiveCardHasItsWholeAnswerHere()
    {
        var s = With([Give(5)]);
        foreach (var (options, body, where) in new[] { (Card(s, 5).Options, Card(s, 5).Body, "chat"), (Step(s, 5).Options, Step(s, 5).Body, "Needs you") })
        {
            Assert.IsTrue(options.Gives, $"{where}: Give's white row");
            Assert.AreEqual((OptionsKind.Press, 0), (options.Kind, options.Absent.Count), where);
            Assert.IsNull(body.Task, $"{where}: no task in front");
            Assert.IsNull(body.TodoBehind, $"{where}: and none behind Details");
        }
        Assert.IsNull(Card(s, 5).Todo, "the chat's card has no task of words");
        Assert.IsFalse(Item(s, 5).TaskInFront, "an item that carries its grant has none in front (the Mac's taskInFront)");

        hub.Snapshot["needs"] = new JsonArray(Give(5));
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.Hold(5, CardAnswer.Option(0), Page.Chat("manager"));
        Assert.IsTrue(Card(store.State, 5).Holds, "folded with Undo, as every answer");
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Answers(5).Length == 1, "Give reaches the hub after its 5 seconds");
        Assert.AreEqual(0, Answers(5).Single().GetProperty("choice").GetInt32(), "as the first option's press, which the hub reads as Give");
    }

    /// <summary>Bugs that this catches: a team card's yes is taken for an option that only a computer presses and is left
    /// off the PC, as the phone leaves it (FleetCore's onlyOnAComputer .teamYes: the hub takes a PC's press, from a client
    /// that shows the Details); or its Details, the hub's own words of the change, do not open. So: the yes and No are
    /// rows to press in a chat and on Needs you, "Details" opens the hub's words whole, and his press of the yes reaches
    /// the hub as its choice.</summary>
    [TestMethod]
    public async Task ATeamCardsYesIsPressedHere()
    {
        var s = With([Team(6)]);
        foreach (var (options, body, where) in new[] { (Card(s, 6).Options, Card(s, 6).Body, "chat"), (Step(s, 6).Options, Step(s, 6).Body, "Needs you") })
        {
            Assert.AreEqual((OptionsKind.Press, 0, false), (options.Kind, options.Absent.Count, options.Gives), where);
            Assert.AreEqual(OptionClickKind.Press, options.Click(0, onPicture: false).Kind, $"{where}: the yes is pressed here");
            Assert.AreEqual("Details", body.MoreClosed, where);
            Assert.AreEqual(Item(s, 6).Details, body.Details, $"{where}: the hub's words of the change, whole");
        }

        hub.Snapshot["needs"] = new JsonArray(Team(6));
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.Hold(6, CardAnswer.Option(0), Page.Needs);
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Answers(6).Length == 1, "the yes reaches the hub");
        Assert.AreEqual(0, Answers(6).Single().GetProperty("choice").GetInt32());
    }

    /// <summary>Bugs that this catches: a key card draws the three quick replies and the answer box, and the hub refuses
    /// every answer to a key request (409, SECRET_NO_WORDS), so each press and each Send does nothing; or the key card
    /// takes its words and its Details away with them. So (U5's rule: its words and no action but its own form): in a chat
    /// and on Needs you its dispatch is the key's form, whose place holds the key card (piece U5d), and its words stand;
    /// every other card's dispatch is its options and box.</summary>
    [TestMethod]
    public void AKeyCardShowsItsWordsAndNoAction()
    {
        var s = With([Key(7), Give(5)]);
        Assert.AreEqual((RequestAnswers.KeyForm, RequestAnswers.KeyForm), (Card(s, 7).Answers, Step(s, 7).Answers));
        Assert.AreEqual((RequestAnswers.Options, RequestAnswers.Options), (Card(s, 5).Answers, Step(s, 5).Answers));
        Assert.AreEqual(("The API key of the example shop", "For the price import."), (Card(s, 7).Title, Card(s, 7).Body.Why), "its words stand");
        Assert.IsNull(Card(s, 7).Clarify, "and no link that the hub does not take (its own Needs clarification is the form's)");
        Assert.IsNull(NeedRecommended.Of(With([Key(7)], NeedRecommended.Feature), Item(s, 7), [], OptionsModel.QuickReplies),
                      "no badge on a key card");

        var root = Path.Combine(AppContext.BaseDirectory, "sources", "windows", "Pages");
        var requests = File.ReadAllText(Path.Combine(root, "Requests.cs")).Replace("\r\n", "\n");
        Assert.Contains("bool options = !folded && next.Answers == RequestAnswers.Options;", requests, "the chat's card");
        Assert.Contains("bool options = !next.Ended && next.Answers == RequestAnswers.Options;", requests, "the request at hand");
        Assert.Contains("keyForm = new KeyFormPlace(answers, KeyFormAt.Card);", requests, "the chat's card holds the key card (U5d)");
        Assert.Contains("keyForm = new KeyFormPlace(answers, KeyFormAt.Step)", requests, "and so does the request at hand");
    }

    /// <summary>Bugs that this catches (U5's rule, and App shell's word of 29 November 2026: "a grey control is a control
    /// that does nothing"): the door card's yes and Full access stand as rows, and this PC, which has no owner's
    /// signature yet (U5e), sends them unsigned and the hub refuses each; the first option of a GitHub App's or an Add
    /// device card stands grey and off; Give of a key that stays the owner's (its grant's first resource `secret:`, which
    /// only the owner key on the Mac signs) draws the white Give row and sends choice 0, which the hub refuses (409
    /// NEED_GIVE_KEY_UNSIGNED); a route of the store still sends one of them; the Recommended badge stands on an option
    /// that the card does not draw. So: those options show their words and no control, a click on one does nothing, the
    /// store holds and sends none of them, the card's other options still go, and a recommendation of one of them shows
    /// no badge. (The area's decision of 30 November 2026: the words stand in the option's place, as plain words.)</summary>
    [TestMethod]
    public async Task NoCardShowsAControlThatDoesNothing()
    {
        var github = Need(9, "Make the example App?", "The repository needs it.", "manager", Now - 40, "Make the App", "Not now");
        github["github_app"] = "example-org";
        var device = Need(10, "Add your phone?", "It answers when you are away.", "manager", Now - 30, "Show the picture", "Not now");
        device["add_device"] = 1;
        var door = Door(8);
        door["recommended"] = "Run it once";
        var s = With([door, github, device], NeedRecommended.Feature);
        foreach (var options in new[] { Card(s, 8).Options, Step(s, 8).Options })
        {
            CollectionAssert.AreEqual(new[] { 0, 1 }, options.Absent.ToArray(), "the door's yes and Full access are not drawn");
            Assert.AreEqual((OptionClickKind.Nothing, OptionClickKind.Nothing, OptionClickKind.Press),
                            (options.Click(0, false).Kind, options.Click(1, false).Kind, options.Click(2, false).Kind));
            Assert.IsNull(options.Recommended, "no badge on an option that the card does not draw");
        }
        foreach (var id in new long[] { 9, 10 })
            CollectionAssert.AreEqual(new[] { 0 }, Card(s, id).Options.Absent.ToArray(), $"card {id}: its first option is not drawn");
        var key = Need(11, "Give Theo the example key?", "The deploy needs it.", "theo", Now - 20, "Give", "Not now");
        key["give"] = new JsonObject { ["agent"] = "theo", ["resources"] = new JsonArray("secret:bws://00000000-0000-0000-0000-000000000000") };
        var repo = Need(12, "Give Theo the shop?", "The fix needs it.", "theo", Now - 10, "Give", "Not now");
        repo["give"] = new JsonObject { ["agent"] = "theo", ["level"] = "write", ["repos"] = new JsonArray("example-org/shop") };
        var inbox = Need(13, "Give Theo the example inbox?", "The replies need it.", "theo", Now - 5, "Give", "Not now");
        inbox["give"] = new JsonObject { ["agent"] = "theo", ["resources"] = new JsonArray("gmail:example-inbox") };
        var gives = With([key, repo, inbox]);
        Assert.AreEqual((true, false), (Card(gives, 11).Options.Absent.Contains(0), Card(gives, 11).Options.Gives), "Give of a key: its words, no white row");
        Assert.AreEqual(OptionClickKind.Nothing, Card(gives, 11).Options.Click(0, false).Kind);
        Assert.AreEqual(OptionClickKind.Press, Card(gives, 11).Options.Click(1, false).Kind, "No still goes");
        Assert.AreEqual((false, true), (Card(gives, 12).Options.Absent.Contains(0), Card(gives, 12).Options.Gives), "Give of a repository stays white");
        Assert.AreEqual((false, true), (Card(gives, 13).Options.Absent.Contains(0), Card(gives, 13).Options.Gives), "and so does Give of another resource");

        hub.Snapshot["needs"] = new JsonArray(Door(8));
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        Assert.IsNull(store.Hold(8, CardAnswer.Option(0), Page.Needs));
        Assert.IsNull(store.Hold(8, CardAnswer.Option(1), Page.Needs));
        Assert.IsTrue(store.State.HeldAnswers.IsEmpty, "neither waits");
        store.Press(8, 1);
        clock.Advance(TimeSpan.FromSeconds(6));
        await Task.Delay(300);
        Assert.AreEqual(0, hub.Writes.Count, "and neither reaches the hub");
        store.Hold(8, CardAnswer.Option(2), Page.Needs);
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Answers(8).Length == 1, "No goes");
        Assert.AreEqual(2, Answers(8).Single().GetProperty("choice").GetInt32());

        var requests = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", "windows", "Pages", "Requests.cs")).Replace("\r\n", "\n");
        Assert.Contains("FrameworkElement placed = absent ? OptionWords(label)", requests, "the window draws its words in its place");
        var words = requests[requests.IndexOf("private FrameworkElement OptionWords(string label)", StringComparison.Ordinal)..];
        words = words[..words.IndexOf("\n    }\n", StringComparison.Ordinal)];
        foreach (var control in new[] { "Button", "Pointer", "IsTabStop = true", "Click" })
            Assert.DoesNotContain(control, words, "as plain words, with no control");
        Assert.DoesNotContain("IsEnabled = !off", requests, "and no grey row");
    }

    /// <summary>Bugs that this catches (owner feature `need_recommended`, the Mac's recommendedRow and NeedAnswerBox; the
    /// owner's pick "B: badge on the edge" of 20 November 2026): the PC draws the badge only on a card with steps; it
    /// stands on another row than the agent's words, or on two rows; the agent's own words on an item with no options get
    /// no row, or a row whose press sends something else; a hub without the feature, or a key card, gets a badge. So:
    /// the option of those words, a tick, Give's white row, the reply of the same words, or a row of the agent's own words
    /// over the three replies, whose press sends those words; none without the feature.</summary>
    [TestMethod]
    public void TheRecommendedAnswerWearsItsBadgeOnEveryCard()
    {
        var press = Need(11, "Send the spring sale email on Monday?", "Marketing finished it.", "manager", Now - 90,
                         "Send it on Monday", "Show me the email first");
        press["recommended"] = "Show me the email first";
        var ticks = Need(12, "Which channels for the sale?", "Pick any.", "orla", Now - 80, "Email", "Social", "Banner");
        ticks["multi"] = true;
        ticks["recommended"] = "Banner";
        var give = Give(13);
        give["recommended"] = "Give Developer write";
        var reply = Need(14, "Is the deploy done?", "The release waits on it.", "manager", Now - 70);
        reply["options"] = new JsonArray();
        reply["recommended"] = "Not now";
        var own = Need(15, "When do we ship?", "The release is ready.", "manager", Now - 60);
        own["options"] = new JsonArray();
        own["recommended"] = "Ship it today";
        var odd = Need(16, "Pick one", "Two ways.", "manager", Now - 50, "A", "B");
        odd["recommended"] = "C";
        var s = With([press, ticks, give, reply, own, odd], NeedRecommended.Feature);

        Assert.AreEqual(1, Card(s, 11).Options.Recommended, "the option of its words");
        Assert.AreEqual(1, Step(s, 11).Options.Recommended, "on Needs you too");
        Assert.AreEqual((OptionsKind.Ticks, (int?)2), (Card(s, 12).Options.Kind, Card(s, 12).Options.Recommended), "a tick");
        Assert.AreEqual((true, (int?)0), (Card(s, 13).Options.Gives, Card(s, 13).Options.Recommended), "Give's white row");
        var replies = Card(s, 14).Options;
        Assert.AreEqual((OptionsKind.QuickReplies, (int?)1, 3), (replies.Kind, replies.Recommended, replies.Labels.Count),
                        "the reply of the same words, and no second row of them");
        var words = Card(s, 15).Options;
        CollectionAssert.AreEqual(new[] { "Ship it today", "Done", "Not now", "Tell me more" }, words.Labels.ToArray(),
                                  "the agent's own words over the three replies");
        Assert.AreEqual(0, words.Recommended);
        Assert.AreEqual((OptionClickKind.Reply, "Ship it today"), (words.Click(0, false).Kind, words.Click(0, false).Words),
                        "a press sends those words as his answer");
        Assert.IsNull(Card(s, 16).Options.Recommended, "words that are no option of the card: no badge");
        Assert.AreEqual("Recommended", Card(s, 11).Options.RecommendedWords);

        var without = With([press, own]);
        Assert.IsNull(Card(without, 11).Options.Recommended, "a hub without need_recommended: no badge");
        Assert.AreEqual(3, Card(without, 15).Options.Labels.Count, "and no row of the agent's words");
    }
}
