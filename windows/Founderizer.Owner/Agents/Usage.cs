using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Founderizer.Owner.Agents;

/// <summary>An agent's usage reading from <c>GET /ui/state</c> (<c>agents[].usage</c>), matching FleetCore's
/// <c>AgentUsage</c>: recorded token totals, provider account limits, desktop screen route usage, and the last token
/// reading of the agent's earlier runtime after a switch (<c>runtime_switch</c>).</summary>
public sealed record AgentUsage(
    TokenUsage? Tokens = null,
    AccountLimits? Limits = null,
    ScreenUsage? Screen = null,
    PreviousUsage? Previous = null)
{
    /// <summary>Whether the live parts of this reading pass the hub's bounds and invariants. An invalid
    /// <see cref="Previous"/> reading is dropped at decode so history never hides a live reading.</summary>
    [JsonIgnore]
    public bool IsValid =>
        Tokens?.IsValid != false &&
        Limits?.IsValid != false &&
        Screen?.IsValid != false;

    /// <summary>The agent's recorded tokens: its runtime's sessions, its Codex screen tasks, and its earlier runtime's
    /// total. The reading time and error come from the live readings when there is one: the earlier total is history of
    /// a runtime that no longer runs, so its reading time never makes a current reading look old.</summary>
    [JsonIgnore]
    public TokenUsage? CombinedTokens
    {
        get
        {
            var live = new List<TokenUsage>(2);
            if (Tokens is not null) live.Add(Tokens);
            if (Screen?.Tokens is { } screenTokens) live.Add(screenTokens);

            var parts = new List<TokenUsage>(live.Count + 1);
            parts.AddRange(live);
            if (Previous?.Tokens is { } previousTokens) parts.Add(previousTokens);

            if (parts.Count == 0) return null;
            if (parts.Count == 1) return parts[0];

            var clock = live.Count == 0 ? parts : live;
            var source = live.Count > 1 ? "Workspace sessions and Codex screen events" : clock[0].Source;
            var combinedSource = Previous?.Tokens is null ? source : $"{source}, with the earlier runtime's total";

            long input = 0, output = 0, cacheRead = 0, cacheWrite = 0, total = 0, sessions = 0;
            double? since = null, lastActivity = null;
            foreach (var part in parts)
            {
                checked
                {
                    input += part.Input;
                    output += part.Output;
                    cacheRead += part.CacheRead;
                    cacheWrite += part.CacheWrite;
                    total += part.Total;
                    sessions += part.Sessions;
                }
                if (part.Since is { } partSince && double.IsFinite(partSince))
                    since = since is { } knownSince ? Math.Min(knownSince, partSince) : partSince;
                if (part.LastActivity is { } partLast && double.IsFinite(partLast))
                    lastActivity = lastActivity is { } knownLast ? Math.Max(knownLast, partLast) : partLast;
            }

            var collectedAt = clock[0].CollectedAt;
            string? error = null;
            foreach (var item in clock)
            {
                if (item.CollectedAt < collectedAt) collectedAt = item.CollectedAt;
                error ??= item.Error;
            }

            return new TokenUsage(
                Input: input,
                Output: output,
                CacheRead: cacheRead,
                CacheWrite: cacheWrite,
                Total: total,
                Sessions: sessions,
                CollectedAt: collectedAt,
                Source: combinedSource,
                Scope: "Work recorded by Founderizer",
                Since: since,
                LastActivity: lastActivity,
                Error: error);
        }
    }
}

/// <summary>The token total of an agent's runtime before its latest switch (<c>runtime_switch</c>), from the
/// transcripts that its machine keeps, so it can still take that runtime's final turn after the switch. It is history:
/// it has no account and no allowance, and a switch back replaces it, so nothing counts twice.</summary>
public sealed record PreviousUsage(
    string Runtime,
    double Until,
    TokenUsage? Tokens = null)
{
    [JsonIgnore]
    public bool IsValid =>
        !string.IsNullOrEmpty(Runtime) &&
        Tokens?.IsValid != false &&
        UsageTime.IsValid(Until);
}

/// <summary>Usage of an agent's desktop screen route (Codex screen tasks), kept apart from its primary route.</summary>
public sealed record ScreenUsage(
    TokenUsage? Tokens = null,
    AccountLimits? Limits = null)
{
    [JsonIgnore]
    public bool IsValid =>
        Tokens?.IsValid != false &&
        Limits?.IsValid != false;
}

/// <summary>Recorded token counts of an agent's sessions, using 64-bit counters so fleet totals never overflow 32-bit
/// integers.</summary>
public sealed record TokenUsage(
    long Input,
    long Output,
    long CacheRead,
    long CacheWrite,
    long Total,
    long Sessions,
    double CollectedAt,
    string Source,
    string Scope,
    double? Since = null,
    double? LastActivity = null,
    string? Error = null)
{
    /// <summary>Upper bound of each recorded token counter (10^15, matching Swift's <c>TokenUsage.isValid</c>).</summary>
    public const long MaxTokenCount = 1_000_000_000_000_000L;

    [JsonIgnore]
    public bool IsValid =>
        InRange(Input) && InRange(Output) && InRange(CacheRead) && InRange(CacheWrite) && InRange(Total) &&
        Total == Input + Output + CacheRead + CacheWrite &&
        InRange(Sessions) &&
        UsageTime.IsValid(CollectedAt) &&
        UsageTime.IsValidOptional(Since) &&
        UsageTime.IsValidOptional(LastActivity) &&
        !string.IsNullOrEmpty(Source) &&
        !string.IsNullOrEmpty(Scope);

    /// <summary>Whether the token reading has an error, is older than 10 minutes before <paramref name="time"/>, or is
    /// more than a minute ahead of it.</summary>
    public bool IsStale(double time) =>
        Error is not null ||
        !double.IsFinite(time) ||
        !double.IsFinite(CollectedAt) ||
        time < CollectedAt - 60 ||
        time - CollectedAt > 600;

    private static bool InRange(long count) => count is >= 0 and <= MaxTokenCount;
}

/// <summary>Provider account allowance reading for one route (<c>agents[].usage.limits</c> or
/// <c>agents[].usage.screen.limits</c>), matching FleetCore's <c>AccountLimits</c>.</summary>
public sealed record AccountLimits(
    string Source,
    IReadOnlyList<UsageWindow> Windows,
    double? CollectedAt = null,
    string? Plan = null,
    string? AccountKey = null,
    string? Error = null,
    [property: JsonPropertyName("account_email")] string? RawAccountEmail = null)
{
    /// <summary>The owner feature that adds <c>account_email</c> to an account reading and to <c>/ui/capacity</c>.</summary>
    public const string EmailFeature = "account_email";

    /// <summary>The email of the provider account that this route is signed in to, as its runtime gave it in this
    /// reading. Null when unknown (an older helper, an API key, a local model, Grok, an untimed reading, or a value
    /// outside the hub's email format). Routes share an allowance by <see cref="AccountKey"/>, never by email. This is
    /// the last reading's value; <see cref="CurrentEmail"/> says if it is current.</summary>
    [JsonIgnore]
    public string? AccountEmail =>
        CollectedAt is { } collected && double.IsFinite(collected) ? UsageTime.ReportedEmail(RawAccountEmail) : null;

    [JsonIgnore]
    public bool IsValid
    {
        get
        {
            if (!UsageTime.IsValidOptional(CollectedAt) || string.IsNullOrEmpty(Source) || Windows is null || Windows.Count > 24)
                return false;
            if (Windows.Count > 0 && CollectedAt is null) return false;
            var ids = new HashSet<string>(StringComparer.Ordinal);
            foreach (var window in Windows)
            {
                if (window is null || !window.IsValid || !ids.Add(window.Id)) return false;
            }
            return true;
        }
    }

    /// <summary>No reading time, a time more than 10 minutes before <paramref name="time"/>, or one more than a minute
    /// after it.</summary>
    private bool IsOld(double time) =>
        CollectedAt is not { } collected ||
        !double.IsFinite(collected) ||
        !double.IsFinite(time) ||
        time < collected - 60 ||
        time - collected > 600;

    /// <summary>Whether the reading carries an error or is old at <paramref name="time"/>.</summary>
    public bool IsStale(double time) => Error is not null || IsOld(time);

    /// <summary>The account email while this reading is current at <paramref name="time"/>; null for an unknown email
    /// and for an old reading, which must not look current. An allowance error and missing windows do not hide it: a
    /// reading can name its account when the provider gave no allowance.</summary>
    public string? CurrentEmail(double time) => IsOld(time) ? null : AccountEmail;

    /// <summary>The windows of this account that the owner reads: the one that comes back inside a day and the week of
    /// the plan, in the provider's own order. A window scoped to one model (such as <c>7 days (Fable)</c>) is included
    /// only once something has been spent in it.</summary>
    public IReadOnlyList<UsageWindow> OwnWindows(double time)
    {
        _ = time;
        if (Windows is null || Windows.Count == 0) return [];
        var kept = new List<UsageWindow>(Windows.Count);
        foreach (var window in Windows)
        {
            if (window is null) continue;
            if (!window.IsScoped || (double.IsFinite(window.UsedPercent) && Math.Round(window.UsedPercent, MidpointRounding.AwayFromZero) > 0))
                kept.Add(window);
        }
        return kept;
    }

    /// <summary>The provider reported no whole week of the plan. A reading that gives windows but no whole week has
    /// left unsaid the number a choice of account is made on; a reading with no window at all says nothing here.</summary>
    [JsonIgnore]
    public bool WeekMissing => Windows is { Count: > 0 } && !Windows.Any(w => w is not null && w.IsWholeWeek);

    public bool Equals(AccountLimits? other) =>
        other is not null &&
        Source == other.Source &&
        Nullable.Equals(CollectedAt, other.CollectedAt) &&
        Plan == other.Plan &&
        AccountKey == other.AccountKey &&
        Error == other.Error &&
        RawAccountEmail == other.RawAccountEmail &&
        (Windows is null ? other.Windows is null : other.Windows is not null && Windows.SequenceEqual(other.Windows));

    public override int GetHashCode()
    {
        var hash = new HashCode();
        hash.Add(Source, StringComparer.Ordinal);
        hash.Add(CollectedAt);
        hash.Add(Plan, StringComparer.Ordinal);
        hash.Add(AccountKey, StringComparer.Ordinal);
        hash.Add(Error, StringComparer.Ordinal);
        hash.Add(RawAccountEmail, StringComparer.Ordinal);
        hash.Add(Windows?.Count ?? 0);
        return hash.ToHashCode();
    }
}

/// <summary>One allowance window reported by a provider (for example 5 hours or 7 days), matching FleetCore's
/// <c>UsageWindow</c>.</summary>
public sealed partial record UsageWindow(
    string Id,
    string Label,
    double UsedPercent,
    double? ResetsAt = null,
    long? WindowMinutes = null)
{
    /// <summary>Remaining share in percent, floored at 0 (a provider can report more than 100% used).</summary>
    [JsonIgnore]
    public double RemainingPercent => double.IsFinite(UsedPercent) ? Math.Max(0.0, 100.0 - UsedPercent) : 0.0;

    [JsonIgnore]
    public bool IsValid =>
        !string.IsNullOrEmpty(Id) &&
        !string.IsNullOrEmpty(Label) &&
        double.IsFinite(UsedPercent) &&
        UsedPercent is >= 0 and <= 1_000_000 &&
        UsageTime.IsValidOptional(ResetsAt) &&
        (WindowMinutes is null || WindowMinutes > 0);

    /// <summary>Whether the reported reset time has passed at <paramref name="time"/>.</summary>
    public bool ResetIsPast(double time) =>
        ResetsAt is { } reset && double.IsFinite(reset) && double.IsFinite(time) && reset <= time;

    /// <summary>The length of the window in few characters (<c>5 h</c>, <c>7 d</c>, <c>45 min</c>), or the hub's label
    /// without a length.</summary>
    [JsonIgnore]
    public string ShortLabel
    {
        get
        {
            if (WindowMinutes is not { } minutes || minutes <= 0) return Label;
            if (minutes % 1440 == 0) return $"{(minutes / 1440).ToString(CultureInfo.InvariantCulture)} d";
            if (minutes % 60 == 0) return $"{(minutes / 60).ToString(CultureInfo.InvariantCulture)} h";
            return $"{minutes.ToString(CultureInfo.InvariantCulture)} min";
        }
    }

    /// <summary>The window's short name: its length in few characters (<c>5 h</c>, <c>7 d</c>), with the model the
    /// provider scoped it to (<c>7 d (Fable)</c>), or the label when it carries no length.</summary>
    [JsonIgnore]
    public string ShortTitle
    {
        get
        {
            if (WindowMinutes is not { } minutes || minutes <= 0) return Label;
            var match = string.IsNullOrEmpty(Label) ? Match.Empty : ScopedModel().Match(Label);
            return match.Success ? $"{ShortLabel} {match.Value}" : ShortLabel;
        }
    }

    /// <summary>Whether the provider scoped this window to one model (its label carries a parenthesised name).</summary>
    [JsonIgnore]
    public bool IsScoped => !string.IsNullOrEmpty(Label) && ScopedModel().IsMatch(Label);

    /// <summary>A week of the plan itself: a window of a week or longer (at least 10,080 minutes) that the provider
    /// scoped to no model.</summary>
    [JsonIgnore]
    public bool IsWholeWeek => WindowMinutes is >= 10_080 && !IsScoped;

    /// <summary>Rounds a reset timestamp to the nearest minute (matching the Mac's <c>ResetLine.minute</c>), so two
    /// readings of one account at 14:59:59.9 and 15:00:00.2 agree on 15:00.</summary>
    public static double RoundResetMinute(double resetsAt) =>
        double.IsFinite(resetsAt) ? Math.Round(resetsAt / 60.0, MidpointRounding.AwayFromZero) * 60.0 : resetsAt;

    [GeneratedRegex(@"\([^)]*\)", RegexOptions.CultureInvariant)]
    private static partial Regex ScopedModel();
}

/// <summary>Shared timestamp bounds and email checks matching Swift's <c>Usage.swift</c>.</summary>
internal static class UsageTime
{
    /// <summary>Exclusive upper bound for usage timestamps (year 3000 UTC, matching Swift's <c>validUsageTime</c>).</summary>
    public const double MaxUnixTime = 32_503_680_000;

    public static bool IsValid(double time) => double.IsFinite(time) && time > 0 && time < MaxUnixTime;

    public static bool IsValidOptional(double? time) => time is not { } value || IsValid(value);

    /// <summary>An account email in the hub's format (<c>account_email</c>): at most 254 Unicode scalars, exactly one
    /// <c>@</c> with text on each side, and no whitespace or control/format character (matching Apple Foundation's
    /// <c>CharacterSet.whitespacesAndNewlines</c> and <c>CharacterSet.controlCharacters</c>, including BiDi overrides
    /// such as U+202E and zero-width characters such as U+200B). Any other value counts as unknown, so a bad identity
    /// never hides its reading.</summary>
    public static string? ReportedEmail(string? value)
    {
        if (string.IsNullOrEmpty(value)) return null;
        var at = value.IndexOf('@');
        if (at <= 0 || at == value.Length - 1 || value.IndexOf('@', at + 1) >= 0) return null;

        var scalars = 0;
        for (var i = 0; i < value.Length;)
        {
            if (!Rune.TryGetRuneAt(value, i, out var rune)) return null;
            scalars++;
            if (scalars > 254 || IsDisallowedEmailRune(rune)) return null;
            i += rune.Utf16SequenceLength;
        }
        return value;
    }

    private static bool IsDisallowedEmailRune(Rune rune)
    {
        if (Rune.IsWhiteSpace(rune)) return true;
        var code = rune.Value;
        if (code is '\t' or ' ' or '\u00A0' or '\u1680' or (>= '\u2000' and <= '\u200B') or '\u202F' or '\u205F' or '\u3000'
            or (>= '\n' and <= '\r') or '\u0085' or '\u2028' or '\u2029')
            return true;
        return Rune.GetUnicodeCategory(rune) is
            UnicodeCategory.Control or
            UnicodeCategory.Format or
            UnicodeCategory.SpaceSeparator or
            UnicodeCategory.LineSeparator or
            UnicodeCategory.ParagraphSeparator;
    }
}
