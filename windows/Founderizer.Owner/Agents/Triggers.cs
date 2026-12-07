using System;
using System.Collections.Generic;
using System.Diagnostics.CodeAnalysis;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Founderizer.Core;

namespace Founderizer.Owner.Agents;

/// <summary>The hub's approval of one exact saved check revision: who approved it, and in which code prompt.</summary>
public sealed record TriggerCheckApproval(long Prompt, string Approver);

/// <summary>The numeric comparison of a value-form trigger check (for example <c>&gt; 0</c>).</summary>
public sealed record TriggerCheckCondition(string Op, double Value);

/// <summary>A trigger's check: a pinned repository file (owner API 1.8), code that an agent saved (kept by its
/// SHA-256), a check that prints lines (<c>form == "lines"</c>), or a read that the hub itself makes
/// (<c>form == "read"</c>, UI-API.md 1.191).</summary>
[JsonConverter(typeof(TriggerCheckJsonConverter))]
public sealed partial record TriggerCheck(
    string Path,
    string Commit,
    string Sha256,
    IReadOnlyDictionary<string, JsonElement> Args,
    int TimeoutSeconds = 30,
    string? Form = null,
    string? Read = null,
    TriggerCheckCondition? Condition = null,
    int? RepeatMinutes = null,
    string? Code = null,
    int? Bytes = null,
    string? CodeBy = null,
    string? RunOn = null,
    TriggerCheckApproval? Approval = null)
{
    /// <summary>True when the check runs agent-saved code rather than a repository file.</summary>
    [JsonIgnore]
    public bool IsSaved => Code == "saved";

    /// <summary>True when the hub itself makes the read for this rule (<c>form == "read"</c>, UI-API.md 1.191).</summary>
    [JsonIgnore]
    public bool IsRead => Form == "read";

    /// <summary>True when the check prints lines of items that need the agent (<c>form == "lines"</c>).</summary>
    [JsonIgnore]
    public bool IsLines => Form == "lines";

    /// <summary>The agent whose machine runs the check.</summary>
    public string Runner(string target) => RunOn ?? target;

    /// <summary>True when this check meets the hub's contract for its form (saved, read, or pinned file).</summary>
    [JsonIgnore]
    public bool IsValid
    {
        get
        {
            bool source;
            if (IsSaved)
            {
                source = Path.Length == 0 && Commit.Length == 0 &&
                         Bytes is >= 1 and <= 65_536 &&
                         CodeBy is { } by && AgentNameShape().IsMatch(by) &&
                         (RunOn is null || AgentNameShape().IsMatch(RunOn));
            }
            else if (IsRead)
            {
                // UI-API.md 1.191: a reader asks for `form` first. Compatibility `path` and `commit` may be present
                // (`checks/no_file_read_by_the_hub.py`, 40 zeros) or omitted on a newer hub when `read` is named.
                source = Code is null &&
                         (Read is null || ReadNameShape().IsMatch(Read)) &&
                         (Path.Length == 0 ? Read is not null : CheckPathShape().IsMatch(Path)) &&
                         (Commit.Length == 0 ? Read is not null : CommitShape().IsMatch(Commit));
            }
            else
            {
                source = Code is null && CheckPathShape().IsMatch(Path) && CommitShape().IsMatch(Commit);
            }

            var compares = Condition is null ||
                           (Condition.Op is ">" or ">=" or "<" or "<=" or "==" or "!=" && double.IsFinite(Condition.Value));
            return source &&
                   ShaShape().IsMatch(Sha256) &&
                   TimeoutSeconds >= 1 &&
                   compares &&
                   (RepeatMinutes is null or >= 0) &&
                   ArgsByteSize(Args) <= 4096;
        }
    }

    internal static int ArgsByteSize(IReadOnlyDictionary<string, JsonElement> args)
    {
        using var stream = new MemoryStream();
        using (var writer = new Utf8JsonWriter(stream))
        {
            writer.WriteStartObject();
            foreach (var (key, value) in args)
            {
                writer.WritePropertyName(key);
                value.WriteTo(writer);
            }
            writer.WriteEndObject();
        }
        return (int)stream.Length;
    }

    internal static bool IsAgentName(string name) => AgentNameShape().IsMatch(name);

    [GeneratedRegex(@"\A[a-z][a-z0-9_-]{0,63}\z", RegexOptions.CultureInvariant)]
    private static partial Regex AgentNameShape();

    [GeneratedRegex(@"\Achecks/[a-z0-9_]{1,64}\.py\z", RegexOptions.CultureInvariant)]
    private static partial Regex CheckPathShape();

    [GeneratedRegex(@"\A[a-z][a-z0-9_]{0,63}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ReadNameShape();

    [GeneratedRegex(@"\A[a-f0-9]{40}\z", RegexOptions.CultureInvariant)]
    private static partial Regex CommitShape();

    [GeneratedRegex(@"\A[a-f0-9]{64}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ShaShape();
}

/// <summary>When a wake-up rule runs (<c>every</c>, <c>once</c>, <c>daily</c> or <c>monthly</c>).</summary>
public sealed partial record TriggerSchedule(
    string Kind,
    string? At = null,
    int? Minutes = null,
    string? Time = null,
    IReadOnlyList<string>? Days = null,
    int? Day = null,
    string? Timezone = null)
{
    public static readonly IReadOnlyList<string> Weekdays = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"];

    /// <summary>This schedule with <see cref="Days"/> ordered Monday through Sunday.</summary>
    [JsonIgnore]
    public TriggerSchedule Normalized =>
        Days is null
            ? this
            : this with { Days = Weekdays.Where(d => Days.Contains(d, StringComparer.Ordinal)).ToList() };

    /// <summary>True when this schedule meets the hub's rules for its kind and time zone.</summary>
    [JsonIgnore]
    public bool IsValid
    {
        get
        {
            if (Kind == "every")
                return Minutes is >= 1 && At is null && Time is null && Days is null && Day is null && Timezone is null;
            if (Timezone is null || !TryFindTimeZone(Timezone, out _) || Minutes is not null)
                return false;
            if (Kind == "once")
                return At is not null && OnceAtShape().IsMatch(At) && Time is null && Days is null && Day is null;
            if (At is not null || Time is null || !TimeShape().IsMatch(Time))
                return false;
            if (Kind == "monthly")
                return Day is >= 1 and <= 31 && Days is null;
            return Kind == "daily" && Day is null &&
                   (Days is null ||
                    (Days.Count > 0 &&
                     Days.All(d => d is not null && Weekdays.Contains(d, StringComparer.Ordinal)) &&
                     Days.Distinct(StringComparer.Ordinal).Count() == Days.Count));
        }
    }

    internal static bool TryFindTimeZone(string id, [NotNullWhen(true)] out TimeZoneInfo? zone)
    {
        if (string.IsNullOrWhiteSpace(id))
        {
            zone = null;
            return false;
        }
        return TimeZoneInfo.TryFindSystemTimeZoneById(id, out zone);
    }

    [GeneratedRegex(@"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}\z", RegexOptions.CultureInvariant)]
    private static partial Regex OnceAtShape();

    [GeneratedRegex(@"\A([01][0-9]|2[0-3]):[0-5][0-9]\z", RegexOptions.CultureInvariant)]
    private static partial Regex TimeShape();
}

/// <summary>Where a rule that sends a ready text delivers it (<c>owner</c>, <c>conversation</c> or <c>chat</c>),
/// with the name of the person, group or channel.</summary>
public sealed record TriggerSend(string To, string? Name = null)
{
    /// <summary>The row's title in "On a schedule": what goes where, in the app's own words. Null for a target that
    /// this version does not know, so the row falls back to the hub's task title.</summary>
    [JsonIgnore]
    public string? Title
    {
        get
        {
            var trimmed = (Name ?? "").Trim();
            return To switch
            {
                "owner" => "Send to you",
                "chat" when trimmed.Length > 0 => $"Send to {trimmed}",
                "conversation" when trimmed.Length > 0 => $"Reminder for {trimmed}",
                _ => null,
            };
        }
    }
}

/// <summary>The task (or ready-text send) that a wake-up rule starts when it fires.</summary>
public sealed record TriggerTask(
    string Title,
    string Details,
    string DoneWhen,
    string Needs,
    long? GoalId = null,
    TriggerSend? Send = null)
{
    /// <summary>This task with CRLF normalized to LF and surrounding whitespace trimmed on its text fields.</summary>
    [JsonIgnore]
    public TriggerTask Normalized => this with
    {
        Title = NormalizeText(Title),
        Details = NormalizeText(Details),
        DoneWhen = NormalizeText(DoneWhen),
    };

    /// <summary>True when title, details, done-when, needs and goal id meet the hub's rules.</summary>
    [JsonIgnore]
    public bool IsValid
    {
        get
        {
            var normalized = Normalized;
            return normalized.Title.Length > 0 &&
                   RuneCount(Title) <= 200 &&
                   !Title.Contains('\n') && !Title.Contains('\r') &&
                   RuneCount(Details) <= 8000 &&
                   normalized.DoneWhen.Length > 0 &&
                   RuneCount(DoneWhen) <= 2000 &&
                   Needs is "none" or "browser" or "screen" &&
                   (GoalId is null or > 0);
        }
    }

    private static string NormalizeText(string text) =>
        text.Replace("\r\n", "\n", StringComparison.Ordinal).Trim();

    private static int RuneCount(string text)
    {
        var count = 0;
        foreach (var _ in text.EnumerateRunes()) count++;
        return count;
    }
}

/// <summary>One run of a wake-up rule.</summary>
public sealed record TriggerRun(
    long Id,
    double Due,
    bool Manual,
    int Revision,
    string State,
    double Created,
    string? Reason = null,
    long? Task = null,
    bool? CheckNow = null,
    int? Attempts = null,
    double? RetryAt = null,
    double? Value = null,
    string? Summary = null,
    string? Error = null,
    string? Detail = null,
    double? Finished = null,
    long? EventId = null,
    long? ParentTask = null)
{
    /// <summary>The states of a run that are no trouble: it started a wake-up, it was quiet, it is with its helper, or
    /// its new lines joined the open wake-up (<c>joined</c>, PARITY.md).</summary>
    public static readonly IReadOnlySet<string> GoodStates = new HashSet<string>(StringComparer.Ordinal)
    {
        "started", "quiet", "sent", "joined",
    };

    /// <summary>True when this run's state is no trouble.</summary>
    [JsonIgnore]
    public bool IsGood => GoodStates.Contains(State);

    /// <summary>True when a manual check-only run matched and produced a value without error.</summary>
    [JsonIgnore]
    public bool IsCheckMatch => CheckNow == true && State == "not_started" && Value is not null && Error is null;

    /// <summary>True when every field of this run meets the hub's contract.</summary>
    [JsonIgnore]
    public bool IsValid =>
        Id > 0 &&
        Revision > 0 &&
        double.IsFinite(Due) &&
        double.IsFinite(Created) &&
        State.Length > 0 &&
        (Task is null or > 0) &&
        (EventId is null or > 0) &&
        (ParentTask is null or > 0) &&
        (CheckNow != true || (Manual && Task is null)) &&
        (Attempts is null or >= 0) &&
        (RetryAt is null || double.IsFinite(RetryAt.Value)) &&
        (Value is null || double.IsFinite(Value.Value)) &&
        (Finished is null || double.IsFinite(Finished.Value));
}

/// <summary>Whether an owner's value-check rule is currently armed.</summary>
public sealed record TriggerArmed(bool Armed, string? Reason = null);

/// <summary>The fleet's daily wake-up budget of a hub from before plan C12; a newer hub sends none.</summary>
public sealed record TriggerLimits(int MaxTasksPerDay, int Tasks24h);

/// <summary>One wake-up rule (<c>GET /ui/triggers</c>, owner feature `triggers`).</summary>
public sealed partial record FleetTrigger(
    long Id,
    string Agent,
    string State,
    int Revision,
    TriggerSchedule Schedule,
    TriggerTask Task,
    double Created,
    double Updated,
    string RequestId,
    string? PausedBy = null,
    string? PausedReason = null,
    int? LateMinutes = null,
    int? MaxTasksPerDay = null,
    double? NextDue = null,
    TriggerRun? LastRun = null,
    long? LastTask = null,
    int? Tasks24h = null,
    TriggerCheck? Check = null,
    int? Failures = null,
    TriggerArmed? Armed = null,
    string? Project = null,
    string? CreatedBy = null)
{
    /// <summary>Who saved this rule last (<c>"owner"</c> for the owner's own rules).</summary>
    [JsonIgnore]
    public string Author => CreatedBy ?? "owner";

    /// <summary>True when an agent rather than the owner saved this rule.</summary>
    [JsonIgnore]
    public bool IsAgentRule => Author != "owner";

    /// <summary>A rule that runs again and again. A rule that runs once is a reminder.</summary>
    [JsonIgnore]
    public bool Repeats => Schedule.Kind != "once";

    /// <summary>The row title shown in Behaviour: the send target's own words when it sends a ready text, else the task title.</summary>
    [JsonIgnore]
    public string DisplayTitle => Task.Send?.Title ?? Task.Title;

    /// <summary>True when this rule meets the hub's contract.</summary>
    [JsonIgnore]
    public bool IsValid =>
        Id > 0 &&
        Revision > 0 &&
        TriggerCheck.IsAgentName(Agent) &&
        Schedule.IsValid &&
        Task.IsValid &&
        double.IsFinite(Created) &&
        double.IsFinite(Updated) &&
        (LateMinutes ?? 0) >= 0 &&
        (MaxTasksPerDay ?? 0) >= 0 &&
        Check?.IsValid != false &&
        State.Length > 0 &&
        (Tasks24h ?? 0) >= 0 &&
        LastRun?.IsValid != false &&
        (Project is null || ProjectShape().IsMatch(Project)) &&
        (Author == "owner" || TriggerCheck.IsAgentName(Author)) &&
        (Check?.IsSaved != true || IsAgentRule);

    [GeneratedRegex(@"\A[a-z][a-z0-9-]{1,30}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ProjectShape();
}

/// <summary>Every wake-up rule that is not deleted (<c>GET /ui/triggers</c>, owner feature `triggers`).</summary>
public sealed record TriggerList(
    string Db,
    IReadOnlyList<FleetTrigger> Triggers,
    TriggerLimits? Fleet = null)
{
    /// <summary>The hub's feature word for wake-up rules.</summary>
    public const string Feature = "triggers";

    /// <summary>The hub's feature word for trigger checks.</summary>
    public const string ChecksFeature = "trigger_checks";

    /// <summary>What breaks the hub's contract for this reading, or null when it is valid.</summary>
    public string? Problem(string database)
    {
        if (Db != database) return "the triggers are of another generation";
        if (Triggers.Any(t => t is null)) return "a trigger entry is null";
        if (!Triggers.All(t => t.IsValid)) return "a trigger breaks the hub contract";
        if (Triggers.Select(t => t.Id).Distinct().Count() != Triggers.Count) return "two triggers have one id";
        if (Fleet is { } limits && (limits.MaxTasksPerDay < 0 || limits.Tasks24h < 0))
            return "a fleet trigger limit is negative";
        return null;
    }

    /// <summary>Validates this reading against <paramref name="database"/>, throwing <see cref="HubException"/> on failure.</summary>
    public void Validate(string database)
    {
        if (Problem(database) is { } why) throw HubException.InvalidResponse("GET /ui/triggers", why);
    }
}

/// <summary>Read-only Behaviour summary helpers for wake-up rules, matching the Mac's <c>TriggersView.swift</c> and
/// <c>TaskMarks.swift</c>.</summary>
public static class TriggerBehaviour
{
    private static readonly IReadOnlyDictionary<string, string> ShortWeekdays = new Dictionary<string, string>(StringComparer.Ordinal)
    {
        ["mon"] = "Mon",
        ["tue"] = "Tue",
        ["wed"] = "Wed",
        ["thu"] = "Thu",
        ["fri"] = "Fri",
        ["sat"] = "Sat",
        ["sun"] = "Sun",
    };

    /// <summary>The active and paused schedules of <paramref name="agent"/>, newest id first.</summary>
    public static IReadOnlyList<FleetTrigger> RowsForAgent(TriggerList? list, string agent) =>
        list is null
            ? []
            : list.Triggers
                .Where(t => t is not null && t.Agent == agent && t.State is "active" or "paused")
                .OrderByDescending(t => t.Id)
                .ToList();

    /// <summary>The one thing that is not right: a paused rule's reason, or the hub's reason for a last run that did
    /// not succeed. Returns null when the rule is running cleanly (including a <c>joined</c> run).</summary>
    public static string? Trouble(FleetTrigger trigger)
    {
        if (trigger.State == "paused") return trigger.PausedReason ?? "Paused";
        if (trigger.LastRun is not { } last || last.IsCheckMatch || last.IsGood) return null;
        if (last.Reason is not null) return last.Reason;
        var words = last.State.Replace('_', ' ');
        return words.Length == 0 ? words : char.ToUpperInvariant(words[0]) + words[1..];
    }

    /// <summary>The schedule in few words, for a compact row or hover text.</summary>
    public static string ShortSchedule(TriggerSchedule schedule) => schedule.Kind switch
    {
        "once" => $"Once {(schedule.At ?? "").Replace('T', ' ')}",
        "every" => $"Every {schedule.Minutes ?? 0} min",
        "monthly" => $"Day {schedule.Day ?? 1} · {schedule.Time ?? ""}",
        _ => $"{(schedule.Days is { Count: > 0 } days ? string.Join(", ", days.Select(ShortDay)) : "Daily")} · {schedule.Time ?? ""}",
    };

    /// <summary>The schedule summary for Behaviour's "On a schedule" list, showing the zone only when it differs from
    /// <paramref name="localZone"/> (converting Windows timezone IDs to IANA IDs before comparison).</summary>
    public static string ScheduleSummary(TriggerSchedule schedule, TimeZoneInfo? localZone = null) =>
        ScheduleSummary(schedule, (localZone ?? TimeZoneInfo.Local).Id, CurrentRegionCode());

    internal static string ScheduleSummary(TriggerSchedule schedule, string localZoneId, string? region = null)
    {
        var zone = !string.IsNullOrEmpty(schedule.Timezone) && !IsSameTimeZone(schedule.Timezone, localZoneId, region)
            ? schedule.Timezone
            : null;
        static string JoinParts(params string?[] parts) =>
            string.Join(" · ", parts.Where(p => !string.IsNullOrEmpty(p)));

        return schedule.Kind switch
        {
            "once" => JoinParts("Once", schedule.At?.Replace('T', ' '), zone),
            "every" => $"Every {schedule.Minutes ?? 0} minutes",
            "monthly" => JoinParts($"Day {schedule.Day ?? 1}", schedule.Time, zone),
            _ => schedule.Days is { } days
                ? JoinParts(string.Join(", ", days.Select(ShortDay)), schedule.Time, zone)
                : JoinParts("Daily", schedule.Time, zone),
        };
    }

    internal static string CanonicalIanaId(string timeZoneId, string? region = null)
    {
        var resolved = timeZoneId;
        if (!string.IsNullOrEmpty(region) && TimeZoneInfo.TryConvertWindowsIdToIanaId(timeZoneId, region, out var regionalIana))
            resolved = regionalIana;
        else if (TimeZoneInfo.TryConvertWindowsIdToIanaId(timeZoneId, out var defaultIana))
            resolved = defaultIana;
        return resolved is "UTC" or "Etc/UTC" or "Etc/GMT" or "GMT" ? "UTC" : resolved;
    }

    internal static bool IsSameTimeZone(string scheduleTimezone, string localZoneId, string? region = null) =>
        string.Equals(
            CanonicalIanaId(scheduleTimezone, region),
            CanonicalIanaId(localZoneId, region),
            StringComparison.OrdinalIgnoreCase);

    private static string? CurrentRegionCode()
    {
        try
        {
            return RegionInfo.CurrentRegion.TwoLetterISORegionName;
        }
        catch
        {
            return null;
        }
    }

    /// <summary>When the rule runs, when it runs next, and whose rule it is.</summary>
    public static string When(
        FleetTrigger trigger,
        string agent,
        AgentBook? names = null,
        DateTimeOffset? now = null,
        TimeZoneInfo? localZone = null)
    {
        var parts = new List<string>(3) { ScheduleSummary(trigger.Schedule, localZone) };
        if (trigger.State == "active" && trigger.NextDue is { } due && double.IsFinite(due))
            parts.Add($"next {ScheduleDate(due, trigger.Schedule.Timezone, now, localZone)}");
        if (!trigger.IsAgentRule)
            parts.Add("set by you");
        else if (trigger.Author != agent)
            parts.Add($"set by {(names ?? AgentBook.Empty).Label(trigger.Author)}");
        return string.Join(" · ", parts);
    }

    /// <summary>When a rule runs next, in a few words: <c>"09:00"</c> today, <c>"tomorrow 09:00"</c>, else
    /// <c>"Thu 29 Oct 09:00"</c>. The rule's own time zone decides what today is.</summary>
    public static string ScheduleDate(
        double timestamp,
        string? timezone,
        DateTimeOffset? now = null,
        TimeZoneInfo? localZone = null)
    {
        var zone = timezone is not null && TriggerSchedule.TryFindTimeZone(timezone, out var parsed)
            ? parsed
            : localZone ?? TimeZoneInfo.Local;
        var target = TimeZoneInfo.ConvertTime(DateTimeOffset.UnixEpoch.AddSeconds(timestamp), zone);
        var reference = TimeZoneInfo.ConvertTime(now ?? DateTimeOffset.UtcNow, zone);
        var time = target.ToString("HH:mm", CultureInfo.InvariantCulture);
        if (target.Date == reference.Date) return time;
        if (target.Date == reference.Date.AddDays(1)) return $"tomorrow {time}";
        return target.ToString("ddd d MMM HH:mm", CultureInfo.InvariantCulture);
    }

    private static string ShortDay(string? day) =>
        string.IsNullOrEmpty(day)
            ? ""
            : ShortWeekdays.TryGetValue(day, out var label)
                ? label
                : char.ToUpperInvariant(day[0]) + day[1..];
}

/// <summary>Reflection-free JSON converter for <see cref="TriggerCheck"/>, matching FleetCore's <c>Triggers.swift</c>
/// and UI-API.md 1.191 (<c>form == "read"</c>).</summary>
internal sealed class TriggerCheckJsonConverter : JsonConverter<TriggerCheck>
{
    public override TriggerCheck Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.StartObject)
            throw new JsonException("a trigger check must be a JSON object");
        using var document = JsonDocument.ParseValue(ref reader);
        var root = document.RootElement;

        var code = OptionalString(root, "code");
        var form = OptionalString(root, "form");
        string path;
        string commit;
        string? read = null;
        int? bytes = null;
        string? codeBy = null;
        string? runOn = null;
        TriggerCheckApproval? approval = null;

        if (code == "saved")
        {
            path = "";
            commit = "";
            bytes = RequiredInt32(root, "bytes");
            codeBy = RequiredString(root, "code_by");
            runOn = OptionalString(root, "run_on");
            if (root.TryGetProperty("approval", out var approvalEl) && approvalEl.ValueKind == JsonValueKind.Object &&
                approvalEl.TryGetProperty("prompt", out var promptEl) && promptEl.ValueKind == JsonValueKind.Number &&
                promptEl.TryGetInt64(out var prompt) && prompt > 0 &&
                approvalEl.TryGetProperty("approver", out var approverEl) && approverEl.ValueKind == JsonValueKind.String &&
                approverEl.GetString() is { } approver && TriggerCheck.IsAgentName(approver))
            {
                approval = new TriggerCheckApproval(prompt, approver);
            }
        }
        else if (form == "read")
        {
            read = OptionalString(root, "read");
            path = OptionalString(root, "path") ?? "";
            commit = OptionalString(root, "commit") ?? "";
        }
        else
        {
            path = RequiredString(root, "path");
            commit = RequiredString(root, "commit");
        }

        var sha256 = RequiredString(root, "sha256");

        var args = new Dictionary<string, JsonElement>(StringComparer.Ordinal);
        if (root.TryGetProperty("args", out var argsEl) && argsEl.ValueKind != JsonValueKind.Null)
        {
            if (argsEl.ValueKind != JsonValueKind.Object)
                throw new JsonException("trigger check args must be a JSON object");
            foreach (var prop in argsEl.EnumerateObject())
                args[prop.Name] = prop.Value.Clone();
        }

        var timeoutSeconds = OptionalInt32(root, "timeout_seconds") ?? 30;
        TriggerCheckCondition? condition = null;
        if (root.TryGetProperty("condition", out var condEl) && condEl.ValueKind != JsonValueKind.Null)
        {
            if (condEl.ValueKind != JsonValueKind.Object ||
                !condEl.TryGetProperty("op", out var opEl) || opEl.ValueKind != JsonValueKind.String ||
                opEl.GetString() is not { } op ||
                !condEl.TryGetProperty("value", out var valEl) || valEl.ValueKind != JsonValueKind.Number ||
                !valEl.TryGetDouble(out var val))
                throw new JsonException("trigger check condition must hold op and numeric value");
            condition = new TriggerCheckCondition(op, val);
        }

        var repeatMinutes = OptionalInt32(root, "repeat_minutes");

        return new TriggerCheck(
            Path: path,
            Commit: commit,
            Sha256: sha256,
            Args: args,
            TimeoutSeconds: timeoutSeconds,
            Form: form,
            Read: read,
            Condition: condition,
            RepeatMinutes: repeatMinutes,
            Code: code,
            Bytes: bytes,
            CodeBy: codeBy,
            RunOn: runOn,
            Approval: approval);
    }

    public override void Write(Utf8JsonWriter writer, TriggerCheck value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        if (value.IsSaved)
        {
            writer.WriteString("code", value.Code);
            if (value.Bytes is { } bytes) writer.WriteNumber("bytes", bytes);
            if (value.CodeBy is not null) writer.WriteString("code_by", value.CodeBy);
            if (value.RunOn is not null) writer.WriteString("run_on", value.RunOn);
        }
        else if (value.IsRead)
        {
            if (value.Read is not null) writer.WriteString("read", value.Read);
            if (value.Path.Length > 0) writer.WriteString("path", value.Path);
            if (value.Commit.Length > 0) writer.WriteString("commit", value.Commit);
        }
        else
        {
            writer.WriteString("path", value.Path);
            writer.WriteString("commit", value.Commit);
        }

        writer.WriteString("sha256", value.Sha256);
        writer.WritePropertyName("args");
        writer.WriteStartObject();
        foreach (var (key, item) in value.Args)
        {
            writer.WritePropertyName(key);
            item.WriteTo(writer);
        }
        writer.WriteEndObject();
        writer.WriteNumber("timeout_seconds", value.TimeoutSeconds);
        if (value.Form is not null) writer.WriteString("form", value.Form);
        if (value.Form is null)
        {
            writer.WritePropertyName("condition");
            if (value.Condition is { } cond)
            {
                writer.WriteStartObject();
                writer.WriteString("op", cond.Op);
                writer.WriteNumber("value", cond.Value);
                writer.WriteEndObject();
            }
            else
            {
                writer.WriteNullValue();
            }
            writer.WritePropertyName("repeat_minutes");
            if (value.RepeatMinutes is { } repeat) writer.WriteNumberValue(repeat);
            else writer.WriteNullValue();
        }
        writer.WriteEndObject();
    }

    private static string RequiredString(JsonElement root, string name)
    {
        if (!root.TryGetProperty(name, out var el) || el.ValueKind != JsonValueKind.String || el.GetString() is not { } s)
            throw new JsonException($"trigger check requires string {name}");
        return s;
    }

    private static string? OptionalString(JsonElement root, string name)
    {
        if (!root.TryGetProperty(name, out var el) || el.ValueKind == JsonValueKind.Null) return null;
        if (el.ValueKind != JsonValueKind.String) throw new JsonException($"trigger check {name} must be a string");
        return el.GetString();
    }

    private static int RequiredInt32(JsonElement root, string name)
    {
        if (!root.TryGetProperty(name, out var el) || el.ValueKind != JsonValueKind.Number || !el.TryGetInt32(out var v))
            throw new JsonException($"trigger check requires integer {name}");
        return v;
    }

    private static int? OptionalInt32(JsonElement root, string name)
    {
        if (!root.TryGetProperty(name, out var el) || el.ValueKind == JsonValueKind.Null) return null;
        if (el.ValueKind != JsonValueKind.Number || !el.TryGetInt32(out var v))
            throw new JsonException($"trigger check {name} must be an integer");
        return v;
    }
}
