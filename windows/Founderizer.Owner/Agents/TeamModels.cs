using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Founderizer.Core;
using Founderizer.Owner.Reads;

namespace Founderizer.Owner.Agents;

/// <summary>Shared shape rules of agent names, team.json hashes, models, efforts and tags (the Mac's FleetCore
/// patterns in Team.swift, AgentSetup.swift, Accounts.swift and AgentPlacement.swift).</summary>
internal static partial class AgentPatterns
{
    public static bool IsAgent(string name) => AgentShape().IsMatch(name);
    public static bool IsPlacementAgent(string name) => PlacementAgentShape().IsMatch(name);
    public static bool IsEntryId(string id) => EntryIdShape().IsMatch(id);
    public static bool IsSha(string text) => ShaShape().IsMatch(text);
    public static bool IsRevision(string text) => RevisionShape().IsMatch(text);
    public static bool IsModel(string text) => ModelShape().IsMatch(text);
    public static bool IsEffort(string text) => EffortShape().IsMatch(text);
    public static bool IsTag(string text) => TagShape().IsMatch(text);
    public static bool IsSpelling(string text) => SpellingShape().IsMatch(text);

    public static int SequenceHash<T>(IReadOnlyList<T>? list)
    {
        if (list is null) return 0;
        var hash = new HashCode();
        foreach (var item in list) hash.Add(item);
        return hash.ToHashCode();
    }

    public static bool SequenceEquals<T>(IReadOnlyList<T>? a, IReadOnlyList<T>? b) =>
        ReferenceEquals(a, b) || (a is not null && b is not null && a.SequenceEqual(b));

    [GeneratedRegex(@"\A[a-z][a-z0-9_-]{0,63}\z", RegexOptions.CultureInvariant)]
    private static partial Regex AgentShape();

    [GeneratedRegex(@"\A[a-z][a-z0-9-]{1,30}\z", RegexOptions.CultureInvariant)]
    private static partial Regex PlacementAgentShape();

    [GeneratedRegex(@"\A[a-z][a-z0-9-]{1,30}\z", RegexOptions.CultureInvariant)]
    private static partial Regex EntryIdShape();

    [GeneratedRegex(@"\A[a-f0-9]{64}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ShaShape();

    [GeneratedRegex(@"\A[a-f0-9]{40}\z", RegexOptions.CultureInvariant)]
    private static partial Regex RevisionShape();

    [GeneratedRegex(@"\A[A-Za-z0-9._:/\[\]-]{1,120}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ModelShape();

    [GeneratedRegex(@"\A[a-z]{1,20}\z", RegexOptions.CultureInvariant)]
    private static partial Regex EffortShape();

    [GeneratedRegex(@"\A[a-z0-9-]{1,30}\z", RegexOptions.CultureInvariant)]
    private static partial Regex TagShape();

    [GeneratedRegex(@"\A[A-Za-z][A-Za-z0-9-]{1,30}\z", RegexOptions.CultureInvariant)]
    private static partial Regex SpellingShape();
}

/// <summary>**One entry of team.json <c>accounts</c>** (the Mac's <c>TeamAccount</c>): either the owner's label of a
/// paid account, or an account with a kind (<c>key</c> with its <c>bws://</c> reference in <c>Secret</c>, or
/// <c>server</c> with <c>Address</c> and optional <c>Secret</c>, and its <c>Model</c>). A field of a kind that does
/// not read as text leaves the entry a label and never hides the team.</summary>
[JsonConverter(typeof(TeamAccountConverter))]
public sealed record TeamAccount(
    string Provider,
    string Title = "",
    string? Kind = null,
    string? Secret = null,
    string? Address = null,
    string? Model = null)
{
    /// <summary>Reads one account entry from a JSON object, or null when the entry is no object with a string
    /// <c>provider</c>. Fields of a kind that are of another type read as null.</summary>
    internal static TeamAccount? Read(JsonElement entry)
    {
        if (entry.ValueKind != JsonValueKind.Object) return null;
        if (!entry.TryGetProperty("provider", out var p) || p.ValueKind != JsonValueKind.String) return null;
        var title = "";
        if (entry.TryGetProperty("title", out var t) && t.ValueKind != JsonValueKind.Null)
        {
            if (t.ValueKind != JsonValueKind.String) return null;
            title = t.GetString()!;
        }
        string? LenientText(string name) =>
            entry.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
        return new TeamAccount(p.GetString()!, title, LenientText("kind"), LenientText("secret"),
                               LenientText("address"), LenientText("model"));
    }
}

internal sealed class TeamAccountConverter : JsonConverter<TeamAccount>
{
    public override TeamAccount Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var doc = JsonDocument.ParseValue(ref reader);
        return TeamAccount.Read(doc.RootElement) ?? throw new JsonException("account entry requires a string provider");
    }

    public override void Write(Utf8JsonWriter writer, TeamAccount value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        writer.WriteString("provider", value.Provider);
        writer.WriteString("title", value.Title);
        if (value.Kind is not null) writer.WriteString("kind", value.Kind);
        if (value.Secret is not null) writer.WriteString("secret", value.Secret);
        if (value.Address is not null) writer.WriteString("address", value.Address);
        if (value.Model is not null) writer.WriteString("model", value.Model);
        writer.WriteEndObject();
    }
}

/// <summary>One machine of GET /ui/team (owner feature <c>agent_auth</c>, the Mac's <c>TeamMachine</c>): the OS user
/// that its agents run as, reported by its own helper.</summary>
public sealed record TeamMachine(string? WorkerUser = null);

/// <summary>Lenient decoder for GET /ui/team <c>machines</c>: an entry that cannot be read never hides the team
/// (matching Swift's <c>(try? values.decodeIfPresent([String: TeamMachine].self, forKey: .machines)) ?? nil</c>).</summary>
internal sealed class LenientMachinesConverter : JsonConverter<IReadOnlyDictionary<string, TeamMachine>>
{
    public override IReadOnlyDictionary<string, TeamMachine>? Read(ref Utf8JsonReader reader, Type typeToConvert,
                                                                   JsonSerializerOptions options)
    {
        using var doc = JsonDocument.ParseValue(ref reader);
        if (doc.RootElement.ValueKind != JsonValueKind.Object) return null;
        var map = new Dictionary<string, TeamMachine>(StringComparer.Ordinal);
        foreach (var entry in doc.RootElement.EnumerateObject())
        {
            if (entry.Value.ValueKind != JsonValueKind.Object) return null;
            string? user = null;
            if (entry.Value.TryGetProperty("worker_user", out var wu) && wu.ValueKind != JsonValueKind.Null)
            {
                if (wu.ValueKind != JsonValueKind.String) return null;
                user = wu.GetString();
            }
            map[entry.Name] = new TeamMachine(user);
        }
        return map;
    }

    public override void Write(Utf8JsonWriter writer, IReadOnlyDictionary<string, TeamMachine> value,
                               JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        foreach (var (name, machine) in value)
        {
            writer.WritePropertyName(name);
            writer.WriteStartObject();
            if (machine.WorkerUser is not null) writer.WriteString("worker_user", machine.WorkerUser);
            else writer.WriteNull("worker_user");
            writer.WriteEndObject();
        }
        writer.WriteEndObject();
    }
}

/// <summary>The owner's default model and reasoning for one AI provider (owner feature <c>default_models</c>, the Mac's
/// <c>ModelDefault</c>).</summary>
public sealed record ModelDefault(
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Model = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Effort = null)
{
    [JsonIgnore]
    public bool IsEmpty => Model is null && Effort is null;
}

/// <summary>Lenient decoder for GET /ui/team <c>default_models</c>: a malformed field never hides the team.</summary>
internal sealed class LenientDefaultModelsConverter : JsonConverter<IReadOnlyDictionary<string, ModelDefault>>
{
    public override IReadOnlyDictionary<string, ModelDefault> Read(ref Utf8JsonReader reader, Type typeToConvert,
                                                                   JsonSerializerOptions options)
    {
        using var doc = JsonDocument.ParseValue(ref reader);
        if (doc.RootElement.ValueKind != JsonValueKind.Object) return new Dictionary<string, ModelDefault>(StringComparer.Ordinal);
        var map = new Dictionary<string, ModelDefault>(StringComparer.Ordinal);
        foreach (var entry in doc.RootElement.EnumerateObject())
        {
            if (entry.Value.ValueKind != JsonValueKind.Object) return new Dictionary<string, ModelDefault>(StringComparer.Ordinal);
            string? model = null, effort = null;
            if (entry.Value.TryGetProperty("model", out var m) && m.ValueKind != JsonValueKind.Null)
            {
                if (m.ValueKind != JsonValueKind.String) return new Dictionary<string, ModelDefault>(StringComparer.Ordinal);
                model = m.GetString();
            }
            if (entry.Value.TryGetProperty("effort", out var e) && e.ValueKind != JsonValueKind.Null)
            {
                if (e.ValueKind != JsonValueKind.String) return new Dictionary<string, ModelDefault>(StringComparer.Ordinal);
                effort = e.GetString();
            }
            map[entry.Name] = new ModelDefault(model, effort);
        }
        return map;
    }

    public override void Write(Utf8JsonWriter writer, IReadOnlyDictionary<string, ModelDefault> value,
                               JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        foreach (var (runtime, item) in value)
        {
            writer.WritePropertyName(runtime);
            writer.WriteStartObject();
            if (item.Model is not null) writer.WriteString("model", item.Model);
            else writer.WriteNull("model");
            if (item.Effort is not null) writer.WriteString("effort", item.Effort);
            else writer.WriteNull("effort");
            writer.WriteEndObject();
        }
        writer.WriteEndObject();
    }
}

/// <summary>**The Tools boxes of one agent that the owner can see and set** (<c>boxes</c> of a GET /ui/team line,
/// the Mac's <c>AgentBoxes</c>): the boxes that the agent has in effect (<see cref="On"/>), each box offered
/// (<see cref="Offered"/>), those that do nothing for it now (<see cref="Idle"/>), and those that a write cannot turn
/// off (<see cref="StaysOn"/>). A value that cannot be read falls back to the four boxes.</summary>
[JsonConverter(typeof(AgentBoxesConverter))]
public sealed record AgentBoxes(
    IReadOnlyList<string>? On,
    IReadOnlyList<string> Offered,
    IReadOnlyList<string> Idle,
    IReadOnlyList<string> StaysOn)
{
    public static AgentBoxes Default { get; } = new(null, AgentSettingsInput.Capabilities, [], []);

    /// <summary>The boxes of a line, or the four of a hub that does not say.</summary>
    public static AgentBoxes Of(TeamLine? line) => line?.Boxes ?? Default;

    public bool Equals(AgentBoxes? other) =>
        other is not null &&
        AgentPatterns.SequenceEquals(On, other.On) &&
        AgentPatterns.SequenceEquals(Offered, other.Offered) &&
        AgentPatterns.SequenceEquals(Idle, other.Idle) &&
        AgentPatterns.SequenceEquals(StaysOn, other.StaysOn);

    public override int GetHashCode() =>
        HashCode.Combine(AgentPatterns.SequenceHash(On), AgentPatterns.SequenceHash(Offered),
                         AgentPatterns.SequenceHash(Idle), AgentPatterns.SequenceHash(StaysOn));
}

internal sealed class AgentBoxesConverter : JsonConverter<AgentBoxes>
{
    private static readonly HashSet<string> Known = new(AgentSettingsInput.Capabilities, StringComparer.Ordinal);

    public override AgentBoxes Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var doc = JsonDocument.ParseValue(ref reader);
        if (doc.RootElement.ValueKind != JsonValueKind.Object) return AgentBoxes.Default;
        IReadOnlyList<string>? ReadList(string key)
        {
            if (!doc.RootElement.TryGetProperty(key, out var v) || v.ValueKind != JsonValueKind.Array) return null;
            var items = new List<string>();
            foreach (var item in v.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.String) return null;
                var name = item.GetString()!;
                if (Known.Contains(name)) items.Add(name);
            }
            return items;
        }
        var on = ReadList("on");
        var offered = ReadList("offered") ?? AgentSettingsInput.Capabilities;
        var idle = ReadList("idle") ?? [];
        var staysOn = ReadList("stays_on") ?? [];
        return new AgentBoxes(on, offered, idle, staysOn);
    }

    public override void Write(Utf8JsonWriter writer, AgentBoxes value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        if (value.On is not null) WriteList(writer, "on", value.On);
        WriteList(writer, "offered", value.Offered);
        WriteList(writer, "idle", value.Idle);
        WriteList(writer, "stays_on", value.StaysOn);
        writer.WriteEndObject();
    }

    private static void WriteList(Utf8JsonWriter writer, string name, IReadOnlyList<string> items)
    {
        writer.WriteStartArray(name);
        foreach (var item in items) writer.WriteStringValue(item);
        writer.WriteEndArray();
    }
}

/// <summary>One agent's use of its machine's vault store (owner feature <c>vault_access</c>, the Mac's
/// <c>VaultAccess</c>): <c>broker</c> or <c>none</c>; <c>file</c> is never set from the app.</summary>
public enum VaultAccess
{
    Broker,
    None,
}

/// <summary>The wire words and feature name of <see cref="VaultAccess"/>.</summary>
public static class VaultAccessWords
{
    /// <summary>The hub feature of the owner vault grant interface.</summary>
    public const string Feature = "vault_access";

    public static string Word(this VaultAccess access) => access == VaultAccess.Broker ? "broker" : "none";

    public static VaultAccess? Of(string? raw) => raw switch
    {
        "broker" => VaultAccess.Broker,
        "none" => VaultAccess.None,
        _ => null,
    };
}

/// <summary><c>vault_grant</c> or <c>vault_create_grant</c> of a GET /ui/team line: whether the hub can give the
/// permission now, and the codes of what is missing.</summary>
public sealed record VaultGrant(bool Ready, IReadOnlyList<string> Missing)
{
    public bool Equals(VaultGrant? other) =>
        other is not null && Ready == other.Ready && AgentPatterns.SequenceEquals(Missing, other.Missing);

    public override int GetHashCode() => HashCode.Combine(Ready, AgentPatterns.SequenceHash(Missing));
}

/// <summary>The one vault permission change offered by <see cref="VaultAccessControl"/> or
/// <see cref="LoginCreateControl"/>.</summary>
public enum VaultAction
{
    Grant,
    Revoke,
}

/// <summary>What an agent's settings show for its machine vault (owner feature <c>vault_access</c>, the Mac's
/// <c>VaultAccessControl</c>): the saved access, and one change only when the hub offers it and the server's broker
/// explicitly reports <c>callers: true</c> in a current reading.</summary>
public sealed record VaultAccessControl
{
    public const string Feature = VaultAccessWords.Feature;

    public string? Status { get; }
    public VaultAction? Action { get; }
    /// <summary>Why a change is not possible now, in ordinary words, in the hub's order.</summary>
    public IReadOnlyList<string> Reasons { get; }

    public VaultAccessControl(string? role, string? vault, bool offered, VaultGrant? grant, bool? callers)
    {
        var changeable = offered && role is "worker" or "lead";
        var paired = changeable && callers == true;
        var waiting = changeable && !paired && vault is "broker" or "none";
        (Status, Action) = vault switch
        {
            "broker" => ("Uses this server's vault.", paired ? VaultAction.Revoke : (VaultAction?)null),
            "none" => ("No credential access.", paired && grant?.Ready == true ? VaultAction.Grant : (VaultAction?)null),
            "file" => ("Uses its own vault files.", (VaultAction?)null),
            _ => ((string?)null, (VaultAction?)null),
        };
        if (waiting)
        {
            Reasons =
            [
                callers == false
                    ? "This server's vault needs its update before this access can change here."
                    : "Founderizer has no current answer from this server's vault, so this access cannot change here now.",
            ];
        }
        else
        {
            Reasons = paired && vault == "none" && grant?.Ready == false
                ? grant.Missing.Select(Reason).ToList()
                : [];
        }
    }

    /// <summary>The server broker's <c>callers</c> answer from a current machine reading, or null when unknown or
    /// stale (the Mac's <c>MachineStatus.brokerCallers(at:)</c>).</summary>
    public static bool? BrokerCallers(MachineStatus? machine, double time) =>
        machine is not null && machine.IsCurrent(time) &&
        machine.Security.ValueKind == JsonValueKind.Object &&
        machine.Security.TryGetProperty("vault", out var vault) && vault.ValueKind == JsonValueKind.Object &&
        vault.TryGetProperty("callers", out var callers) &&
        callers.ValueKind is JsonValueKind.True or JsonValueKind.False
            ? callers.GetBoolean()
            : null;

    /// <summary>The hub's <c>vault_grant.missing</c> codes as plain facts.</summary>
    public static string Reason(string code) => code switch
    {
        "agent_without_key" => "This agent has no agent key yet.",
        "helper_without_broker_callers" => "Founderizer on its server is not updated for a shared vault yet.",
        "no_vault_store" => "Its server has no vault store.",
        "broker_status_unknown" => "Founderizer has no recent vault status from its server.",
        "vault_store_mismatch" => "The server's vault key is not the key that Founderizer recorded for it.",
        "broker_without_callers" => "The server's vault cannot serve more than one agent yet.",
        _ => "Founderizer cannot give vault access now.",
    };

    public bool Equals(VaultAccessControl? other) =>
        other is not null && Status == other.Status && Action == other.Action &&
        AgentPatterns.SequenceEquals(Reasons, other.Reasons);

    public override int GetHashCode() => HashCode.Combine(Status, Action, AgentPatterns.SequenceHash(Reasons));
}

/// <summary>One agent's permission to save new logins with <c>create_login</c> (owner feature <c>login_create</c>,
/// the Mac's <c>LoginCreateControl</c>).</summary>
public sealed record LoginCreateControl
{
    public const string Feature = "login_create";

    public string? Status { get; }
    public VaultAction? Action { get; }
    /// <summary>Why the permission cannot be given now, in ordinary words, in the hub's order.</summary>
    public IReadOnlyList<string> Reasons { get; }

    public LoginCreateControl(string? role, bool? permitted, bool offered, VaultGrant? grant)
    {
        if (!offered || role is not ("worker" or "lead") || permitted is not { } on)
        {
            Status = null;
            Action = null;
            Reasons = [];
            return;
        }
        if (on)
        {
            Status = "Can save new logins.";
            Action = VaultAction.Revoke;
            Reasons = [];
        }
        else
        {
            Status = "Cannot save new logins.";
            Action = grant?.Ready == true ? VaultAction.Grant : null;
            Reasons = grant?.Ready == false ? grant.Missing.Select(Reason).ToList() : [];
        }
    }

    /// <summary>The hub's <c>vault_create_grant.missing</c> codes as plain facts.</summary>
    public static string Reason(string code) => code switch
    {
        "no_broker_access" => "This agent does not use its server's vault.",
        "helper_without_login_create" => "Founderizer on its server is not updated for new logins yet.",
        "broker_status_unknown" => "Founderizer has no recent vault status from its server.",
        "broker_without_creates" => "Set up this server's vault to save new logins.",
        _ => "Founderizer cannot give this permission now.",
    };

    public bool Equals(LoginCreateControl? other) =>
        other is not null && Status == other.Status && Action == other.Action &&
        AgentPatterns.SequenceEquals(Reasons, other.Reasons);

    public override int GetHashCode() => HashCode.Combine(Status, Action, AgentPatterns.SequenceHash(Reasons));
}

/// <summary>The model and effort that an agent's newest session reported (the Mac's <c>ReportedModel</c>).</summary>
public sealed record ReportedModel(double At, string? Model = null, string? Effort = null);

/// <summary>One model choice offered by a machine's runtime (the Mac's <c>RuntimeModels.Option</c>).</summary>
public sealed record RuntimeModelOption(
    string Model,
    string DisplayName,
    bool Default,
    IReadOnlyList<string> Efforts,
    string? DefaultEffort = null)
{
    public bool Equals(RuntimeModelOption? other) =>
        other is not null && Model == other.Model && DisplayName == other.DisplayName && Default == other.Default &&
        DefaultEffort == other.DefaultEffort && AgentPatterns.SequenceEquals(Efforts, other.Efforts);

    public override int GetHashCode() =>
        HashCode.Combine(Model, DisplayName, Default, DefaultEffort, AgentPatterns.SequenceHash(Efforts));
}

/// <summary>The models offered by one runtime on a machine (the Mac's <c>RuntimeModels</c>).</summary>
public sealed record RuntimeModels(
    string Runtime,
    bool Ok,
    double ReadAt,
    string Source,
    bool OtherNames,
    IReadOnlyList<RuntimeModelOption> Options,
    string? Error = null)
{
    public bool IsCurrent(double time) => Ok && double.IsFinite(ReadAt) && time - ReadAt >= -5 && time - ReadAt <= 86_400;

    /// <summary>True only for the runtime that the agent runs now (not a list from before a switch).</summary>
    public bool IsFor(string? runtime) => Ok && runtime is not null && Runtime == runtime;

    /// <summary>True when this list offers <paramref name="model"/>: a listed option, or a full <c>claude-*</c> name
    /// where Claude takes other names.</summary>
    public bool Offers(string model) =>
        Options.Any(o => o.Model == model) ||
        (OtherNames && Runtime == "claude" && model.StartsWith("claude-", StringComparison.Ordinal));

    /// <summary>The reasoning efforts offered for <paramref name="model"/> (or the default model when null).</summary>
    public IReadOnlyList<string> Efforts(string? model)
    {
        var option = model is not null
            ? Options.FirstOrDefault(o => o.Model == model)
            : Options.FirstOrDefault(o => o.Default);
        return option?.Efforts ?? (OtherNames ? Options.FirstOrDefault()?.Efforts ?? [] : []);
    }

    public bool Supports(AgentSettingsInput input, double time)
    {
        if (!input.IsValid) return false;
        if (input.Model is null && input.Effort is null) return true;
        if (!IsCurrent(time)) return false;
        if (input.Model is { } model && !Offers(model)) return false;
        return input.Effort is null || Efforts(input.Model).Contains(input.Effort);
    }

    public bool SupportsScreen(ScreenSettingsInput input, double time) =>
        Runtime == "codex" && Supports(new AgentSettingsInput(input.Model, input.Effort, []), time);

    /// <summary>The reasoning that stays with a new model: <paramref name="current"/> when that model offers it, else
    /// null (the runtime's default for that model).</summary>
    public string? Effort(string? current, string? with) =>
        current is not null && Efforts(with).Contains(current) ? current : null;

    public bool Equals(RuntimeModels? other) =>
        other is not null && Runtime == other.Runtime && Ok == other.Ok && ReadAt.Equals(other.ReadAt) &&
        Source == other.Source && OtherNames == other.OtherNames && Error == other.Error &&
        AgentPatterns.SequenceEquals(Options, other.Options);

    public override int GetHashCode() =>
        HashCode.Combine(Runtime, Ok, ReadAt, Source, OtherNames, Error, AgentPatterns.SequenceHash(Options));
}

/// <summary>The model and reasoning of desktop tasks (owner feature <c>screen_model</c>, the Mac's
/// <c>ScreenSettingsInput</c>). Both <c>model</c> and <c>effort</c> keys are always required on decode and always
/// written on encode (explicit null for the screen runtime's default).</summary>
[JsonConverter(typeof(ScreenSettingsInputConverter))]
public sealed record ScreenSettingsInput(string? Model = null, string? Effort = null)
{
    [JsonIgnore]
    public bool IsValid => new AgentSettingsInput(Model, Effort, []).IsValid;
}

internal sealed class ScreenSettingsInputConverter : JsonConverter<ScreenSettingsInput>
{
    public override ScreenSettingsInput Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var doc = JsonDocument.ParseValue(ref reader);
        if (doc.RootElement.ValueKind != JsonValueKind.Object)
            throw new JsonException("Screen settings must be an object.");
        if (!doc.RootElement.TryGetProperty("model", out var m) || !doc.RootElement.TryGetProperty("effort", out var e))
            throw new JsonException("Screen settings require model and effort.");
        string? ReadStringOrNull(JsonElement el, string key) => el.ValueKind switch
        {
            JsonValueKind.Null => null,
            JsonValueKind.String => el.GetString(),
            _ => throw new JsonException($"Screen {key} must be a string or null."),
        };
        return new ScreenSettingsInput(ReadStringOrNull(m, "model"), ReadStringOrNull(e, "effort"));
    }

    public override void Write(Utf8JsonWriter writer, ScreenSettingsInput value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        if (value.Model is not null) writer.WriteString("model", value.Model);
        else writer.WriteNull("model");
        if (value.Effort is not null) writer.WriteString("effort", value.Effort);
        else writer.WriteNull("effort");
        writer.WriteEndObject();
    }
}

/// <summary>One agent's saved model, reasoning, capabilities and optional screen settings (owner feature
/// <c>agent_setup</c>, the Mac's <c>AgentSettingsInput</c>).</summary>
public sealed record AgentSettingsInput
{
    public static readonly IReadOnlyList<string> Capabilities = ["shell", "web", "browser", "screen"];

    [JsonIgnore(Condition = JsonIgnoreCondition.Never)]
    public string? Model { get; init; }

    [JsonIgnore(Condition = JsonIgnoreCondition.Never)]
    public string? Effort { get; init; }

    public IReadOnlyList<string> Can { get; init; }

    public ScreenSettingsInput? Screen { get; init; }

    [JsonConstructor]
    public AgentSettingsInput(IReadOnlyList<string> can, string? model = null, string? effort = null,
                              ScreenSettingsInput? screen = null)
    {
        Model = model;
        Effort = effort;
        Can = can;
        Screen = screen;
    }

    public AgentSettingsInput(string? model, string? effort, IReadOnlyList<string> can, ScreenSettingsInput? screen = null)
        : this(can, model, effort, screen)
    {
    }

    [JsonIgnore]
    public bool IsValid =>
        (Model is null || AgentPatterns.IsModel(Model)) &&
        (Effort is null || AgentPatterns.IsEffort(Effort)) &&
        Can.Distinct(StringComparer.Ordinal).Count() == Can.Count &&
        Can.All(c => Capabilities.Contains(c)) &&
        Screen?.IsValid != false;

    [JsonIgnore]
    public AgentSettingsInput Normalized =>
        new(Model, Effort, Capabilities.Where(c => Can.Contains(c)).ToList(), Screen);

    /// <summary>Omits <see cref="Screen"/> when unchanged from <paramref name="saved"/>.</summary>
    public AgentSettingsInput Changes(AgentSettingsInput saved)
    {
        var result = Normalized;
        return Equals(result.Screen, saved.Screen) ? result with { Screen = null } : result;
    }

    public bool Differs(AgentSettingsInput saved) =>
        Model != saved.Model || Effort != saved.Effort ||
        !Normalized.Can.SequenceEqual(saved.Normalized.Can) ||
        (Screen is not null && !Equals(Screen, saved.Screen));

    public bool Equals(AgentSettingsInput? other) =>
        other is not null && Model == other.Model && Effort == other.Effort &&
        AgentPatterns.SequenceEquals(Can, other.Can) && Equals(Screen, other.Screen);

    public override int GetHashCode() => HashCode.Combine(Model, Effort, AgentPatterns.SequenceHash(Can), Screen);
}

/// <summary>One field of an agent's Settings page that saves by itself.</summary>
public enum AgentSettingField
{
    Role,
    ReportsTo,
    Model,
    Capabilities,
    Screen,
}

/// <summary>Why the hub would refuse a single-field setting change, in the owner's words (the Mac's
/// <c>SettingProblem</c>).</summary>
public sealed class SettingProblemException(string words) : Exception(words)
{
    public string Words => Message;
}

/// <summary>The prepared request for one <see cref="AgentSettingEdit"/> against a team snapshot.</summary>
public abstract record AgentSettingRequest
{
    private AgentSettingRequest() { }

    /// <summary>A reporting-lines update (<c>POST /ui/team/lines</c>).</summary>
    public sealed record Lines(string BaseSha256, TeamLinesInput Input) : AgentSettingRequest;

    /// <summary>An agent-settings update (<c>POST /ui/team/agents/&lt;agent&gt;</c>).</summary>
    public sealed record Settings(string Agent, string BaseSha256, AgentSettingsInput Input) : AgentSettingRequest;
}

/// <summary>**One change on an agent's Settings tab** (the Mac's <c>AgentSettingEdit</c>): one field and its new value,
/// sent against the newest <c>team.json</c> with every other field taken from that version. Model and reasoning effort
/// are one field so they are always sent together.</summary>
public abstract record AgentSettingEdit
{
    private AgentSettingEdit() { }

    public abstract AgentSettingField Target { get; }

    public sealed record Role(string Value) : AgentSettingEdit
    {
        public override AgentSettingField Target => AgentSettingField.Role;
    }

    public sealed record ReportsTo(string? Value) : AgentSettingEdit
    {
        public override AgentSettingField Target => AgentSettingField.ReportsTo;
    }

    public sealed record Model(string? Name, string? Effort) : AgentSettingEdit
    {
        public override AgentSettingField Target => AgentSettingField.Model;
    }

    public sealed record Capabilities(IReadOnlyList<string> Can) : AgentSettingEdit
    {
        public override AgentSettingField Target => AgentSettingField.Capabilities;

        public bool Equals(Capabilities? other) =>
            other is not null && AgentPatterns.SequenceEquals(Can, other.Can);

        public override int GetHashCode() => AgentPatterns.SequenceHash(Can);
    }

    public sealed record Screen(ScreenSettingsInput Value) : AgentSettingEdit
    {
        public override AgentSettingField Target => AgentSettingField.Screen;
    }

    /// <summary>True when <paramref name="line"/> already holds this value so nothing needs to be sent.
    /// <paramref name="can"/> stands for the line's capabilities when the hub omits them.</summary>
    public bool IsSaved(TeamLine line, IReadOnlyList<string> can) => this switch
    {
        Role r => line.Role == r.Value,
        ReportsTo p => line.ReportsTo == p.Value,
        Model m => line.Model == m.Name && line.Effort == m.Effort,
        Capabilities c => new HashSet<string>(c.Can, StringComparer.Ordinal).SetEquals(line.Can ?? can),
        Screen s => Equals(line.Screen, s.Value),
        _ => false,
    };

    /// <summary>True when <paramref name="field"/> differs between <paramref name="before"/> and
    /// <paramref name="after"/>: another save changed that field.</summary>
    public static bool Changed(AgentSettingField field, TeamLine before, TeamLine after) => field switch
    {
        AgentSettingField.Role => before.Role != after.Role,
        AgentSettingField.ReportsTo => before.ReportsTo != after.ReportsTo,
        AgentSettingField.Model => before.Model != after.Model || before.Effort != after.Effort,
        AgentSettingField.Capabilities => !new HashSet<string>(before.Can ?? [], StringComparer.Ordinal)
            .SetEquals(after.Can ?? []),
        AgentSettingField.Screen => !Equals(before.Screen, after.Screen),
        _ => false,
    };

    /// <summary>Builds the request that saves only this field against <paramref name="team"/>, or throws
    /// <see cref="SettingProblemException"/> with the reason when the hub would refuse it.</summary>
    public AgentSettingRequest BuildRequest(string agent, TeamReading team, IReadOnlyList<string> can,
                                            bool allowsLeads = true, AgentBook? book = null)
    {
        var index = -1;
        for (var i = 0; i < team.Lines.Count; i++)
        {
            if (team.Lines[i].Agent == agent) { index = i; break; }
        }
        if (index < 0)
            throw new SettingProblemException($"{(book ?? AgentBook.Empty).Label(agent)} is not in the team now.");

        var line = team.Lines[index];
        if (this is Role or ReportsTo)
        {
            var updated = team.Lines.Select(l => new ReportingLinePosition(l.Agent, l.Role, l.ReportsTo)).ToList();
            updated[index] = this switch
            {
                Role r => updated[index] with { Role = r.Value },
                ReportsTo p => updated[index] with { ReportsTo = p.Value },
                _ => updated[index],
            };
            var linesInput = new TeamLinesInput(updated);
            if (linesInput.Problem(team, allowsLeads, book) is { } issue)
                throw new SettingProblemException(issue);
            return new AgentSettingRequest.Lines(team.Sha256, linesInput);
        }

        var settings = new AgentSettingsInput(line.Model, line.Effort, line.Can ?? can);
        settings = this switch
        {
            Model m => settings with { Model = m.Name, Effort = m.Effort },
            Capabilities c => settings with { Can = c.Can },
            Screen s => settings with { Screen = s.Value },
            _ => settings,
        };
        if (!settings.IsValid) throw new SettingProblemException("The hub does not take this value.");
        return new AgentSettingRequest.Settings(agent, team.Sha256, settings.Normalized);
    }
}

/// <summary>The outcome of a single-field <see cref="AgentSettingEdit"/> save with 409 conflict rebase.</summary>
public enum SettingSaveOutcomeKind
{
    Saved,
    ChangedElsewhere,
    Refused,
    GenerationChanged,
}

/// <summary>The result of <see cref="AgentsClient.SaveEditAsync"/>.</summary>
public sealed record SettingSaveOutcome(
    SettingSaveOutcomeKind Kind,
    string? Reason = null,
    TeamSettingsReceipt? SettingsReceipt = null,
    TeamLinesReceipt? LinesReceipt = null);

/// <summary>An agent's logical identity (<c>POST /ui/team/agents/&lt;agent&gt;</c>, the Mac's
/// <c>AgentIdentityInput</c>): its title, expertise tags and paid account label.</summary>
public sealed record AgentIdentityInput
{
    [JsonIgnore(Condition = JsonIgnoreCondition.Never)]
    public string? Title { get; init; }

    public IReadOnlyList<string> Expertise { get; init; }

    [JsonIgnore(Condition = JsonIgnoreCondition.Never)]
    public string? Account { get; init; }

    [JsonConstructor]
    public AgentIdentityInput(string? title = null, IReadOnlyList<string>? expertise = null, string? account = null)
    {
        Title = title;
        Expertise = expertise ?? [];
        Account = account;
    }

    [JsonIgnore]
    public AgentIdentityInput Normalized
    {
        get
        {
            var text = Title is null ? null : global::Founderizer.Owner.Vault.FoundationText.Trim(Title);
            var seen = new HashSet<string>(StringComparer.Ordinal);
            var tags = new List<string>();
            foreach (var raw in Expertise)
            {
                var tag = global::Founderizer.Owner.Vault.FoundationText.TrimBlanks(raw).ToLowerInvariant();
                if (tag.Length > 0 && seen.Add(tag)) tags.Add(tag);
            }
            return new AgentIdentityInput(
                string.IsNullOrEmpty(text) ? null : text,
                tags,
                string.IsNullOrEmpty(Account) ? null : Account);
        }
    }

    public bool IsValid(IReadOnlySet<string> accounts)
    {
        var value = Normalized;
        return (value.Title is null || (value.Title.Length <= 60 && !value.Title.Contains('\n'))) &&
               value.Expertise.Count <= 8 &&
               value.Expertise.All(AgentPatterns.IsTag) &&
               (value.Account is null || accounts.Contains(value.Account));
    }

    public bool Equals(AgentIdentityInput? other) =>
        other is not null && Title == other.Title && Account == other.Account &&
        AgentPatterns.SequenceEquals(Expertise, other.Expertise);

    public override int GetHashCode() => HashCode.Combine(Title, Account, AgentPatterns.SequenceHash(Expertise));
}

/// <summary>One line of a reporting-lines save (<c>POST /ui/team/lines</c>): only <c>agent</c>, <c>role</c> and
/// <c>reports_to</c> (explicit null for the manager), never vault or settings fields.</summary>
public sealed record ReportingLinePosition(
    string Agent,
    string Role,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? ReportsTo = null);

/// <summary>The reporting lines of a fleet (owner feature <c>reporting_lines</c>, owner feature <c>leads</c>;
/// the Mac's <c>TeamLinesInput</c>), with validation and DFS tree ordering.</summary>
public sealed record TeamLinesInput(IReadOnlyList<ReportingLinePosition> Lines)
{
    public static TeamLinesInput From(IReadOnlyList<TeamLine> lines) =>
        new(lines.Select(l => new ReportingLinePosition(l.Agent, l.Role, l.ReportsTo)).ToList());

    [JsonIgnore]
    public bool IsValid => Problem(Lines) is null;

    /// <summary>Why <paramref name="lines"/> cannot form a valid reporting tree, or null.</summary>
    public static string? Problem(IReadOnlyList<ReportingLinePosition> lines)
    {
        if (lines.Count is 0 or > 1000 ||
            lines.Select(l => l.Agent).Distinct(StringComparer.Ordinal).Count() != lines.Count ||
            !lines.All(l => AgentPatterns.IsAgent(l.Agent)))
            return "The team contains an invalid or repeated agent.";
        var managers = lines.Where(l => l.Role == "manager").ToList();
        if (managers.Count != 1 || managers[0].ReportsTo is not null)
            return "The team must have one manager.";
        var manager = managers[0];
        var members = lines.ToDictionary(l => l.Agent, StringComparer.Ordinal);
        foreach (var line in lines.Where(l => l.Agent != manager.Agent))
        {
            if (line.Role is not ("lead" or "worker") || line.ReportsTo is not { } parent || parent == line.Agent ||
                !members.TryGetValue(parent, out var recipient) || recipient.Role is not ("manager" or "lead"))
                return "Each agent must report to the manager or a lead.";
            var seen = new HashSet<string>(StringComparer.Ordinal) { line.Agent };
            string? next = parent;
            while (next is { } name && name != manager.Agent)
            {
                if (!seen.Add(name) || !members.TryGetValue(name, out var member))
                    return "Reporting lines cannot form a loop.";
                next = member.ReportsTo;
            }
            if (next != manager.Agent) return "Each reporting line must reach the manager.";
        }
        return null;
    }

    /// <summary>Why saving these lines against <paramref name="original"/> would be refused, or null.</summary>
    public string? Problem(TeamReading original, bool allowsLeads, AgentBook? book = null)
    {
        if (Problem(Lines) is { } issue) return issue;
        var currentSet = Lines.Select(l => l.Agent).ToHashSet(StringComparer.Ordinal);
        var originalSet = original.Lines.Select(l => l.Agent).ToHashSet(StringComparer.Ordinal);
        if (!currentSet.SetEquals(originalSet) ||
            Lines.FirstOrDefault(l => l.Role == "manager")?.Agent != original.Manager?.Agent)
            return "Refresh the team before saving.";
        foreach (var line in Lines)
        {
            var before = original.LineOf(line.Agent);
            if (before is null) return "Refresh the team before saving.";
            if (before.Role != line.Role)
            {
                if (!allowsLeads) return "Update the hub to change agent roles.";
                if (original.OpenTasks.GetValueOrDefault(line.Agent, 0) > 0)
                    return $"{(book ?? AgentBook.Empty).Label(line.Agent)} has open tasks. Change its role when those tasks end.";
            }
        }
        return null;
    }

    /// <summary>Depth-first ordering from the manager at depth 0; falls back to flat depth 0 when invalid.</summary>
    [JsonIgnore]
    public IReadOnlyList<(ReportingLinePosition Line, int Depth)> Tree
    {
        get
        {
            if (!IsValid || Lines.FirstOrDefault(l => l.Role == "manager") is not { } manager)
                return Lines.Select(l => (l, 0)).ToList();
            var children = new Dictionary<string, List<ReportingLinePosition>>(StringComparer.Ordinal);
            foreach (var line in Lines)
            {
                if (line.ReportsTo is not { } parent) continue;
                if (!children.TryGetValue(parent, out var list)) children[parent] = list = [];
                list.Add(line);
            }
            var result = new List<(ReportingLinePosition, int)>(Lines.Count);
            var stack = new Stack<(ReportingLinePosition Line, int Depth)>();
            stack.Push((manager, 0));
            while (stack.Count > 0)
            {
                var (line, depth) = stack.Pop();
                result.Add((line, depth));
                if (children.TryGetValue(line.Agent, out var kids))
                {
                    for (var i = kids.Count - 1; i >= 0; i--)
                        stack.Push((kids[i], depth + 1));
                }
            }
            return result;
        }
    }

    public bool Equals(TeamLinesInput? other) =>
        other is not null && AgentPatterns.SequenceEquals(Lines, other.Lines);

    public override int GetHashCode() => AgentPatterns.SequenceHash(Lines);
}

/// <summary>One value in <see cref="AgentSettingChange.Before"/> or <see cref="AgentSettingChange.After"/>
/// (the Mac's <c>AgentSettingValue</c>).</summary>
[JsonConverter(typeof(AgentSettingValueConverter))]
public abstract record AgentSettingValue
{
    private AgentSettingValue() { }

    public sealed record None : AgentSettingValue
    {
        public static None Instance { get; } = new();
    }

    public sealed record Flag(bool Value) : AgentSettingValue;

    public sealed record Text(string Value) : AgentSettingValue;

    public sealed record List(IReadOnlyList<string> Values) : AgentSettingValue
    {
        public bool Equals(List? other) =>
            other is not null && AgentPatterns.SequenceEquals(Values, other.Values);

        public override int GetHashCode() => AgentPatterns.SequenceHash(Values);
    }

    public sealed record Screen(ScreenSettingsInput Value) : AgentSettingValue;
}

internal sealed class AgentSettingValueConverter : JsonConverter<AgentSettingValue>
{
    public override bool HandleNull => true;

    public override AgentSettingValue Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var doc = JsonDocument.ParseValue(ref reader);
        var root = doc.RootElement;
        return root.ValueKind switch
        {
            JsonValueKind.Null => AgentSettingValue.None.Instance,
            JsonValueKind.True => new AgentSettingValue.Flag(true),
            JsonValueKind.False => new AgentSettingValue.Flag(false),
            JsonValueKind.String => new AgentSettingValue.Text(root.GetString()!),
            JsonValueKind.Object => ReadScreen(root),
            JsonValueKind.Array => ReadList(root),
            _ => throw new JsonException("unsupported agent setting change value"),
        };
    }

    private static AgentSettingValue.Screen ReadScreen(JsonElement root)
    {
        if (!root.TryGetProperty("model", out var m) || !root.TryGetProperty("effort", out var e))
            throw new JsonException("screen value requires model and effort");
        string? Str(JsonElement el) => el.ValueKind switch
        {
            JsonValueKind.Null => null,
            JsonValueKind.String => el.GetString(),
            _ => throw new JsonException("screen field must be string or null"),
        };
        return new AgentSettingValue.Screen(new ScreenSettingsInput(Str(m), Str(e)));
    }

    private static AgentSettingValue.List ReadList(JsonElement root)
    {
        var list = new List<string>();
        foreach (var item in root.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.String) throw new JsonException("list setting item must be string");
            list.Add(item.GetString()!);
        }
        return new AgentSettingValue.List(list);
    }

    public override void Write(Utf8JsonWriter writer, AgentSettingValue value, JsonSerializerOptions options)
    {
        switch (value)
        {
            case AgentSettingValue.None:
                writer.WriteNullValue();
                break;
            case AgentSettingValue.Flag f:
                writer.WriteBooleanValue(f.Value);
                break;
            case AgentSettingValue.Text t:
                writer.WriteStringValue(t.Value);
                break;
            case AgentSettingValue.List l:
                writer.WriteStartArray();
                foreach (var item in l.Values) writer.WriteStringValue(item);
                writer.WriteEndArray();
                break;
            case AgentSettingValue.Screen s:
                writer.WriteStartObject();
                if (s.Value.Model is not null) writer.WriteString("model", s.Value.Model);
                else writer.WriteNull("model");
                if (s.Value.Effort is not null) writer.WriteString("effort", s.Value.Effort);
                else writer.WriteNull("effort");
                writer.WriteEndObject();
                break;
            default:
                throw new JsonException("unknown AgentSettingValue");
        }
    }
}

/// <summary>One field change reported in <see cref="TeamSettingsReceipt.Changed"/>.</summary>
public sealed record AgentSettingChange(string Field, AgentSettingValue Before, AgentSettingValue After);

/// <summary>One reporting position in <see cref="ReportingChange"/>.</summary>
public sealed record ReportingPosition(string Role, string? ReportsTo = null);

/// <summary>One agent's reporting-line change in <see cref="TeamLinesReceipt.Changed"/>.</summary>
public sealed record ReportingChange(string Agent, ReportingPosition Before, ReportingPosition After);

/// <summary>The hub's receipt for <c>POST /ui/team/lines</c>.</summary>
public sealed record TeamLinesReceipt(
    bool Ok,
    string RequestId,
    string Revision,
    string Sha256,
    IReadOnlyList<ReportingChange> Changed,
    IReadOnlyList<string>? UpdatesRequested = null,
    string? Client = null,
    bool? Replayed = null)
{
    public bool Matches(TeamLinesInput input)
    {
        if (!Ok || !AgentPatterns.IsSha(Sha256) || !AgentPatterns.IsRevision(Revision) || !input.IsValid)
            return false;
        if (Changed.Select(c => c.Agent).Distinct(StringComparer.Ordinal).Count() != Changed.Count)
            return false;
        return Changed.All(change => input.Lines.Any(l =>
            l.Agent == change.Agent && l.Role == change.After.Role && l.ReportsTo == change.After.ReportsTo));
    }

    public bool Equals(TeamLinesReceipt? other) =>
        other is not null && Ok == other.Ok && RequestId == other.RequestId && Revision == other.Revision &&
        Sha256 == other.Sha256 && Client == other.Client && Replayed == other.Replayed &&
        AgentPatterns.SequenceEquals(Changed, other.Changed) &&
        AgentPatterns.SequenceEquals(UpdatesRequested, other.UpdatesRequested);

    public override int GetHashCode() =>
        HashCode.Combine(Ok, RequestId, Revision, Sha256, Client, Replayed,
                         AgentPatterns.SequenceHash(Changed), AgentPatterns.SequenceHash(UpdatesRequested));
}

/// <summary>The hub's receipt for <c>POST /ui/team/agents/&lt;agent&gt;</c> (settings, identity, activation, vault
/// access, login creation and runtime switch).</summary>
public sealed record TeamSettingsReceipt(
    bool Ok,
    string RequestId,
    string Agent,
    string Revision,
    string Sha256,
    IReadOnlyList<AgentSettingChange> Changed,
    IReadOnlyList<string>? UpdatesRequested = null,
    bool? SettingsPending = null,
    ActivationCheck? Activation = null,
    IReadOnlyList<long>? OpenTasks = null,
    string? Client = null,
    bool? Replayed = null)
{
    private bool DistinctFields =>
        Changed.Select(c => c.Field).Distinct(StringComparer.Ordinal).Count() == Changed.Count;

    private bool HasCommonSettingsFields(string agent) =>
        Ok && Agent == agent && AgentPatterns.IsSha(Sha256) && AgentPatterns.IsRevision(Revision) &&
        DistinctFields && UpdatesRequested is not null && UpdatesRequested.All(u => u == agent) &&
        SettingsPending is not null;

    public bool MatchesSettings(string agent, AgentSettingsInput input)
    {
        if (!HasCommonSettingsFields(agent) || Activation is not null || !input.IsValid) return false;
        var expected = new Dictionary<string, AgentSettingValue>(StringComparer.Ordinal)
        {
            ["model"] = input.Model is { } m ? new AgentSettingValue.Text(m) : AgentSettingValue.None.Instance,
            ["effort"] = input.Effort is { } e ? new AgentSettingValue.Text(e) : AgentSettingValue.None.Instance,
            ["can"] = new AgentSettingValue.List(input.Normalized.Can),
        };
        if (input.Screen is { } screen) expected["screen"] = new AgentSettingValue.Screen(screen);
        return Changed.All(c => expected.TryGetValue(c.Field, out var want) && want.Equals(c.After));
    }

    public bool MatchesIdentity(string agent, AgentIdentityInput input)
    {
        if (!Ok || Agent != agent || !AgentPatterns.IsSha(Sha256) || !AgentPatterns.IsRevision(Revision) ||
            Activation is not null || !DistinctFields)
            return false;
        var norm = input.Normalized;
        var expected = new Dictionary<string, AgentSettingValue>(StringComparer.Ordinal)
        {
            ["title"] = norm.Title is { } t ? new AgentSettingValue.Text(t) : AgentSettingValue.None.Instance,
            ["expertise"] = new AgentSettingValue.List(norm.Expertise),
            ["account"] = norm.Account is { } a ? new AgentSettingValue.Text(a) : AgentSettingValue.None.Instance,
        };
        return Changed.All(c => expected.TryGetValue(c.Field, out var want) && want.Equals(c.After));
    }

    public bool MatchesActivation(string agent, bool active)
    {
        if (!HasCommonSettingsFields(agent)) return false;
        var want = new AgentSettingValue.Flag(active);
        if (!Changed.All(c => c.Field == "active" && c.After.Equals(want))) return false;
        if (active && Changed.Count > 0)
            return Activation is { Check: > 0 } check && double.IsFinite(check.CheckedAt) && check.CheckedAt > 0;
        return Activation is null;
    }

    public bool MatchesVault(string agent, VaultAccess access)
    {
        if (!HasCommonSettingsFields(agent) || Activation is not null) return false;
        var want = new AgentSettingValue.Text(access.Word());
        return Changed.All(c => c.Field == "vault" && c.After.Equals(want));
    }

    public bool MatchesVaultCreate(string agent, bool allow)
    {
        if (!Ok || Agent != agent || !AgentPatterns.IsSha(Sha256) || Activation is not null || !DistinctFields)
            return false;
        var want = new AgentSettingValue.Flag(allow);
        return Changed.All(c => c.Field == "vault_create" && c.After.Equals(want));
    }

    public bool MatchesRuntime(string agent, string runtime)
    {
        if (!HasCommonSettingsFields(agent) || Activation is not null) return false;
        if (Changed.Count == 0) return UpdatesRequested!.Count == 0;
        var want = new AgentSettingValue.Text(runtime);
        return Changed.Any(c => c.Field == "runtime" && c.After.Equals(want)) &&
               Changed.All(c => (c.Field == "runtime" && c.After.Equals(want)) ||
                                (c.Field is "model" or "effort" or "account" && c.After.Equals(AgentSettingValue.None.Instance)));
    }

    public bool Equals(TeamSettingsReceipt? other) =>
        other is not null && Ok == other.Ok && RequestId == other.RequestId && Agent == other.Agent &&
        Revision == other.Revision && Sha256 == other.Sha256 && SettingsPending == other.SettingsPending &&
        Equals(Activation, other.Activation) && Client == other.Client && Replayed == other.Replayed &&
        AgentPatterns.SequenceEquals(Changed, other.Changed) &&
        AgentPatterns.SequenceEquals(UpdatesRequested, other.UpdatesRequested) &&
        AgentPatterns.SequenceEquals(OpenTasks, other.OpenTasks);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        hash.Add(Ok);
        hash.Add(RequestId);
        hash.Add(Agent);
        hash.Add(Revision);
        hash.Add(Sha256);
        hash.Add(SettingsPending);
        hash.Add(Activation);
        hash.Add(Client);
        hash.Add(Replayed);
        hash.Add(AgentPatterns.SequenceHash(Changed));
        hash.Add(AgentPatterns.SequenceHash(UpdatesRequested));
        hash.Add(AgentPatterns.SequenceHash(OpenTasks));
        return hash.ToHashCode();
    }
}
