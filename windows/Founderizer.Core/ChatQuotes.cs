using System;
using System.Collections.Generic;
using System.Linq;

namespace Founderizer.Core;

/// <summary>One quoted excerpt from an agent's reply and the owner's inline reply to it (the Mac's <c>ChatQuote</c> in
/// FleetCore; owner's approval of 2 December 2026: <c>chat-quote-reply-2026-12-02</c>).</summary>
public sealed record ChatQuote(Guid Id, string Quote, string Reply = "")
{
    /// <summary>Creates a quote when <paramref name="quote"/> holds visible characters; null for empty or whitespace-only
    /// selections. His reply keeps its lines, each ending in "\n" (<see cref="BoxDraft.Lines"/>).</summary>
    public static ChatQuote? Make(string quote, string reply = "", Guid? id = null)
    {
        var clean = NormalizeExcerpt(quote);
        return clean.Length == 0 ? null : new ChatQuote(id ?? Guid.NewGuid(), clean, BoxDraft.Lines(reply).Trim());
    }

    /// <summary>Collapses internal line breaks and repeated whitespace into single spaces so one highlighted passage
    /// stays one <c>&gt; …</c> block and one compact chip line.</summary>
    public static string NormalizeExcerpt(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        return string.Join(" ", raw.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
    }

    /// <summary>Composes staged quote chips and the main composer's message into the final Markdown text sent to the
    /// hub, matching FleetCore's <c>ChatQuote.compose(_:message:)</c> byte for byte.</summary>
    public static string Compose(IReadOnlyList<ChatQuote>? quotes, string message)
    {
        var overall = (message ?? "").Trim();
        if (quotes is not { Count: > 0 }) return overall;
        var valid = quotes.Where(q => !string.IsNullOrWhiteSpace(q.Quote)).ToList();
        if (valid.Count == 0) return overall;
        if (valid.Count == 1 && string.IsNullOrWhiteSpace(valid[0].Reply) && overall.Length > 0)
            return $"> {valid[0].Quote}\n{overall}";
        var blocks = valid.Select(item =>
        {
            var note = item.Reply.Trim();
            return note.Length == 0 ? $"> {item.Quote}" : $"> {item.Quote}\n{note}";
        });
        var body = string.Join("\n\n", blocks);
        return overall.Length == 0 ? body : $"{body}\n\n{overall}";
    }

    /// <summary>The words that the owner typed themselves (inline replies plus the main message), without quoted agent
    /// text, so <see cref="KeyHold"/> catches secrets typed in an inline reply without firing on agent words.</summary>
    public static string OwnerTypedText(IReadOnlyList<ChatQuote>? quotes, string message)
    {
        var parts = new List<string>();
        if (quotes is not null)
        {
            foreach (var item in quotes)
            {
                var reply = item.Reply.Trim();
                if (reply.Length > 0) parts.Add(reply);
            }
        }
        var overall = (message ?? "").Trim();
        if (overall.Length > 0) parts.Add(overall);
        return string.Join("\n", parts);
    }
}
