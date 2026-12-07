using System;
using System.Collections.Generic;
using System.Diagnostics.CodeAnalysis;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Founderizer.Core;

namespace Founderizer.Owner.Agents;

/// <summary>The owner's default model and reasoning for one AI provider (owner feature `default_models`, owner API
/// 1.108): the runtime fact <c>default_model</c> of <c>team.json</c>. Both JSON keys (<c>model</c> and <c>effort</c>)
/// are always serialized, with <c>null</c> for the provider's own, because <c>lifecycle.routine_check</c> requires
/// exactly those two keys.</summary>
public sealed partial record ModelDefaultSetting(
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Model = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Effort = null)
{
    /// <summary>True when neither model nor effort is overridden (clearing back to the provider's own).</summary>
    [JsonIgnore]
    public bool IsEmpty => Model is null && Effort is null;

    /// <summary>True when any non-null model and effort match the hub's <c>MODEL_KEY</c> and <c>EFFORT_KEY</c> rules.</summary>
    [JsonIgnore]
    public bool IsValid =>
        (Model is null || ModelKeyShape().IsMatch(Model)) &&
        (Effort is null || EffortKeyShape().IsMatch(Effort));

    [GeneratedRegex(@"\A[A-Za-z0-9._:/\[\]-]{1,120}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ModelKeyShape();

    [GeneratedRegex(@"\A[a-z]{1,20}\z", RegexOptions.CultureInvariant)]
    private static partial Regex EffortKeyShape();
}

/// <summary>One model option reported by a provider's servers (<c>GET /ui/settings</c> <c>models</c>).</summary>
public sealed record DefaultModelOption(
    string Model,
    string DisplayName,
    bool Default,
    IReadOnlyList<string> Efforts,
    string? DefaultEffort = null)
{
    [JsonIgnore]
    public string Id => Model;
}

/// <summary>A server's reported model reading for one runtime, used by <see cref="DefaultModels.Session"/> to resolve
/// the model and reasoning effort that a new agent session gets.</summary>
public sealed record ProviderModelList(
    string Runtime,
    bool Ok,
    double ReadAt,
    string Source,
    bool OtherNames,
    IReadOnlyList<DefaultModelOption> Options,
    string? Error = null)
{
    /// <summary>True when this list is a healthy reading of <paramref name="runtime"/>.</summary>
    public bool IsFor(string? runtime) => Ok && runtime is not null && Runtime == runtime;

    /// <summary>True when this list offers <paramref name="model"/>: a listed one, or a full <c>claude-*</c> name
    /// where Claude takes other names.</summary>
    public bool Offers(string model) =>
        Options.Any(o => o is not null && o.Model == model) ||
        (OtherNames && Runtime == "claude" && model.StartsWith("claude-", StringComparison.Ordinal));
}

/// <summary><c>GET /ui/settings</c> (owner feature `settings`, owner feature `default_models`), as the Default models
/// section reads it: each provider's default from <c>runtime_facts.&lt;runtime&gt;.default_model.value</c>, and the
/// merged models reported by its servers (<c>models</c>).</summary>
[JsonConverter(typeof(DefaultModelsPageJsonConverter))]
public sealed record DefaultModelsPage(
    string Db,
    IReadOnlyDictionary<string, ModelDefaultSetting> Defaults,
    IReadOnlyDictionary<string, IReadOnlyList<DefaultModelOption>> Models)
{
    /// <summary>The hub's feature word for default models.</summary>
    public const string Feature = "default_models";

    /// <summary>The hub's feature word for fleet settings (<c>/ui/settings</c>).</summary>
    public const string SettingsFeature = "settings";

    /// <summary>The providers that get a row: each one whose servers report models, and one whose default is set even
    /// while no server reports it, so the owner can still see and clear it. Claude Code first, then Codex, then by name.</summary>
    [JsonIgnore]
    public IReadOnlyList<string> Runtimes =>
        Models.Where(kv => kv.Value.Count > 0).Select(kv => kv.Key)
            .Union(Defaults.Keys, StringComparer.Ordinal)
            .OrderBy(DefaultModels.Order)
            .ThenBy(r => r, StringComparer.Ordinal)
            .ToList();

    /// <summary>The efforts that <paramref name="model"/> takes among a provider's options.</summary>
    public IReadOnlyList<string> Efforts(string runtime, string? model) =>
        DefaultModels.Efforts(Models.TryGetValue(runtime, out var options) ? options : [], model);

    /// <summary>What breaks the hub's contract for this reading, or null when it is valid.</summary>
    public string? Problem(string database) =>
        Db != database ? "the settings are of another generation" : null;

    /// <summary>Validates this reading against <paramref name="database"/>, throwing <see cref="HubException"/> on failure.</summary>
    public void Validate(string database)
    {
        if (Problem(database) is { } why) throw HubException.InvalidResponse("GET /ui/settings", why);
    }
}

/// <summary>One runtime's <c>default_model</c> entry inside <c>POST /ui/settings</c> <c>runtime_facts</c>. Always writes
/// the key even when <see cref="DefaultModel"/> is null (which clears the provider's default).</summary>
public sealed record RuntimeDefaultModelFact(
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] ModelDefaultSetting? DefaultModel);

/// <summary>The body of <c>POST /ui/settings</c> for changing provider default models. The hub's <c>ui_settings_save</c>
/// accepts only <c>settings</c>, <c>runtime_facts</c> and <c>only_unset</c> beside the envelope's <c>db</c> and
/// <c>request_id</c> (no <c>base_sha256</c>, because <c>save_settings</c> moves only the keys it names).</summary>
public sealed record DefaultModelsSaveAsk(IReadOnlyDictionary<string, RuntimeDefaultModelFact> RuntimeFacts);

/// <summary>The hub's receipt for <c>POST /ui/settings</c>.</summary>
public sealed record SettingsReceipt(
    bool Ok,
    string RequestId,
    string Client,
    IReadOnlyList<string> Changed,
    bool? Replayed = null,
    string? Revision = null,
    string? Sha256 = null);

/// <summary>Helpers for resolving provider model defaults, reasoning levels, and effective session settings
/// (matching FleetCore's <c>DefaultModels.swift</c>).</summary>
public static class DefaultModels
{
    public const string Feature = DefaultModelsPage.Feature;
    public const string SettingsFeature = DefaultModelsPage.SettingsFeature;
    public const string AutomaticChoice = "Automatic";

    /// <summary>Display ordering for providers: Claude Code first, Codex second, then alphabetical.</summary>
    public static int Order(string runtime) => runtime switch
    {
        "claude" => 0,
        "codex" => 1,
        _ => 2,
    };

    /// <summary>A reasoning level as the owner reads it: "Extra high" for <c>xhigh</c>, else capitalized.</summary>
    public static string ReasoningName(string level) => level switch
    {
        "xhigh" => "Extra high",
        "" => "",
        _ => char.ToUpperInvariant(level[0]) + level[1..],
    };

    /// <summary>The efforts of <paramref name="model"/> among <paramref name="options"/>; with no model or one that is
    /// not listed, those of the list's single default model, else the union of every model's efforts in order.</summary>
    public static IReadOnlyList<string> Efforts(IReadOnlyList<DefaultModelOption> options, string? model)
    {
        if (model is not null && options.FirstOrDefault(o => o is not null && o.Model == model) is { } entry)
            return entry.Efforts;
        var defaults = options.Where(o => o is not null && o.Default).ToList();
        if (model is null && defaults.Count == 1)
            return defaults[0].Efforts;
        var all = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var option in options)
        {
            if (option?.Efforts is null) continue;
            foreach (var effort in option.Efforts)
            {
                if (effort is not null && seen.Add(effort)) all.Add(effort);
            }
        }
        return all;
    }

    internal static DefaultModelOption? Entry(IReadOnlyList<DefaultModelOption> options, string? model)
    {
        if (model is not null) return options.FirstOrDefault(o => o is not null && o.Model == model);
        var defaults = options.Where(o => o is not null && o.Default).ToList();
        return defaults.Count == 1 ? defaults[0] : null;
    }

    /// <summary>The model and effort that a new session of an agent gets, as its helper picks them
    /// (<c>fleet.run_settings</c>), short of the list's own default model: its own model, else the owner's default where
    /// its server's list offers it; its own effort, which gives way where it has no model of its own and the model it
    /// gets does not offer it; else the default's effort where that model offers it.</summary>
    public static ModelDefaultSetting Session(
        ModelDefaultSetting? chosen,
        string? model,
        string? effort,
        ProviderModelList? machine,
        string? runtime,
        bool takes)
    {
        var outModel = model;
        var outEffort = effort;
        if (machine is null || !machine.IsFor(runtime))
            return new ModelDefaultSetting(outModel, outEffort);
        var wanted = takes ? chosen : null;
        if (model is null && wanted?.Model is { } name && machine.Offers(name))
            outModel = name;
        var efforts = Efforts(machine.Options, outModel);
        if (model is null && effort is { } own &&
            Entry(machine.Options, outModel) is { } listed &&
            !listed.Efforts.Contains(own, StringComparer.Ordinal))
        {
            outEffort = null;
        }
        if (outEffort is null && wanted?.Effort is { } level && efforts.Contains(level, StringComparer.Ordinal))
            outEffort = level;
        return new ModelDefaultSetting(outModel, outEffort);
    }
}

/// <summary>Reflection-free lenient JSON converter for <see cref="DefaultModelsPage"/>, matching FleetCore's
/// <c>DefaultModels.swift</c>: unknown settings and malformed runtime facts never fail the page.</summary>
internal sealed class DefaultModelsPageJsonConverter : JsonConverter<DefaultModelsPage>
{
    public override DefaultModelsPage Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.StartObject)
            throw new JsonException("settings response must be a JSON object");
        using var document = JsonDocument.ParseValue(ref reader);
        var root = document.RootElement;
        if (!root.TryGetProperty("db", out var dbEl) || dbEl.ValueKind != JsonValueKind.String || dbEl.GetString() is not { } db)
            throw new JsonException("settings response requires string db");

        var defaults = new Dictionary<string, ModelDefaultSetting>(StringComparer.Ordinal);
        if (root.TryGetProperty("runtime_facts", out var factsEl) && factsEl.ValueKind == JsonValueKind.Object)
        {
            foreach (var runtime in factsEl.EnumerateObject())
            {
                if (runtime.Value.ValueKind != JsonValueKind.Object) continue;
                if (!runtime.Value.TryGetProperty("default_model", out var factEl) || factEl.ValueKind != JsonValueKind.Object) continue;
                if (!factEl.TryGetProperty("value", out var valEl) || valEl.ValueKind != JsonValueKind.Object) continue;
                if (!TryOptionalString(valEl, "model", out var model)) continue;
                if (!TryOptionalString(valEl, "effort", out var effort)) continue;
                var setting = new ModelDefaultSetting(model, effort);
                if (!setting.IsEmpty) defaults[runtime.Name] = setting;
            }
        }

        var models = new Dictionary<string, IReadOnlyList<DefaultModelOption>>(StringComparer.Ordinal);
        if (root.TryGetProperty("models", out var modelsEl) && modelsEl.ValueKind == JsonValueKind.Object)
        {
            var parsed = new Dictionary<string, IReadOnlyList<DefaultModelOption>>(StringComparer.Ordinal);
            var valid = true;
            foreach (var runtime in modelsEl.EnumerateObject())
            {
                if (runtime.Value.ValueKind != JsonValueKind.Array)
                {
                    valid = false;
                    break;
                }
                var list = new List<DefaultModelOption>();
                foreach (var item in runtime.Value.EnumerateArray())
                {
                    if (!TryReadOption(item, out var option))
                    {
                        valid = false;
                        break;
                    }
                    list.Add(option);
                }
                if (!valid) break;
                parsed[runtime.Name] = list;
            }
            if (valid) models = parsed;
        }

        return new DefaultModelsPage(db, defaults, models);
    }

    public override void Write(Utf8JsonWriter writer, DefaultModelsPage value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        writer.WriteString("db", value.Db);
        writer.WritePropertyName("runtime_facts");
        writer.WriteStartObject();
        foreach (var (runtime, setting) in value.Defaults)
        {
            writer.WritePropertyName(runtime);
            writer.WriteStartObject();
            writer.WritePropertyName("default_model");
            writer.WriteStartObject();
            writer.WritePropertyName("value");
            writer.WriteStartObject();
            if (setting.Model is not null) writer.WriteString("model", setting.Model);
            else writer.WriteNull("model");
            if (setting.Effort is not null) writer.WriteString("effort", setting.Effort);
            else writer.WriteNull("effort");
            writer.WriteEndObject();
            writer.WriteEndObject();
            writer.WriteEndObject();
        }
        writer.WriteEndObject();
        writer.WritePropertyName("models");
        writer.WriteStartObject();
        foreach (var (runtime, list) in value.Models)
        {
            writer.WritePropertyName(runtime);
            writer.WriteStartArray();
            foreach (var opt in list)
            {
                writer.WriteStartObject();
                writer.WriteString("model", opt.Model);
                writer.WriteString("display_name", opt.DisplayName);
                writer.WriteBoolean("default", opt.Default);
                writer.WritePropertyName("efforts");
                writer.WriteStartArray();
                foreach (var effort in opt.Efforts) writer.WriteStringValue(effort);
                writer.WriteEndArray();
                if (opt.DefaultEffort is not null) writer.WriteString("default_effort", opt.DefaultEffort);
                writer.WriteEndObject();
            }
            writer.WriteEndArray();
        }
        writer.WriteEndObject();
        writer.WriteEndObject();
    }

    private static bool TryOptionalString(JsonElement obj, string name, out string? value)
    {
        value = null;
        if (!obj.TryGetProperty(name, out var el) || el.ValueKind == JsonValueKind.Null) return true;
        if (el.ValueKind != JsonValueKind.String) return false;
        value = el.GetString();
        return true;
    }

    private static bool TryReadOption(JsonElement item, [NotNullWhen(true)] out DefaultModelOption? option)
    {
        option = null;
        if (item.ValueKind != JsonValueKind.Object) return false;
        if (!item.TryGetProperty("model", out var modelEl) || modelEl.ValueKind != JsonValueKind.String || modelEl.GetString() is not { } model)
            return false;
        if (!item.TryGetProperty("display_name", out var displayEl) || displayEl.ValueKind != JsonValueKind.String || displayEl.GetString() is not { } display)
            return false;
        if (!item.TryGetProperty("default", out var defaultEl) || defaultEl.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
            return false;
        if (!item.TryGetProperty("efforts", out var effortsEl) || effortsEl.ValueKind != JsonValueKind.Array)
            return false;
        var efforts = new List<string>();
        foreach (var e in effortsEl.EnumerateArray())
        {
            if (e.ValueKind != JsonValueKind.String || e.GetString() is not { } s) return false;
            efforts.Add(s);
        }
        if (!TryOptionalString(item, "default_effort", out var defaultEffort)) return false;
        option = new DefaultModelOption(model, display, defaultEl.GetBoolean(), efforts, defaultEffort);
        return true;
    }
}
