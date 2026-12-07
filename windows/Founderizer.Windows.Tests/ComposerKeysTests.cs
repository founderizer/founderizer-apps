using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using Founderizer.Core;
using Founderizer.Windows.Pages;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>**The keys and the height of a composer** (<see cref="ComposerKeys"/>; the owner, 3 December 2026: "textarea on
/// agent chats should support SHIFT + ENTER for new lines (up to a max resize the textarea)"): the chat's box, a request's
/// answer box, Needs clarification and a task's guidance take Shift+Enter as a new line and grow with their lines, as the
/// Mac's composer; a page's one-line box keeps its Enter.</summary>
[TestClass]
public sealed class ComposerKeysTests
{
    private static WordsEdit EditOf(EnterPress press) => press.Edit ?? throw new AssertFailedException("Shift+Enter changed no words");

    /// <summary>Enter and Ctrl+Enter send (the handler reads no Ctrl, as before); Shift+Enter writes a new line where the
    /// caret stands, in its middle too, in the place of what is selected, with the caret after it. The bug: Shift+Enter
    /// sends his half-written message (every Enter was Send), or the new line goes to the end of his words and not to the
    /// caret, or the caret stays before the new line, so his next letter goes onto the line above.</summary>
    [TestMethod]
    public void EnterSendsAndShiftEnterMakesANewLineAtTheCaret()
    {
        Assert.AreEqual(new EnterPress(EnterDoes.Send), ComposerKeys.Enter(composer: true, shift: false, composing: false, 5, 0));

        var end = ComposerKeys.Enter(composer: true, shift: true, composing: false, 5, 0);
        Assert.AreEqual(EnterDoes.NewLine, end.Does);
        Assert.AreEqual("hello\n", EditOf(end).Apply("hello"));
        Assert.AreEqual(6, EditOf(end).Caret);

        var middle = ComposerKeys.Enter(composer: true, shift: true, composing: false, 2, 0);
        Assert.AreEqual("he\nllo", EditOf(middle).Apply("hello"));
        Assert.AreEqual(3, EditOf(middle).Caret);

        var selected = ComposerKeys.Enter(composer: true, shift: true, composing: false, 5, 6);
        Assert.AreEqual("hello\n", EditOf(selected).Apply("hello world"));
        Assert.AreEqual(6, EditOf(selected).Caret);
    }

    /// <summary>While an input method has text in the making (Pinyin, Korean, Japanese), its Enter is its own: it neither
    /// sends nor writes a new line, with Shift or not. The bug: the Enter that takes a Japanese word sends the message
    /// that it ends, half written, or adds a line under it.</summary>
    [TestMethod]
    public void AnInputMethodsEnterIsTheMethods()
    {
        Assert.AreEqual(new EnterPress(EnterDoes.Theirs), ComposerKeys.Enter(composer: true, shift: false, composing: true, 3, 0));
        Assert.AreEqual(new EnterPress(EnterDoes.Theirs), ComposerKeys.Enter(composer: true, shift: true, composing: true, 3, 0));
    }

    /// <summary>A held Enter sends once: in a box that takes lines, a repeat of a held plain Enter (Ctrl too) does
    /// nothing, and a held Shift+Enter writes a line at each repeat; a page box keeps its action at each repeat, as before.
    /// The bug (the PC readers of composer-newline, S1): he holds Enter in the quote's reply, the first press adds the
    /// quote and gives the keys to the chat's box, and the key's repeats send his half-written message from there.</summary>
    [TestMethod]
    public void AHeldEnterSendsOnceAndAHeldShiftEnterWritesLines()
    {
        Assert.AreEqual(new EnterPress(EnterDoes.Nothing), ComposerKeys.Enter(composer: true, shift: false, composing: false, 5, 0, held: true));
        Assert.AreEqual(new EnterPress(EnterDoes.Send), ComposerKeys.Enter(composer: true, shift: false, composing: false, 5, 0, held: false));
        Assert.AreEqual("hello\n", EditOf(ComposerKeys.Enter(composer: true, shift: true, composing: false, 5, 0, held: true)).Apply("hello"));
        Assert.AreEqual(new EnterPress(EnterDoes.Theirs), ComposerKeys.Enter(composer: true, shift: false, composing: true, 5, 0, held: true));
        Assert.AreEqual(new EnterPress(EnterDoes.Send), ComposerKeys.Enter(composer: false, shift: false, composing: false, 4, 0, held: true));
    }

    /// <summary>A quote's reply card opens just over the quoted words near the window's foot, 8 over them, and grows up as
    /// the reply gets lines, its foot where it was; where the card with its most lines fits under the words, it stands
    /// there and grows down. The bug (the PC readers of composer-newline, S1): its place over the words came from its most
    /// height, so the card of one line opened 54 pixels farther over the words than before this piece.</summary>
    [TestMethod]
    public void AQuotesReplyCardOpensJustOverTheWordsAndGrowsUp()
    {
        var most = 132 + 3 * ComposerKeys.Line(13.5);
        foreach (var height in new[] { 118.0, 136, most })
        {
            Assert.AreEqual(792.0, ComposerKeys.ReplyCardTop(800, 820, 900, height, most) + height, $"over the words, {height} high");
            Assert.AreEqual(128.0, ComposerKeys.ReplyCardTop(100, 120, 900, height, most), $"under the words, {height} high");
        }
        Assert.AreEqual(12.0, ComposerKeys.ReplyCardTop(60, 80, 200, 118, most), "never over the window's top");
    }

    /// <summary>A page's one-line box (Settings' address, the code of Add this PC) keeps its Enter, as before this change:
    /// every Enter is its action, Shift+Enter too, and never a new line. The bug: Shift+Enter writes a line break into an
    /// address or a code, which then fails to connect, or Enter there no longer connects.</summary>
    [TestMethod]
    public void APageBoxKeepsItsEnter()
    {
        foreach (var shift in new[] { false, true })
        {
            foreach (var composing in new[] { false, true })
            {
                Assert.AreEqual(new EnterPress(EnterDoes.Send), ComposerKeys.Enter(composer: false, shift, composing, 4, 0),
                                $"shift {shift}, composing {composing}");
            }
        }
    }

    /// <summary>A composer's words keep their place of one line at rest, also where WinUI's line is up to two pixels
    /// higher than the one reckoned, with room over and under them as the field grows; and the box shows its most lines,
    /// the Mac's (the chat's 10, a request's 8, a task's guidance 5, a quote's reply 4), each whole, and no more, where
    /// they scroll. The chat's composer (38 inside its edge, words of 14, 4 under the middle) and a request's box at hand
    /// (42, words of 15, 5); the heights of the chat's box with 1 to 9 lines, as a lane measured them. The bug: the field
    /// stands taller at rest than the approved pictures, or its words touch its edge as it grows; or the box's line comes
    /// from a TextBlock's, 2 pixels short, so the box stops a line early and cuts the first of his lines (measured on
    /// 3 December 2026: 10 lines in 170 pixels), or it never stops and covers the chat.</summary>
    [TestMethod]
    public void TheComposersWordsKeepTheirPlaceAndShowTheirMostLines()
    {
        foreach (var (rest, nudge, size, gap) in new[] { (38.0, 4.0, 14.0, 6.0), (42.0, 5.0, 15.0, 7.0) })
        {
            var line = ComposerKeys.Line(size);
            Assert.AreEqual(gap, ComposerKeys.Gap(rest, nudge, line), $"words of {size}");
            Assert.IsTrue(nudge + gap + (line + 2) + gap <= rest, $"words of {size}: a line two pixels higher fits at rest");
        }
        var measured = new[] { 19.0, 37, 56, 74, 93, 112, 130, 149, 168 };
        for (var lines = 1; lines <= measured.Length; lines++)
        {
            var most = ComposerKeys.BoxMost(ComposerKeys.Line(14), lines);
            // within half a pixel, as the box puts its lines on whole pixels
            Assert.IsTrue(most + 0.5 >= measured[lines - 1], $"{lines} lines of 14 show whole in {most}");
            Assert.IsTrue(most < measured[lines - 1] + 1, $"{lines} lines of 14: no part of the next line shows in {most}");
        }
    }

    /// <summary>**A chip's editor that is open stays open while the page draws again** (PC reader 1 of composer-newline,
    /// S3): a draw with the same quotes gives the same chips, and the box's panel never takes out a chip that stays, so its
    /// editor keeps the focus and his words; a changed quote gets a new chip, and another chat or task gets its own. The
    /// bug: each draw made new chips (at each change of the store: every 15 s in the sample's app, more often with a live
    /// hub), so the editor closed while he wrote in it and its lost focus saved his half reply; or the panel took each chip
    /// out and in again, which takes the focus all the same; or a quote of another chat took this chat's chip.</summary>
    [TestMethod]
    public void AnOpenChipEditorOutlivesAPageDraw()
    {
        var made = new List<string>();
        object Make(ChatQuote quote) { made.Add(quote.Quote); return new object(); }
        var keeper = new QuoteChipKeeper<object>();
        var (dates, plan, cost) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        var first = keeper.Views("agent:manager", new[] { new ChatQuote(dates, "the dates"), new ChatQuote(plan, "the plan", "Check it") }, Make);
        var panel = new Watched();
        QuoteChipKeeper<object>.Place(panel, first);
        CollectionAssert.AreEqual(first.ToList(), panel.ToList());

        // the store changed for another reason: the same quotes, in new records
        var again = keeper.Views("agent:manager", new[] { new ChatQuote(dates, "the dates"), new ChatQuote(plan, "the plan", "Check it") }, Make);
        Assert.AreSame(first[0], again[0], "the same quote keeps its chip");
        Assert.AreSame(first[1], again[1], "the same quote keeps its chip");
        panel.Changes.Clear();
        QuoteChipKeeper<object>.Place(panel, again);
        Assert.AreEqual("", string.Join(", ", panel.Changes), "a draw of the same quotes takes no chip out and puts none in");

        // his reply to the plan changed, and a new quote came before it
        var changed = keeper.Views("agent:manager", new[] { new ChatQuote(dates, "the dates"), new ChatQuote(cost, "the cost"),
                                                            new ChatQuote(plan, "the plan", "Check it\nand the dates") }, Make);
        Assert.AreSame(first[0], changed[0], "the quote that did not change keeps its chip");
        Assert.AreNotSame(first[1], changed[2], "a changed reply gets a new chip");
        QuoteChipKeeper<object>.Place(panel, changed);
        CollectionAssert.AreEqual(changed.ToList(), panel.ToList());
        Assert.IsFalse(panel.Removed.Any(view => ReferenceEquals(view, first[0])), "the chip that stays never left the panel");

        // another chat, with a quote of the same values
        var other = keeper.Views("agent:atlas", new[] { new ChatQuote(dates, "the dates") }, Make);
        Assert.AreNotSame(first[0], other[0], "another chat makes its own chip");
        CollectionAssert.AreEqual(new[] { "the dates", "the plan", "the cost", "the plan", "the dates" }, made);
    }

    /// <summary>A panel's children that write down each chip that goes out or comes in.</summary>
    private sealed class Watched : Collection<object>
    {
        public List<string> Changes { get; } = new();
        public List<object> Removed { get; } = new();
        protected override void RemoveItem(int index) { Removed.Add(this[index]); Changes.Add($"out {index}"); base.RemoveItem(index); }
        protected override void InsertItem(int index, object item) { Changes.Add($"in {index}"); base.InsertItem(index, item); }
        protected override void SetItem(int index, object item) { Removed.Add(this[index]); Changes.Add($"set {index}"); base.SetItem(index, item); }
        protected override void ClearItems() { Removed.AddRange(this); Changes.Add("clear"); base.ClearItems(); }
    }
}
