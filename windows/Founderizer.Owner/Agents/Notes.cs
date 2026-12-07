using System.Collections.Generic;
using System.Linq;
using System.Text.Json.Serialization;
using Founderizer.Core;

namespace Founderizer.Owner.Agents;

/// <summary>One version of an agent's working notes (<c>GET /ui/notes/&lt;agent&gt;</c>), with what it changed
/// (<see cref="Why"/>) and where it was written (<see cref="Task"/> and <see cref="DutyCase"/>).</summary>
public sealed record NoteVersion(
    int Revision,
    string Text,
    string? Why = null,
    string? By = null,
    double? At = null,
    long? Task = null,
    long? DutyCase = null)
{
    [JsonIgnore]
    public int Id => Revision;
}

/// <summary>An agent's own working notes (owner feature `agent_notes`, <c>GET /ui/notes/&lt;agent&gt;</c>): a short
/// text the agent writes about how it works, with every version newest first. Read-only in the owner app.</summary>
public sealed record AgentNotes(
    string Db,
    string Agent,
    int Revision,
    IReadOnlyList<NoteVersion> Versions,
    string? Text = null)
{
    /// <summary><c>ui_features</c> of a hub that serves the notes.</summary>
    public const string Feature = "agent_notes";

    /// <summary>The notes as they stand, without their surrounding blank lines, or null when there are none to show.</summary>
    [JsonIgnore]
    public string? NoteSaid
    {
        get
        {
            var words = (Text ?? "").Trim();
            return words.Length == 0 ? null : words;
        }
    }

    /// <summary>Alias for <see cref="NoteSaid"/>, matching FleetCore's <c>AgentNotes.said</c>.</summary>
    [JsonIgnore]
    public string? Said => NoteSaid;

    /// <summary>The versions before the one that stands now, newest first.</summary>
    [JsonIgnore]
    public IReadOnlyList<NoteVersion> NoteEarlier => Versions.Where(v => v is not null && v.Revision != Revision).ToList();

    /// <summary>Alias for <see cref="NoteEarlier"/>, matching FleetCore's <c>AgentNotes.earlier</c>.</summary>
    [JsonIgnore]
    public IReadOnlyList<NoteVersion> Earlier => NoteEarlier;

    /// <summary>What breaks the hub's contract for this reading, or null when it is valid.</summary>
    public string? Problem(string database, string agent)
    {
        if (Db != database) return "the notes are of another generation";
        if (Agent != agent) return "the notes are of another agent";
        if (Revision < 0) return "negative revision";
        if (Versions.Count > 4096) return "more than 4096 versions";
        if (Versions.Any(v => v is null)) return "a note version is null";
        if (!Versions.All(v => v.Revision > 0 && (v.At is null || double.IsFinite(v.At.Value))))
            return "a version has an invalid revision or timestamp";
        if (Versions.Select(v => v.Revision).Distinct().Count() != Versions.Count)
            return "two versions have one revision";
        var newest = Versions.Count > 0 ? Versions[0].Revision : 0;
        if (newest != Revision) return "the newest version does not match the current revision";
        if ((Revision == 0) != (Text is null)) return "revision zero must have null text and a positive revision must have text";
        return null;
    }

    /// <summary>Validates this reading against <paramref name="database"/> and <paramref name="agent"/>, throwing
    /// <see cref="HubException"/> on failure.</summary>
    public void Validate(string database, string agent)
    {
        if (Problem(database, agent) is { } why) throw HubException.InvalidResponse($"GET /ui/notes/{agent}", why);
    }
}
