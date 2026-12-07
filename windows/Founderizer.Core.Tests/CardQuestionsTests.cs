using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using static Founderizer.Core.Tests.SampleFleet;

namespace Founderizer.Core.Tests;

/// <summary>**The card with steps on the PC** (owner API 1.404, owner feature `need_steps`; the owner's "Yes, build it" of
/// 28 November 2026 to the PC's pictures of page P, part 4; steps-build-design.md, sections 2, 5 and 6): the marks show
/// the question at hand, a done mark goes back, No at the first question sends its `choice`, the last press sends
/// `steps` after the 5 seconds of Undo, a double click on Yes sends nothing, typed words that are an option go as its
/// press, the build says `need_steps` only while each of its card places draws them, an older app's refused press shows
/// its line, Narrator reads each mark, and the answered card shows words or a press by the design's rule. Example names
/// only.</summary>
[TestClass]
public sealed class CardQuestionsTests
{
    private const string Title = "Add an Android developer to the example team?";
    private const string Yes = "Yes: add it on worker-1; also change the team policy";
    private const long Card = 9;

    private string folder = "";
    private FakeHub hub = null!;

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-questions-").FullName;
        hub = new FakeHub();
        hub.Snapshot = Fleet(Steps());
    }

    [TestCleanup]
    public async Task Remove()
    {
        hub.Hold?.Set();
        hub.Dispose();
        for (var i = 0; i < 10; i++)
        {
            try { Directory.Delete(folder, recursive: true); break; }
            catch (IOException) { await Task.Delay(100); }
        }
    }

    private static JsonObject Question(string label, string? question, string[] options, string recommended, params string[] ends) => new()
    {
        ["label"] = label, ["question"] = question, ["options"] = new JsonArray(options.Select(o => (JsonNode?)o).ToArray()),
        ["recommended"] = recommended, ["ends"] = new JsonArray(ends.Select(e => (JsonNode?)e).ToArray()),
    };

    /// <summary>The manager's card with steps: "Add" (Yes, which goes on, or No, which ends it), "Name" (Nico, Tess,
    /// Bruno), and with <paramref name="third"/> "Server".</summary>
    private static JsonObject Steps(bool third = false, JsonNode? chosen = null, bool answered = false)
    {
        var need = Need(Card, Title, "The apps lane has no developer.", "manager", Now - 120, Yes, "No");
        need["details"] = "Add a developer on worker-1.";
        need["clarify"] = true;
        var steps = new JsonArray
        {
            Question("Add", Title, [Yes, "No"], Yes, "No"),
            Question("Name", "Which name?", ["Nico", "Tess", "Bruno"], "Nico"),
        };
        if (third) steps.Add(Question("Server", "Which server?", ["worker-1", "worker-2"], "worker-1"));
        need["steps"] = steps;
        need["steps_chosen"] = chosen;
        if (answered)
        {
            need["answer"] = "Add: No";
            need["answered"] = Now - 60;
            need["chosen"] = chosen is JsonArray list && list.Count > 0 ? list[0]!.DeepClone() : null;
        }
        return need;
    }

    /// <summary>The sample fleet on a hub that names the feature and takes a message under a card, with this card as its
    /// one open request.</summary>
    private static JsonObject Fleet(JsonObject need, bool feature = true)
    {
        var snapshot = Snapshot();
        if (feature) snapshot["ui_features"]!.AsArray().Add((JsonNode)CardQuestions.Feature);
        snapshot["ui_features"]!.AsArray().Add((JsonNode)NeedClarify.Feature);
        var needs = snapshot["needs"]!.AsArray();
        needs.Clear();
        needs.Add(need);
        return snapshot;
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

    private JsonElement[] Answers() => hub.Writes.Where(w => w.Path == $"/ui/needs/{Card}").Select(w => w.Body).ToArray();

    private static RequestCard CardOf(StoreState s) => Screens.Card(s, s.Fleet!.Needs.Single(n => n.Id == Card), [], Clock, Utc);
    private static RequestStep StepOf(StoreState s) => Screens.Step(s, s.Fleet!.Needs.Single(n => n.Id == Card), [], Clock, Utc);

    private static StoreState At(StoreState s, params int[] pressed) =>
        s with { Presses = s.Presses.SetItem(Card, new QuestionPresses(s.Hub!, s.Fleet!.Db, ValueList.Of(pressed))) };

    private static string Keys(JsonElement body) =>
        string.Join(",", body.EnumerateObject().Select(p => p.Name).Where(n => n is not ("request_id" or "db")).Order());

    /// <summary>Bugs that this catches: a mark of the wrong question at hand, a done mark that is not enabled or has no
    /// value "Done", a later mark that takes a press; a later question that shows the first one's reason, Details, talk
    /// or Needs clarification, or the first one's options; the badge on another option; marks from a hub that does not
    /// name the feature, or from presses of another database; a file with no words that goes on a card with steps,
    /// which the hub refuses ("Files only with words", section 5). So: in the chat's card and on Needs you, at each
    /// question, the marks, the title, the parts and the options are those of page P's pictures, and Send stands down
    /// for a file alone on a card with steps only.</summary>
    [TestMethod]
    public void TheMarksShowTheQuestionAtHandAndItsPartsOnly()
    {
        var state = State(Decode(Fleet(Steps(third: true))), Clock);
        foreach (var (card, hand) in new[] { (CardOf(state), StepOf(state)) })
        {
            CollectionAssert.AreEqual(new[] { ("Add", false, true), ("Name", false, false), ("Server", false, false) },
                                      card.Questions.Select(m => (m.Label, m.Done, m.AtHand)).ToArray(), "the first question at hand");
            Assert.AreEqual(card.Questions, hand.Questions, "Needs you shows the same marks");
            Assert.IsFalse(card.Questions.Any(m => m.Enabled), "the mark at hand and the later ones take no press");
            Assert.AreEqual((Title, "The apps lane has no developer.", "Details"), (card.Title, card.Why, card.Body.MoreClosed));
            Assert.AreEqual((Title, "Details"), (hand.Title, hand.Body.MoreClosed));
            Assert.IsNotNull(card.Clarify, "Needs clarification at the first question");
            CollectionAssert.AreEqual(new[] { Yes, "No" }, card.Options.Labels.ToArray());
            Assert.AreEqual((0, (int?)0, OptionsKind.Press), (card.Options.Question, card.Options.Recommended, card.Options.Kind));
        }

        var second = At(state, 0);
        var later = CardOf(second);
        var laterHand = StepOf(second);
        CollectionAssert.AreEqual(new[] { ("Add", true, false, true, "Done"), ("Name", false, true, false, ""), ("Server", false, false, false, "") },
                                  later.Questions.Select(m => (m.Label, m.Done, m.AtHand, m.Enabled, m.Value)).ToArray(),
                                  "a done mark is enabled with the value Done; the one at hand is not enabled; a later one is not");
        Assert.AreEqual(later.Questions, laterHand.Questions);
        foreach (var (title, why, more, details, talk, clarify, body) in new[]
                 {
                     (later.Title, later.Why, later.MoreClosed, later.Details, later.Talk.Count, later.Clarify is null, later.Body.MoreClosed),
                     (laterHand.Title, laterHand.Why, laterHand.MoreClosed, laterHand.Details, laterHand.Talk.Count, laterHand.Clarify is null, laterHand.Body.MoreClosed),
                 })
            Assert.AreEqual(("Which name?", "", (string?)null, (string?)null, 0, true, (string?)null), (title, why, more, details, talk, clarify, body),
                            "a later question: its question, who asks, its options and the box only");
        Assert.AreEqual("From Fleet Manager · 15:10", later.From, "who asks stands at each question");
        CollectionAssert.AreEqual(new[] { "Nico", "Tess", "Bruno" }, later.Options.Labels.ToArray());
        CollectionAssert.AreEqual(later.Options.Labels.ToArray(), laterHand.Options.Labels.ToArray());
        Assert.AreEqual((1, (int?)0), (later.Options.Question, later.Options.Recommended), "the badge on Nico");

        var plain = State(Decode(Fleet(Steps(), feature: false)), Clock);
        Assert.AreEqual((0, -1, (int?)null), (CardOf(plain).Questions.Count, CardOf(plain).Options.Question, CardOf(plain).Options.Recommended),
                        "a hub that does not name the feature: the card of before, with no badge");
        Assert.IsFalse(AnswerBoxModel.CanSend(state, Clock, Card, "", 1, wordsOnly: CardOf(state).Answer.WordsOnly), "a file alone does not go on a card with steps");
        Assert.IsTrue(AnswerBoxModel.CanSend(plain, Clock, Card, "", 1, wordsOnly: CardOf(plain).Answer.WordsOnly), "a file alone goes on the card of before");
        var other = state with { Presses = state.Presses.SetItem(Card, new QuestionPresses(state.Hub!, "gen0", ValueList.Of(new[] { 0 }))) };
        Assert.AreEqual(0, CardOf(other).QuestionAtHand, "presses of another database show nowhere");
    }

    /// <summary>Bugs that this catches: a done mark that goes back and keeps the later presses, so the card sends an answer
    /// that he took back; a later mark that moves him on; the presses kept by the configuration's generation, so his write
    /// elsewhere drops them; presses kept across another database. So: on a card of three questions, the first mark goes
    /// back to the first question with no presses; another write and a read keep the presses; a new database drops them;
    /// nothing reaches the hub.</summary>
    [TestMethod]
    public async Task ADoneMarkGoesBackAndDropsTheLaterAnswers()
    {
        hub.Snapshot = Fleet(Steps(third: true));
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.PressQuestion(Card, 0, 0);
        store.PressQuestion(Card, 1, 2);
        Assert.AreEqual("[0, 2]", store.State.PressedOn(Card).ToString(), "Yes, then Bruno: the third question at hand");
        store.BackTo(Card, 2);
        Assert.AreEqual("[0, 2]", store.State.PressedOn(Card).ToString(), "the mark at hand takes no press");
        store.BackTo(Card, 1);
        Assert.AreEqual(1, CardOf(store.State).QuestionAtHand, "the second mark goes back to the second question");
        Assert.AreEqual("[0]", store.State.PressedOn(Card).ToString(), "and drops the press of the second");
        store.BackTo(Card, 0);
        Assert.AreEqual((0, "[]"), (CardOf(store.State).QuestionAtHand, store.State.PressedOn(Card).ToString()),
                        "the first mark goes back to the first question, with no option chosen");
        store.PressQuestion(Card, 0, 0);
        store.SetDraft("manager", "A message of his elsewhere");
        hub.Snapshot["time"] = Now + 30;    // the hub's state moved on: a read with a new body
        await store.RefreshAsync();
        Assert.AreEqual("[0]", store.State.PressedOn(Card).ToString(), "another write of his and a read keep the presses");
        hub.Snapshot["db"] = "gen2";
        await store.RefreshAsync();
        Assert.AreEqual(0, store.State.PressedOn(Card).Count, "a new database drops them");
        await Task.Delay(200);
        Assert.AreEqual(0, Answers().Length, "no press of a mark or that goes on reaches the hub");
    }

    /// <summary>Bugs that this catches: No at the first question goes on to the next question, or goes as `steps`, which
    /// the hub refuses (an option that ends the card is a `choice`); a press of a later question's option that reaches
    /// the press of before (a page that does not name the question) goes as the first question's option of that index,
    /// so Tess closes the card as "Add: No". So: at the second question an option's press of before holds and sends
    /// nothing; at the first, No folds the card with Undo and the hub's line, and after 5 seconds the hub gets its
    /// `choice` alone.</summary>
    [TestMethod]
    public async Task NoAtTheFirstQuestionSendsItsChoice()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.PressQuestion(Card, 0, 0);
        store.Hold(Card, CardAnswer.Option(1));
        store.Press(Card, 1);
        await Task.Delay(300);
        Assert.AreEqual((true, false, 0), (store.State.HeldAnswers.IsEmpty, CardOf(store.State).Folded, Answers().Length),
                        "at the second question, index 1 is Tess, never No");
        store.BackTo(Card, 0);
        // pressed in the manager's chat: its Undo stands on this card's line (HeldAnswer.Place)
        store.PressQuestion(Card, 0, 1, Page.Chat("manager"));
        var held = CardOf(store.State);
        Assert.AreEqual((true, true, "Add: No"), (held.Folded, held.Holds, held.AnswerWords), "folded with Undo and the hub's line");
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Answers().Length == 1, "No reaches the hub after its 5 seconds");
        Assert.AreEqual(("choice", 1), (Keys(Answers()[0]), Answers()[0].GetProperty("choice").GetInt32()));
    }

    /// <summary>Bugs that this catches: a press that goes on sends, holds or folds the card; words typed at the first
    /// question stay in the box for the second, also in a draw of the window that takes the store's changes one by
    /// one; the last press goes at once, or as words, or never; Undo loses the
    /// earlier presses. So: Yes shows the second question at once with an empty box and nothing held; Tess folds the card
    /// with Undo; Undo opens the second question with Yes kept; Tess again sends nothing for 4.9 seconds, then `steps`
    /// [0, 1] alone.</summary>
    [TestMethod]
    public async Task TheLastPressSendsEachQuestionsIndexAfterFiveSeconds()
    {
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        // the window's box takes the store's words as each change draws it (AnswerBoxLoad): the readers' round 1 found a
        // draw of the next question with the first one's words, which no later draw took out
        var load = new AnswerBoxLoad();
        var box = "";
        var states = new List<StoreState>();
        store.Changed += (_, change) => { lock (states) states.Add(change.After); };
        store.SetAnswerDraft(Card, "Words of the first question");
        store.PressQuestion(Card, 0, 0);
        lock (states)
        {
            foreach (var drawn in states)
                if (CardOf(drawn) is { Folded: false } shown && load.Show(Card, shown.Options, shown.Answer).Load is { } words) box = words;
        }
        Assert.AreEqual("", box, "his words at the first question, then the second question with an empty box");
        var next = CardOf(store.State);
        Assert.AreEqual((false, 1, true, ""), (next.Folded, next.QuestionAtHand, store.State.HeldAnswers.IsEmpty, next.Answer.Draft),
                        "Yes goes on at once, holds nothing, and empties the box");
        store.PressQuestion(Card, 1, 1, Page.Chat("manager"));
        var held = CardOf(store.State);
        Assert.AreEqual((true, true, "Add: " + Yes + "\nName: Tess"), (held.Folded, held.Holds, held.AnswerWords));
        Assert.IsTrue(store.Undo(Card));
        Assert.AreEqual((false, 1, "[0]"), (CardOf(store.State).Folded, CardOf(store.State).QuestionAtHand, store.State.PressedOn(Card).ToString()),
                        "Undo opens the second question, with Yes kept");
        store.PressQuestion(Card, 1, 1);
        clock.Advance(TimeSpan.FromSeconds(4.9));
        await Task.Delay(300);
        Assert.AreEqual(0, Answers().Length, "nothing reaches the hub during the 5 seconds, nor at a press that goes on");
        clock.Advance(TimeSpan.FromSeconds(0.2));
        await Until(() => Answers().Length == 1, "the last press reaches the hub after 5 seconds");
        var body = Answers()[0];
        Assert.AreEqual(("steps", "[0,1]"), (Keys(body), body.GetProperty("steps").GetRawText()), "one index for each question, and no words");
    }

    /// <summary>Bugs that this catches: the second click of a double click on Yes in a chat's card answers the next
    /// question's first option (the rule of the second click only at hand, as before the card with steps); a press of a
    /// question that is no longer at hand is taken as a press of the one at hand. So: Windows' second click is a second
    /// one on a card with questions in a chat too, and not on a chat's card with none; and a second press that names the
    /// first question changes nothing and sends nothing.</summary>
    [TestMethod]
    public async Task ADoubleClickOnYesSendsNothing()
    {
        SecondClick Clicks(bool atHand, bool questions) => new(atHand, () => 500_000UL, () => 4, () => 4) { Questions = questions };
        bool Double(SecondClick clicks)
        {
            clicks.Pressed(1_000_000, 100, 40);
            if (clicks.Is()) return true;
            clicks.Pressed(1_120_000, 101, 40);
            return clicks.Is();
        }
        Assert.IsTrue(Double(Clicks(atHand: false, questions: true)), "a chat's card with steps: the second click does nothing");
        Assert.IsFalse(Double(Clicks(atHand: false, questions: false)), "a chat's card with none: as before");
        Assert.IsTrue(Double(Clicks(atHand: true, questions: false)), "the request at hand: as before");

        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.PressQuestion(Card, 0, 0);
        store.PressQuestion(Card, 0, 0);
        Assert.AreEqual(("[0]", true), (store.State.PressedOn(Card).ToString(), store.State.HeldAnswers.IsEmpty),
                        "the second press names the first question: nothing more");
        clock.Advance(TimeSpan.FromSeconds(6));
        await Task.Delay(300);
        Assert.AreEqual(0, Answers().Length);
    }

    /// <summary>Bugs that this catches: the PC's compare of typed words is not the hub's (app/vectors/answer-words.json),
    /// so he meets the hub's refusal, for example a fold by .NET's lower case, which keeps the ligature "fi" and the micro
    /// sign where Python's casefold gives "fi" and the Greek mu; typed "Yes" goes as words, which the hub refuses, or closes the card with half a
    /// decision; typed words at a later question go without the presses before them, as the first question's answer.
    /// So: each pair of the shared file compares as the hub's; "YES, add it on worker_1 -- ..." goes on as Yes's press and
    /// leaves the box; other words at the second question send `steps` [0] and the words; "TESS" there sends `steps`
    /// [0, 1].</summary>
    [TestMethod]
    public async Task TypedWordsThatAreAnOptionGoAsItsPress()
    {
        foreach (var pair in Vectors.Read("answer-words.json").GetProperty("pairs").EnumerateArray())
        {
            var (typed, option) = (pair.GetProperty("typed").GetString()!, pair.GetProperty("option").GetString()!);
            Assert.AreEqual(pair.GetProperty("typed_words").GetString(), CardQuestions.Words(typed), typed);
            Assert.AreEqual(pair.GetProperty("option_words").GetString(), CardQuestions.Words(option), option);
            var one = new[] { new CardQuestion("Ask", ValueList.Of(new[] { option, "Something else entirely" }), "Ask?", null, ValueList<string>.Empty) };
            Assert.AreEqual(pair.GetProperty("same").GetBoolean(), CardQuestions.Typed(one, 0, typed) == 0, $"{typed} / {option}");
        }
        // the shared file's casefold pairs of the Needs-you area (commit bdd5554ae), held here until the file has them
        Assert.AreEqual(("file", "\u03bcs"), (CardQuestions.Words("\ufb01le"), CardQuestions.Words("\u00b5s")), "folded by casefold, as the hub");

        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.SetAnswerDraft(Card, "  YES, add it on worker_1 -- also change the team policy! ");
        store.Hold(Card, CardAnswer.Typed);
        Assert.AreEqual(("[0]", "", true), (store.State.PressedOn(Card).ToString(), store.State.AnswerDrafts.GetValueOrDefault(Card, ""),
                                           store.State.HeldAnswers.IsEmpty), "typed Yes goes on as its press, and leaves the box");
        store.SetAnswerDraft(Card, "Someone from the iOS lane");
        store.Hold(Card, CardAnswer.Typed);
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Answers().Length == 1, "his words at the second question go");
        var words = Answers()[0];
        Assert.AreEqual(("answer,steps", "[0]", "Someone from the iOS lane"),
                        (Keys(words), words.GetProperty("steps").GetRawText(), words.GetProperty("answer").GetString()));
        // (this hub keeps the card open after its receipt, and the store opens it again with Yes kept)
        await Until(() => store.State is { Pending: null, Sending: false, HeldAnswers.IsEmpty: true } &&
                          !store.State.AnswersTaken.ContainsKey(Card), "its receipt came, and the card is open again");
        hub.Writes.Clear();
        store.SetAnswerDraft(Card, "TESS");
        store.Hold(Card, CardAnswer.Typed);
        clock.Advance(TimeSpan.FromSeconds(5.1));
        await Until(() => Answers().Length == 1, "typed Tess goes as its press");
        Assert.AreEqual(("steps", "[0,1]"), (Keys(Answers()[0]), Answers()[0].GetProperty("steps").GetRawText()));
    }

    /// <summary>Bugs that this catches: words typed at a later question stand at an earlier one and go as its answer: a
    /// done mark goes back and keeps them in the box; the drafts' file keeps them for a start of the app, where the
    /// presses, which are in memory only, are gone; a new database drops the presses and keeps the words; a reading that
    /// leaves the card's row out (the PC's soft decode) drops the presses and keeps the words, so the card that the next
    /// reading shows again has them at its first question (the readers of 79962390d). So: his words at the second question
    /// stand in the box and never in the drafts' file, the mark Add takes them out of the box, a reading that left the card
    /// out keeps the presses with the words and the next whole reading shows them at the second question, and a new
    /// database takes them out with the presses.</summary>
    [TestMethod]
    public async Task WordsAtALaterQuestionNeverStandAtAnEarlierOne()
    {
        const string words = "Someone from the iOS lane";
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        var drafts = Path.Combine(folder, "drafts.json");
        store.PressQuestion(Card, 0, 0);
        store.SetAnswerDraft(Card, words);
        Assert.AreEqual(words, CardOf(store.State).Answer.Draft, "his words at the second question");
        Assert.IsFalse(File.Exists(drafts) && File.ReadAllText(drafts).Contains(words), "the drafts' file keeps no words of a later question");
        store.BackTo(Card, 0);
        Assert.AreEqual((0, ""), (CardOf(store.State).QuestionAtHand, CardOf(store.State).Answer.Draft), "the mark Add empties the box");
        store.PressQuestion(Card, 0, 0);
        store.SetAnswerDraft(Card, words);
        var raised = hub.Snapshot["needs"]![0]!["raised"]!.DeepClone();
        hub.Snapshot["needs"]![0]!["raised"] = "soon";    // the card's row does not decode: the reading leaves it out
        await store.RefreshAsync();
        Assert.IsTrue(store.State.Fleet!.MayBeLeftOut(Card));
        Assert.AreEqual(("[0]", words), (store.State.PressedOn(Card).ToString(), store.State.AnswerDrafts.GetValueOrDefault(Card, "")),
                        "a reading that left the card out keeps its presses with its words");
        hub.Snapshot["needs"]![0]!["raised"] = raised;
        await store.RefreshAsync();
        Assert.AreEqual((1, words), (CardOf(store.State).QuestionAtHand, CardOf(store.State).Answer.Draft),
                        "the card opens again at the question where he stood, with his words there");
        store.SetAnswerDraft(99, "Plain single-question draft");
        Assert.AreEqual("Plain single-question draft", store.State.AnswerDrafts.GetValueOrDefault(99, ""));
        hub.Snapshot["db"] = "gen2";
        await store.RefreshAsync();
        Assert.AreEqual("", store.State.AnswerDrafts.GetValueOrDefault(Card, ""), "a new database takes them out with the presses");
        Assert.AreEqual("", store.State.AnswerDrafts.GetValueOrDefault(99, ""), "CLI-10: a new database clears all AnswerDrafts");
        Assert.IsFalse(File.Exists(drafts) && File.ReadAllText(drafts).Contains("Plain single-question draft"),
                       "CLI-10: drafts.json no longer holds the old generation's answer draft");
    }

    /// <summary>Bugs that this catches: the build says `need_steps` while a place of the window that draws a request's
    /// options does not draw the questions (a new place, or one whose marks went), so the hub gives him a card that one
    /// place cannot answer. So: each class of the window that builds a request's options is a place of
    /// CardQuestions.Places and builds and shows the marks, while the build says the name (each read of the state says
    /// exactly what the build draws: NeedPicturesTests).</summary>
    [TestMethod]
    public void TheAppSaysNeedStepsOnlyWhileEveryCardPlaceDrawsThem()
    {
        var root = Path.Combine(AppContext.BaseDirectory, "sources", "windows");
        var places = Directory.EnumerateFiles(root, "*.cs", SearchOption.AllDirectories)
            .SelectMany(f => Classes(File.ReadAllText(f).Replace("\r\n", "\n")))
            .Where(c => c.Body.Contains("new AnswerParts(", StringComparison.Ordinal))
            .ToList();
        CollectionAssert.AreEquivalent(CardQuestions.Places.ToArray(), places.Select(c => c.Name).ToArray(),
                                       "each place that draws a request's options is named");
        foreach (var place in places)
        {
            Assert.Contains("new QuestionMarks(", place.Body, place.Name);
            Assert.Contains("marks.Show(next.Id,", place.Body, place.Name);
        }
        CollectionAssert.Contains(HubClient.Draws.ToArray(), CardQuestions.Feature);
        // and each press of an option there names its question, and the second click knows that the card has questions: the
        // options' tracker and Needs clarification's own (a press on the link or its Send then an option's press)
        var parts = Classes(File.ReadAllText(Path.Combine(root, "Pages", "Requests.cs")).Replace("\r\n", "\n")).Single(c => c.Name == "AnswerParts").Body;
        Assert.Contains("if (shown.OfQuestions) answers.PressQuestion(need, shown.Question, click.Index);", parts);
        Assert.Contains("\n        clicks.Questions = model.OfQuestions;\n", parts, "the options' second click");
        Assert.Contains("\n        clarifyClicks.Questions = model.OfQuestions;\n", parts, "Needs clarification's second click");
        // and Send of each place's box knows that a file alone does not go on a card with steps (section 5)
        Assert.Contains("wordsOnly: card.Answer.WordsOnly", File.ReadAllText(Path.Combine(root, "Pages", "ChatPage.cs")), "ChatPage");
        Assert.Contains("wordsOnly: hand.Answer.WordsOnly", File.ReadAllText(Path.Combine(root, "Pages", "NeedsPage.cs")), "NeedsPage");
    }

    /// <summary>The classes of a source file, each with its body to the next class at the file's own level.</summary>
    private static (string Name, string Body)[] Classes(string source)
    {
        var heads = System.Text.RegularExpressions.Regex.Matches(source, @"(?m)^(?:internal|public)\s+(?:sealed\s+)?(?:partial\s+)?class\s+(\w+)");
        return heads.Select((m, i) => (m.Groups[1].Value, source[m.Index..(i + 1 < heads.Count ? heads[i + 1].Index : source.Length)])).ToArray();
    }

    /// <summary>Bugs that this catches: the hub's words of an older app's refused press are lost, or changed, in the line
    /// of an answer that did not go. An older PC draws a card with steps as the card of before, and its press of Yes is
    /// refused (400, `steps_newest_app`). So: the request line says "Not sent: " and the hub's words, as page P draws
    /// it.</summary>
    [TestMethod]
    public async Task AnOlderAppsRefusedPressShowsItsLine()
    {
        var need = Steps();
        need.Remove("steps");       // as an app of before reads the card: no steps
        hub.Snapshot = Fleet(need, feature: false);
        hub.Refuse = (400, """{"error":"This card has more questions: answer it in the newest Founderizer.","code":"steps_newest_app"}""");
        var clock = new ManualClock(DateTimeOffset.UtcNow);
        await using var store = await Store(clock);
        store.Press(Card, 0);
        await Until(() => store.State.Pending?.Refusal is not null && !store.State.Sending, "the hub refused the press");
        Assert.AreEqual("Not sent: This card has more questions: answer it in the newest Founderizer.",
                        Screens.PendingBar(store.State, clock.Now)?.State);
    }

    /// <summary>Bugs that this catches: Narrator reads a mark that is no button, a mark at hand that is not selected, a
    /// done mark with no value, a later mark that is enabled, or marks after the title. The window's views call WinUI,
    /// which loads in no test, so their wiring is read from the source that the build copies beside the tests: the mark's
    /// automation peer gives SelectionItem and Value from the mark's model, its button is enabled by the model and named
    /// by its label, and the marks stand before the title in the chat's card and on Needs you.</summary>
    [TestMethod]
    public void NarratorReadsEachMarkAsAButtonWithItsState()
    {
        var source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", "windows", "Pages", "Requests.cs")).Replace("\r\n", "\n");
        var classes = Classes(source).ToDictionary(c => c.Name, c => c.Body);
        var mark = classes["QuestionMarkButton"];
        var peer = classes["QuestionMarkPeer"];
        Assert.Contains("OnCreateAutomationPeer() => new QuestionMarkPeer(this);", mark);
        Assert.Contains("IsEnabled = model.Enabled;", mark);
        Assert.Contains("AutomationProperties.SetName(this, model.Label);", mark);
        Assert.Contains(": Microsoft.UI.Xaml.Automation.Peers.ButtonAutomationPeer,", peer);
        Assert.Contains("public QuestionMarkPeer(QuestionMarkButton owner) : base(owner)", peer);
        Assert.Contains("PatternInterface.SelectionItem or Microsoft.UI.Xaml.Automation.Peers.PatternInterface.Value\n            ? this", peer);
        Assert.Contains("public bool IsSelected => owner.Model.AtHand;", peer);
        Assert.Contains("public string Value => owner.Model.Value;", peer);
        Assert.Contains("public bool IsReadOnly => true;", peer);
        var card = classes["RequestCardView"];
        Assert.IsTrue(card.IndexOf("stack.Children.Add(marks);", StringComparison.Ordinal) is var m && m > 0 &&
                      m < card.IndexOf("stack.Children.Add(title);", StringComparison.Ordinal), "the chat's card: marks before the title");
        var step = classes["RequestStepView"];
        Assert.IsTrue(step.IndexOf("Children.Add(marks);", StringComparison.Ordinal) is var s && s > 0 &&
                      s < step.IndexOf("Children.Add(title);", StringComparison.Ordinal), "Needs you: marks before the title");
    }

    /// <summary>Bugs that this catches: today's rule on a card with steps, where `chosen` is the first press of every
    /// answer, so his words at the second question show as a press with a check; a whole press on its way that shows as a
    /// bubble of words; the hub's message of a press that stands in the chat as his words. So: the answered card is in
    /// words with no presses or with fewer than its questions, and a press with all of them or with the one press of No;
    /// a whole press on its way is no answer in words and his words with the presses before them are; the hub's lines of a
    /// press are a press.</summary>
    [TestMethod]
    public void TheAnsweredCardShowsWordsOrAPressByItsOwnRule()
    {
        bool InWords(JsonNode? chosen) => Decode(Fleet(Steps(chosen: chosen, answered: true))).Needs.Single().AnsweredInWords;
        Assert.IsFalse(InWords(new JsonArray(0, 1)), "a whole press");
        Assert.IsFalse(InWords(new JsonArray(1)), "the press of No");
        Assert.IsTrue(InWords(new JsonArray(0)), "words at the second question, after Yes");
        Assert.IsTrue(InWords(null), "words at the first question");

        var hubAt = new Uri("http://192.0.2.10:8765/");
        Assert.IsFalse(PendingRequest.New(hubAt, "gen1", "PC", "Add: Yes\nName: Tess", needId: Card, steps: [0, 1]).AnswersInWords);
        Assert.IsTrue(PendingRequest.New(hubAt, "gen1", "PC", "Tomorrow", needId: Card, steps: [0], stepsWithWords: true).AnswersInWords);
        var open = Decode(Fleet(Steps())).Needs.Single();
        Assert.IsTrue(open.Offers("Add: " + Yes + "\nName: Tess"), "the hub's lines of a whole press");
        Assert.IsTrue(open.Offers("Add: No"), "the hub's line of No");
        Assert.IsFalse(open.Offers("Add: " + Yes + "\nName: Someone else"), "his words at the second question");
    }
}
