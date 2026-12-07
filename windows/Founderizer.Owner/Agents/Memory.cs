using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using Founderizer.Core;

namespace Founderizer.Owner.Agents;

/// <summary>What kind of lesson one is. A kind this app does not know yet decodes as <see cref="Other"/> and is drawn
/// as a lesson, with no mark of its own: a newer hub must never make the whole list unreadable.</summary>
public readonly struct MemoryKind : IEquatable<MemoryKind>
{
    public enum KindTag { Lesson = 0, DeadEnd = 1, Other = 2 }

    private readonly string? otherRaw;

    public KindTag Tag { get; }

    public string Raw => Tag switch
    {
        KindTag.Lesson => "lesson",
        KindTag.DeadEnd => "dead_end",
        _ => otherRaw ?? "",
    };

    private MemoryKind(KindTag tag, string? otherRaw = null)
    {
        Tag = tag;
        this.otherRaw = otherRaw;
    }

    public static MemoryKind Lesson { get; } = new(KindTag.Lesson);

    /// <summary>What did NOT work: a dated observation about somebody else's system, with what it cost and how to test
    /// cheaply whether the wall still stands.</summary>
    public static MemoryKind DeadEnd { get; } = new(KindTag.DeadEnd);

    public static MemoryKind Other(string raw) => new(KindTag.Other, raw);

    public bool IsLesson => Tag == KindTag.Lesson;
    public bool IsDeadEnd => Tag == KindTag.DeadEnd;
    public bool IsOther => Tag == KindTag.Other;

    public static MemoryKind Parse(string raw) => raw switch
    {
        "lesson" => Lesson,
        "dead_end" => DeadEnd,
        _ => Other(raw),
    };

    public bool Equals(MemoryKind other) =>
        Tag == other.Tag && (Tag != KindTag.Other || string.Equals(Raw, other.Raw, StringComparison.Ordinal));

    public override bool Equals(object? obj) => obj is MemoryKind other && Equals(other);

    public override int GetHashCode() =>
        Tag == KindTag.Other ? HashCode.Combine(Tag, StringComparer.Ordinal.GetHashCode(Raw)) : (int)Tag;

    public static bool operator ==(MemoryKind left, MemoryKind right) => left.Equals(right);
    public static bool operator !=(MemoryKind left, MemoryKind right) => !left.Equals(right);

    public override string ToString() => Raw;
}

/// <summary>The category of one mark of news the hub has about a lesson.</summary>
public enum MemoryNews
{
    DeadEnd,
    Stale,
    Contradicted,
}

/// <summary>One mark of a lesson's row: news the hub has about it, and nothing that is fine.</summary>
public readonly record struct LessonNews(MemoryNews Kind, int Count = 0)
{
    public static LessonNews DeadEnd { get; } = new(MemoryNews.DeadEnd);
    public static LessonNews Stale { get; } = new(MemoryNews.Stale);
    public static LessonNews Contradicted(int times) => new(MemoryNews.Contradicted, times);

    /// <summary>The words behind the mark: its hover text and its accessibility label.</summary>
    public string Words => Kind switch
    {
        MemoryNews.DeadEnd => "Dead end",
        MemoryNews.Stale => "Stale",
        MemoryNews.Contradicted => Count > 1 ? $"Contradicted {Count} times" : "Contradicted",
        _ => "",
    };
}

/// <summary>One lesson that stands (<c>GET /ui/memory/&lt;agent&gt;</c>). The words are the agent's own and untrusted:
/// they are display text and nothing else. The lesson itself (<see cref="Id"/> and <see cref="Text"/>) is required;
/// every mark of evidence is read leniently so a hub that adds, drops or retypes one never makes the list unreadable.</summary>
[JsonConverter(typeof(MemoryLessonJsonConverter))]
public sealed record MemoryLesson(
    long Id,
    string Text,
    MemoryKind Kind = default,
    string About = "",
    string? Prevents = null,
    double? At = null,
    long? Task = null,
    int Contradicted = 0,
    double? ContradictedAt = null,
    bool Stale = false,
    int Held = 0,
    double? HeldUntil = null,
    int? CostMinutes = null,
    string? Recheck = null)
{
    /// <summary>What the hub has news about, in the order a row draws it from left to right; empty for a lesson with
    /// nothing to tell, which shows no mark at all.</summary>
    [JsonIgnore]
    public IReadOnlyList<LessonNews> News
    {
        get
        {
            var said = new List<LessonNews>(3);
            if (Kind == MemoryKind.DeadEnd) said.Add(LessonNews.DeadEnd);
            if (Stale) said.Add(LessonNews.Stale);
            if (Contradicted > 0) said.Add(LessonNews.Contradicted(Contradicted));
            return said;
        }
    }
}

/// <summary>An agent's own memory (owner feature `agent_memory`, <c>GET /ui/memory/&lt;agent&gt;</c>): the lessons it
/// keeps for its own next sessions, newest first, with how many stand in all.</summary>
public sealed record AgentMemory(
    string Db,
    string Agent,
    int Total,
    IReadOnlyList<MemoryLesson> Lessons)
{
    /// <summary><c>ui_features</c> of a hub that serves the lessons.</summary>
    public const string Feature = "agent_memory";

    /// <summary>What breaks the hub's contract for this reading, or null when it is valid.</summary>
    public string? Problem(string database, string agent)
    {
        if (Db != database) return "the memory is of another generation";
        if (Agent != agent) return "the memory is of another agent";
        if (Total < Lessons.Count) return "the total lesson count is smaller than the returned list";
        if (Lessons.Count > 4096) return "more than 4096 lessons";
        if (Lessons.Any(l => l is null)) return "a lesson entry is null";
        if (!Lessons.All(l => l.Id > 0)) return "a lesson has a non-positive id";
        if (Lessons.Select(l => l.Id).Distinct().Count() != Lessons.Count) return "two lessons have one id";
        return null;
    }

    /// <summary>Validates this reading against <paramref name="database"/> and <paramref name="agent"/>, throwing
    /// <see cref="HubException"/> on failure.</summary>
    public void Validate(string database, string agent)
    {
        if (Problem(database, agent) is { } why) throw HubException.InvalidResponse($"GET /ui/memory/{agent}", why);
    }
}

/// <summary>Reflection-free lenient JSON converter for <see cref="MemoryLesson"/>, matching FleetCore's <c>Memory.swift</c>.</summary>
internal sealed class MemoryLessonJsonConverter : JsonConverter<MemoryLesson>
{
    public override bool HandleNull => true;

    public override MemoryLesson Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.StartObject)
            throw new JsonException("a memory lesson must be a JSON object");
        using var document = JsonDocument.ParseValue(ref reader);
        var root = document.RootElement;
        if (!root.TryGetProperty("id", out var idEl) || idEl.ValueKind != JsonValueKind.Number || !idEl.TryGetInt64(out var id))
            throw new JsonException("a memory lesson requires an integer id");
        if (!root.TryGetProperty("text", out var textEl) || textEl.ValueKind != JsonValueKind.String || textEl.GetString() is not { } text)
            throw new JsonException("a memory lesson requires a text string");

        var kind = MemoryKind.Lesson;
        if (root.TryGetProperty("kind", out var kindEl) && kindEl.ValueKind != JsonValueKind.Null)
            kind = kindEl.ValueKind == JsonValueKind.String ? MemoryKind.Parse(kindEl.GetString()!) : MemoryKind.Other("");

        return new MemoryLesson(
            Id: id,
            Text: text,
            Kind: kind,
            About: TryString(root, "about") ?? "",
            Prevents: TryString(root, "prevents"),
            At: TryFiniteDouble(root, "at"),
            Task: TryInt64(root, "task"),
            Contradicted: TryInt32(root, "contradicted") ?? 0,
            ContradictedAt: TryFiniteDouble(root, "contradicted_at"),
            Stale: TryBool(root, "stale") ?? false,
            Held: TryInt32(root, "held") ?? 0,
            HeldUntil: TryFiniteDouble(root, "held_until"),
            CostMinutes: TryInt32(root, "cost_minutes"),
            Recheck: TryString(root, "recheck"));
    }

    public override void Write(Utf8JsonWriter writer, MemoryLesson value, JsonSerializerOptions options)
    {
        if (value is null)
        {
            writer.WriteNullValue();
            return;
        }
        writer.WriteStartObject();
        writer.WriteNumber("id", value.Id);
        writer.WriteString("kind", value.Kind.Raw);
        writer.WriteString("about", value.About);
        writer.WriteString("text", value.Text);
        if (value.Prevents is not null) writer.WriteString("prevents", value.Prevents);
        if (value.At is { } at) writer.WriteNumber("at", at);
        if (value.Task is { } task) writer.WriteNumber("task", task);
        writer.WriteNumber("contradicted", value.Contradicted);
        if (value.ContradictedAt is { } contradictedAt) writer.WriteNumber("contradicted_at", contradictedAt);
        writer.WriteBoolean("stale", value.Stale);
        writer.WriteNumber("held", value.Held);
        if (value.HeldUntil is { } heldUntil) writer.WriteNumber("held_until", heldUntil);
        if (value.CostMinutes is { } costMinutes) writer.WriteNumber("cost_minutes", costMinutes);
        if (value.Recheck is not null) writer.WriteString("recheck", value.Recheck);
        writer.WriteEndObject();
    }

    private static string? TryString(JsonElement root, string name) =>
        root.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.String ? el.GetString() : null;

    private static int? TryInt32(JsonElement root, string name) =>
        root.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.Number && el.TryGetInt32(out var v) ? v : null;

    private static long? TryInt64(JsonElement root, string name) =>
        root.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.Number && el.TryGetInt64(out var v) ? v : null;

    private static double? TryFiniteDouble(JsonElement root, string name) =>
        root.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out var v) && double.IsFinite(v) ? v : null;

    private static bool? TryBool(JsonElement root, string name) =>
        root.TryGetProperty(name, out var el) && el.ValueKind is JsonValueKind.True or JsonValueKind.False ? el.GetBoolean() : null;
}
