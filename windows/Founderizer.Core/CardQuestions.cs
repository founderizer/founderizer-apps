using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.Json;

namespace Founderizer.Core;

/// <summary>One question of a card with steps (owner API 1.404, owner feature `need_steps`): its label beside its mark,
/// its question (the first one's is the card's title), its options, the one that the agent recommends (null where the
/// hub gives none that is an option), and, on the first question only, the options that end the card (No). Its name is
/// not "Step": the request at hand is <see cref="RequestStep"/> (steps-build-design.md, section 5, "Types").</summary>
public sealed record CardQuestion(string Label, ValueList<string> Options, string Question, string? Recommended, ValueList<string> Ends);

/// <summary>The presses on one card with steps, in memory only (<see cref="StoreState.Presses"/>): the hub and its
/// database id (`db`) that they are of, and the index that he pressed at each question before the one at hand. Never
/// the hub's generation of its configuration, which each write of his changes (steps-build-design.md, section 5,
/// "State").</summary>
public sealed record QuestionPresses(Uri Hub, string Database, ValueList<int> Pressed);

/// <summary>One mark of the row over a card with steps, as the pictures of the PC draw it (page P, part 4): a dot and the
/// question's label. The mark at hand is outlined; a done one has its dot green, and a press on it goes back to its
/// question; a later one is not enabled. For Narrator each mark is a button with its label; a done one has the value
/// "Done", and the one at hand is selected (UI Automation's SelectionItem). No count is spoken.</summary>
public sealed record QuestionMark(string Label, bool Done, bool AtHand)
{
    /// <summary>Only a done mark takes a press (it goes back to its question): the one at hand and a later one wait, as
    /// the pictures' marks do.</summary>
    public bool Enabled => Done;
    /// <summary>The value that Narrator reads after the label.</summary>
    public string Value => Done ? DoneWords : "";
    public const string DoneWords = "Done";
}

/// <summary>**The card with steps** (owner API 1.404, owner feature `need_steps`; the owner's "B: steps" of 28 November
/// 2026: "For the same question, one card can be enough... sometimes the agent has multiple questions and answers, so there
/// are too many options!", and his "Yes, build it" of the same day to the pictures of the PC's card in a chat and on
/// Needs you, page P part 4). Two or three questions of one job on one card, which he answers in order: a press that
/// goes on shows the next question and sends nothing; the last press (an option of the last question, or an option of
/// the first that ends the card) sends, with the 5 seconds of Undo of every answer (OwnerStore.Hold). The build design
/// is steps-build-design.md (section 5 is the apps' contract).</summary>
public static class CardQuestions
{
    /// <summary>The hub's name of the card with steps: what this build draws (hub.py APP_DRAWS), and the feature of a hub
    /// that gives them.</summary>
    public const string Feature = "need_steps";

    /// <summary>The most questions of one card (hub.py STEPS_MOST).</summary>
    public const int Most = 3;

    /// <summary>**Each place of the window that draws a request's options**, by its view: the card in a chat and the
    /// request at hand on Needs you. Each of them draws the questions of a card with steps, so the build says
    /// <see cref="Feature"/> in each read of the state (<see cref="HubClient.Draws"/>): the hub gives a card steps only
    /// while every app of the owner draws them in every place (steps-build-design.md, section 6). A new place that draws
    /// a request's options and not its questions takes the name out of the header first (CardQuestionsTests reads
    /// it).</summary>
    public static readonly IReadOnlyList<string> Places = ["RequestCardView", "RequestStepView"];

    /// <summary>The questions of an item as the hub gives them (`steps`), checked, or none, which is the card of before:
    /// two or three, each with a label of its own (on one line, in any case), a question (the first one's is the title),
    /// options that are a choice as <see cref="OwnerNeed.Choices"/> reads one, a recommended option or none, and on the
    /// first question the options that end it, which are some of its options and never all. The first question's
    /// options are the item's own (the hub keeps them in `options`, which an app of before draws and presses). No secret
    /// request, no options that combine and no pictures have steps.</summary>
    public static IReadOnlyList<CardQuestion> Of(OwnerNeed need)
    {
        if (need.RawSteps is not { ValueKind: JsonValueKind.Array } raw || need.AsksForSecret || need.Multi == true ||
            need.Pictures is { Count: > 0 })
            return [];
        var count = raw.GetArrayLength();
        if (count < 2 || count > Most) return [];
        var questions = new List<CardQuestion>();
        var labels = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var step in raw.EnumerateArray())
        {
            if (step.ValueKind != JsonValueKind.Object) return [];
            var first = questions.Count == 0;
            var label = Text(step, "label")?.Trim();
            if (string.IsNullOrEmpty(label) || HasControl(label) || !labels.Add(label)) return [];
            if (Choice(step) is not { } options) return [];
            var question = (first ? need.Title : Text(step, "question") ?? "").Trim();
            if (question.Length == 0 || HasControl(question)) return [];
            var said = Text(step, "recommended");
            var recommended = options.FirstOrDefault(o => o == said) ?? options.FirstOrDefault(o => string.Equals(o, said, StringComparison.OrdinalIgnoreCase));
            var ends = new List<string>();
            if (step.TryGetProperty("ends", out var listed) && listed.ValueKind == JsonValueKind.Array)
            {
                foreach (var end in listed.EnumerateArray())
                {
                    if (!first || end.ValueKind != JsonValueKind.String || !options.Contains(end.GetString()!.Trim())) return [];
                    ends.Add(end.GetString()!.Trim());
                }
            }
            else if (step.TryGetProperty("ends", out var other) && other.ValueKind != JsonValueKind.Null) return [];
            if (ends.Distinct().Count() >= options.Count) return [];
            questions.Add(new CardQuestion(label, ValueList.Of(options), question, recommended, ValueList.Of(options.Where(ends.Contains))));
        }
        return questions[0].Options.SequenceEqual(need.Choices) ? questions : [];
    }

    /// <summary>The questions that a card draws: those of an open item on a hub that names <see cref="Feature"/>, else
    /// none, and the card is the card of before (an answered card is today's answered card, with no marks).</summary>
    public static IReadOnlyList<CardQuestion> Drawn(StoreState s, OwnerNeed need) =>
        need.IsOpen && s.Offers(Feature) ? Of(need) : [];

    /// <summary>Option <paramref name="index"/> of the first question ends the card (No): its press is the item's
    /// `choice`, and the card's last press.</summary>
    public static bool Ends(IReadOnlyList<CardQuestion> questions, int index) =>
        questions.Count > 0 && index >= 0 && index < questions[0].Options.Count && questions[0].Ends.Contains(questions[0].Options[index]);

    /// <summary>**The answer's text as the hub writes it** (hub.py need_step_answer): a line for each question pressed,
    /// "&lt;label&gt;: &lt;option&gt;", then his words at the question after them, "&lt;label&gt;: &lt;words&gt;". The card shows
    /// it while the answer waits and goes; the hub's own is the answer after that.</summary>
    public static string Lines(IReadOnlyList<CardQuestion> questions, IReadOnlyList<int> pressed, string? words = null)
    {
        var lines = pressed.Select((index, k) => $"{questions[k].Label}: {questions[k].Options[index]}").ToList();
        if (words is not null) lines.Add($"{questions[pressed.Count].Label}: {words}");
        return string.Join("\n", lines);
    }

    /// <summary><paramref name="words"/> are the hub's text of a press, not of his words: a line for each question with
    /// one of its options and a first that goes on, or the one line of an option of the first question that ends the
    /// card. The hub writes the answer as his message in the agent's chat too, and that message is no bubble of words
    /// (ChatPlaces.InTime).</summary>
    public static bool IsPress(IReadOnlyList<CardQuestion> questions, string words)
    {
        var lines = words.Split('\n');
        bool Line(int k, string line) => questions[k].Options.Any(o => line == $"{questions[k].Label}: {o}");
        if (lines.Length == 1) return questions[0].Ends.Any(o => lines[0] == $"{questions[0].Label}: {o}");
        return lines.Length == questions.Count && Enumerable.Range(0, lines.Length).All(k => Line(k, lines[k])) &&
               !questions[0].Ends.Any(o => lines[0] == $"{questions[0].Label}: {o}");
    }

    /// <summary>**Typed words as the hub compares them with an option's words** (hub.door_answer_words): the words folded
    /// by Python's str.casefold (<see cref="CaseFold"/>: "\ufb01" is "fi", the micro sign is the Greek mu, the sharp s is
    /// "ss"), then their letters and digits, with one space where marks, quotes, underscores or spaces stood between them,
    /// and no space at either end. The fold comes first, as in the hub, so a fold's own letters count as letters.
    /// app/vectors/answer-words.json holds the hub's own answers.</summary>
    public static string Words(string text)
    {
        var folded = new StringBuilder();
        foreach (var rune in text.EnumerateRunes()) folded.Append(CaseFold.Of(rune));
        var said = new StringBuilder();
        var gap = false;
        foreach (var rune in folded.ToString().EnumerateRunes())
        {
            if (!IsWordRune(rune))
            {
                gap = said.Length > 0;
                continue;
            }
            if (gap) said.Append(' ');
            gap = false;
            said.Append(rune.ToString());
        }
        return said.ToString();
    }

    /// <summary>A letter or a digit as Python's str.isalnum reads one (the rest of the pattern \w, the underscore, is a
    /// mark here, as in the hub's [\W_]).</summary>
    private static bool IsWordRune(Rune rune) => Rune.GetUnicodeCategory(rune) is
        UnicodeCategory.UppercaseLetter or UnicodeCategory.LowercaseLetter or UnicodeCategory.TitlecaseLetter or
        UnicodeCategory.ModifierLetter or UnicodeCategory.OtherLetter or UnicodeCategory.DecimalDigitNumber or
        UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber;

    /// <summary>**Typed words that are an option of the question at hand** go as that option's press, by the hub's own
    /// compare (<see cref="Words"/>; steps-build-design.md, section 2: "his own apps never show that refusal"): the index
    /// of that option, or null. An option of the first question that ends the card counts too: its press is the item's
    /// `choice`, where the hub would read his typed "No" as words.</summary>
    public static int? Typed(IReadOnlyList<CardQuestion> questions, int at, string typed)
    {
        if (at < 0 || at >= questions.Count) return null;
        var said = Words(typed);
        if (said.Length == 0) return null;
        for (var i = 0; i < questions[at].Options.Count; i++)
            if (Words(questions[at].Options[i]) == said) return i;
        return null;
    }

    /// <summary>The marks of a card with steps at question <paramref name="at"/>: the questions before it done, it at
    /// hand, the later ones waiting.</summary>
    public static ValueList<QuestionMark> Marks(IReadOnlyList<CardQuestion> questions, int at) =>
        ValueList.Of(questions.Select((q, k) => new QuestionMark(q.Label, k < at, k == at)));

    private static string? Text(JsonElement value, string name) =>
        value.TryGetProperty(name, out var field) && field.ValueKind == JsonValueKind.String ? field.GetString() : null;

    private static bool HasControl(string text) => text.Any(c => c < 32 || c == 127);

    /// <summary>A question's options as one answer each, or null, by the rules of <see cref="OwnerNeed.Choices"/>: two
    /// or more, none empty, no control character, and no two that say the same thing.</summary>
    private static List<string>? Choice(JsonElement step)
    {
        if (!step.TryGetProperty("options", out var listed) || listed.ValueKind != JsonValueKind.Array) return null;
        var options = new List<string>();
        var seen = new HashSet<string>();
        foreach (var option in listed.EnumerateArray())
        {
            if (option.ValueKind != JsonValueKind.String) return null;
            var label = option.GetString()!.Trim();
            if (label.Length == 0 || HasControl(label) || !seen.Add(label.ToLowerInvariant())) return null;
            options.Add(label);
        }
        return options.Count >= 2 ? options : null;
    }
}

/// <summary>**A click that is the second of a double click** (the Mac's SecondClick): the next request comes to hand under
/// the pointer as the first click answers the request at hand, and the next question of a card with steps comes under it
/// as the first click goes on, in a chat's card too (steps-build-design.md, section 5: "SecondClick also guards a press
/// that goes on, so a double click on Yes does not fall on step 2's first option"). A second click is Windows' own, by
/// the pointer's presses and not by when the window gets to the click: within its double-click time of the press before
/// it and within its double-click rectangle, so a quick press on another row goes. A press of the keyboard or of an
/// assistive app has no pointer press, and is never one. Each click of a run of quick clicks counts as a second
/// one. In a chat each card's parts have their own: a second click that falls on another card, or on a done mark, is not
/// caught there, and the 5 seconds of Undo of each answer cover it.</summary>
/// <param name="atHand">The parts of the request at hand on Needs you, which each answer leaves.</param>
/// <param name="time">Windows' double-click time, in microseconds.</param>
/// <param name="width">The width of Windows' double-click rectangle, in the pointer's points.</param>
/// <param name="height">The height of Windows' double-click rectangle, in the pointer's points.</param>
public sealed class SecondClick(bool atHand, Func<ulong> time, Func<double> width, Func<double> height)
{
    private (ulong At, double X, double Y)? pressed, lastPress;

    /// <summary>The card that the parts show has questions: a press can go on to the next one.</summary>
    public bool Questions { get; set; }

    /// <summary>The pointer pressed on a control that answers (its time in microseconds and its place).</summary>
    public void Pressed(ulong at, double x, double y) => pressed = (at, x, y);

    /// <summary>The click that comes now is the second of a double click: it does nothing.</summary>
    public bool Is()
    {
        var press = pressed;
        pressed = null;
        var previous = lastPress;
        lastPress = press;
        if (!(atHand || Questions) || press is not { } now || previous is not { } before || now.At < before.At) return false;
        return now.At - before.At < time() && Math.Abs(now.X - before.X) * 2 <= width() && Math.Abs(now.Y - before.Y) * 2 <= height();
    }
}
