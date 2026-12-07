using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json.Serialization;
using Founderizer.Core;
using Founderizer.Owner.Reads;

namespace Founderizer.Owner.Agents;

/// <summary>An agent's account with a kind, as <c>GET /ui/state</c> gives it on each agent (<c>model_account</c>): its
/// kind (<c>key</c> or <c>server</c>), its provider, the name that the owner picked, and a model server's address.
/// Never its key.</summary>
public sealed record AgentModelAccount(
    string Kind,
    string Provider,
    string? Label = null,
    string? Address = null)
{
    /// <summary>The Account row's words: <c>Key</c>, or the model server's address.</summary>
    [JsonIgnore]
    public string AccountWords => Kind == "server" ? (Address ?? "") : "Key";

    /// <summary>The Usage row's words: a key and a model server have no allowance.</summary>
    [JsonIgnore]
    public string UsageWords => Kind == "server" ? "Local model" : "Paid per use";

    /// <summary>The AI that the owner picked, or null if the provider name is unknown.</summary>
    [JsonIgnore]
    public ModelProvider? ModelProvider => ModelProviders.Of(Provider);
}

/// <summary>Why an agent's account cannot work now (<c>agents[].account_problem</c>): the hub's record of the newest
/// turn on the account, until a later turn works.</summary>
public sealed record AccountProblem(string Code, string Error)
{
    /// <summary>The owner's words for known codes, or the hub's text for any other code.</summary>
    [JsonIgnore]
    public string Words => Code switch
    {
        "key_no_credit" => "The key has no credit.",
        "server_no_answer" => "Its model server does not answer.",
        _ => Error,
    };
}

/// <summary>Slim agent snapshot from <c>GET /ui/state</c> (<c>agents[]</c>), carrying the identity, status, usage,
/// limit, and account fields needed by <see cref="UsageBar"/> and <see cref="ProviderAccountFacts"/>.</summary>
public sealed record OwnerAgentState
{
    /// <summary>The error stored in <see cref="UsageError"/> when an agent's <c>usage</c> JSON fails to decode or fails
    /// validation, matching Swift's <c>FleetAgent.init(from:)</c>.</summary>
    public const string InvalidUsageMessage = "The usage reading is invalid. Waiting for a new reading.";

    public string Name { get; init; }
    public string Role { get; init; }
    public string Runtime { get; init; }
    public IReadOnlyList<string> Can { get; init; }
    public string? Title { get; init; }
    public string? Spelling { get; init; }
    public bool? Active { get; init; }
    public bool? DirectChat { get; init; }
    public bool? LocalModel { get; init; }
    public string? ReportsTo { get; init; }
    public double? LastSeen { get; init; }
    public double? AliveTs { get; init; }
    public double? ClientSeen { get; init; }
    public string? Alive { get; init; }
    public string? Client { get; init; }
    public AgentUsage? Usage { get; init; }
    public RuntimeLimit? Limit { get; init; }
    public string? UsageError { get; init; }
    public bool? SignedIn { get; init; }
    public bool? ChatReady { get; init; }
    public bool Placed { get; init; }
    public double? TurnEndedAfter { get; init; }
    public bool? ChatUndelivered { get; init; }
    public AgentModelAccount? ModelAccount { get; init; }
    public AccountProblem? AccountProblem { get; init; }
    public long? Kpis { get; init; }

    public OwnerAgentState(
        string name,
        string role,
        string runtime,
        IReadOnlyList<string>? can = null,
        string? title = null,
        string? spelling = null,
        bool? active = null,
        bool? directChat = null,
        bool? localModel = null,
        string? reportsTo = null,
        double? lastSeen = null,
        double? aliveTs = null,
        double? clientSeen = null,
        string? alive = null,
        string? client = null,
        AgentUsage? usage = null,
        RuntimeLimit? limit = null,
        string? usageError = null,
        bool? signedIn = null,
        bool? chatReady = null,
        bool placed = true,
        double? turnEndedAfter = null,
        bool? chatUndelivered = null,
        AgentModelAccount? modelAccount = null,
        AccountProblem? accountProblem = null,
        long? kpis = null)
    {
        Name = name;
        Role = role;
        Runtime = runtime;
        Can = can ?? Array.Empty<string>();
        Title = title;
        Spelling = spelling;
        Active = active;
        DirectChat = directChat;
        LocalModel = localModel;
        ReportsTo = reportsTo;
        LastSeen = lastSeen;
        AliveTs = aliveTs;
        ClientSeen = clientSeen;
        Alive = alive;
        Client = client;
        Usage = usage;
        Limit = limit;
        UsageError = usageError;
        SignedIn = signedIn;
        ChatReady = chatReady;
        Placed = placed;
        TurnEndedAfter = turnEndedAfter;
        ChatUndelivered = chatUndelivered;
        ModelAccount = modelAccount;
        AccountProblem = accountProblem;
        Kpis = kpis;
    }

    /// <summary>The AI that the owner picked for an agent on a key or model server; null for an agent on a plan.</summary>
    public ModelProvider? ModelProvider => ModelAccount?.ModelProvider;

    /// <summary>Primary provider account limits, or null for a local model (whose cached vendor windows never show).</summary>
    public AccountLimits? AccountLimits => LocalModel == true ? null : Usage?.Limits;

    /// <summary>The email of the agent's primary route from a current reading; null for unknown, local model, or old
    /// reading. The desktop screen route keeps its own via <c>Usage?.Screen?.Limits?.CurrentEmail(time)</c>.</summary>
    public string? AccountEmail(double time) => AccountLimits?.CurrentEmail(time);

    /// <summary>The helper answered in the last minute of the hub's own clock (matching Swift's
    /// <c>FleetAgent.helperIsRecent</c>).</summary>
    public bool HelperIsRecent(double serverTime) =>
        LastSeen is { } seen && double.IsFinite(serverTime) && double.IsFinite(seen) &&
        serverTime - seen >= -5 && serverTime - seen < 60;

    public bool Equals(OwnerAgentState? other) =>
        other is not null &&
        Name == other.Name &&
        Role == other.Role &&
        Runtime == other.Runtime &&
        Can.SequenceEqual(other.Can, StringComparer.Ordinal) &&
        Title == other.Title &&
        Spelling == other.Spelling &&
        Active == other.Active &&
        DirectChat == other.DirectChat &&
        LocalModel == other.LocalModel &&
        ReportsTo == other.ReportsTo &&
        Nullable.Equals(LastSeen, other.LastSeen) &&
        Nullable.Equals(AliveTs, other.AliveTs) &&
        Nullable.Equals(ClientSeen, other.ClientSeen) &&
        Alive == other.Alive &&
        Client == other.Client &&
        Equals(Usage, other.Usage) &&
        Equals(Limit, other.Limit) &&
        UsageError == other.UsageError &&
        SignedIn == other.SignedIn &&
        ChatReady == other.ChatReady &&
        Placed == other.Placed &&
        Nullable.Equals(TurnEndedAfter, other.TurnEndedAfter) &&
        ChatUndelivered == other.ChatUndelivered &&
        Equals(ModelAccount, other.ModelAccount) &&
        Equals(AccountProblem, other.AccountProblem) &&
        Kpis == other.Kpis;

    public override int GetHashCode()
    {
        var hash = new HashCode();
        hash.Add(Name, StringComparer.Ordinal);
        hash.Add(Role, StringComparer.Ordinal);
        hash.Add(Runtime, StringComparer.Ordinal);
        hash.Add(Can.Count);
        hash.Add(Title, StringComparer.Ordinal);
        hash.Add(Spelling, StringComparer.Ordinal);
        hash.Add(Usage);
        hash.Add(Limit);
        hash.Add(UsageError, StringComparer.Ordinal);
        return hash.ToHashCode();
    }
}

/// <summary>Slim snapshot of <c>GET /ui/state</c>, carrying the generation, hub clock, feature flags, and agent rows
/// needed for usage bars and provider account facts.</summary>
public sealed record OwnerStateSnapshot(
    string Db,
    double Time,
    IReadOnlyList<OwnerAgentState> Agents,
    IReadOnlyList<string>? UiFeatures = null)
{
    public bool Offers(string feature) => UiFeatures?.Contains(feature) == true;

    public OwnerAgentState? Agent(string name) => Agents.FirstOrDefault(a => a.Name == name);

    /// <summary>The manager's name (the agent with role <c>manager</c>), or <c>manager</c> when none is listed.</summary>
    public string ManagerName => Agents.FirstOrDefault(a => a.Role == "manager")?.Name ?? "manager";

    /// <summary>The agent names book for this reading (titles and spellings when <c>agent_spelling</c> is served).</summary>
    public AgentBook Names() =>
        new(Agents.Select(a => (a.Name, a.Title)),
            AgentBook.Spellings(Agents.Select(a => (a.Name, a.Spelling)), Offers(AgentBook.SpellingFeature)));

    public bool Equals(OwnerStateSnapshot? other) =>
        other is not null &&
        Db == other.Db &&
        Time.Equals(other.Time) &&
        Agents.SequenceEqual(other.Agents) &&
        (UiFeatures is null ? other.UiFeatures is null : other.UiFeatures is not null && UiFeatures.SequenceEqual(other.UiFeatures, StringComparer.Ordinal));

    public override int GetHashCode() => HashCode.Combine(Db, Time, Agents.Count, UiFeatures?.Count ?? 0);
}

/// <summary>One agent's share of a shared account's main window, in percentage points of that window.</summary>
public sealed record AgentShare(string Agent, double Points);

/// <summary>One window entry inside an account of <c>GET /ui/costs</c>.</summary>
public sealed record AccountShareWindow(string Label, bool? Main = null);

/// <summary>One account's shares from <c>GET /ui/costs</c> (<c>accounts[]</c>).</summary>
public sealed record AccountShare(
    string Account,
    IReadOnlyDictionary<string, double> Shares,
    IReadOnlyList<AccountShareWindow> Windows)
{
    /// <summary>The label of the window that <see cref="Shares"/> are of (the one marked <c>main: true</c>).</summary>
    [JsonIgnore]
    public string? MainLabel => Windows?.FirstOrDefault(w => w is { Main: true })?.Label;

    public bool Equals(AccountShare? other)
    {
        if (other is null || Account != other.Account || Shares.Count != other.Shares.Count ||
            !Windows.SequenceEqual(other.Windows))
            return false;
        foreach (var (agent, value) in Shares)
        {
            if (!other.Shares.TryGetValue(agent, out var otherValue) || !value.Equals(otherValue))
                return false;
        }
        return true;
    }

    public override int GetHashCode() => HashCode.Combine(Account, Shares.Count, Windows.Count);
}

/// <summary>Each agent's part of its account's main window (<c>GET /ui/costs</c>, its <c>accounts</c>), matching
/// FleetCore's <c>AccountShares</c>: the points of the main window that each agent's own sessions used since the window
/// began.</summary>
public sealed record AccountShares(
    string Db,
    IReadOnlyList<AccountShare> Accounts)
{
    /// <summary>The owner feature required to read <c>GET /ui/costs</c> for account shares.</summary>
    public const string CostsFeature = "costs";

    /// <summary>The part of <paramref name="agent"/> in the window <paramref name="windowLabel"/> of
    /// <paramref name="account"/>, in points of that window; null where the hub gave none, where the window is not the
    /// account's main one, and where the agent shares the account with no other agent (whose part is the whole use).</summary>
    public double? Share(string agent, string? account, string windowLabel)
    {
        if (account is null || Accounts is null) return null;
        var found = Accounts.FirstOrDefault(a => a is not null && a.Account == account);
        if (found is null || found.MainLabel != windowLabel || found.Shares is null || found.Shares.Count <= 1) return null;
        return found.Shares.TryGetValue(agent, out var share) && double.IsFinite(share) && share >= 0 ? share : null;
    }

    /// <summary>Every agent's share of <paramref name="account"/>'s main window when it matches
    /// <paramref name="windowLabel"/> and more than one agent shares the account, ordered by share descending then
    /// agent name.</summary>
    public IReadOnlyList<AgentShare> AgentSharesOf(string? account, string windowLabel)
    {
        if (account is null || Accounts is null) return [];
        var found = Accounts.FirstOrDefault(a => a is not null && a.Account == account);
        if (found is null || found.MainLabel != windowLabel || found.Shares is null || found.Shares.Count <= 1) return [];
        return found.Shares
            .Where(kv => double.IsFinite(kv.Value) && kv.Value >= 0)
            .OrderByDescending(kv => kv.Value)
            .ThenBy(kv => kv.Key, StringComparer.Ordinal)
            .Select(kv => new AgentShare(kv.Key, kv.Value))
            .ToList();
    }

    /// <summary>Returns this reading only when it matches the active hub generation <paramref name="database"/>,
    /// matching Swift's <c>FleetStore.accountShares</c>.</summary>
    public AccountShares? ForDatabase(string? database) => Db == database ? this : null;

    /// <summary>Computes the agent's own filled fraction (0..1) inside a shared account's meter, clamped to the total
    /// bar fill (matching Swift's <c>AllowanceMeter</c>: <c>min(share, max(0, own) / 100)</c>).</summary>
    public static double? OwnFill(double usedPercent, double? ownPoints)
    {
        if (ownPoints is not { } own || !double.IsFinite(usedPercent) || !double.IsFinite(own)) return null;
        var totalFill = Math.Min(100.0, Math.Max(0.0, usedPercent)) / 100.0;
        return Math.Min(totalFill, Math.Max(0.0, own) / 100.0);
    }

    /// <summary>Validates generation and rejects null entries inside decoded lists (STJ's
    /// <c>RespectNullableAnnotations</c> does not reject <c>[null]</c> array elements).</summary>
    internal string? Problem(string database)
    {
        if (Db != database || Db.Length == 0) return "the account shares are of another generation";
        if (Accounts is null) return "accounts is missing";
        foreach (var entry in Accounts)
        {
            if (entry is null) return "accounts contains a null entry";
            if (entry.Account is null) return "an account key is missing";
            if (entry.Shares is null) return "an account's shares are missing";
            if (entry.Shares.Values.Any(v => !double.IsFinite(v))) return "an account's shares contain a non-finite number";
            if (entry.Windows is null) return "an account's windows are missing";
            if (entry.Windows.Any(w => w is null)) return "an account's windows contain a null entry";
        }
        return null;
    }

    public bool Equals(AccountShares? other) =>
        other is not null &&
        Db == other.Db &&
        Accounts.SequenceEqual(other.Accounts);

    public override int GetHashCode() => HashCode.Combine(Db, Accounts.Count);
}
