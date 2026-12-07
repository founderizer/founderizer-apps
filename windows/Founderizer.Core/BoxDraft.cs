using System;

namespace Founderizer.Core;

/// <summary>**A box of the window and the store's draft of it.** On the Mac the box IS the draft (its composer binds the
/// store's draft); on the PC the box is a text box of its own, which gives each of its texts to the store's draft as he
/// types (SetDraft). So the store's own change of the draft reaches the box here: at each change of the store, the box
/// shows the store's draft again when the store changed it after the box's last give and the box still holds what it
/// gave. That is how a Send's words leave the box: the store takes them once the outbox has them (OwnerStore's Queue),
/// also the words that he typed while a file went up again, also in a box that a new page made during the Send. A Send
/// that stops before keeps them (the draft did not change). A state older than the box's last give changes nothing: a
/// key that he typed after it stays. **A text that the page put in the box is no text of his** (the readers' round 2 of
/// win-keep-words): its echo (the box's change event) gives nothing back, so a draft that the store took between that
/// draw and the echo stays taken, and a page that opens writes no draft. One page's box has one of these.</summary>
public sealed class BoxDraft
{
    private string given = "";
    private long givenAt;

    /// <summary>The page left the window (its Unloaded; false again at its Loaded): its box gives nothing more to the
    /// draft, and the end of a Send that it started changes nothing in it.</summary>
    public bool Gone { get; set; }

    /// <summary>His <paramref name="text"/> in the box goes to the store's draft by <paramref name="give"/>, which gives
    /// back the store's version after its own change, unless the box's last give was that text (the echo of a text that
    /// the page put in the box, or a Send's give of words that went to the draft as he typed them).</summary>
    public void Give(string text, Func<string, long> give)
    {
        text = Lines(text);
        if (Gone || text == given) return;
        var at = give(text);
        given = text;
        givenAt = at;
    }

    /// <summary>The page put <paramref name="text"/> in the box from the state of version <paramref name="version"/> (its
    /// first draw): it counts as the box's last give.</summary>
    public void Showed(string text, long version)
    {
        given = Lines(text);
        givenAt = version;
    }

    /// <summary>The words that the box shows now for the store's <paramref name="draft"/> in the state of version
    /// <paramref name="version"/>, or null to leave the box as it is (<see cref="Shows"/>). The words that it shows count
    /// as the box's last give.</summary>
    public string? Take(string box, string draft, long version)
    {
        if (Gone || Shows(Lines(box), given, givenAt, Lines(draft), version) is not { } shown) return null;
        Showed(shown, version);
        return shown;
    }

    /// <summary>The words that the box shows now, or null to leave it as it is: <paramref name="draft"/>, the store's
    /// draft in a state of version <paramref name="version"/>, when that state is newer than the box's last give
    /// (<paramref name="given"/>, in the state of version <paramref name="givenAt"/>), the draft is not what the box gave,
    /// and the box still holds what it gave (<paramref name="box"/>).</summary>
    public static string? Shows(string box, string given, long givenAt, string draft, long version) =>
        version > givenAt && draft != given && box == given ? draft : null;

    /// <summary>**His words with each line ended by "\n"**, as the store keeps them and the hub gets them, as on the Mac and
    /// the iPhone. A composer of the PC takes new lines (Shift+Enter, a paste), and WinUI's text box gives each one as
    /// "\r"; a pasted line end can come as "\r\n". The hub's own change takes only "\r\n" (Outbox.NormalizedOwnerText).
    /// Each text that the box gives, shows or holds goes through this, so a box's "\r" lines equal the store's "\n"
    /// draft.</summary>
    public static string Lines(string text) => text.Replace("\r\n", "\n").Replace('\r', '\n');
}
