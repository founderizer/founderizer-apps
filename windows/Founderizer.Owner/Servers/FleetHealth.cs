using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using Founderizer.Core;

namespace Founderizer.Owner.Servers;

/// <summary>Rounding mode for <see cref="FleetHealth.StorageWords"/>:
/// <see cref="Down"/> for free space and <see cref="Up"/> for a needed size, so near a bound both never round to the same
/// words.</summary>
public enum StorageRounding
{
    Down,
    Up,
}

/// <summary>The hub's health reading from GET /ui/health (owner feature <c>health</c>, the Mac's <c>FleetHealth</c>):
/// the hub itself, its database integrity, its helpers, its warnings and its confirmed backup copy.</summary>
public sealed record FleetHealth(
    string Db,
    bool Ok,
    double Time,
    HealthHub Hub,
    IReadOnlyList<HealthHelper> Helpers,
    IReadOnlyList<HealthWarning> Warnings,
    string? Revision = null,
    bool? BackupsEnabled = null,
    HealthBackup? Backup = null)
{
    /// <summary>The hub's feature word for GET /ui/health.</summary>
    public const string Feature = "health";

    /// <summary>Whether the owner can take a copy from System status: a hub that serves backups and has not turned them off.</summary>
    [JsonIgnore]
    public bool TakesCopies => BackupsEnabled == true;

    /// <summary>The helpers this reading can still speak for on a list that reads health every 15 seconds; an older reading
    /// returns none so the row falls back to the server's own reading.</summary>
    public IReadOnlyList<HealthHelper> CurrentHelpers(double now) => now - Time < 45 ? Helpers : [];

    /// <summary>The Mac's <c>validate(database:)</c>: this generation, finite positive time, at most 1000 helpers and
    /// warnings, unique helper agents, non-negative storage byte counts, a valid backup record when present, and no warnings
    /// when <see cref="Ok"/> is true. Returns the problem message, or null when valid.</summary>
    public string? Problem(string database)
    {
        if (Db != database) return "the health reading is of another generation";
        if (!double.IsFinite(Time) || Time <= 0) return "time is not a valid timestamp";
        if (Helpers.Count > 1000) return "more than 1000 helpers";
        if (Warnings.Count > 1000) return "more than 1000 warnings";
        if (Helpers.Any(h => h is null)) return "a helper entry is null";
        if (Warnings.Any(w => w is null)) return "a warning entry is null";
        if (Helpers.Select(h => h.Agent).Distinct(StringComparer.Ordinal).Count() != Helpers.Count)
            return "two helpers have one agent";
        if (Hub.DbBytes < 0 || Hub.DiskFreeBytes < 0 || Hub.DiskTotalBytes < 0)
            return "a storage size is negative";
        if (Backup is { } backup && (!double.IsFinite(backup.At) || backup.At <= 0 || backup.Bytes <= 0 || !HealthBackup.IsDigest(backup.Sha256)))
            return "the backup record is of no valid shape";
        if (Ok && Warnings.Count > 0) return "ok is true while warnings are present";
        return null;
    }

    /// <summary>Validates this reading against <paramref name="database"/>, throwing <see cref="HubException"/> if invalid.</summary>
    public void Validate(string database)
    {
        if (Problem(database) is { } why) throw HubException.InvalidResponse("GET /ui/health", why);
    }

    /// <summary>Decodes a kept health reading for <paramref name="database"/>, or returns null when unreadable, invalid, or
    /// belonging to another hub generation.</summary>
    public static FleetHealth? Kept(ReadOnlySpan<byte> data, string database)
    {
        try
        {
            var health = JsonSerializer.Deserialize(data, ServersJson.Default.FleetHealth);
            return health is not null && health.Problem(database) is null ? health : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>Encodes this reading as UTF-8 JSON for keeping across starts.</summary>
    public byte[] ToJsonBytes() => JsonSerializer.SerializeToUtf8Bytes(this, ServersJson.Default.FleetHealth);

    /// <summary>A storage size in a few words, with one decimal from MB upward ("512 B", "830 KB", "12.4 MB", "829.8 GB"),
    /// in the given <paramref name="culture"/> (or the current culture).</summary>
    public static string StorageWords(long bytes, StorageRounding? rounding = null, CultureInfo? culture = null)
    {
        var format = culture ?? CultureInfo.CurrentCulture;
        string[] units = ["KB", "MB", "GB", "TB", "PB"];
        if (bytes < 1024) return $"{Math.Max(bytes, 0).ToString("N0", format)} B";
        var size = bytes / 1024.0;
        var unit = 0;
        while (size >= 1024.0 && unit < units.Length - 1)
        {
            size /= 1024.0;
            unit++;
        }
        if (rounding is { } rule)
        {
            var scale = unit == 0 ? 1.0 : 10.0;
            size = rule == StorageRounding.Down
                ? Math.Floor(size * scale) / scale
                : Math.Ceiling(size * scale) / scale;
        }
        var words = unit == 0
            ? ((long)size).ToString("N0", format)
            : size.ToString("N1", format);
        return $"{words} {units[unit]}";
    }

    /// <summary>Groups warnings into display blocks in the order the hub gave the first of each: all updatable agents
    /// (<c>machine_behind</c>, <c>machine_failed</c>) become one <see cref="UpdateBlock"/>; each agent's server warnings
    /// (<c>helper_offline</c>, <c>machine_stale</c>, etc., excluding <c>machine_refused</c>) become one block; every other
    /// warning stands in a block of its own.</summary>
    public static IReadOnlyList<HealthBlock> Blocks(
        IReadOnlyList<HealthWarning> warnings,
        string? manager = null,
        bool reportsOff = false,
        AgentBook? names = null)
    {
        var order = new List<string>();
        var groups = new Dictionary<string, List<HealthWarning>>(StringComparer.Ordinal);
        for (var index = 0; index < warnings.Count; index++)
        {
            var warning = warnings[index];
            string key;
            if (warning.Agent is not null && IsUpdate(warning.Kind))
                key = "update";
            else if (warning.Agent is not null && AboutServer(warning.Kind))
                key = $"server {warning.Agent}";
            else
                key = $"warning {index}";
            if (!groups.TryGetValue(key, out var list))
            {
                list = [];
                groups[key] = list;
                order.Add(key);
            }
            list.Add(warning);
        }

        var blocks = new List<HealthBlock>(order.Count);
        foreach (var key in order)
        {
            var group = groups[key];
            if (group.Count == 0) continue;
            if (key == "update")
            {
                blocks.Add(UpdateBlock(group, names));
                continue;
            }
            var silent = group.Any(w => w.Kind == "helper_offline");
            var said = group.Where(w => !(silent && w.Kind == "machine_stale")).ToList();
            var acts = new List<HealthWarningAction>();
            var labels = new HashSet<string>(StringComparer.Ordinal);
            foreach (var warning in group)
            {
                var action = warning.Act(manager);
                if (labels.Add(action.Label(names))) acts.Add(action);
            }
            if (reportsOff && group.Any(w => w.Kind == "hub_fault"))
                acts.Add(new HealthWarningAction.OpenReports());
            var details = Once(said.Select(w => w.Kind == "manager_down" ? ManagerSession.BandWords(w.Detail) : w.Detail));
            var fixes = Once(said.Where(w => w.Kind != "manager_down" && !string.IsNullOrEmpty(w.Fix)).Select(w => w.Fix!));
            blocks.Add(new HealthBlock(group, group[0].Title(names), string.Join(" ", details), fixes, acts));
        }
        return blocks;
    }

    /// <summary>Combines all agents running an older version (or whose update failed) into a single block with one
    /// <see cref="HealthWarningAction.UpdateFleet"/> button.</summary>
    public static HealthBlock UpdateBlock(IReadOnlyList<HealthWarning> group, AgentBook? names = null)
    {
        if (group.Count == 0) throw new ArgumentException("an update block needs at least one warning", nameof(group));
        var book = names ?? AgentBook.Empty;
        var agents = Once(group.Where(w => w.Agent is not null).Select(w => w.Agent!));
        if (agents.Count == 0) throw new ArgumentException("an update block needs at least one named agent", nameof(group));
        var failed = group.Where(w => w.Kind == "machine_failed" && w.Agent is not null)
            .Select(w => w.Agent!)
            .ToHashSet(StringComparer.Ordinal);
        var title = agents.Count == 1
            ? $"{book.Label(agents[0])} runs an older version"
            : $"{agents.Count} agents run an older version";
        var labels = agents.Select(a => failed.Contains(a) ? $"{book.Label(a)} (its update failed)" : book.Label(a));
        return new HealthBlock(group, title, string.Join(", ", labels) + ".", [], [new HealthWarningAction.UpdateFleet(agents)]);
    }

    /// <summary>True for a warning kind that belongs in the fleet-update block (<c>machine_behind</c> or
    /// <c>machine_failed</c>). A refused release (<c>machine_refused</c>) is not one.</summary>
    public static bool IsUpdate(string kind) => kind is "machine_behind" or "machine_failed";

    /// <summary>True for a warning about an agent's server (silent helper or machine warning other than
    /// <c>machine_refused</c>).</summary>
    internal static bool AboutServer(string kind) =>
        kind == "helper_offline" || (kind.StartsWith("machine_", StringComparison.Ordinal) && kind != "machine_refused");

    private static List<T> Once<T>(IEnumerable<T> items) where T : notnull
    {
        var seen = new HashSet<T>();
        var result = new List<T>();
        foreach (var item in items)
            if (seen.Add(item)) result.Add(item);
        return result;
    }
}

/// <summary>The hub section of GET /ui/health.</summary>
public sealed record HealthHub(
    HealthIntegrity Integrity,
    double? StartedAt = null,
    string? Python = null,
    string? Sqlite = null,
    long? DbBytes = null,
    long? DiskFreeBytes = null,
    long? DiskTotalBytes = null,
    string? Machine = null);

/// <summary>Database integrity check status of the hub.</summary>
public sealed record HealthIntegrity(string? Result = null, double? At = null);

/// <summary>The latest confirmed backup copy reported by GET /ui/health.</summary>
public sealed record HealthBackup(double At, long Bytes, string Sha256, double? Age = null)
{
    /// <summary>True when <paramref name="text"/> is a 64-character lowercase hexadecimal SHA-256 digest.</summary>
    public static bool IsDigest(string text) =>
        text.Length == 64 && text.AsSpan().IndexOfAnyExcept("0123456789abcdef") < 0;
}

/// <summary>One helper row in GET /ui/health.</summary>
public sealed record HealthHelper(string Agent, bool Offline, double? LastSeen = null);

/// <summary>One warning reported by GET /ui/health, with its kind, detail, optional fix and optional agent.</summary>
public sealed record HealthWarning(string Kind, string Detail, string? Fix = null, string? Agent = null)
{
    /// <summary>The action for this warning without a manager name.</summary>
    [JsonIgnore]
    public HealthWarningAction DefaultAction => Act();

    /// <summary>The one action button for this warning; when <paramref name="manager"/> is given, a worker's usage warning
    /// opens the manager's chat instead of the worker's machine page.</summary>
    public HealthWarningAction Act(string? manager = null)
    {
        if (Kind.StartsWith("allowance_", StringComparison.Ordinal) && manager is not null && Agent != manager)
            return new HealthWarningAction.OpenAgent(manager);
        return Kind switch
        {
            "backup_missing" or "backup_old" => new HealthWarningAction.SaveCopy(),
            "machine_behind" or "machine_failed" => Agent is not null ? new HealthWarningAction.Update(Agent) : new HealthWarningAction.TellUs(),
            "machine_refused" => new HealthWarningAction.TellUs(),
            "manager_down" => new HealthWarningAction.TellUs(),
            _ when Kind.StartsWith("manager_", StringComparison.Ordinal) => Agent is not null ? new HealthWarningAction.OpenAgent(Agent) : new HealthWarningAction.TellUs(),
            _ => Agent is not null ? new HealthWarningAction.OpenMachine(Agent) : new HealthWarningAction.TellUs(),
        };
    }

    /// <summary>The row's short title in plain words, using <paramref name="names"/> to format the agent label.</summary>
    public string Title(AgentBook? names = null)
    {
        var who = string.IsNullOrEmpty(Agent) ? "" : (names ?? AgentBook.Empty).Label(Agent);
        return Kind switch
        {
            "backup_missing" => "No copy of your fleet",
            "backup_old" => "Your copy is old",
            "integrity" => "The hub's own records",
            "schema" => "The hub runs without a step",
            "disk_low" => "The hub's disk is nearly full",
            "helper_offline" => who.Length == 0 ? "An agent is not answering" : $"{who} is not answering",
            "allowance_pace" => who.Length == 0 ? "An agent nears its usage limit" : $"{who} nears its usage limit",
            "machine_stale" => who.Length == 0 ? "A server sent no status" : $"{who} sent no status",
            "machine_behind" => who.Length == 0 ? "A server is behind" : $"{who} is behind",
            "machine_failed" => who.Length == 0 ? "An update failed" : $"The update of {who} failed",
            "machine_refused" => "A release did not start",
            "manager_down" => who.Length == 0 ? "The manager session is not running" : $"{who}'s session is not running",
            _ when Kind.StartsWith("manager_", StringComparison.Ordinal) => "The manager needs you",
            "allowance_spent" => who.Length == 0 ? "An agent reached its usage limit" : $"{who} reached its usage limit",
            "timers_stalled" => "The hub's timers stopped",
            "vault_behind" => who.Length == 0 ? "A server's vault is out of date" : $"{who}'s vault is out of date",
            "vault_pin_ends" => who.Length == 0 ? "The trust in a server's vault ends soon" : $"The trust in {who}'s vault ends soon",
            "vault_pin_ended" => who.Length == 0 ? "The trust in a server's vault has ended" : $"The trust in {who}'s vault has ended",
            "tasks_stuck" => "Some tasks are stuck",
            "circles_stuck" => "Some work runs in circles",
            "reports_undecided" => "Reports wait for a decision",
            "hub_fault" => "The hub hit an error",
            _ => AgentBook.Capitalized(Kind.Replace('_', ' ')),
        };
    }
}

/// <summary>The kind of a <see cref="HealthWarningAction"/>.</summary>
public enum HealthWarningActionKind
{
    SaveCopy,
    Update,
    OpenAgent,
    OpenMachine,
    TellUs,
    UpdateFleet,
    OpenReports,
}

/// <summary>The one action button attached to a <see cref="HealthWarning"/> or <see cref="HealthBlock"/> (the Mac's
/// <c>FleetHealth.Warning.Act</c>).</summary>
public abstract record HealthWarningAction
{
    private HealthWarningAction() { }

    /// <summary>The discriminator for this action.</summary>
    public abstract HealthWarningActionKind Kind { get; }

    /// <summary>The button label in plain words.</summary>
    public string Label(AgentBook? names = null)
    {
        var book = names ?? AgentBook.Empty;
        return this switch
        {
            SaveCopy => "Save copy",
            Update(var agent) => $"Update {book.Label(agent)}",
            OpenAgent(var agent) => $"Open {book.Label(agent)}",
            OpenMachine(var machine) => $"Open {AgentBook.Capitalized(machine)}",
            TellUs => "Report a problem",
            UpdateFleet => "Update fleet",
            OpenReports => "Help improve Founderizer",
            _ => "Report a problem",
        };
    }

    /// <summary>Progress text shown while Update fleet sends requests one by one ("Updating 3 of 11…", or "Updating…" for one).</summary>
    public static string UpdatingWords(int at, int total) => total > 1 ? $"Updating {at} of {total}…" : "Updating…";

    public sealed record SaveCopy : HealthWarningAction
    {
        public override HealthWarningActionKind Kind => HealthWarningActionKind.SaveCopy;
    }

    public sealed record Update(string Agent) : HealthWarningAction
    {
        public override HealthWarningActionKind Kind => HealthWarningActionKind.Update;
    }

    public sealed record OpenAgent(string Agent) : HealthWarningAction
    {
        public override HealthWarningActionKind Kind => HealthWarningActionKind.OpenAgent;
    }

    public sealed record OpenMachine(string Machine) : HealthWarningAction
    {
        public override HealthWarningActionKind Kind => HealthWarningActionKind.OpenMachine;
    }

    public sealed record TellUs : HealthWarningAction
    {
        public override HealthWarningActionKind Kind => HealthWarningActionKind.TellUs;
    }

    public sealed record UpdateFleet(IReadOnlyList<string> Agents) : HealthWarningAction
    {
        public override HealthWarningActionKind Kind => HealthWarningActionKind.UpdateFleet;

        public bool Equals(UpdateFleet? other) =>
            other is not null && Agents.SequenceEqual(other.Agents, StringComparer.Ordinal);

        public override int GetHashCode()
        {
            var hash = new HashCode();
            foreach (var agent in Agents) hash.Add(agent, StringComparer.Ordinal);
            return hash.ToHashCode();
        }
    }

    public sealed record OpenReports : HealthWarningAction
    {
        public override HealthWarningActionKind Kind => HealthWarningActionKind.OpenReports;
    }
}

/// <summary>One grouped block of warnings for System status and Report a problem (the Mac's <c>FleetHealth.Block</c>).</summary>
public sealed record HealthBlock(
    IReadOnlyList<HealthWarning> Warnings,
    string Title,
    string Detail,
    IReadOnlyList<string> Fixes,
    IReadOnlyList<HealthWarningAction> Acts)
{
    /// <summary>The first warning of the block.</summary>
    public HealthWarning First => Warnings[0];

    /// <summary>The agent this block is about, or null for a fleet-wide warning.</summary>
    public string? Agent => First.Agent;

    /// <summary>The agents covered by an <see cref="HealthWarningAction.UpdateFleet"/> block; empty for all other blocks.</summary>
    public IReadOnlyList<string> Updates =>
        Acts.Count > 0 && Acts[0] is HealthWarningAction.UpdateFleet update ? update.Agents : [];
}
