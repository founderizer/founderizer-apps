using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using Founderizer.Core;
using Founderizer.Owner.Reads;

namespace Founderizer.Owner.Agents;

/// <summary>What keeps an agent busy so a runtime switch waits until it is idle (the Mac's
/// <c>RuntimeSwitch.Busy</c>).</summary>
public sealed record RuntimeSwitchBusy(
    IReadOnlyList<string> OpenTasks,
    int ChatsWaiting,
    string? Desktop = null)
{
    public bool Equals(RuntimeSwitchBusy? other) =>
        other is not null && ChatsWaiting == other.ChatsWaiting && Desktop == other.Desktop &&
        AgentPatterns.SequenceEquals(OpenTasks, other.OpenTasks);

    public override int GetHashCode() =>
        HashCode.Combine(ChatsWaiting, Desktop, AgentPatterns.SequenceHash(OpenTasks));
}

/// <summary>**<c>runtime_switch</c> of a GET /ui/team line** (owner feature <c>runtime_switch</c>, owner feature
/// <c>server_prepare</c>; the Mac's <c>RuntimeSwitch</c>): whether the hub can switch this agent to its other provider
/// now. A reading that cannot be read decodes as not ready with no target so the app never offers a switch from it.</summary>
[JsonConverter(typeof(RuntimeSwitchConverter))]
public sealed record RuntimeSwitch(
    string? To,
    bool Ready,
    IReadOnlyList<string> Missing,
    RuntimeSwitchBusy? Busy = null)
{
    /// <summary>The hub feature of switching an agent between providers.</summary>
    public const string Feature = "runtime_switch";

    /// <summary>The hub feature of preparing the other provider on a joined server before a switch.</summary>
    public const string PrepareFeature = "server_prepare";

    /// <summary>The first choice of a model or reasoning menu while the owner chose none: the provider decides.</summary>
    public const string AutomaticChoice = "Automatic";

    /// <summary>The only runtimes that Founderizer switches between.</summary>
    public static readonly IReadOnlyList<string> Runtimes = ["codex", "claude"];

    /// <summary>The reasons that the target runtime's own setup on the agent's server can resolve.</summary>
    public static readonly IReadOnlySet<string> SetupReasons = new HashSet<string>(StringComparer.Ordinal)
    {
        "runtime_not_installed",
        "runtime_not_signed_in",
        "runtime_sign_in_unknown",
    };

    /// <summary>The display name of an AI runtime (the Mac's <c>providerName(_:)</c>).</summary>
    public static string ProviderName(string runtime) => runtime switch
    {
        "claude" => "Claude Code",
        "codex" => "Codex",
        "grok" => "Grok Build",
        _ => AgentBook.Capitalized(runtime),
    };

    /// <summary>One reasoning level as the owner reads it (the Mac's <c>reasoningName(_:)</c>): <c>xhigh</c> is
    /// <c>Extra high</c>, and every other level has its first character uppercased.</summary>
    public static string ReasoningName(string level) => level switch
    {
        "xhigh" => "Extra high",
        "" => "",
        _ => char.ToUpperInvariant(level[0]) + level[1..],
    };

    /// <summary>True when the target runtime needs its own setup on the agent's machine first.</summary>
    [JsonIgnore]
    public bool NeedsSetup => To is not null && !Ready && Missing.Any(SetupReasons.Contains);

    /// <summary>The hub's <see cref="Missing"/> codes as short facts in the hub's order.</summary>
    public IReadOnlyList<string> Reasons(string current)
    {
        if (Ready) return [];
        if (Missing.Count == 0) return ["Founderizer cannot tell yet."];
        return Missing.Select(code => Reason(code, To, current, Busy)).ToList();
    }

    /// <summary>The same reasons for a row that already names the provider, naming <paramref name="machine"/> for
    /// machine-specific reasons and <paramref name="agent"/> when access is not equivalent.</summary>
    public IReadOnlyList<string> RowReasons(string current, string machine, string agent, AgentBook? book = null)
    {
        if (Ready) return [];
        if (Missing.Count == 0) return ["Founderizer cannot tell yet."];
        var label = (book ?? AgentBook.Empty).Label(agent);
        return Missing.Select(code => code switch
        {
            "runtime_not_installed" => $"Not installed on {machine}.",
            "runtime_not_signed_in" => $"Not signed in on {machine}.",
            "runtime_sign_in_unknown" => $"Sign-in on {machine} is not known.",
            "access_not_equivalent" => To is not null
                ? $"{ProviderName(To)} cannot do everything {label} does."
                : $"The other provider cannot do everything {label} does.",
            _ => Reason(code, To, current, Busy),
        }).ToList();
    }

    /// <summary>Translates one hub <c>missing</c> code into a short sentence.</summary>
    public static string Reason(string code, string? to, string current, RuntimeSwitchBusy? busy)
    {
        var name = to is not null ? ProviderName(to) : "The other provider";
        switch (code)
        {
            case "manager_not_supported": return "Switching the manager is not supported yet.";
            case "runtime_not_supported": return $"{ProviderName(current)} cannot switch.";
            case "helper_without_runtime_switch": return "Update Founderizer on its server first.";
            case "helper_status_unknown": return "No recent status from Founderizer on its server.";
            case "runtime_not_installed": return $"{name} is not installed.";
            case "runtime_not_signed_in": return $"{name} is not signed in.";
            case "runtime_sign_in_unknown": return $"{name} sign-in is unknown.";
            case "access_not_equivalent": return $"{name} cannot do everything this agent does.";
            case "settings_pending": return "Waiting for its current settings.";
            case "chat_not_bound": return "Link its existing chat first.";
            case "wakeup_rules_depend": return "Pause its code wake-up rules or change their runner first.";
            case "capability_not_supported": return $"{name} cannot give all its capabilities.";
            case "agent_busy":
                var parts = new List<string>();
                if (busy is not null)
                {
                    if (busy.OpenTasks.Count > 0)
                        parts.Add(busy.OpenTasks.Count == 1 ? "1 task open" : $"{busy.OpenTasks.Count} tasks open");
                    if (busy.ChatsWaiting > 0)
                        parts.Add($"{busy.ChatsWaiting} chat waiting");
                    if (busy.Desktop is not null)
                        parts.Add("its desktop in use");
                }
                return parts.Count == 0 ? "Busy." : $"Busy: {string.Join(", ", parts)}.";
            default: return "Cannot switch now.";
        }
    }

    /// <summary>Why no switch readiness can be shown, or null when <paramref name="readiness"/> decides.</summary>
    public static string? Unavailable(bool offered, RuntimeSwitch? readiness)
    {
        if (!offered) return "This hub cannot switch providers.";
        return readiness is null ? "No switch status yet." : null;
    }

    /// <summary>The server's preparation job that Change provider shows (the Mac's <c>RuntimeSwitch.shows(_:)</c>):
    /// one for <see cref="To"/> while open, after a failure, or after <c>done</c> until the helper's new reading clears
    /// <see cref="NeedsSetup"/>.</summary>
    public ServerJob? Shows(ServerJob? job)
    {
        if (To is null || job is null || job.Kind != "prepare" || job.Runtime != To) return null;
        return job.IsOpen || job.State == "failed" || (job.State == "done" && NeedsSetup) ? job : null;
    }

    public bool Equals(RuntimeSwitch? other) =>
        other is not null && To == other.To && Ready == other.Ready && Equals(Busy, other.Busy) &&
        AgentPatterns.SequenceEquals(Missing, other.Missing);

    public override int GetHashCode() =>
        HashCode.Combine(To, Ready, Busy, AgentPatterns.SequenceHash(Missing));
}

internal sealed class RuntimeSwitchConverter : JsonConverter<RuntimeSwitch>
{
    public override RuntimeSwitch Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var doc = JsonDocument.ParseValue(ref reader);
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object) return new RuntimeSwitch(null, false, [], null);

        string? to = null;
        if (root.TryGetProperty("to", out var toEl) && toEl.ValueKind == JsonValueKind.String &&
            toEl.GetString() is { } candidate && RuntimeSwitch.Runtimes.Contains(candidate))
        {
            to = candidate;
        }
        var rawReady = root.TryGetProperty("ready", out var readyEl) && readyEl.ValueKind == JsonValueKind.True;
        var ready = to is not null && rawReady;
        var missing = ReadStrings(root, "missing") ?? [];

        RuntimeSwitchBusy? busy = null;
        if (root.TryGetProperty("busy", out var busyEl) && busyEl.ValueKind != JsonValueKind.Null)
        {
            if (busyEl.ValueKind != JsonValueKind.Object)
            {
                busy = new RuntimeSwitchBusy([], 0, null);
            }
            else
            {
                var openTasks = ReadStrings(busyEl, "open_tasks") ?? [];
                var chatsWaiting = busyEl.TryGetProperty("chats_waiting", out var cwEl) &&
                                   cwEl.ValueKind == JsonValueKind.Number && cwEl.TryGetInt32(out var cw)
                    ? Math.Max(0, cw)
                    : 0;
                string? desktop = null;
                if (busyEl.TryGetProperty("desktop", out var deskEl))
                {
                    if (deskEl.ValueKind == JsonValueKind.String) desktop = deskEl.GetString();
                    else if (deskEl.ValueKind == JsonValueKind.Number && deskEl.TryGetInt64(out var taskId))
                        desktop = $"T-{taskId}";
                }
                busy = new RuntimeSwitchBusy(openTasks, chatsWaiting, desktop);
            }
        }
        return new RuntimeSwitch(to, ready, missing, busy);
    }

    private static IReadOnlyList<string>? ReadStrings(JsonElement obj, string key)
    {
        if (!obj.TryGetProperty(key, out var el) || el.ValueKind != JsonValueKind.Array) return null;
        var list = new List<string>();
        foreach (var item in el.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.String) return null;
            list.Add(item.GetString()!);
        }
        return list;
    }

    public override void Write(Utf8JsonWriter writer, RuntimeSwitch value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        if (value.To is not null) writer.WriteString("to", value.To);
        else writer.WriteNull("to");
        writer.WriteBoolean("ready", value.Ready);
        writer.WriteStartArray("missing");
        foreach (var item in value.Missing) writer.WriteStringValue(item);
        writer.WriteEndArray();
        if (value.Busy is { } busy)
        {
            writer.WritePropertyName("busy");
            writer.WriteStartObject();
            writer.WriteStartArray("open_tasks");
            foreach (var task in busy.OpenTasks) writer.WriteStringValue(task);
            writer.WriteEndArray();
            writer.WriteNumber("chats_waiting", busy.ChatsWaiting);
            if (busy.Desktop is not null) writer.WriteString("desktop", busy.Desktop);
            else writer.WriteNull("desktop");
            writer.WriteEndObject();
        }
        writer.WriteEndObject();
    }
}

/// <summary>An agent's provider as Founderizer can confirm it (the Mac's <c>ProviderState</c>): only a current machine
/// reading whose loaded runtime matches <see cref="Configured"/> with no settings pending confirms it.</summary>
public sealed record ProviderState(string Configured, string? Loaded, bool Pending, bool Known)
{
    public ProviderState(string configured, MachineStatus? machine, double time)
        : this(
            configured,
            machine is not null && machine.IsCurrent(time) ? machine.Runtime.Name : null,
            machine is not null && machine.IsCurrent(time) && machine.SettingsPending == true,
            machine is not null && machine.IsCurrent(time))
    {
    }

    /// <summary>The helper has loaded the provider of team.json with no settings pending.</summary>
    public bool IsConfirmed => Known && Loaded == Configured && !Pending;

    /// <summary>The provider the helper still runs while team.json names another one.</summary>
    public string? SwitchingFrom => Loaded is { } loaded && loaded != Configured ? loaded : null;
}

/// <summary>The answer of <c>POST /ui/servers/&lt;server&gt;/prepare</c> (the Mac's
/// <c>ServerPrepareReceipt</c>).</summary>
public sealed record ServerPrepareReceipt(
    bool Ok,
    string RequestId,
    string Agent,
    string Server,
    string Runtime,
    long Job);
