using System;
using System.IO;
using System.Linq;
using System.Text.Json.Nodes;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using static Founderizer.Core.Tests.SampleFleet;

namespace Founderizer.Core.Tests;

/// <summary>The words that the library gives the screens where the Swift writes them in its views, which no FleetCore
/// test can call: each is held equal to the Swift's own literal, read from the source file that the build copies beside
/// the tests (as CreditTests reads Credit.swift). A value that the Swift puts into its sentence, "\(n)", is put into the
/// literal here, so the sentence is compared whole.</summary>
[TestClass]
public sealed class SwiftWordsTests
{
    /// <summary>The Swift literal in <paramref name="file"/>, as written there between its quotes; the test fails when
    /// the file does not hold it, so a change of the Swift's words fails here first.</summary>
    private static string Literal(string file, string literal)
    {
        var source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", file));
        Assert.IsTrue(source.Contains("\"" + literal + "\"", StringComparison.Ordinal), $"{file} no longer says \"{literal}\"");
        return literal;
    }

    private static string With(string literal, string swiftValue, object value) => literal.Replace(swiftValue, value.ToString());

    /// <summary>The Swift of one button in <paramref name="file"/>: from the last <c>Button {</c> before its
    /// <c>.accessibilityIdentifier("<paramref name="identifier"/></c> up to that call, with no other identifier between. A
    /// word that a test reads there is that button's own, not a word anywhere in the file; the test fails when the file
    /// has no such button.</summary>
    private static string Control(string file, string identifier)
    {
        var source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", file));
        var end = source.IndexOf(".accessibilityIdentifier(\"" + identifier, StringComparison.Ordinal);
        Assert.IsTrue(end > 0, $"{file} has no control {identifier}");
        var start = source.LastIndexOf("Button {", end, StringComparison.Ordinal);
        Assert.IsTrue(start >= 0, $"{file} has no Button before {identifier}");
        var control = source[start..end];
        Assert.DoesNotContain(".accessibilityIdentifier(", control, $"{identifier}: another control stands between");
        return control;
    }

    /// <summary>The argument of the <c>.accessibilityValue(…)</c> that ends <paramref name="control"/> (the last modifier
    /// before its identifier), with its own brackets balanced; the test fails when the control ends with another
    /// modifier.</summary>
    private static string LastValue(string control, string identifier)
    {
        var value = System.Text.RegularExpressions.Regex.Match(control,
            @"\.accessibilityValue\((?<v>(?>[^()]+|\((?<d>)|\)(?<-d>))*(?(d)(?!)))\)\s*$");
        Assert.IsTrue(value.Success, $"{identifier}: its last modifier is no accessibilityValue");
        return value.Groups["v"].Value;
    }

    [TestMethod]
    public void APressedOptionSaysSendingAsTheMacsCard()
    {
        Assert.AreEqual(Literal("NeedRequestCard.swift", "Sending…"), new OptionsModel().SendingWords);
    }

    /// <summary>An answer that waits ends its line with the Mac's "Undo", the task's Pause there says "Pause", and an
    /// assistive app hears the Mac's "Open the task" for the mark that opens it (NeedRequestCard.lineEnd and its
    /// actions): a Windows word of its own would be a word that the owner did not approve.</summary>
    [TestMethod]
    public void AnAnswerThatWaitsSaysUndoAsTheMacsCard()
    {
        var card = new RequestCard();
        Assert.AreEqual((Literal("NeedRequestCard.swift", "Undo"), Literal("NeedRequestCard.swift", "Pause"),
                         Literal("NeedRequestCard.swift", "Open the task")), (card.UndoWords, card.PauseWords, card.OpenWords));
    }

    /// <summary>**Narrator hears whether a request's Details and an asking agent's fold are open**, in the Mac's words (the
    /// accessibilityValue of NeedRequestCard's Details and of its NeedQuestionFolds: the catalog's "Open (a state)", whose
    /// English is "Open", and "Closed"), on each of the three presses: the card's Details, the Details of the request at
    /// hand, and each fold (one method fills the folds of both); a fold's name is the Mac's "&lt;Agent&gt;'s question". The
    /// window's views call WinUI, which loads in no test, so their wiring is read from the source that the build copies
    /// beside the tests. The bugs: a press whose state Narrator does not hear (only its name, as each fold had after
    /// 618d13d28f), the state of another press, or a name or a state word of the PC's own that the owner did not
    /// approve.</summary>
    [TestMethod]
    public void NarratorHearsWhetherARequestsFoldsAreOpenInTheMacsWords()
    {
        var snapshot = Snapshot();
        snapshot["needs"]![0]!["asked_questions"] = new JsonArray(new JsonObject { ["agent"] = "wren", ["text"] = "Which order is it?" });
        var fleet = Decode(snapshot);
        var names = State(fleet, Clock).Names;
        // Each word where the Mac says it: the fold's name in the fold's own button, and the two states in the
        // accessibilityValue of that button and of the Details button, the open word for a true state and the closed one
        // for a false one.
        const string fold = "need-question-fold-", details = "need-more-";
        const string label = "\\(item.agent.agentLabel)'s question";
        Assert.Contains("Text(\"" + label + "\")", Control("NeedRequestCard.swift", fold), "the fold's name in the fold's own button");
        Assert.AreEqual(With(label, "\\(item.agent.agentLabel)", names.Label("wren")),
                        Screens.BodyOf(fleet.Needs[0], step: false, names).AskedQuestions.Single().Label);
        foreach (var identifier in new[] { fold, details })
            Assert.IsTrue(System.Text.RegularExpressions.Regex.IsMatch(LastValue(Control("NeedRequestCard.swift", identifier), identifier),
                              @"^\s*\w+\s*\?\s*String\(localized: ""Open \(a state\)"", defaultValue: """ + FoldWords.State(open: true) +
                              @""",.*:\s*String\(l10n: """ + FoldWords.State(open: false) + @"""\)\s*$",
                              System.Text.RegularExpressions.RegexOptions.Singleline),
                          $"{identifier}: the Mac's state words, open for true and closed for false");
        var requests = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", "windows", "Pages", "Requests.cs"));
        Assert.Contains("SetItemStatus(moreButton, FoldWords.State(whole));", requests, "the card's Details");
        Assert.Contains("SetItemStatus(details, FoldWords.State(open));", requests, "the Details of the request at hand");
        Assert.Contains("SetItemStatus(toggle, FoldWords.State(isOpen));", requests, "each asking agent's fold");
    }

    /// <summary>The badge of a held answer says the Mac's words (AnswerBadge.swift, F12): "Undo", an assistive app's
    /// "&lt;title&gt;, answered: &lt;words&gt;", and "Answered: &lt;words&gt;" as the request leaves Needs you, "Answered" alone
    /// only for files alone. A Windows word of its own would be a word that the owner did not approve.</summary>
    [TestMethod]
    public void TheBadgeOfAHeldAnswerSaysTheMacsWords()
    {
        var badge = new AnswerBadgeModel { Title = "Send the spring sale email on Monday?", Words = "Send it on Monday" };
        Assert.AreEqual(Literal("AnswerBadge.swift", "Undo"), badge.UndoWords);
        Assert.AreEqual(With(With(Literal("AnswerBadge.swift", "\\(title), answered: \\(look.words)"), "\\(title)", badge.Title),
                             "\\(look.words)", badge.Words), badge.Spoken);
        Assert.AreEqual(With(Literal("AnswerBadge.swift", "Answered: \\(words)"), "\\(words)", badge.Words), badge.Announced);
        Assert.AreEqual(Literal("AnswerBadge.swift", "Answered"), (badge with { Words = "Answered", FilesAlone = true }).Announced,
                        "files alone: Answered alone");
        Assert.AreEqual("Answered: Answered", (badge with { Words = "Answered" }).Announced, "his own word Answered is his words");
    }

    /// <summary>The hold of words that look like a key says the Mac's words (KeyHoldBanner): its first line, the start of
    /// its second up to what this app cannot do (the vault's form), and "Keep it". A Windows word of its own would be a
    /// word that the owner did not approve.</summary>
    [TestMethod]
    public void TheHoldOfAKeySaysTheMacsWords()
    {
        var line = Literal("SecretRequestViews.swift", "In a message, \\(agent.agentLabel) and its transcripts would have it. Saved as a secret, it goes straight into the vault, and \\(agent.agentLabel) gets only its name.");
        var s = State(Decode(Snapshot()), Clock) with { Drafts = System.Collections.Immutable.ImmutableDictionary<string, string>.Empty.Add("wren", "sk-proj-" + "EXAMPLEexampleEXAMPLE0123456789ab") };
        var hold = Screens.Chat(s, "wren", Clock, Utc).Composer.KeyHold!;
        Assert.AreEqual(Literal("SecretRequestViews.swift", "This message holds what looks like a key."), hold.Words);
        Assert.AreEqual(Literal("SecretRequestViews.swift", "Keep it"), hold.KeepWords);
        Assert.AreEqual(With(line, "\\(agent.agentLabel)", s.Names.Label("wren"))[..hold.Line.Length], hold.Line);
    }

    [TestMethod]
    public void TheComposersPlusHasTheAttachButtonsHover()
    {
        var some = Literal("AttachmentViews.swift", "Send a picture, a PDF, a ZIP or a text file with this message");
        var full = Literal("AttachmentViews.swift", "A message carries at most \\(MessageAttachment.perMessage) files");
        var s = State(Decode(Snapshot()), Clock);
        Assert.AreEqual(some, Screens.Chat(s, "manager", Clock, Utc).Composer.PlusHover);
        Assert.AreEqual(some, AttachWords.PlusHover(0));
        Assert.AreEqual(With(full, "\\(MessageAttachment.perMessage)", MessageAttachment.PerMessage),
                        AttachWords.PlusHover(MessageAttachment.PerMessage));
        Assert.AreEqual(Screens.Chat(s, "manager", Clock, Utc).Composer.PlusHover,
                        Screens.Card(s, s.Fleet!.Needs[0], [], Clock, Utc).Answer.PlusHover, "one plus, one sentence");
    }

    [TestMethod]
    public void TheTaskbarCountIsSaidInTheWordsOfTheMacsNeedsRow()
    {
        var none = Literal("FleetView.swift", "Nothing needs you");
        var one = Literal("FleetView.swift", "1 item needs you");
        var many = Literal("FleetView.swift", "\\(waiting) items need you");
        Assert.AreEqual((none, one, With(many, "\\(waiting)", 3)), (NeedsWords.Count(0), NeedsWords.Count(1), NeedsWords.Count(3)));
        Assert.AreEqual(With(many, "\\(waiting)", 2), Screens.TaskbarWords(State(Decode(Snapshot()), Clock)));
        var single = Snapshot();
        single["needs"]!.AsArray().RemoveAt(1);
        Assert.AreEqual(one, Screens.TaskbarWords(State(Decode(single), Clock)));
        var empty = Snapshot();
        empty["needs"] = new System.Text.Json.Nodes.JsonArray();
        Assert.IsNull(Screens.TaskbarWords(State(Decode(empty), Clock)), "no count, no sentence");
        Assert.AreEqual(none, Screens.Pane(State(Decode(empty), Clock), Page.Needs, Clock, Utc).NeedsHover);
    }

    [TestMethod]
    public void AUsageShareIsWrittenAsBothAppsWriteIt()
    {
        // The Mac: Text("\(Int(window.used_percent.rounded()))%"); the iPhone: Text("\(percent)%").
        var mac = Literal("AgentStatusPanel.swift", "\\(Int(window.used_percent.rounded()))%");
        var phone = Literal(Path.Combine("ios", "AgentPage.swift"), "\\(percent)%");
        Assert.AreEqual(With(mac, "\\(Int(window.used_percent.rounded()))", 42), ShareWords.Of(42));
        Assert.AreEqual(With(phone, "\\(percent)", 100), new UsageRow("5 h", 100, UsageLevel.Full, null).ShareWords);
    }

    [TestMethod]
    public void AnEmptyChatAndAChatThatWasNotReadSayWhatTheAppsSay()
    {
        var empty = Literal("ThreadViews.swift", "No messages with \\(agent.agentLabel) yet");
        var reading = Literal(Path.Combine("ios", "ChatPage.swift"), "Reading…");
        var s = State(Decode(Snapshot()), Clock);
        var chat = Screens.Chat(s, "pax", Clock, Utc);
        Assert.AreEqual(With(empty, "\\(agent.agentLabel)", "Pax"), chat.EmptyWords);
        Assert.AreEqual(reading, chat.LoadingWords);
    }

    [TestMethod]
    public void ATasksResultHasTheMacsLabels()
    {
        var model = new ResultModel();
        Assert.AreEqual(Literal("ThreadViews.swift", "Output"), model.OutputLabel);
        Assert.AreEqual(Literal("ThreadViews.swift", "How it was checked"), model.HowLabel);
        Assert.IsTrue(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", "ThreadViews.swift"))
                          .Contains("String(l10n: \"No result reported\")", StringComparison.Ordinal));
    }
}
