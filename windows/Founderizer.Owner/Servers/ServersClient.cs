using System;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;

namespace Founderizer.Owner.Servers;

/// <summary>The source-generated JSON context for the Servers &amp; System status family: health, capacity, verify
/// checklists, and server/machine command bodies and receipts.</summary>
[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true,
    NumberHandling = JsonNumberHandling.Strict,
    UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(FleetHealth))]
[JsonSerializable(typeof(CapacityReport))]
[JsonSerializable(typeof(VerifyCheck[]))]
[JsonSerializable(typeof(RemoveServerAsk))]
[JsonSerializable(typeof(ServerRemoveReceipt))]
[JsonSerializable(typeof(KeepShapeAsk))]
[JsonSerializable(typeof(FleetShapeReceipt))]
[JsonSerializable(typeof(MachineCommandAsk))]
[JsonSerializable(typeof(MachineUpdateReceipt))]
[JsonSerializable(typeof(ManagerStartReceipt))]
internal sealed partial class ServersJson : JsonSerializerContext;

/// <summary>Body of POST /ui/servers/&lt;server&gt;/remove.</summary>
public sealed record RemoveServerAsk(string BaseSha256);

/// <summary>Receipt of POST /ui/servers/&lt;server&gt;/remove (the Mac's <c>ServerRemoval</c>).</summary>
public sealed record ServerRemoveReceipt(
    bool Ok,
    string RequestId,
    string Server,
    bool Removed,
    string? Revision = null,
    string? Sha256 = null);

/// <summary>Body of POST /ui/servers/shape (owner feature <c>fleet_shape</c>).</summary>
public sealed record KeepShapeAsk(string BaseSha256, string Step);

/// <summary>Receipt of POST /ui/servers/shape (the Mac's <c>ShapeReceipt</c>).</summary>
public sealed record FleetShapeReceipt(
    bool Ok,
    string RequestId,
    string Step,
    bool HubShared,
    string Revision,
    string Sha256,
    bool? RootStep = null);

/// <summary>Body of POST /ui/machines/&lt;agent&gt;/update and POST /ui/machines/&lt;agent&gt;/manager.</summary>
public sealed record MachineCommandAsk(string Agent, string Note);

/// <summary>Receipt of POST /ui/machines/&lt;agent&gt;/update.</summary>
public sealed record MachineUpdateReceipt(
    bool Ok,
    string RequestId,
    string Agent,
    string State,
    string? DesiredRevision = null);

/// <summary>Receipt of POST /ui/machines/&lt;agent&gt;/manager (owner feature <c>manager_start</c>).</summary>
public sealed record ManagerStartReceipt(
    bool Ok,
    string RequestId,
    string Agent,
    string State);

/// <summary>Owner HTTP call seam for the Servers &amp; System status routes: <see cref="ServersClient.On"/> binds an
/// <see cref="OwnerStore"/>, and tests supply a stand-in.</summary>
public interface IServersCalls
{
    string? Database { get; }

    Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type, int limit, CancellationToken cancel)
        where T : class;

    Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
        string route,
        TBody body,
        JsonTypeInfo<TBody> bodyType,
        JsonTypeInfo<TAnswer> answerType,
        Guid? requestId,
        CancellationToken cancel)
        where TAnswer : class;
}

/// <summary>Owner API routes for System status, capacity, server removal, fleet shape, helper update and manager session
/// start.</summary>
public static class ServersClient
{
    /// <summary>The Mac's response-size caps: 1 MiB for health, 2 MiB for capacity.</summary>
    public const int HealthLimit = 1_048_576, CapacityLimit = 2_097_152;

    /// <summary>The owner feature word for <see cref="KeepShapeAsync"/>.</summary>
    public const string ShapeFeature = "fleet_shape";

    /// <summary>The owner feature word for <see cref="UpdateMachineAsync"/>.</summary>
    public const string MachinesFeature = "machines";

    /// <summary>Adapts an <see cref="OwnerStore"/> to <see cref="IServersCalls"/>.</summary>
    public static IServersCalls On(OwnerStore store) => new StoreCalls(store);

    /// <summary>GET /ui/health (owner feature <c>health</c>), validated against the store's current generation.</summary>
    public static Task<OwnerAnswer<FleetHealth>> HealthAsync(IServersCalls calls, CancellationToken cancel = default) =>
        HealthAsync(calls, calls.Database ?? throw new InvalidOperationException("no generation of the hub is read yet"), cancel);

    /// <summary>GET /ui/health (owner feature <c>health</c>), validated against <paramref name="db"/>.</summary>
    public static async Task<OwnerAnswer<FleetHealth>> HealthAsync(IServersCalls calls, string db, CancellationToken cancel = default)
    {
        if (string.IsNullOrEmpty(db)) throw new ArgumentException("the generation must not be empty", nameof(db));
        var answer = await calls.GetAsync(HubWireRoutes.PageHealth, ServersJson.Default.FleetHealth, HealthLimit, cancel)
            .ConfigureAwait(false);
        if (answer.Value is { } health && health.Problem(db) is { } why)
            throw HubException.InvalidResponse("GET /ui/health", why);
        return answer;
    }

    /// <summary>GET /ui/capacity, validated against the store's current generation.</summary>
    public static Task<OwnerAnswer<CapacityReport>> CapacityAsync(IServersCalls calls, CancellationToken cancel = default) =>
        CapacityAsync(calls, calls.Database ?? throw new InvalidOperationException("no generation of the hub is read yet"), cancel);

    /// <summary>GET /ui/capacity, validated against <paramref name="db"/>.</summary>
    public static async Task<OwnerAnswer<CapacityReport>> CapacityAsync(IServersCalls calls, string db, CancellationToken cancel = default)
    {
        if (string.IsNullOrEmpty(db)) throw new ArgumentException("the generation must not be empty", nameof(db));
        var answer = await calls.GetAsync(HubWireRoutes.PageCapacity, ServersJson.Default.CapacityReport, CapacityLimit, cancel)
            .ConfigureAwait(false);
        if (answer.Value is { } report && report.Problem(db) is { } why)
            throw HubException.InvalidResponse("GET /ui/capacity", why);
        return answer;
    }

    /// <summary>POST /ui/servers/&lt;server&gt;/remove: removes an empty server from the fleet against the read
    /// <c>team.json</c> SHA-256.</summary>
    public static async Task<OwnerAnswer<ServerRemoveReceipt>> RemoveServerAsync(
        IServersCalls calls,
        string server,
        string sha256,
        Guid? requestId = null,
        CancellationToken cancel = default)
    {
        if (server is null || !ServerNames.IsMachine(server) || !IsSha256(sha256))
            throw new ArgumentException("the server or the base SHA-256 is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/servers/{server}/remove";
        var answer = await calls.PostAsync(route, new RemoveServerAsk(sha256), ServersJson.Default.RemoveServerAsk,
            ServersJson.Default.ServerRemoveReceipt, id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(r.Ok && r.Removed && r.Server == server && Same(r.RequestId, id)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the removal of this request");
        return answer;
    }

    /// <summary>POST /ui/servers/shape (owner feature <c>fleet_shape</c>): persists the owner's server shape step
    /// (<c>"one"</c>, <c>"two"</c> or <c>"each"</c>) against the read <c>team.json</c> SHA-256.</summary>
    public static async Task<OwnerAnswer<FleetShapeReceipt>> KeepShapeAsync(
        IServersCalls calls,
        string sha256,
        string step,
        Guid? requestId = null,
        CancellationToken cancel = default)
    {
        if (!IsSha256(sha256) || step is not ("one" or "two" or "each"))
            throw new ArgumentException("the base SHA-256 or the shape step is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        const string route = "ui/servers/shape";
        var answer = await calls.PostAsync(route, new KeepShapeAsk(sha256, step), ServersJson.Default.KeepShapeAsk,
            ServersJson.Default.FleetShapeReceipt, id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(r.Ok && Same(r.RequestId, id) && r.Step == step))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the shape of this request");
        return answer;
    }

    /// <summary>POST /ui/machines/&lt;agent&gt;/update (owner feature <c>machines</c>): asks an agent's helper to update
    /// Fleet when idle.</summary>
    public static async Task<OwnerAnswer<MachineUpdateReceipt>> UpdateMachineAsync(
        IServersCalls calls,
        string agent,
        Guid? requestId = null,
        CancellationToken cancel = default)
    {
        if (!IsAgentName(agent))
            throw new ArgumentException("the agent is of no valid shape", nameof(agent));
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/machines/{agent}/update";
        var answer = await calls.PostAsync(route, new MachineCommandAsk(agent, ""), ServersJson.Default.MachineCommandAsk,
            ServersJson.Default.MachineUpdateReceipt, id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r &&
            !(r.Ok && Same(r.RequestId, id) && r.Agent == agent &&
              r.State is "current" or "requested" && IsRevision(r.DesiredRevision)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the update of this request");
        return answer;
    }

    /// <summary>POST /ui/machines/&lt;agent&gt;/manager (owner feature <c>manager_start</c>): asks the manager's helper
    /// to start its standing session.</summary>
    public static async Task<OwnerAnswer<ManagerStartReceipt>> StartManagerAsync(
        IServersCalls calls,
        string agent,
        Guid? requestId = null,
        CancellationToken cancel = default)
    {
        if (!IsAgentName(agent))
            throw new ArgumentException("the agent is of no valid shape", nameof(agent));
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/machines/{agent}/manager";
        var answer = await calls.PostAsync(route, new MachineCommandAsk(agent, ""), ServersJson.Default.MachineCommandAsk,
            ServersJson.Default.ManagerStartReceipt, id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(r.Ok && Same(r.RequestId, id) && r.Agent == agent && r.State == "requested"))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the manager start of this request");
        return answer;
    }

    private static bool Same(string said, Guid id) =>
        string.Equals(said, id.ToString("D"), StringComparison.OrdinalIgnoreCase);

    private static bool IsAgentName(string? name) =>
        !string.IsNullOrEmpty(name) && name.Length <= 64 && name[0] is >= 'a' and <= 'z' &&
        name.AsSpan(1).IndexOfAnyExcept("abcdefghijklmnopqrstuvwxyz0123456789_-") < 0;

    private static bool IsSha256(string? text) =>
        text is { Length: 64 } && text.AsSpan().IndexOfAnyExcept("0123456789abcdef") < 0;

    private static bool IsRevision(string? text) =>
        text is { Length: 40 } && text.AsSpan().IndexOfAnyExcept("0123456789abcdef") < 0;

    private sealed class StoreCalls(OwnerStore store) : IServersCalls
    {
        public string? Database => store.State.Fleet?.Db;

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type, int limit, CancellationToken cancel)
            where T : class =>
            store.OwnerGetAsync(route, type, null, limit, cancel);

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
            string route,
            TBody body,
            JsonTypeInfo<TBody> bodyType,
            JsonTypeInfo<TAnswer> answerType,
            Guid? requestId,
            CancellationToken cancel)
            where TAnswer : class =>
            store.OwnerPostAsync(route, body, bodyType, answerType, requestId, cancel);
    }
}
