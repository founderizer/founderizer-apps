using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json.Serialization;
using Founderizer.Core;
using Founderizer.Owner.Reads;

namespace Founderizer.Owner.Agents;

/// <summary>One server of the fleet and whether an agent can move there (<c>GET /ui/team/agents/&lt;agent&gt;/move</c>,
/// the Mac's <c>MoveTargets.Target</c>).</summary>
public sealed record MoveTarget(
    string Name,
    bool Hub,
    int Agents,
    bool To,
    IReadOnlyList<string> Why,
    IReadOnlyList<string> Waits,
    string? Kind = null,
    bool? ShareHub = null)
{
    [JsonIgnore]
    public bool IsMac => Kind == "mac";

    /// <summary>The hub's own server has no server service yet: a root step there comes before the move.</summary>
    [JsonIgnore]
    public bool NeedsService => Hub && Waits.Contains("service");

    public bool Equals(MoveTarget? other) =>
        other is not null && Name == other.Name && Hub == other.Hub && Agents == other.Agents && To == other.To &&
        Kind == other.Kind && ShareHub == other.ShareHub &&
        AgentPatterns.SequenceEquals(Why, other.Why) &&
        AgentPatterns.SequenceEquals(Waits, other.Waits);

    public override int GetHashCode() =>
        HashCode.Combine(Name, Hub, Agents, To, Kind, ShareHub,
                         AgentPatterns.SequenceHash(Why), AgentPatterns.SequenceHash(Waits));
}

/// <summary>The waiting move of an agent: the target server and what it waits for, first first.</summary>
public sealed record MoveWaiting(string Server, IReadOnlyList<string> Waits)
{
    public bool Equals(MoveWaiting? other) =>
        other is not null && Server == other.Server && AgentPatterns.SequenceEquals(Waits, other.Waits);

    public override int GetHashCode() => HashCode.Combine(Server, AgentPatterns.SequenceHash(Waits));
}

/// <summary>**Where an agent can move** (<c>GET /ui/team/agents/&lt;agent&gt;/move</c>, owner feature
/// <c>agent_move_targets</c>, owner feature <c>agent_move_share_hub</c>, owner feature <c>agent_move</c>;
/// the Mac's <c>MoveTargets</c>).</summary>
public sealed record MoveTargets(
    string Db,
    string Agent,
    IReadOnlyList<MoveTarget> Servers,
    string? Server = null,
    MoveWaiting? Waiting = null,
    IReadOnlyList<string>? Stays = null)
{
    /// <summary>The hub serves GET /ui/team/agents/&lt;agent&gt;/move.</summary>
    public const string Feature = "agent_move_targets";

    /// <summary>The move takes the owner's confirmation <c>share_hub</c> for a hub server that takes no agents.</summary>
    public const string ShareFeature = "agent_move_share_hub";

    /// <summary>The hub serves POST /ui/team/agents/&lt;agent&gt;/move.</summary>
    public const string MoveFeature = "agent_move";

    /// <summary>True when nothing in <see cref="Stays"/> blocks offering moves in the Server menu.</summary>
    [JsonIgnore]
    public bool OffersMoves => Stays is null || Stays.Count == 0;

    public bool Equals(MoveTargets? other) =>
        other is not null && Db == other.Db && Agent == other.Agent && Server == other.Server &&
        Equals(Waiting, other.Waiting) &&
        AgentPatterns.SequenceEquals(Servers, other.Servers) &&
        AgentPatterns.SequenceEquals(Stays, other.Stays);

    public override int GetHashCode() =>
        HashCode.Combine(Db, Agent, Server, Waiting,
                         AgentPatterns.SequenceHash(Servers), AgentPatterns.SequenceHash(Stays));
}

/// <summary>What one press on a row of the Server move menu does (the Mac's <c>MoveMenu.Press</c>).</summary>
public enum MovePress
{
    Nothing,
    Confirm,
    RootStepFirst,
    Move,
}

/// <summary>**The menu of the Server row** (the Mac's <c>MoveMenu</c>): the agent's own server first, then each server
/// that can take it (<c>to</c>), with the hub's own server last. Servers that cannot take the agent are omitted.</summary>
public static class MoveMenu
{
    public sealed record Row(
        string Server,
        bool Mac,
        bool Hub,
        bool Here,
        bool WaitsHere,
        bool Confirms,
        bool Service);

    /// <summary>F1 P8 is held: no row of the hub's own server that asks the owner's confirmation or a root step is
    /// offered by default, whatever a hub says.</summary>
    public const bool HubMoveHeld = true;

    private static readonly HashSet<string> EndedByAReading = new(StringComparer.Ordinal) { "no_reading", "offline" };

    /// <summary>The rows in the menu's order: the agent's own server first, then each server that can take it in the
    /// hub's order, with the hub's own server last.</summary>
    public static IReadOnlyList<Row> Rows(MoveTargets targets, bool held = HubMoveHeld)
    {
        var waiting = targets.Waiting?.Server;
        Row ToRow(MoveTarget target) => new(
            target.Name,
            target.IsMac,
            target.Hub,
            target.Name == targets.Server,
            target.Name == waiting && target.Name != targets.Server,
            target.ShareHub == true && target.Name != targets.Server,
            target.NeedsService && target.Name != targets.Server);

        Row? own = targets.Servers.FirstOrDefault(s => s.Name == targets.Server) is { } ownTarget
            ? ToRow(ownTarget)
            : targets.Server is { } name
                ? new Row(name, false, false, true, false, false, false)
                : null;

        var others = targets.Servers
            .Where(s => s.To && s.Name != targets.Server)
            .Where(s => !held || !(s.Hub && (s.ShareHub == true || s.NeedsService)))
            .ToList();

        var result = new List<Row>(others.Count + (own is not null ? 1 : 0));
        if (own is not null) result.Add(own);
        foreach (var s in others)
            if (!s.Hub) result.Add(ToRow(s));
        foreach (var s in others)
            if (s.Hub) result.Add(ToRow(s));
        return result;
    }

    public static MovePress Press(Row? row)
    {
        if (row is null || row.Here) return MovePress.Nothing;
        if (row.Confirms) return MovePress.Confirm;
        return row.Service ? MovePress.RootStepFirst : MovePress.Move;
    }

    /// <summary>After the root step on the hub's own server, whether the move goes now: yes when the server takes the
    /// agent and waits for no service; no while it waits for the new service's first reading; and yes when a reason
    /// stays that no reading ends or the server is absent so the hub's refusal explains why.</summary>
    public static bool SendsAfterRootStep(MoveTarget? row)
    {
        if (row is null) return true;
        if (row.To) return !row.NeedsService;
        return !row.Why.All(EndedByAReading.Contains);
    }

    /// <summary>True when a refusal of a move to <paramref name="server"/> has passed: the agent runs there now, or
    /// the server takes it now with nothing to wait for.</summary>
    public static bool RefusalEnded(string server, MoveTargets targets)
    {
        if (targets.Server == server) return true;
        return targets.Servers.FirstOrDefault(s => s.Name == server) is { To: true, Waits.Count: 0 };
    }

    /// <summary>The muted line of the Server row while a move waits, by the first thing it waits for; null when no
    /// move is waiting.</summary>
    public static string? Line(MoveTargets? targets)
    {
        if (targets?.Waiting is not { } waiting) return null;
        var server = waiting.Server;
        return waiting.Waits.FirstOrDefault() switch
        {
            "turn" => $"Moves to {server} when its turn ends",
            "job" => $"Moves to {server} when {server} is free",
            "reading" => $"Moves to {server} when {server} answers",
            _ => $"Moves to {server} when {server} is ready",
        };
    }
}

/// <summary>The body of <c>POST /ui/team/agents/&lt;agent&gt;/move</c>. <c>Runtime</c> is omitted when keeping the
/// agent's current provider; <c>ShareHub</c> is only sent when true.</summary>
public sealed record AgentMoveAsk(
    string BaseSha256,
    string Server,
    string? Runtime = null,
    bool? ShareHub = null);

/// <summary>The answer of <c>POST /ui/team/agents/&lt;agent&gt;/move</c> when the move job started (the Mac's
/// <c>AgentMoveReceipt</c>).</summary>
public sealed record AgentMoveReceipt(
    bool Ok,
    string RequestId,
    string Agent,
    string Server,
    string Runtime,
    long Job,
    string Revision,
    string Sha256,
    string? Was = null);

/// <summary>The answer of <c>POST /ui/team/agents/&lt;agent&gt;/move</c> with <c>share_hub: true</c> onto a hub server
/// that has no server service yet (the Mac's <c>HubShareReceipt</c>).</summary>
public sealed record HubShareReceipt(
    bool Ok,
    string RequestId,
    string Agent,
    string Server,
    bool HubShared,
    bool RootStep,
    string Revision,
    string Sha256,
    string? Was = null,
    string? Runtime = null);

/// <summary>What a move command returned: either the agent moved with a server job, or the hub recorded sharing and a
/// root step comes first (the Mac's <c>MenuMove</c>).</summary>
public abstract record MenuMoveResult
{
    private MenuMoveResult() { }

    public sealed record Moved(AgentMoveReceipt Receipt) : MenuMoveResult;

    public sealed record RootStep(HubShareReceipt Receipt) : MenuMoveResult;
}

/// <summary>A new name for an agent (owner feature <c>agent_rename</c>, the Mac's <c>AgentRename</c>).</summary>
public static class AgentRename
{
    public const string Feature = "agent_rename";

    /// <summary>Why <paramref name="agent"/> cannot take <paramref name="name"/>, or null. The name it already has is
    /// no problem.</summary>
    public static string? Problem(string name, string agent, IEnumerable<string> existing)
    {
        if (name == agent) return null;
        if (!AgentPatterns.IsPlacementAgent(name) || name is "owner" or "hub")
            return "Use a name of 2 to 31 characters: a-z, 0-9 and -, starting with a letter.";
        return existing.Contains(name, StringComparer.Ordinal) ? "An agent with this name exists." : null;
    }

    /// <summary>The open or failed rename job of <paramref name="agent"/> on its server, or null.</summary>
    public static ServerJob? Job(string agent, ServerList? list)
    {
        var job = list?.ServerOf(agent)?.Job;
        return job is { Kind: "rename" } && job.Agent == agent && (job.IsOpen || job.State == "failed") ? job : null;
    }
}

/// <summary>The answer of <c>POST /ui/team/agents/&lt;agent&gt;/rename</c> (the Mac's <c>AgentRenameReceipt</c>).
/// <see cref="Server"/> and <see cref="Job"/> are null for an unplaced manager rename or a spelling-only update.</summary>
public sealed record AgentRenameReceipt(
    bool Ok,
    string RequestId,
    [property: JsonPropertyName("was")] string OldName,
    [property: JsonPropertyName("agent")] string Name,
    string Revision,
    string Sha256,
    string? Server = null,
    long? Job = null,
    string? Spelling = null)
{
    [JsonIgnore]
    public string Was => OldName;

    [JsonIgnore]
    public string Agent => Name;
}

/// <summary>**Delete an agent** (owner feature <c>agent_remove</c>, the Mac's <c>AgentRemoval</c>): who has Delete,
/// the confirmation question, and the line naming its server and the agents that stay there.</summary>
public static class AgentRemoval
{
    public const string Feature = "agent_remove";

    /// <summary>True on a hub with <c>agent_remove</c> for any listed non-manager agent.</summary>
    public static bool Offered(string? role, IReadOnlyList<string>? features) =>
        features?.Contains(Feature) == true && role is not null && role != "manager";

    /// <summary>The confirmation's question.</summary>
    public static string Question(string agent, AgentBook? book = null) => $"Delete {(book ?? AgentBook.Empty).Label(agent)}?";

    /// <summary>The confirmation's one line naming the server and the agents that stay; null when no server lists
    /// <paramref name="agent"/>.</summary>
    public static string? Line(string agent, ServerList? list, AgentBook? book = null)
    {
        if (list?.ServerOf(agent) is not { } server) return null;
        var first = $"Its account and files on {server.Name} go too.";
        var others = server.Agents.Where(a => a != agent).ToList();
        if (others.Count == 0) return first;
        var words = AgentWords(others, book);
        return others.Count == 1 ? $"{first} {words} stays." : $"{first} {words} stay.";
    }

    private static string AgentWords(IReadOnlyList<string> agents, AgentBook? book)
    {
        var names = book ?? AgentBook.Empty;
        return agents.Count switch
        {
            0 => "No agent",
            1 => names.Label(agents[0]),
            _ => $"{string.Join(", ", agents.Take(agents.Count - 1).Select(names.Label))} and {names.Label(agents[^1])}",
        };
    }
}

/// <summary>The answer of <c>POST /ui/team/agents/&lt;agent&gt;/remove</c> (the Mac's <c>AgentRemovalReceipt</c>).
/// <see cref="Server"/> and <see cref="Job"/> are null for an agent that had no server.</summary>
public sealed record AgentRemovalReceipt(
    bool Ok,
    string RequestId,
    string Agent,
    string Revision,
    string Sha256,
    string? Server = null,
    long? Job = null);
