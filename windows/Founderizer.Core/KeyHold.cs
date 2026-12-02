using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Linq;

namespace Founderizer.Core;

/// <summary>**The hold of words that look like a key, over a box that the owner writes in** (the Mac's KeyHoldBanner, in
/// the chat's composer, a request's answer box and the field of Needs clarification; UI-PATTERNS.md): while the box's
/// words hold what looks like a key (<see cref="KeyInText"/>), they do not go, Send stands down, and the hold asks him
/// what to do. "Keep it" (<see cref="OwnerStore.KeepKey"/>) lets those words go, and no second question comes while the
/// key stays in the box. Such words are never kept in the drafts' file, also after "Keep it".
///
/// **On a hub that keeps secrets** (owner features <c>secrets</c> and <c>secret_grants</c>, the Mac's
/// <c>SecretEntryView.isOffered</c>) the hold has the Mac's second button, "Save it as a secret", which takes the key out
/// of his words and into the secure form, and its line says so. **The hold of a paste** (<see cref="Paste"/>, the Mac's
/// <c>KeyPasteGuard</c>, PC piece U5d): Ctrl+V with what looks like a key on the clipboard pastes nothing, and the hold
/// asks him; "Paste it anyway" pastes it and lets it go, as "Keep it" does. A hub without the form has the text hold of
/// before, with "Keep it" alone and a line that names no vault, and no hold of a paste.</summary>
public sealed record KeyHoldModel
{
    /// <summary>The hold of a paste that did not happen; false for words in the box.</summary>
    public bool Paste { get; init; }
    /// <summary>The hub keeps secrets: "Save it as a secret" stands.</summary>
    public bool Saves { get; init; }
    /// <summary>The hold's first line, the Mac's.</summary>
    public string Words => Paste ? "That looks like a key, so it was not pasted." : "This message holds what looks like a key.";
    /// <summary>Its second line, in the muted colour: who would have the key, and where it goes as a secret.</summary>
    public string Line { get; init; } = "";
    /// <summary>The button that lets the key go as he wrote it.</summary>
    public string KeepWords => Paste ? "Paste it anyway" : "Keep it";
    /// <summary>The button that saves the key as a secret, or null where the hub keeps none.</summary>
    public string? SaveWords => Saves ? "Save it as a secret" : null;
    /// <summary>What an assistive app reads for the hold.</summary>
    public string Spoken => Words + " " + Line;

    /// <summary>The Mac's second line of a message, whole where the hub keeps secrets.</summary>
    public static string LineOf(string agent, bool saves) => saves
        ? $"In a message, {agent} and its transcripts would have it. Saved as a secret, it goes straight into the vault, and {agent} gets only its name."
        : $"In a message, {agent} and its transcripts would have it.";
}

/// <summary>**The text with what looks like a key taken out of it, and that key** (the Mac's <c>KeyCut</c>): the two parts of
/// "Save it as a secret". The key goes into the secure form and nowhere else; the rest stays in his box.</summary>
public static class KeyCut
{
    /// <summary>The Mac's limit of a clipboard's text that the guard of a paste reads: a longer one is no key here.</summary>
    public const int Most = 100_000;

    /// <summary>The words without their first key, two spaces made one and the ends trimmed, and that key; null for words
    /// with no key.</summary>
    public static (string Words, string Key)? Split(string text)
    {
        if (KeyInText.First(text) is not { } found) return null;
        var rest = text.Remove(found.Start, found.Length).Replace("  ", " ").Trim(' ', '\t');
        return (rest, text.Substring(found.Start, found.Length));
    }

    /// <summary>The key of a clipboard's text, read at the moment of his choice; nothing of it was kept before. Null for a
    /// text over 100,000 characters (the Mac's limit) or with no key.</summary>
    public static string? Of(string? clipboard) =>
        clipboard is { Length: <= Most } text && Split(text) is { } cut ? cut.Key : null;

    /// <summary>The guard of a paste reads a text up to the Mac's 100,000 characters, and holds it when it has a key.</summary>
    public static bool Holds(string? clipboard) => clipboard is { Length: <= Most } text && KeyInText.Contains(text);
}

/// <summary>The boxes that the hold watches, by the names of their files' composers, and the hold of one box.</summary>
public static class KeyHold
{
    /// <summary>A chat's composer.</summary>
    public static string Chat(string agent) => "agent:" + agent;
    /// <summary>A request's answer box.</summary>
    public static string Answer(long need) => "need:" + need;
    /// <summary>The field of Needs clarification under a request.</summary>
    public static string Talk(long need) => "talk:" + need;

    /// <summary>The hold over <paramref name="box"/>, whose words go to <paramref name="agent"/>, or null while it holds
    /// nothing: its words hold no key, or he chose to keep it.</summary>
    public static KeyHoldModel? Of(StoreState s, string box, string text, string agent) =>
        s.HoldsKey(box, text)
            ? new KeyHoldModel { Saves = SavesKeys(s), Line = KeyHoldModel.LineOf(s.Names.Label(agent), SavesKeys(s)) }
            : null;

    /// <summary>The hold of a paste of a key into a box whose words go to <paramref name="agent"/> (PC piece U5d): only where
    /// the hub keeps secrets, as the Mac's guard of a paste watches a box only then.</summary>
    public static KeyHoldModel? Pasted(StoreState s, string agent) =>
        SavesKeys(s) ? new KeyHoldModel { Paste = true, Saves = true, Line = KeyHoldModel.LineOf(s.Names.Label(agent), true) } : null;

    /// <summary>The hub keeps secrets, so the secure form can take a key (the Mac's <c>SecretEntryView.isOffered</c>).</summary>
    public static bool SavesKeys(StoreState s) => s.Offers("secrets") && s.Offers("secret_grants");

    /// <summary>The words of a box in the state, or null for a name that is no box.</summary>
    internal static string? TextOf(StoreState s, string box)
    {
        if (box.StartsWith("agent:", StringComparison.Ordinal))
            return ChatQuote.OwnerTypedText(s.QuotesFor(box), s.Drafts.GetValueOrDefault(box[6..], ""));
        if (box.StartsWith("need:", StringComparison.Ordinal) && long.TryParse(box.AsSpan(5), out var need))
            return s.AnswerDrafts.GetValueOrDefault(need, "");
        if (box.StartsWith("talk:", StringComparison.Ordinal) && long.TryParse(box.AsSpan(5), out var card))
            return s.ClarifyDrafts.GetValueOrDefault(card, "");
        return null;
    }

    /// <summary>The state after a change: "Keep it" only for the boxes whose words still hold a key (a box whose words hold
    /// none, because he took the key out or it went, asks again for the next one, as the Mac's keyAllowed ends), and the
    /// drafts out of the file only while their box is not empty (<see cref="StoreState.KeyDrafts"/>).</summary>
    public static StoreState Tidy(StoreState s)
    {
        if (s.KeysKept.Count > 0 && !s.KeysKept.All(box => TextOf(s, box) is { } text && KeyInText.Contains(text)))
            s = s with { KeysKept = s.KeysKept.Where(box => TextOf(s, box) is { } text && KeyInText.Contains(text)).ToImmutableHashSet() };
        if (s.KeyDrafts.Count > 0 && !s.KeyDrafts.All(box => TextOf(s, box) is { Length: > 0 }))
            s = s with { KeyDrafts = s.KeyDrafts.Where(box => TextOf(s, box) is { Length: > 0 }).ToImmutableHashSet() };
        return s;
    }
}
