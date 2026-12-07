using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.Json.Serialization;
using Founderizer.Core;

namespace Founderizer.Owner.Servers;

/// <summary>One window of a provider allowance, as the provider reported it. A value not reported is null, never zero.</summary>
public sealed record CapacityWindow(
    string Label,
    double? UsedPercent = null,
    double? RemainingPercent = null,
    double? ResetsAt = null,
    long? WindowMinutes = null)
{
    /// <summary>Checks the window's bounds as Swift's <c>CapacityWindow.isValid</c> does.</summary>
    [JsonIgnore]
    public bool IsValid =>
        Label.Length > 0 && Label.Length <= 120 &&
        (UsedPercent is null || (double.IsFinite(UsedPercent.Value) && UsedPercent.Value is >= 0 and <= 1_000_000)) &&
        (RemainingPercent is null || (double.IsFinite(RemainingPercent.Value) && RemainingPercent.Value is >= 0 and <= 100)) &&
        (ResetsAt is null || double.IsFinite(ResetsAt.Value)) &&
        (WindowMinutes is null || WindowMinutes.Value > 0);

    /// <summary>True when this window has a reset timestamp at or before <paramref name="time"/>.</summary>
    public bool ResetIsPast(double time) => ResetsAt is { } resets && resets <= time;
}

/// <summary>The kind of an <see cref="AllowanceState"/>.</summary>
public enum AllowanceKind
{
    Unknown,
    AwaitingReading,
    Available,
    UsedUp,
}

/// <summary>What the latest reading says about an account's allowance now (the Mac's <c>AllowanceState</c>).</summary>
public abstract record AllowanceState
{
    private AllowanceState() { }

    public abstract AllowanceKind Kind { get; }

    /// <summary>No reading, or no window with a reported use.</summary>
    public sealed record Unknown : AllowanceState
    {
        public override AllowanceKind Kind => AllowanceKind.Unknown;
    }

    /// <summary>The reading is old or failed, or a used-up window's reset has passed: a new reading is needed first.</summary>
    public sealed record AwaitingReading : AllowanceState
    {
        public override AllowanceKind Kind => AllowanceKind.AwaitingReading;
    }

    /// <summary>A current reading shows available allowance.</summary>
    public sealed record Available : AllowanceState
    {
        public override AllowanceKind Kind => AllowanceKind.Available;
    }

    /// <summary>A current reading or hold shows a used-up window. <paramref name="Until"/> is the known reset time, or
    /// null when none is known (an estimate is never treated as a reset).</summary>
    public sealed record UsedUp(double? Until = null) : AllowanceState
    {
        public override AllowanceKind Kind => AllowanceKind.UsedUp;
    }
}

/// <summary>GET /ui/capacity (owner API 1.10, the Mac's <c>CapacityReport</c>): accounts grouped by provider identity and
/// every agent's routes, holds, eligibility and workload.</summary>
public sealed record CapacityReport(
    string Db,
    double Time,
    double StaleAfter,
    IReadOnlyList<CapacityAccount> Accounts,
    IReadOnlyList<CapacityAgent> Agents)
{
    /// <summary>The feature word for account emails on routes and accounts.</summary>
    public const string AccountEmailFeature = "account_email";

    /// <summary>Looks up an account by its group key, or null.</summary>
    public CapacityAccount? Account(string? group) =>
        group is null ? null : Accounts.FirstOrDefault(a => a.Group == group);

    /// <summary>Validates this report against <paramref name="database"/> (the Mac's <c>CapacityReport.validate</c>).
    /// Returns the problem message, or null when valid.</summary>
    public string? Problem(string database)
    {
        if (Db != database) return "the capacity report is of another generation";
        if (!double.IsFinite(Time)) return "time is not finite";
        if (!double.IsFinite(StaleAfter) || StaleAfter <= 0) return "stale_after is not positive and finite";
        if (Accounts.Count > 1000 || Agents.Count > 1000) return "more than 1000 accounts or agents";

        var accountGroups = new HashSet<string>(StringComparer.Ordinal);
        foreach (var account in Accounts)
        {
            if (account is null) return "an account entry is null";
            if (account.Labels.Any(l => l is null)) return "an account label is null";
            if (account.Routes.Any(r => r is null)) return "an account route is null";
            if (account.Windows.Any(w => w is null)) return "an account window is null";
            if (account.Samples.Any(s => s is null)) return "an account sample is null";
            if (account.Group.Length == 0 || account.State.Length == 0) return "an account lacks a group or state";
            if (!accountGroups.Add(account.Group)) return "two accounts share one group";
            if (account.Windows.Count > 24 || !account.Windows.All(w => w.IsValid)) return "an account has invalid windows";
            if (!FiniteOrNull(account.Until) || !FiniteOrNull(account.RetryAt) || !FiniteOrNull(account.ReadAt))
                return "an account timestamp is not finite";
            if (!account.Routes.All(r => IsRouteName(r.Route))) return "an account names an unknown route";
            if (!account.IsIdentified && account.Provider is not null) return "an unknown account group names a provider";
        }

        var agentNames = new HashSet<string>(StringComparer.Ordinal);
        foreach (var agent in Agents)
        {
            if (agent is null) return "an agent entry is null";
            if (agent.Routes.Any(r => r is null)) return "an agent route is null";
            if (agent.Projects is { } projects && projects.Any(p => p is null)) return "an agent project is null";
            if (agent.Expertise is { } expertise && expertise.Any(e => e is null)) return "an agent expertise entry is null";
            if (agent.WhyNot is { } whyNot && whyNot.Any(w => w is null)) return "an agent why_not entry is null";
            if (!agentNames.Add(agent.Agent)) return "two entries name one agent";
            if ((agent.Workload?.Open ?? 0) < 0) return "an agent has a negative open workload";
            if (!FiniteOrNull(agent.Hold?.Until) || !FiniteOrNull(agent.Hold?.RetryAt))
                return "an agent hold timestamp is not finite";
            var seenRoutes = new HashSet<string>(StringComparer.Ordinal);
            foreach (var route in agent.Routes)
            {
                if (!IsRouteName(route.Route)) return "an agent has an unknown route";
                if (!seenRoutes.Add(route.Route)) return "an agent repeats one route";
                if (!FiniteOrNull(route.ReadAt) || !FiniteOrNull(route.Until) ||
                    !FiniteOrNull(route.RetryAt) || !FiniteOrNull(route.AccountEmailReadAt))
                    return "a route timestamp is not finite";
                if (route.Group is not null && !accountGroups.Contains(route.Group))
                    return "a route names an account group not in the report";
            }
        }
        return null;
    }

    /// <summary>Validates this report against <paramref name="database"/>, throwing <see cref="HubException"/> if invalid.</summary>
    public void Validate(string database)
    {
        if (Problem(database) is { } why) throw HubException.InvalidResponse("GET /ui/capacity", why);
    }

    /// <summary>An account email in the hub's format (<c>account_email</c>): at most 254 Unicode scalars, exactly one
    /// <c>@</c> with non-empty text on both sides, no whitespace and no control character. Any other value returns null so
    /// a bad identity never hides its reading.</summary>
    public static string? ReportedEmail(string? value)
    {
        if (string.IsNullOrEmpty(value)) return null;
        var scalars = 0;
        foreach (var rune in value.EnumerateRunes())
        {
            scalars++;
            if (scalars > 254 || Rune.IsWhiteSpace(rune) || Rune.IsControl(rune)) return null;
        }
        var at = value.IndexOf('@');
        if (at <= 0 || at == value.Length - 1 || value.IndexOf('@', at + 1) >= 0) return null;
        return value;
    }

    private static bool IsRouteName(string route) => route is "primary" or "screen";
    private static bool FiniteOrNull(double? value) => value is null || double.IsFinite(value.Value);
}

/// <summary>Reference to one route of an agent inside <see cref="CapacityAccount.Routes"/>.</summary>
public sealed record CapacityRouteRef(string Agent, string Route);

/// <summary>One provider-allowance sample belonging to an account.</summary>
public sealed record CapacitySample(string Agent, string Route, bool Stale, double? ReadAt = null, string? Error = null);

/// <summary>One provider account in GET /ui/capacity, grouped by provider identity (never merged by owner label).</summary>
public sealed record CapacityAccount(
    string Group,
    IReadOnlyList<string> Labels,
    IReadOnlyList<CapacityRouteRef> Routes,
    IReadOnlyList<CapacityWindow> Windows,
    IReadOnlyList<CapacitySample> Samples,
    string State,
    string? Provider = null,
    string? Label = null,
    string? Plan = null,
    double? ReadAt = null,
    bool? Stale = null,
    string? Error = null,
    string? Mismatch = null,
    string? Reason = null,
    double? Until = null,
    double? RetryAt = null,
    [property: JsonPropertyName("emails")] IReadOnlyList<string>? RawEmails = null)
{
    /// <summary>True when this account carries a provider identity rather than an <c>unknown:</c> per-route group.</summary>
    [JsonIgnore]
    public bool IsIdentified => !Group.StartsWith("unknown:", StringComparison.Ordinal);

    /// <summary>Valid reported account emails (feature <c>account_email</c>), filtering out malformed entries.</summary>
    [JsonIgnore]
    public IReadOnlyList<string> Emails =>
        RawEmails is null
            ? []
            : RawEmails.Select(CapacityReport.ReportedEmail).Where(e => e is not null).Select(e => e!).ToList();

    /// <summary>The hub's allowance state aged to <paramref name="time"/> against <paramref name="staleAfter"/>.</summary>
    public AllowanceState Allowance(double time, double staleAfter)
    {
        switch (State)
        {
            case "limited":
                if (Until is { } until)
                    return until > time ? new AllowanceState.UsedUp(until) : new AllowanceState.AwaitingReading();
                if (RetryAt is not null)
                    return new AllowanceState.UsedUp(null);
                return ReadAt is { } limitedRead && Stale != true && time - limitedRead <= staleAfter && time >= limitedRead - 60
                    ? new AllowanceState.UsedUp(null)
                    : new AllowanceState.AwaitingReading();
            case "available":
                if (ReadAt is not { } read) return new AllowanceState.Unknown();
                if (Stale == true || Error is not null || time - read > staleAfter || time < read - 60 ||
                    Windows.Any(w => w.ResetIsPast(time)))
                    return new AllowanceState.AwaitingReading();
                return new AllowanceState.Available();
            default:
                return ReadAt is null ? new AllowanceState.Unknown() : new AllowanceState.AwaitingReading();
        }
    }
}

/// <summary>One route (<c>primary</c> or <c>screen</c>) of an agent in GET /ui/capacity.</summary>
public sealed record CapacityRoute(
    string Route,
    bool Stale,
    string State,
    string? Runtime = null,
    string? Group = null,
    double? ReadAt = null,
    string? Reason = null,
    double? Until = null,
    double? RetryAt = null,
    [property: JsonPropertyName("account_email")] string? RawAccountEmail = null,
    double? AccountEmailReadAt = null)
{
    /// <summary>The valid email of the provider account this route is signed in to, or null when unknown/invalid.</summary>
    [JsonIgnore]
    public string? AccountEmail => CapacityReport.ReportedEmail(RawAccountEmail);
}

/// <summary>A hub scheduling hold across all of an agent's work after a session reached its usage limit.</summary>
public sealed record CapacityHold(
    string? Reason = null,
    double? Until = null,
    double? RetryAt = null,
    long? Task = null,
    string? Route = null);

/// <summary>One project membership of an agent in GET /ui/capacity.</summary>
public sealed record CapacityMembership(string Project, string Role);

/// <summary>Open workload counts of an agent in GET /ui/capacity.</summary>
public sealed record CapacityWorkload(long Open, IReadOnlyList<long>? Tasks = null);

/// <summary>One agent entry in GET /ui/capacity.</summary>
public sealed record CapacityAgent(
    string Agent,
    IReadOnlyList<CapacityRoute> Routes,
    string? Title = null,
    string? Role = null,
    bool? Active = null,
    IReadOnlyList<string>? Expertise = null,
    IReadOnlyList<CapacityMembership>? Projects = null,
    string? ReportsTo = null,
    string? Account = null,
    double? SeenAt = null,
    CapacityHold? Hold = null,
    CapacityWorkload? Workload = null,
    bool? Eligible = null,
    IReadOnlyList<string>? WhyNot = null);

/// <summary>The kind of a <see cref="RouteAvailability"/>.</summary>
public enum RouteAvailabilityKind
{
    Agent,
    LocalModel,
    Account,
}

/// <summary>What one route of an agent can take now: an agent-level state, a local model with no provider account, or its
/// account's aged allowance (the Mac's <c>RouteAvailability</c>).</summary>
public abstract record RouteAvailability
{
    private RouteAvailability() { }

    public abstract RouteAvailabilityKind Kind { get; }

    public sealed record Agent(string State) : RouteAvailability
    {
        public override RouteAvailabilityKind Kind => RouteAvailabilityKind.Agent;
    }

    public sealed record LocalModel : RouteAvailability
    {
        public override RouteAvailabilityKind Kind => RouteAvailabilityKind.LocalModel;
    }

    public sealed record Account(AllowanceState Allowance) : RouteAvailability
    {
        public override RouteAvailabilityKind Kind => RouteAvailabilityKind.Account;
    }
}

/// <summary>The app's view of GET /ui/capacity over time (the Mac's <c>CapacityFeed</c>, also used by Usage pages): keeps
/// the latest report and error, treating readings as current only while Fleet is fresh, the latest fetch succeeded and the
/// report is at most <see cref="MaxAge"/> seconds old.</summary>
public sealed class CapacityFeed
{
    public const double MaxAge = 90.0;

    public CapacityReport? Report { get; private set; }
    public string? Error { get; private set; }

    public void Received(CapacityReport report)
    {
        Report = report;
        Error = null;
    }

    public void Failed(Exception error)
    {
        Error = error is HubException hub
            ? hub.Kind == HubErrorKind.Refusal && hub.Auth is null && !string.IsNullOrEmpty(hub.HubWords)
                ? hub.HubWords
                : hub.Message
            : "Capacity could not be read.";
    }

    public void Failed(string? message)
    {
        Error = string.IsNullOrWhiteSpace(message) ? "Capacity could not be read." : message;
    }

    public bool IsCurrent(double now, bool fresh) =>
        fresh && Error is null && Report is { } report && now - report.Time <= MaxAge && now >= report.Time - 60;

    public RouteAvailability Availability(CapacityRoute route, double now, bool fresh)
    {
        if (route.Group is not { } group)
            return route.State == "available" ? new RouteAvailability.LocalModel() : new RouteAvailability.Agent(route.State);
        if (Report?.Account(group) is not { } account || route.State != account.State)
            return new RouteAvailability.Agent(route.State);
        return new RouteAvailability.Account(Allowance(account, now, fresh));
    }

    public AllowanceState Allowance(CapacityAccount account, double now, bool fresh)
    {
        if (!IsCurrent(now, fresh) || Report is not { } report)
            return account.ReadAt is null ? new AllowanceState.Unknown() : new AllowanceState.AwaitingReading();
        return account.Allowance(now, report.StaleAfter);
    }

    /// <summary>The account email of a route from a current report and from the route's own non-stale email reading.</summary>
    public string? Email(CapacityRoute route, double now, bool fresh)
    {
        if (!IsCurrent(now, fresh) || Report is not { } report || route.AccountEmailReadAt is not { } read ||
            now - read > report.StaleAfter || now < read - 60)
            return null;
        return route.AccountEmail;
    }

    /// <summary>The emails of an account currently confirmed by its routes: one route's newer reading never refreshes
    /// another route's stale email.</summary>
    public IReadOnlyList<string> Emails(CapacityAccount account, double now, bool fresh)
    {
        var current = (Report?.Agents ?? [])
            .SelectMany(a => a.Routes)
            .Where(r => r.Group == account.Group)
            .Select(r => Email(r, now, fresh))
            .Where(e => e is not null)
            .Select(e => e!)
            .ToHashSet(StringComparer.Ordinal);
        return account.Emails.Where(current.Contains).ToList();
    }
}
