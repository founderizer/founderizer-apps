using System;
using System.Collections.Generic;
using Founderizer.Core;

namespace Founderizer.Windows.Pages;

/// <summary>What a press of Enter does in a field (<see cref="ComposerKeys.Enter"/>).</summary>
internal enum EnterDoes
{
    /// <summary>Nothing of the field's: an input method's text in the making takes its own Enter (Pinyin, Korean,
    /// Japanese), as on the Mac.</summary>
    Theirs,
    /// <summary>The words go (Send, or a page box's own action).</summary>
    Send,
    /// <summary>A new line at the caret (<see cref="EnterPress.Edit"/>).</summary>
    NewLine,
    /// <summary>Nothing: a repeat of a held plain Enter in a box that takes lines. Its first press sent (or added the
    /// quote, or saved the chip's reply), and its repeats, which can go on into the composer that then has the keys, send
    /// none of his words, as on the Mac ("nothing for a repeat of a plain Return").</summary>
    Nothing,
}

/// <summary>A change of a field's words: the <see cref="Length"/> characters at <see cref="Start"/> become
/// <see cref="Insert"/>, and the caret stands at <see cref="Caret"/>, with nothing selected.</summary>
internal readonly record struct WordsEdit(int Start, int Length, string Insert, int Caret)
{
    /// <summary>These words after the change.</summary>
    public string Apply(string words) => string.Concat(words.AsSpan(0, Start), Insert, words.AsSpan(Start + Length));
}

/// <summary>A press of Enter: what it does, and for a new line the change of the words.</summary>
internal readonly record struct EnterPress(EnterDoes Does, WordsEdit? Edit = null);

/// <summary>**The keys and the height of a composer** (the chat's box, a request's answer box, Needs clarification, a
/// task's guidance, a quote's reply; the owner, 3 December 2026: "textarea on agent chats should support SHIFT + ENTER for new lines (up to
/// a max resize the textarea)"), as the Mac's <c>ComposerCapsule</c>: Enter sends, Shift+Enter makes a new line at the
/// caret, and the field grows with its lines up to its most, then scrolls. A one-line box of a page (Settings' address,
/// the code of Add this PC) keeps its one line, and Enter is its action, with Shift or not.</summary>
internal static class ComposerKeys
{
    /// <summary>The new line that Shift+Enter writes. WinUI's text box keeps it as "\r", one character as this one, and its
    /// words reach the store with "\n" (<c>BoxDraft.Lines</c>).</summary>
    public const string NewLine = "\n";

    /// <summary>What Enter does: in a composer, Shift+Enter makes a new line in the place of what is selected
    /// (<paramref name="start"/>, <paramref name="length"/>), also at each repeat of a held press, plain Enter and
    /// Ctrl+Enter send, but a repeat of a held one (<paramref name="held"/>) does nothing, and Enter of an input method's
    /// text in the making is the method's; in a page box, every Enter is the box's action, as before.</summary>
    public static EnterPress Enter(bool composer, bool shift, bool composing, int start, int length, bool held = false)
    {
        if (!composer) return new EnterPress(EnterDoes.Send);
        if (composing) return new EnterPress(EnterDoes.Theirs);
        if (!shift) return new EnterPress(held ? EnterDoes.Nothing : EnterDoes.Send);
        return new EnterPress(EnterDoes.NewLine, new WordsEdit(start, length, NewLine, start + NewLine.Length));
    }

    /// <summary>The room over and under a composer's words: the field's line is <paramref name="rest"/> high at rest, and
    /// its words, one <paramref name="line"/> high, stand where they stood in one line, <paramref name="nudge"/> under the
    /// middle (<c>FieldLook.Nudge</c>). One pixel less on each side, so that a box whose line is up to two pixels
    /// higher than the measured one keeps the field's height at rest.</summary>
    public static double Gap(double rest, double nudge, double line) => Math.Max(0, Math.Floor((rest - nudge - line) / 2) - 1);

    /// <summary>**The height of one line of words in WinUI's text box**, for words of <paramref name="fontSize"/> in the
    /// app's font (Segoe UI Variable Text): the font's line spacing, 4/3 of the size. Measured on a lane (3 December
    /// 2026): the chat's box, words of 14, stands 19, 37, 56, 74, 93, 112, 130, 149 and 168 high with 1 to 9 lines, 18.6
    /// for each line. A TextBlock's line of "Ag" is 17 high: a most height of 10 of those (170) cut the box's tenth
    /// line.</summary>
    public static double Line(double fontSize) => fontSize * 4 / 3;

    /// <summary>The most height of a composer's words: <paramref name="most"/> lines of <paramref name="line"/>; more lines
    /// scroll. <c>Field</c> gives it to WinUI's box as its most height, with the line at least one line high at rest, and
    /// its words <see cref="Gap"/> from its top and its foot, so the line grows by one line for each line of his words.</summary>
    public static double BoxMost(double line, int most) => most * line;

    /// <summary>**Where a quote's reply card stands**: its top in the window, for quoted words from
    /// <paramref name="wordsTop"/> to <paramref name="wordsBottom"/> in a window <paramref name="window"/> high. Under the
    /// words when the card with a reply of its most lines (<paramref name="most"/> high) fits there, and it grows down;
    /// else over them, its foot 8 over the words from its <paramref name="height"/> now, so it opens just over them with
    /// a reply of one line and grows up as the reply gets lines (the PC readers of composer-newline, S1: a top for the
    /// most height opened the card 54 pixels farther over the words than before).</summary>
    public static double ReplyCardTop(double wordsTop, double wordsBottom, double window, double height, double most)
    {
        var below = wordsBottom + 8;
        return below + most <= window - 12 ? below : Math.Max(12, wordsTop - height - 8);
    }
}

/// <summary>**The quote chips of one box across the page's draws** (PC reader 1 of composer-newline, S3): a draw keeps the
/// view of each quote that did not change (the same Id, words and reply), so a chip's editor that is open stays open with
/// his words while the store changes for other reasons (the sample's app every 15 s, a live hub more often). A changed quote
/// gets a new view, and so does each quote after the box's <c>key</c> changed (the page shows another chat or task).</summary>
internal sealed class QuoteChipKeeper<TView> where TView : class
{
    private Dictionary<ChatQuote, TView> views = new();
    private string key = "";

    /// <summary>The views of <paramref name="quotes"/> in their order: the view of each quote that the last draw of this
    /// <paramref name="key"/> showed, and a new one (<paramref name="make"/>) for the others.</summary>
    public IReadOnlyList<TView> Views(string key, IReadOnlyList<ChatQuote> quotes, Func<ChatQuote, TView> make)
    {
        if (key != this.key) (views, this.key) = (new(), key);
        var next = new Dictionary<ChatQuote, TView>();
        var shown = new List<TView>(quotes.Count);
        foreach (var quote in quotes)
        {
            if (next.ContainsKey(quote)) continue;
            var view = views.TryGetValue(quote, out var kept) ? kept : make(quote);
            next[quote] = view;
            shown.Add(view);
        }
        views = next;
        return shown;
    }

    /// <summary>Makes a panel's children (<paramref name="shown"/>) <paramref name="next"/>, and never takes out a view that
    /// stays in its place: a view that leaves the panel loses the focus, and the chip's editor saves and closes at that.
    /// Only the views that went come out, and the new ones go in at their place.</summary>
    public static void Place(IList<TView> shown, IReadOnlyList<TView> next)
    {
        var stays = new HashSet<TView>(next, ReferenceEqualityComparer.Instance);
        for (var i = shown.Count - 1; i >= 0; i--)
            if (!stays.Contains(shown[i])) shown.RemoveAt(i);
        for (var i = 0; i < next.Count; i++)
        {
            if (i < shown.Count && ReferenceEquals(shown[i], next[i])) continue;
            // a kept view out of its order (only when the store changes the quotes' order) moves
            for (var j = i + 1; j < shown.Count; j++)
                if (ReferenceEquals(shown[j], next[i])) { shown.RemoveAt(j); break; }
            shown.Insert(i, next[i]);
        }
    }
}
