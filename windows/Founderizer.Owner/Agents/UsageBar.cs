using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using Founderizer.Core;

namespace Founderizer.Owner.Agents;

/// <summary>The usage limit of one agent in the Agents table, as one bar: the window with the highest used share in the
/// newest reading of the agent's provider account (<c>agents[].usage.limits</c>). Agents that share an account
/// (<see cref="AccountLimits.AccountKey"/>) show the same bar, and shares are never added up. A missing reading stays
/// unknown, never 0%; an old reading says that it is old; and a usage-limit hold of the hub (<c>agents[].limit</c>)
/// puts its end in the place of the window.</summary>
public sealed record UsageBar
{
    /// <summary>The color of the bar: neutral below 80%, orange from 80%, red at the limit, 100%. It follows the whole
    /// percent that the words show, so that the bar and its number always agree.</summary>
    public enum Level
    {
        Low,
        High,
        Full,
    }

    /// <summary>The errors with which the hub keeps a reading of an account that the agent's runtime is no longer
    /// signed in to. Such a reading is history, never the allowance of the runtime's account now: it gives no other
    /// agent its bar, and it takes no bar of its account.</summary>
    public static IReadOnlySet<string> IdentityErrors { get; } = new HashSet<string>(StringComparer.Ordinal)
    {
        "CLI sign-in is required.",
        "The signed-in account changed.",
    };

    /// <summary>The shown window; null without a reading that has a window, and for a local model.</summary>
    public UsageWindow? Window { get; init; }

    /// <summary>The reading of the shown window, or the agent's own reading when no reading has a window.</summary>
    public AccountLimits? Reading { get; init; }

    /// <summary>The hold of the agent's work until its usage limit resets; null without a hold.</summary>
    public RuntimeLimit? Limit { get; init; }

    /// <summary>The other agents whose bar shows the same account, in the hub's order.</summary>
    public IReadOnlyList<string> SharedWith { get; init; }

    public bool IsLocalModel { get; init; }

    /// <summary>Why the reading is missing or old, in the hub's words: an invalid reading, or the reading's own error.</summary>
    public string? Problem { get; init; }

    /// <summary>The hub state is current. Without it, every reading and every hold is the last one known.</summary>
    public bool IsFresh { get; init; }

    private double ServerTime { get; init; }

    public UsageBar(
        UsageWindow? window,
        AccountLimits? reading,
        RuntimeLimit? limit,
        IReadOnlyList<string>? sharedWith,
        bool isLocalModel,
        string? problem,
        bool isFresh,
        double serverTime)
    {
        Window = window;
        Reading = reading;
        Limit = limit;
        SharedWith = sharedWith ?? Array.Empty<string>();
        IsLocalModel = isLocalModel;
        Problem = problem;
        IsFresh = isFresh;
        ServerTime = serverTime;
    }

    /// <summary>Maps a whole percent to its <see cref="Level"/> (matching Swift's <c>UsageBar.Level(percent:)</c>).</summary>
    public static Level LevelOf(int percent) =>
        percent >= 100 ? Level.Full : percent >= 80 ? Level.High : Level.Low;

    /// <summary>The used share of the window in whole percent, as the words show it (rounded away from zero, matching
    /// Swift's <c>Double.rounded()</c>). Null without a window or for a non-finite share.</summary>
    public int? Percent
    {
        get
        {
            if (Window is null || !double.IsFinite(Window.UsedPercent)) return null;
            var rounded = Math.Round(Window.UsedPercent, MidpointRounding.AwayFromZero);
            return rounded is >= int.MinValue and <= int.MaxValue ? (int)rounded : null;
        }
    }

    /// <summary>The color level of the bar, matching <see cref="Percent"/>.</summary>
    public Level? BarLevel => Percent is { } percent ? LevelOf(percent) : null;

    /// <summary>The full part of the bar, from 0 to 1. A provider can report more than 100%.</summary>
    public double Fill => Math.Min(100, Math.Max(0, Percent ?? 0)) / 100.0;

    /// <summary>The share is the last value known, not the current one: no current hub state, an old reading or one
    /// with an error, or a reset that has passed since the reading. Fleet never assumes that a reset happened.</summary>
    public bool IsStale =>
        Window is not null &&
        Reading is not null &&
        Percent is not null &&
        (!IsFresh || Reading.IsStale(ServerTime) || Window.ResetIsPast(ServerTime));

    /// <summary>The words are the last fact known: an old window, or a hold in a hub state that is not current.</summary>
    public bool WordsAreOld => Limit is null ? IsStale : !IsFresh;

    /// <summary>The words beside the bar: <c>Usage limit until 14:30</c> while the hub holds the agent's work,
    /// <c>5 h · 40%</c> for a window, else <c>Local model</c> or <c>Not reported</c>. <paramref name="time"/> writes a
    /// coming time in few characters.</summary>
    public string Words(Func<double, string> time)
    {
        if (Limit is not null) return $"Usage limit until {time(Limit.Until)}";
        if (Window is not null && Percent is { } percent)
            return $"{Window.ShortLabel} · {percent.ToString(CultureInfo.InvariantCulture)}%";
        return IsLocalModel ? "Local model" : "Not reported";
    }

    /// <summary>The hover text: the hold; the window's full name, its share and its reset; the time of an old reading;
    /// the reason for a missing or old reading; and the agents on the same account. <paramref name="date"/> writes a
    /// date and a time; <paramref name="names"/> formats agent labels (defaults to <see cref="AgentBook.Empty"/>).</summary>
    public string Help(Func<double, string> date, AgentBook? names = null)
    {
        var lines = new List<string>();
        if (Limit is not null)
        {
            lines.Add(Limit.ResetKnown
                ? $"Usage limit reached. The hub holds this agent's work until {date(Limit.Until)}."
                : $"Usage limit reached. The hub holds this agent's work until about {date(Limit.Until)}. The provider gave no reset time.");
        }
        if (Window is not null && Percent is { } percent)
        {
            var reset = Window.ResetsAt is { } resetsAt && double.IsFinite(resetsAt)
                ? $"resets {date(resetsAt)}"
                : "reset not reported";
            lines.Add($"{Window.Label}: {percent.ToString(CultureInfo.InvariantCulture)}% used · {reset}");
            if (IsStale)
            {
                var collected = Reading?.CollectedAt is { } at && double.IsFinite(at)
                    ? date(at)
                    : "time not reported";
                lines.Add($"Last reading: {collected}");
            }
        }
        else if (IsLocalModel)
        {
            lines.Add("A local model has no account limits.");
        }
        else if (Problem is null)
        {
            lines.Add("No usage reading yet.");
        }
        if (Problem is not null) lines.Add(Problem);
        if (SharedWith.Count > 0)
            lines.Add($"Same account as {FormatAgentList(SharedWith, names ?? AgentBook.Empty)}.");
        return string.Join("\n", lines);
    }

    /// <summary>The bar of each agent, by name. <paramref name="time"/> is the hub's time of the state.</summary>
    public static IReadOnlyDictionary<string, UsageBar> Bars(IReadOnlyList<OwnerAgentState> agents, double time, bool isFresh)
    {
        static string? AccountOf(AccountLimits? reading) =>
            reading is null || IdentityErrors.Contains(reading.Error ?? "") ? null : reading.AccountKey;

        static double CollectedScore(AccountLimits reading) =>
            reading.CollectedAt is { } at && double.IsFinite(at) ? at : 0.0;

        // The newest reading of each account, from each route of each agent: a desktop route can use the account of
        // another agent's own route.
        var newest = new Dictionary<string, AccountLimits>(StringComparer.Ordinal);
        foreach (var agent in agents)
        {
            foreach (var candidate in new[] { agent.AccountLimits, agent.Usage?.Screen?.Limits })
            {
                if (candidate is null || AccountOf(candidate) is not { } key) continue;
                if (newest.TryGetValue(key, out var known) && CollectedScore(known) >= CollectedScore(candidate))
                    continue;
                newest[key] = candidate;
            }
        }

        var result = new Dictionary<string, UsageBar>(StringComparer.Ordinal);
        foreach (var agent in agents)
        {
            if (result.ContainsKey(agent.Name)) continue;
            var key = AccountOf(agent.AccountLimits);
            var reading = key is not null && newest.TryGetValue(key, out var latest) ? latest : agent.AccountLimits;
            IReadOnlyList<string> shared = key is null
                ? Array.Empty<string>()
                : agents.Where(other => other.Name != agent.Name && AccountOf(other.AccountLimits) == key)
                        .Select(other => other.Name)
                        .ToList();
            var bar = new UsageBar(
                window: HighestWindow(reading?.Windows),
                reading: reading,
                limit: agent.Limit,
                sharedWith: shared,
                isLocalModel: agent.LocalModel == true,
                problem: agent.UsageError ?? reading?.Error,
                isFresh: isFresh,
                serverTime: time);
            result.Add(agent.Name, bar);
        }
        return result;
    }

    /// <summary>The columns of the Usage page: the short name of each window that the bars' readings show their owner
    /// (<see cref="AccountLimits.OwnWindows"/>), once, so that one window of every row stands under one head
    /// (<c>5 h</c>, <c>7 d</c>). Shorter windows come first; windows of one length keep the order in which the readings
    /// first give them, and a window with no length comes last.</summary>
    public static IReadOnlyList<string> Columns(IReadOnlyList<UsageBar> bars, double time)
    {
        var found = new List<(string Title, long Minutes, int Offset)>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var bar in bars)
        {
            if (bar.Reading is null) continue;
            foreach (var window in bar.Reading.OwnWindows(time))
            {
                var title = window.ShortTitle;
                if (seen.Add(title))
                {
                    var minutes = window.WindowMinutes is { } value && value > 0 ? value : long.MaxValue;
                    found.Add((title, minutes, found.Count));
                }
            }
        }
        found.Sort((a, b) =>
        {
            var byLength = a.Minutes.CompareTo(b.Minutes);
            return byLength != 0 ? byLength : a.Offset.CompareTo(b.Offset);
        });
        return found.Select(entry => entry.Title).ToList();
    }

    /// <summary>Whether at least two agents share an account across <paramref name="bars"/> (used to decide whether to
    /// poll <c>GET /ui/costs</c> for account shares).</summary>
    public static bool HasSharedAccount(IReadOnlyDictionary<string, UsageBar> bars) =>
        bars.Values.Any(bar => bar.SharedWith.Count > 0);

    private static UsageWindow? HighestWindow(IReadOnlyList<UsageWindow>? windows)
    {
        if (windows is null || windows.Count == 0) return null;
        UsageWindow? highest = null;
        foreach (var window in windows)
        {
            if (window is null || !double.IsFinite(window.UsedPercent)) continue;
            if (highest is null || window.UsedPercent > highest.UsedPercent)
                highest = window;
        }
        return highest;
    }

    internal static string FormatAgentList(IReadOnlyList<string> agents, AgentBook names)
    {
        var labels = agents.Select(names.Label).ToList();
        return labels.Count switch
        {
            0 => "",
            1 => labels[0],
            _ => $"{string.Join(", ", labels.Take(labels.Count - 1))} and {labels[^1]}",
        };
    }

    public bool Equals(UsageBar? other) =>
        other is not null &&
        Equals(Window, other.Window) &&
        Equals(Reading, other.Reading) &&
        Equals(Limit, other.Limit) &&
        SharedWith.SequenceEqual(other.SharedWith, StringComparer.Ordinal) &&
        IsLocalModel == other.IsLocalModel &&
        Problem == other.Problem &&
        IsFresh == other.IsFresh &&
        ServerTime.Equals(other.ServerTime);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        hash.Add(Window);
        hash.Add(Reading);
        hash.Add(Limit);
        hash.Add(SharedWith.Count);
        hash.Add(IsLocalModel);
        hash.Add(Problem, StringComparer.Ordinal);
        hash.Add(IsFresh);
        hash.Add(ServerTime);
        return hash.ToHashCode();
    }
}
