using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Vault;

namespace Founderizer.Owner.Agents;

/// <summary>The JSON context of the usage, provider account, slim owner state, and account shares reads: every decode
/// uses source-generated metadata with zero reflection.</summary>
[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true,
    NumberHandling = JsonNumberHandling.Strict,
    UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(WireOwnerStateSnapshot))]
[JsonSerializable(typeof(WireOwnerAgentState))]
[JsonSerializable(typeof(WireAgentUsage))]
[JsonSerializable(typeof(TokenUsage))]
[JsonSerializable(typeof(AccountLimits))]
[JsonSerializable(typeof(UsageWindow))]
[JsonSerializable(typeof(ScreenUsage))]
[JsonSerializable(typeof(PreviousUsage))]
[JsonSerializable(typeof(RuntimeLimit))]
[JsonSerializable(typeof(AgentModelAccount))]
[JsonSerializable(typeof(AccountProblem))]
[JsonSerializable(typeof(AccountShares))]
[JsonSerializable(typeof(AccountShare))]
[JsonSerializable(typeof(AccountShareWindow))]
internal sealed partial class UsageJson : JsonSerializerContext;

/// <summary>Wire form of <see cref="AgentUsage"/>: <c>previous</c> is decoded leniently so an unreadable or invalid
/// earlier runtime reading never hides a live reading (matching Swift's <c>AgentUsage.init(from:)</c>).</summary>
internal sealed record WireAgentUsage(
    TokenUsage? Tokens = null,
    AccountLimits? Limits = null,
    ScreenUsage? Screen = null,
    [property: JsonPropertyName("previous")] JsonElement? RawPrevious = null)
{
    public AgentUsage ToAgentUsage()
    {
        PreviousUsage? previous = null;
        if (RawPrevious is { ValueKind: not JsonValueKind.Null and not JsonValueKind.Undefined } rawPrevious)
        {
            try
            {
                var candidate = rawPrevious.Deserialize(UsageJson.Default.PreviousUsage);
                if (candidate is { IsValid: true }) previous = candidate;
            }
            catch (JsonException)
            {
                // An earlier runtime's reading that cannot be read is left out: it never hides the live reading.
            }
        }
        return new AgentUsage(Tokens, Limits, Screen, previous);
    }
}

/// <summary>Wire form of <see cref="OwnerAgentState"/> matching Swift's <c>FleetAgent.init(from:)</c>: bad
/// <c>usage</c> telemetry becomes <see cref="OwnerAgentState.UsageError"/> and never blocks the agent; bad
/// <c>model_account</c>, <c>account_problem</c>, <c>kpis</c>, or <c>spelling</c> degrade to null.</summary>
internal sealed record WireOwnerAgentState(
    string Name,
    string Role,
    string Runtime,
    IReadOnlyList<string> Can,
    string? Title = null,
    [property: JsonPropertyName("spelling")] JsonElement? RawSpelling = null,
    bool? Active = null,
    bool? DirectChat = null,
    bool? LocalModel = null,
    string? ReportsTo = null,
    double? LastSeen = null,
    double? AliveTs = null,
    double? ClientSeen = null,
    string? Alive = null,
    string? Client = null,
    RuntimeLimit? Limit = null,
    bool? SignedIn = null,
    bool? ChatReady = null,
    bool? Placed = null,
    double? TurnEndedAfter = null,
    bool? ChatUndelivered = null,
    [property: JsonPropertyName("model_account")] JsonElement? RawModelAccount = null,
    [property: JsonPropertyName("account_problem")] JsonElement? RawAccountProblem = null,
    [property: JsonPropertyName("kpis")] JsonElement? RawKpis = null,
    [property: JsonPropertyName("usage")] JsonElement? RawUsage = null)
{
    public OwnerAgentState ToAgentState(string read)
    {
        if (Can is null || Can.Any(item => item is null))
            throw HubException.InvalidResponse(read, "an agent's capabilities list contains a null entry");
        if (!FiniteOptional(LastSeen) || !FiniteOptional(AliveTs) || !FiniteOptional(ClientSeen) || !FiniteOptional(TurnEndedAfter))
            throw HubException.InvalidResponse(read, "an agent timestamp is not finite");
        if (Limit is not null && (!double.IsFinite(Limit.Since) || !double.IsFinite(Limit.Until)))
            throw HubException.InvalidResponse(read, "an agent's usage limit timestamp is not finite");

        string? title = null;
        if (Title is not null)
        {
            var trimmed = FoundationText.Trim(Title);
            if (trimmed.Length > 0) title = trimmed;
        }

        var spelling = RawSpelling is { ValueKind: JsonValueKind.String } rawSpelling ? rawSpelling.GetString() : null;
        var modelAccount = TryDecode(RawModelAccount, UsageJson.Default.AgentModelAccount);
        var accountProblem = TryDecode(RawAccountProblem, UsageJson.Default.AccountProblem);
        long? kpis = RawKpis is { ValueKind: JsonValueKind.Number } rawKpis && rawKpis.TryGetInt64(out var kpiValue) && kpiValue >= 0 ? kpiValue : null;

        AgentUsage? usage = null;
        string? usageError = null;
        if (RawUsage is { ValueKind: not JsonValueKind.Null and not JsonValueKind.Undefined } rawUsage)
        {
            try
            {
                var decoded = rawUsage.Deserialize(UsageJson.Default.WireAgentUsage)?.ToAgentUsage();
                if (decoded is null || !decoded.IsValid)
                    usageError = OwnerAgentState.InvalidUsageMessage;
                else
                    usage = decoded;
            }
            catch (JsonException)
            {
                usageError = OwnerAgentState.InvalidUsageMessage;
            }
        }

        return new OwnerAgentState(
            name: Name,
            role: Role,
            runtime: Runtime,
            can: Can,
            title: title,
            spelling: spelling,
            active: Active,
            directChat: DirectChat,
            localModel: LocalModel,
            reportsTo: ReportsTo,
            lastSeen: LastSeen,
            aliveTs: AliveTs,
            clientSeen: ClientSeen,
            alive: Alive,
            client: Client,
            usage: usage,
            limit: Limit,
            usageError: usageError,
            signedIn: SignedIn,
            chatReady: ChatReady,
            placed: Placed ?? true,
            turnEndedAfter: TurnEndedAfter,
            chatUndelivered: ChatUndelivered,
            modelAccount: modelAccount,
            accountProblem: accountProblem,
            kpis: kpis);
    }

    private static bool FiniteOptional(double? value) => value is not { } number || double.IsFinite(number);

    private static T? TryDecode<T>(JsonElement? raw, JsonTypeInfo<T> type) where T : class
    {
        if (raw is not { ValueKind: not JsonValueKind.Null and not JsonValueKind.Undefined } element) return null;
        try { return element.Deserialize(type); }
        catch (JsonException) { return null; }
    }
}

/// <summary>Wire form of <see cref="OwnerStateSnapshot"/> for <c>GET /ui/state</c>.</summary>
internal sealed record WireOwnerStateSnapshot(
    int SchemaVersion,
    string Db,
    double Time,
    IReadOnlyList<WireOwnerAgentState> Agents,
    IReadOnlyList<string>? UiFeatures = null)
{
    public OwnerStateSnapshot ToSnapshot(string expectedDatabase, string read)
    {
        if (SchemaVersion != 1) throw HubException.InvalidResponse(read, "schema_version is not 1");
        if (Db.Length == 0 || Db != expectedDatabase) throw HubException.InvalidResponse(read, "the state is of another generation");
        if (!double.IsFinite(Time)) throw HubException.InvalidResponse(read, "time is not finite");
        if (UiFeatures is not null && UiFeatures.Any(feature => feature is null))
            throw HubException.InvalidResponse(read, "ui_features contains a null entry");
        if (Agents is null) throw HubException.InvalidResponse(read, "agents is missing");

        var seen = new HashSet<string>(StringComparer.Ordinal);
        var agents = new List<OwnerAgentState>(Agents.Count);
        foreach (var wire in Agents)
        {
            if (wire is null) throw HubException.InvalidResponse(read, "agents contains a null entry");
            if (!seen.Add(wire.Name)) throw HubException.InvalidResponse(read, "two agents have one name");
            agents.Add(wire.ToAgentState(read));
        }
        return new OwnerStateSnapshot(Db, Time, agents, UiFeatures);
    }
}

/// <summary>The owner-API calls needed by <see cref="UsageClient"/>: <see cref="StoreUsageCalls"/> uses an
/// <see cref="OwnerStore"/>, and tests provide a stand-in.</summary>
public interface IUsageCalls
{
    /// <summary>The generation of the hub reading currently held, or null before the first read.</summary>
    string? Database { get; }

    /// <summary>GET <paramref name="route"/> as the owner's computer; the underlying call appends <c>db</c>
    /// automatically before <paramref name="query"/>.</summary>
    Task<OwnerAnswer<T>> GetAsync<T>(
        string route,
        JsonTypeInfo<T> type,
        IReadOnlyList<(string Name, string Value)>? query,
        int limit,
        CancellationToken cancel) where T : class;
}

/// <summary>The calls of an <see cref="OwnerStore"/> as the owner's computer.</summary>
public sealed class StoreUsageCalls(OwnerStore store) : IUsageCalls
{
    public string? Database => store.State.Fleet?.Db;

    public Task<OwnerAnswer<T>> GetAsync<T>(
        string route,
        JsonTypeInfo<T> type,
        IReadOnlyList<(string Name, string Value)>? query,
        int limit,
        CancellationToken cancel) where T : class =>
        store.OwnerGetAsync(route, type, query, limit, cancel);
}

/// <summary>Owner-API client for slim <c>GET /ui/state</c> agent usage snapshots and <c>GET /ui/costs</c> account
/// shares (matching Swift's <c>HubClient.state</c> and <c>HubClient.accountShares</c>).</summary>
public sealed class UsageClient(IUsageCalls calls)
{
    /// <summary>The Mac's byte cap for <c>GET /ui/state</c> (<c>HubState.maximumBytes</c>).</summary>
    public const int StateLimit = 16_000_000;

    /// <summary>The Mac's byte cap for <c>GET /ui/costs</c> account shares (<c>HubClient.accountShares</c>).</summary>
    public const int AccountSharesLimit = 4_194_304;

    private const double MinCostsUnixTime = 60.0;
    private const double MaxCostsUnixTime = 253_402_300_799.0;

    /// <summary>Creates a client backed by <paramref name="store"/> as the owner's computer.</summary>
    public UsageClient(OwnerStore store) : this(new StoreUsageCalls(store)) { }

    /// <summary>Reads slim agent state from <c>GET /ui/state?tasks=window&amp;rest=window</c> (matching Swift's
    /// <c>HubClient.state</c> so mature fleets stay under <see cref="StateLimit"/>), verifying generation, schema
    /// version, finite hub time, unique agent names, and non-null array elements. Unlike <c>GET /ui/costs</c>,
    /// <c>GET /ui/state</c> without <c>since</c> answers HTTP 200 with the new <c>db</c> after a hub reset, which this
    /// method strictly refuses with <see cref="HubErrorKind.InvalidResponse"/> (matching <c>OwnerReads</c>).</summary>
    public async Task<OwnerAnswer<OwnerStateSnapshot>> StateAsync(CancellationToken cancel = default)
    {
        const string read = "GET /ui/state";
        var database = calls.Database ?? throw new InvalidOperationException("no generation of the hub is read yet");
        var answer = await calls.GetAsync(
                HubWireRoutes.PageState,
                UsageJson.Default.WireOwnerStateSnapshot,
                [("tasks", "window"), ("rest", "window")],
                StateLimit,
                cancel)
            .ConfigureAwait(false);
        if (answer.IsGenerationChanged) return OwnerAnswer<OwnerStateSnapshot>.GenerationChanged;
        return new OwnerAnswer<OwnerStateSnapshot>(answer.Value!.ToSnapshot(database, read));
    }

    /// <summary>Reads each agent's share of its shared account's main window from
    /// <c>GET /ui/costs?from=&lt;iso8601(time-60)&gt;&amp;to=&lt;iso8601(time)&gt;</c> (matching Swift's
    /// <c>HubClient.accountShares</c>: <c>db</c> is appended automatically by <c>OwnerStore.OwnerGetAsync</c>).</summary>
    public async Task<OwnerAnswer<AccountShares>> AccountSharesAsync(double atUnixTime, CancellationToken cancel = default)
    {
        const string read = "GET /ui/costs";
        if (!double.IsFinite(atUnixTime) || atUnixTime < MinCostsUnixTime || atUnixTime > MaxCostsUnixTime)
            throw new ArgumentOutOfRangeException(nameof(atUnixTime), "atUnixTime must be a finite Unix timestamp at least 60 seconds after the epoch.");
        var database = calls.Database ?? throw new InvalidOperationException("no generation of the hub is read yet");
        var to = DateTimeOffset.UnixEpoch.AddSeconds(atUnixTime);
        var from = to.AddSeconds(-60);
        var fromText = from.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
        var toText = to.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
        var answer = await calls.GetAsync(
                HubWireRoutes.Costs,
                UsageJson.Default.AccountShares,
                [("from", fromText), ("to", toText)],
                AccountSharesLimit,
                cancel)
            .ConfigureAwait(false);
        if (answer.IsGenerationChanged) return OwnerAnswer<AccountShares>.GenerationChanged;
        var shares = answer.Value!;
        if (shares.Problem(database) is { } why) throw HubException.InvalidResponse(read, why);
        return answer;
    }

    /// <summary>Decodes one <see cref="AgentUsage"/> JSON payload through <see cref="UsageJson"/> with Swift's lenient
    /// handling of <c>previous</c>.</summary>
    internal static AgentUsage DecodeUsage(string json) =>
        (JsonSerializer.Deserialize(json, UsageJson.Default.WireAgentUsage)
            ?? throw new JsonException("usage payload was null"))
        .ToAgentUsage();

    /// <summary>Decodes one <see cref="OwnerAgentState"/> JSON payload through <see cref="UsageJson"/>.</summary>
    internal static OwnerAgentState DecodeAgent(string json) =>
        (JsonSerializer.Deserialize(json, UsageJson.Default.WireOwnerAgentState)
            ?? throw new JsonException("agent payload was null"))
        .ToAgentState("GET /ui/state");
}
