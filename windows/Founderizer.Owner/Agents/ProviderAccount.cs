using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using Founderizer.Core;

namespace Founderizer.Owner.Agents;

/// <summary>What the hub's readings say about the email of a route's provider account. It is the runtime's own
/// identity: an owner's account label never stands for it, and an old reading never looks current.</summary>
public abstract record AccountEmail
{
    private AccountEmail() { }

    /// <summary>The email of a current reading.</summary>
    public sealed record Current(string Value) : AccountEmail;

    /// <summary>The last reading had this email, but the reading is old or the hub state is not current.</summary>
    public sealed record Old(string Value) : AccountEmail;

    /// <summary>The readings give no email: an older helper, an API key, a local model, or no reading yet.</summary>
    public sealed record Unknown : AccountEmail
    {
        public static Unknown Instance { get; } = new();
        private Unknown() { }
    }

    /// <summary>Reads the account email from <paramref name="limits"/> at <paramref name="time"/>; null on a hub
    /// without the <see cref="AccountLimits.EmailFeature"/> feature.</summary>
    public static AccountEmail? Of(AccountLimits? limits, double time, bool fresh, IReadOnlyList<string>? features)
    {
        if (features is null || !features.Contains(AccountLimits.EmailFeature)) return null;
        if (fresh && limits?.CurrentEmail(time) is { } current) return new Current(current);
        if (limits?.AccountEmail is { } old) return new Old(old);
        return Unknown.Instance;
    }

    /// <summary>The words of a compact line.</summary>
    public string Words => this switch
    {
        Current current => current.Value,
        Old => "Email reading is old",
        _ => "Email not reported",
    };

    /// <summary>The address the last reading named, current or not; null when no reading named one.</summary>
    public string? Address => this switch
    {
        Current current => current.Value,
        Old old => old.Value,
        _ => null,
    };

    public bool IsOld => this is Old;

    public bool IsUnknown => this is Unknown;
}

/// <summary>One agent's provider and account, in the owner's own words (matching FleetCore's
/// <c>ProviderAccountFacts</c>). Every line of the agent's Account card, chat panel, and Agents table comes from here
/// so no two views name one fact two ways.</summary>
public sealed record ProviderAccountFacts
{
    /// <summary>The provider the agent runs on, as the hub names it (<c>claude</c>, <c>codex</c>, <c>grok</c>).</summary>
    public string Runtime { get; init; }

    public AccountEmail? Email { get; init; }

    /// <summary>The plan the provider itself reported (<c>Claude Max 5x</c>, <c>plus</c>), never an owner's label.</summary>
    public string? Plan { get; init; }

    public bool LocalModel { get; init; }

    /// <summary>The provider reported no window for the week: a silence, never a 0% row.</summary>
    public bool WeekMissing { get; init; }

    /// <summary>What the agent's machine last said about that provider's sign-in; null when it has not said.</summary>
    public bool? SignedIn { get; init; }

    /// <summary>The reading is the last one known, not the current one.</summary>
    public bool Stale { get; init; }

    public double? CollectedAt { get; init; }

    /// <summary>The other agents whose allowance is this same account (<see cref="AccountLimits.AccountKey"/>), in the
    /// hub's order.</summary>
    public IReadOnlyList<string> SharedWith { get; init; }

    /// <summary>The tokens the hub has recorded for this agent, across its routes.</summary>
    public long? Tokens { get; init; }

    /// <summary>The reading's own error, in the hub's words.</summary>
    public string? Error { get; init; }

    public ProviderAccountFacts(
        string runtime,
        AccountEmail? email,
        string? plan,
        bool localModel = false,
        bool weekMissing = false,
        bool? signedIn = null,
        bool stale = false,
        double? collectedAt = null,
        IReadOnlyList<string>? sharedWith = null,
        long? tokens = null,
        string? error = null)
    {
        Runtime = runtime;
        Email = email;
        Plan = plan;
        LocalModel = localModel;
        WeekMissing = weekMissing;
        SignedIn = signedIn;
        Stale = stale;
        CollectedAt = collectedAt;
        SharedWith = sharedWith ?? Array.Empty<string>();
        Tokens = tokens;
        Error = error;
    }

    /// <summary>Builds the primary account facts of <paramref name="agent"/> from the hub state and its
    /// <see cref="UsageBar"/> (matching Swift's <c>ProviderAccountSection.facts(_:)</c>).</summary>
    public static ProviderAccountFacts Of(
        OwnerAgentState agent,
        UsageBar? bar,
        double time,
        bool isFresh,
        IReadOnlyList<string>? features,
        bool? signedIn = null)
    {
        var limits = agent.AccountLimits;
        return new ProviderAccountFacts(
            runtime: agent.Runtime,
            email: AccountEmail.Of(limits, time, isFresh, features),
            plan: limits?.Plan,
            localModel: agent.LocalModel == true,
            weekMissing: limits?.WeekMissing == true,
            signedIn: signedIn,
            stale: !isFresh || limits?.IsStale(time) == true,
            collectedAt: limits?.CollectedAt,
            sharedWith: bar?.SharedWith,
            tokens: agent.Usage?.CombinedTokens?.Total,
            error: agent.UsageError ?? limits?.Error);
    }

    /// <summary>Builds the desktop tasks account facts of <paramref name="agent"/> when its screen route names a
    /// provider account, or null otherwise (matching Swift's <c>ProviderAccountSection.desktopRow(_:)</c>).</summary>
    public static ProviderAccountFacts? DesktopOf(
        OwnerAgentState agent,
        double time,
        bool isFresh,
        IReadOnlyList<string>? features)
    {
        if (agent.Usage?.Screen?.Limits is not { } screen) return null;
        if (AccountEmail.Of(screen, time, isFresh, features) is not { IsUnknown: false } email) return null;
        var runtime = screen.Source.Contains("codex", StringComparison.OrdinalIgnoreCase) ? "codex" : agent.Runtime;
        return new ProviderAccountFacts(
            runtime: runtime,
            email: email,
            plan: screen.Plan,
            stale: !isFresh || screen.IsStale(time),
            collectedAt: screen.CollectedAt,
            error: screen.Error);
    }

    /// <summary>The account as its own title: the address the provider reported, <c>Local model</c>, or
    /// <c>Account not reported</c>. Never an owner's label.</summary>
    public string Title => LocalModel ? "Local model" : Email?.Address ?? "Account not reported";

    /// <summary>The muted line under the title, including <c>last reading</c> when the reading is old.</summary>
    public string Detail => Line(age: true, AgentBook.Empty);

    /// <summary>The muted line under the title using <paramref name="names"/> to format shared agents.</summary>
    public string DetailFor(AgentBook? names) => Line(age: true, names ?? AgentBook.Empty);

    /// <summary>The same muted line without the age of the reading (for the desktop tasks row, where age stays behind
    /// the row).</summary>
    public string DetailWithoutAge => Line(age: false, AgentBook.Empty);

    /// <summary>The muted line without age using <paramref name="names"/> to format shared agents.</summary>
    public string DetailWithoutAgeFor(AgentBook? names) => Line(age: false, names ?? AgentBook.Empty);

    /// <summary>The account as the value of its own row, beside the AI provider row: the address the provider reported,
    /// <c>Not signed in</c> while the machine says the provider is signed out, <c>Local model</c>, or
    /// <c>Not reported</c>.</summary>
    public string AccountWords
    {
        get
        {
            if (LocalModel) return "Local model";
            if (SignedIn == false) return "Not signed in";
            return Email?.Address ?? "Not reported";
        }
    }

    /// <summary>The muted line under the Account row, only where it has news: the provider's plan, the agents sharing
    /// this allowance, and <c>last reading</c> when an old address is shown. Null for local models, signed-out
    /// providers, or when there is nothing to add.</summary>
    public string? AccountDetail => AccountDetailFor(AgentBook.Empty);

    /// <summary>The muted line under the Account row using <paramref name="names"/> to format shared agents.</summary>
    public string? AccountDetailFor(AgentBook? names)
    {
        if (LocalModel || SignedIn == false) return null;
        var provider = Screens.ProviderName(Runtime);
        var parts = new List<string>();
        if (PlanName(Plan) is { } plan && !provider.Contains(plan, StringComparison.OrdinalIgnoreCase))
            parts.Add(plan);
        if (SharedWith.Count > 0)
            parts.Add($"shared with {UsageBar.FormatAgentList(SharedWith, names ?? AgentBook.Empty)}");
        var oldReading = Email is AccountEmail.Old || Stale;
        if (oldReading && Email?.Address is not null)
            parts.Add("last reading");
        return parts.Count == 0 ? null : string.Join(" · ", parts);
    }

    /// <summary>Behind the row, everything true that is not a decision: local-model note, when the reading was taken,
    /// which other agents spend this same allowance, recorded tokens, and the reading's error.</summary>
    public string Help(Func<double, string> date, AgentBook? names = null, CultureInfo? culture = null)
    {
        var lines = new List<string>();
        if (LocalModel) lines.Add("A local model has no provider account and no allowance.");
        if (CollectedAt is { } collectedAt && double.IsFinite(collectedAt))
            lines.Add(Stale ? $"Last reading: {date(collectedAt)}" : $"Read: {date(collectedAt)}");
        if (SharedWith.Count > 0)
            lines.Add($"Same account as {UsageBar.FormatAgentList(SharedWith, names ?? AgentBook.Empty)}: one allowance between them.");
        if (Tokens is { } tokens)
            lines.Add($"{tokens.ToString("N0", culture ?? CultureInfo.InvariantCulture)} tokens recorded");
        if (!string.IsNullOrEmpty(Error))
            lines.Add(Error);
        return string.Join("\n", lines);
    }

    private string Line(bool age, AgentBook names)
    {
        if (LocalModel) return "No account of a provider";
        var provider = Screens.ProviderName(Runtime);
        var parts = new List<string> { provider };
        if (PlanName(Plan) is { } plan && !provider.Contains(plan, StringComparison.OrdinalIgnoreCase))
            parts.Add(plan);
        if (WeekMissing) parts.Add("week not reported");
        if (SharedWith.Count > 0)
            parts.Add($"shared with {UsageBar.FormatAgentList(SharedWith, names)}");
        if (SignedIn == false) parts.Add("not signed in");
        var oldReading = Email is AccountEmail.Old || Stale;
        if (age && oldReading) parts.Add("last reading");
        return string.Join(" · ", parts);
    }

    /// <summary>The plan as the provider wrote it. A provider that writes it in lower case (<c>plus</c>, <c>free</c>)
    /// gets a capital; one that wrote its own name (<c>Claude Max 5x</c>) keeps it, because capitalising every word
    /// would turn <c>5x</c> into <c>5X</c>.</summary>
    internal static string? PlanName(string? plan)
    {
        if (string.IsNullOrEmpty(plan)) return null;
        return plan == plan.ToLowerInvariant() ? AgentBook.Capitalized(plan) : plan;
    }

    public bool Equals(ProviderAccountFacts? other) =>
        other is not null &&
        Runtime == other.Runtime &&
        Equals(Email, other.Email) &&
        Plan == other.Plan &&
        LocalModel == other.LocalModel &&
        WeekMissing == other.WeekMissing &&
        SignedIn == other.SignedIn &&
        Stale == other.Stale &&
        Nullable.Equals(CollectedAt, other.CollectedAt) &&
        SharedWith.SequenceEqual(other.SharedWith, StringComparer.Ordinal) &&
        Tokens == other.Tokens &&
        Error == other.Error;

    public override int GetHashCode()
    {
        var hash = new HashCode();
        hash.Add(Runtime, StringComparer.Ordinal);
        hash.Add(Email);
        hash.Add(Plan, StringComparer.Ordinal);
        hash.Add(LocalModel);
        hash.Add(WeekMissing);
        hash.Add(SignedIn);
        hash.Add(Stale);
        hash.Add(CollectedAt);
        hash.Add(SharedWith.Count);
        hash.Add(Tokens);
        hash.Add(Error, StringComparer.Ordinal);
        return hash.ToHashCode();
    }
}
