using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;

namespace Founderizer.Core;

public sealed partial class OwnerStore
{
    /// <summary>**A press of option <paramref name="choice"/> of question <paramref name="question"/> on a card with
    /// steps** (owner feature `need_steps`; steps-build-design.md, section 5): the card in a chat and the request at hand
    /// on Needs you call it. A press that goes on shows the next question at once, sends nothing, holds nothing and is no
    /// answer; it takes his words out of the card's box, so that words typed at one question never go as the next one's.
    /// The last press goes as every answer goes, with its 5 seconds of Undo (<see cref="Hold"/>): an option of the last
    /// question sends the index of each question (`steps`), and an option of the first that ends the card (No) sends the
    /// item's `choice`. A press of a question that is not the one at hand does nothing: it is a click of a draw before the
    /// last press, such as the second click of a double click on Yes (<see cref="SecondClick"/> keeps that one in the
    /// window too). A card that draws no questions takes the press of before (<see cref="Hold"/>).
    ///
    /// His words leave the store's draft in the same change as the press (the readers' round 1): a window draws each
    /// change, and a draw of the next question with the words of the one before loads them into the box
    /// (<see cref="AnswerBoxLoad"/>), where a later change of the draft alone loads nothing, so they would go as the next
    /// question's answer. <paramref name="place"/>: the page where he pressed it (<see cref="HeldAnswer.Place"/>), for the
    /// last press's hold.</summary>
    public void PressQuestion(long need, int question, int choice, Page? place = null)
    {
        var s = State;
        if (s.Hub is not { } hub || s.Fleet is not { } fleet || fleet.Needs.FirstOrDefault(n => n.Id == need && n.IsOpen) is not { } item)
            return;
        var questions = CardQuestions.Drawn(s, item);
        if (questions.Count == 0)
        {
            Hold(need, CardAnswer.Option(choice), place);
            return;
        }
        // a folded card takes no press: his answer waits on it, goes, or went
        if (s.HeldOn(need) is not null || s.AnswersTaken.ContainsKey(need) ||
            s.Pending is { NeedId: { } waiting, Refusal: null } && waiting == need)
            return;
        var pressed = s.PressedOn(need);
        if (question != pressed.Count || question >= questions.Count || choice < 0 || choice >= questions[question].Options.Count)
            return;
        if (question == 0 && CardQuestions.Ends(questions, choice))
        {
            Hold(need, CardAnswer.Option(choice), place);
            return;
        }
        if (question == questions.Count - 1)
        {
            Hold(need, CardAnswer.Questions(pressed.Append(choice)), place);
            return;
        }
        Update(x => x.PressedOn(need).Count != question ? x : x with
        {
            Presses = x.Presses.SetItem(need, new QuestionPresses(hub, fleet.Db, ValueList.Of(pressed.Append(choice)))),
            AnswerDrafts = x.AnswerDrafts.Remove(need),
        });
        KeepDrafts();
    }

    /// <summary>**A press of a done mark goes back to its question** (steps-build-design.md, section 5): the presses of
    /// that question and of the ones after it go, so no option shows as chosen there. His words leave the box in the
    /// same change, as at a press that goes on: words typed at a later question never go as an earlier one's answer (the
    /// readers' round 1). A later mark, and the mark at hand, do nothing; nor does a mark of a card whose answer waits
    /// with Undo or went.</summary>
    public void BackTo(long need, int question)
    {
        var went = false;
        Update(x =>
        {
            var pressed = x.PressedOn(need);
            if (question < 0 || question >= pressed.Count || x.HeldOn(need) is not null || x.AnswersTaken.ContainsKey(need))
                return x;
            went = true;
            return x with
            {
                Presses = x.Presses.SetItem(need, x.Presses[need] with { Pressed = ValueList.Of(pressed.Take(question)) }),
                AnswerDrafts = x.AnswerDrafts.Remove(need),
            };
        });
        if (went) KeepDrafts();
    }

    /// <summary>The whole press of a card with steps, as it goes after its wait: one index for each question, and the
    /// hub's lines as the request's words, which go nowhere.</summary>
    private Task<string?> SendQuestionsAsync(long need, IReadOnlyList<int> pressed)
    {
        var item = State.Fleet?.Needs.FirstOrDefault(n => n.Id == need);
        IReadOnlyList<CardQuestion> questions = item is null ? [] : CardQuestions.Drawn(State, item);
        if (item is null || questions.Count != pressed.Count || CardQuestions.Ends(questions, pressed[0]) ||
            pressed.Select((index, k) => index < 0 || index >= questions[k].Options.Count).Any(bad => bad))
            return NoWrite;
        return WriteAsync(CardQuestions.Lines(questions, pressed), needId: need, recipient: item.By,
                          steps: pressed.Select(i => (long)i).ToList());
    }
}
