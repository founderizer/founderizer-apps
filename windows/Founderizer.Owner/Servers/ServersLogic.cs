using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Founderizer.Core;
using Founderizer.Owner.Reads;

namespace Founderizer.Owner.Servers;

/// <summary>Binary/status mark for one row (the Mac's <c>MarkState</c>).</summary>
public enum MarkState
{
    Good,
    Bad,
    Warn,
    Unknown,
    Working,
}

/// <summary>Display helpers for <see cref="MarkState"/>.</summary>
public static class MarkStates
{
    public static string Symbol(this MarkState state) => state switch
    {
        MarkState.Good => "checkmark.circle.fill",
        MarkState.Bad => "xmark.circle.fill",
        MarkState.Warn => "exclamationmark.triangle.fill",
        MarkState.Unknown => "questionmark.circle",
        MarkState.Working => "clock.arrow.circlepath",
        _ => "questionmark.circle",
    };

    public static string Words(this MarkState state) => state switch
    {
        MarkState.Good => "Fine",
        MarkState.Bad => "Not fine",
        MarkState.Warn => "Worth knowing",
        MarkState.Unknown => "Not known",
        MarkState.Working => "Finding out",
        _ => "Not known",
    };

    public static bool Attention(this MarkState state) => state is MarkState.Bad or MarkState.Warn;

    public static MarkState Of(VerifyCheck check) =>
        check.Passed ? MarkState.Good : check.Warned ? MarkState.Warn : check.Failed ? MarkState.Bad : MarkState.Unknown;
}

/// <summary>One answer of <c>python3 fleet.py verify</c> on one machine (the Mac's <c>VerifyCheck</c>).</summary>
public sealed partial record VerifyCheck(
    string Check,
    string State,
    string Says,
    string? Fix = null,
    string? Command = null)
{
    [JsonIgnore]
    public bool Failed => State == "fail";

    [JsonIgnore]
    public bool Warned => State == "warn";

    [JsonIgnore]
    public bool Passed => State == "ok";

    /// <summary>Checks the frozen verify shape: valid id, one of ok/warn/fail, non-empty says up to 300 chars, optional
    /// non-empty fix up to 300 chars, and no fix on a passing check.</summary>
    [JsonIgnore]
    public bool IsValid =>
        CheckId().IsMatch(Check) &&
        State is "ok" or "warn" or "fail" &&
        Says.Length is > 0 and <= 300 &&
        (Fix is null || Fix.Length is > 0 and <= 300) &&
        !(Passed && Fix is not null);

    [JsonIgnore]
    public string Title => VerifyChecklist.Title(Check);

    [JsonIgnore]
    public string Symbol => Failed ? "xmark.circle.fill" : Warned ? "exclamationmark.triangle.fill" : "checkmark.circle.fill";

    [GeneratedRegex(@"\A[a-z][a-z0-9_]{0,30}\z", RegexOptions.CultureInvariant)]
    private static partial Regex CheckId();
}

/// <summary>The ordered checklist of one machine from <c>fleet.py verify --json</c> (the Mac's <c>VerifyChecklist</c>).</summary>
public sealed record VerifyChecklist
{
    private const int Limit = 32;

    /// <summary>The check id a machine fails until its owner signs it in to its provider account.</summary>
    public const string SignInCheck = "runtime_signed_in";

    /// <summary>The last line installers print when all checks pass.</summary>
    public const string ReadyLine = "READY";

    /// <summary>The canonical order of verify check ids.</summary>
    public static readonly IReadOnlyList<string> Ids =
    [
        "services", "hub_answers", "owner_claimed", "tailnet", "firewall", "clock", "disk",
        "runtime_installed", "runtime_signed_in", "desktop", "selftest", "version", "team",
    ];

    /// <summary>The checks that describe the owner's machine itself rather than Founderizer's own installation.</summary>
    public static readonly IReadOnlyList<string> AboutHisMachine =
    [
        "services", "tailnet", "firewall", "clock", "disk", "runtime_installed", "runtime_signed_in",
    ];

    public IReadOnlyList<VerifyCheck> Checks { get; }
    public double? ReadAt { get; }

    public VerifyChecklist(IEnumerable<VerifyCheck> checks, double? readAt = null)
    {
        Checks = Ordered(checks);
        ReadAt = readAt;
    }

    /// <summary>What a closer look found counts only in the launch that ran it (<paramref name="lookedNow"/>).</summary>
    public static VerifyChecklist? Found(VerifyChecklist? checklist, bool lookedNow) => lookedNow ? checklist : null;

    public bool IsReady => Checks.Count > 0 && !Checks.Any(c => c.Failed);
    public IReadOnlyList<VerifyCheck> Failing => Checks.Where(c => c.Failed).ToList();
    public bool OnlyNeedsSignIn => Failing.Count > 0 && Failing.All(c => c.Check == SignInCheck);
    public IReadOnlyList<VerifyCheck> Warning => Checks.Where(c => c.Warned).ToList();

    public IReadOnlyList<VerifyCheck> Said =>
        Checks.Where(c => !c.Passed)
            .Concat(Checks.Where(c => c.Passed && AboutHisMachine.Contains(c.Check)))
            .ToList();

    public int OurOwnPassed => Checks.Count(c => c.Passed && !AboutHisMachine.Contains(c.Check));

    public string Line => Checks.Count == 0
        ? "Not checked"
        : IsReady ? ReadyLine : "NOT READY: " + string.Join(", ", Failing.Select(c => c.Check));

    public string Summary
    {
        get
        {
            if (Checks.Count == 0) return "This server has not been checked yet.";
            if (OnlyNeedsSignIn)
                return "This server is in your fleet. It is not signed in to your provider yet, which is your own next step: no installer can do it for you.";
            var failing = Failing;
            if (failing.Count > 0)
            {
                var names = string.Join(", ", failing.Select(c => c.Title));
                return failing.Count == 1
                    ? $"{names} failed. Its fix is below."
                    : $"{failing.Count} checks failed: {names}.";
            }
            var warnings = Warning;
            if (warnings.Count > 0)
            {
                return warnings.Count == 1
                    ? "Ready, with 1 warning."
                    : $"Ready, with {warnings.Count} warnings.";
            }
            return "Ready. Every check of this server passed.";
        }
    }

    public static VerifyChecklist Decode(ReadOnlySpan<byte> data, double? readAt = null)
    {
        if (data.Length > 65_536) throw HubException.InvalidResponse("verify", "checklist exceeds 64 KiB");
        VerifyCheck[] answers;
        try
        {
            answers = JsonSerializer.Deserialize(data, ServersJson.Default.VerifyCheckArray)
                ?? throw HubException.InvalidResponse("verify", "checklist decoded as null");
        }
        catch (JsonException e)
        {
            throw HubException.InvalidResponse("verify", e.Message, e);
        }
        if (answers.Length > Limit ||
            answers.Any(a => a is null) ||
            answers.Select(a => a.Check).Distinct(StringComparer.Ordinal).Count() != answers.Length ||
            !answers.All(a => a.IsValid))
            throw HubException.InvalidResponse("verify", "checklist contains invalid or duplicate checks");
        return new VerifyChecklist(answers, readAt);
    }

    public static bool HoldsList(string output)
    {
        if (!output.Contains("\"check\"", StringComparison.Ordinal) &&
            string.Concat(output.Where(c => !char.IsWhiteSpace(c))) != "[]")
            return false;
        var end = output.LastIndexOf(']');
        if (end < 0) return false;
        for (var at = 0; at < end; at++)
        {
            var found = output.IndexOf('[', at);
            if (found < 0 || found >= end) break;
            var next = found + 1;
            while (next < output.Length && char.IsWhiteSpace(output[next])) next++;
            if (next < output.Length && output[next] is '{' or ']') return true;
            at = found;
        }
        return false;
    }

    public static VerifyChecklist? Read(string output, double? readAt = null)
    {
        if (output.Length > 262_144) return null;
        var end = output.LastIndexOf(']');
        if (end < 0) return null;
        var starts = new List<int>();
        for (var at = 0; at < end; at++)
        {
            var found = output.IndexOf('[', at);
            if (found < 0 || found >= end) break;
            var next = found + 1;
            while (next < output.Length && char.IsWhiteSpace(output[next])) next++;
            if (next < output.Length && output[next] is '{' or ']') starts.Add(found);
            at = found;
        }
        for (var i = starts.Count - 1; i >= 0; i--)
        {
            try
            {
                return Decode(Encoding.UTF8.GetBytes(output[starts[i]..(end + 1)]), readAt);
            }
            catch (HubException) { }
        }
        return null;
    }

    public static string Title(string id) => id switch
    {
        "services" => "Services",
        "hub_answers" => "The hub answers",
        "owner_claimed" => "Your own address",
        "tailnet" => "Private network",
        "firewall" => "Firewall",
        "clock" => "Clock",
        "disk" => "Disk space",
        "runtime_installed" => "Provider installed",
        "runtime_signed_in" => "Signed in",
        "desktop" => "This Mac's desktop",
        "selftest" => "Self-test",
        "version" => "Revision",
        "team" => "The team file",
        _ => AgentBook.Capitalized(id.Replace('_', ' ')),
    };

    public bool Equals(VerifyChecklist? other) =>
        other is not null && Nullable.Equals(ReadAt, other.ReadAt) && Checks.SequenceEqual(other.Checks);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        hash.Add(ReadAt);
        foreach (var check in Checks) hash.Add(check);
        return hash.ToHashCode();
    }

    private static List<VerifyCheck> Ordered(IEnumerable<VerifyCheck> checks)
    {
        var place = new Dictionary<string, int>(StringComparer.Ordinal);
        for (var i = 0; i < Ids.Count; i++) place[Ids[i]] = i;
        return checks.Select((check, offset) => (check, order: place.TryGetValue(check.Check, out var idx) ? idx : Ids.Count + offset))
            .OrderBy(item => item.order)
            .Select(item => item.check)
            .ToList();
    }
}

/// <summary>A server's CPU, memory and disk usage (the Mac's <c>ServerLoad</c>): decoded leniently from
/// <see cref="ServerEntry.Load"/> so a bad figure drops only that figure and never fails the server list.</summary>
public sealed record ServerLoad(
    double? CpuPercent,
    double? MemoryUsed,
    double? MemoryTotal,
    double? DiskUsed,
    double? DiskTotal,
    double? At)
{
    /// <summary>A rounded percentage at or above this share is highlighted as high usage.</summary>
    public const double High = 90;

    /// <summary>Processor utilization capped at 100.</summary>
    public double? Cpu => CpuPercent is { } cpu ? Math.Min(cpu, 100) : null;

    public double? Memory => Share(MemoryUsed, MemoryTotal);
    public double? Disk => Share(DiskUsed, DiskTotal);

    /// <summary>True as soon as the displayed whole percentage reaches <see cref="High"/> ("90%" is high at 89.5+).</summary>
    public static bool IsHigh(double share) => Math.Round(share, MidpointRounding.AwayFromZero) >= High;

    /// <summary>Read in the last ten minutes by the server's clock.</summary>
    public bool IsCurrent(double time) => At is { } at && time - at >= -5 && time - at < 600;

    /// <summary>Reads a lenient <see cref="ServerLoad"/> from <paramref name="value"/>: null when absent or JSON null;
    /// an all-null <see cref="ServerLoad"/> when present with an unreadable shape.</summary>
    public static ServerLoad? Read(JsonElement? value)
    {
        if (value is not { } given || given.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined) return null;
        if (given.ValueKind != JsonValueKind.Object) return new ServerLoad(null, null, null, null, null, null);
        return new ServerLoad(
            JsonRead.NonNegativeDouble(given, "cpu_percent"),
            JsonRead.NonNegativeDouble(given, "memory_used"),
            JsonRead.NonNegativeDouble(given, "memory_total"),
            JsonRead.NonNegativeDouble(given, "disk_used"),
            JsonRead.NonNegativeDouble(given, "disk_total"),
            JsonRead.NonNegativeDouble(given, "at"));
    }

    private static double? Share(double? used, double? total) =>
        used is { } u && total is { } t && t > 0 ? Math.Min(u / t * 100, 100) : null;
}

/// <summary>Concise wording for CPU, memory and disk figures (the Mac's <c>LoadWords</c>).</summary>
public static class LoadWords
{
    /// <summary>Whole percent ("14%", "100%"), rounded away from zero as Swift's <c>Double.rounded()</c>.</summary>
    public static string Percent(double share) => $"{(long)Math.Round(share, MidpointRounding.AwayFromZero)}%";

    /// <summary>Used and total storage in the unit of the total with one decimal ("11.9 of 74.8 GB used").</summary>
    public static string Used(double used, double total, CultureInfo? culture = null)
    {
        var format = culture ?? CultureInfo.CurrentCulture;
        string[] units = ["KB", "MB", "GB", "TB", "PB"];
        var size = Math.Max(total, 0) / 1024.0;
        var unit = 0;
        while (size >= 1024.0 && unit < units.Length - 1)
        {
            size /= 1024.0;
            unit++;
        }
        var scale = Math.Pow(1024.0, unit + 1);
        string Words(double value) => (value / scale).ToString("N1", format);
        var clamped = Math.Min(Math.Max(used, 0), total);
        return $"{Words(clamped)} of {Words(total)} {units[unit]} used";
    }

    /// <summary>Memory of one agent's sessions ("640 MB", "2.3 GB"), keeping at most three digits before the unit.</summary>
    public static string Memory(double bytes, CultureInfo? culture = null)
    {
        var format = culture ?? CultureInfo.CurrentCulture;
        var megabytes = Math.Max(bytes, 0) / 1024.0 / 1024.0;
        var rounded = Math.Round(megabytes, MidpointRounding.AwayFromZero);
        if (rounded < 1000) return $"{(long)rounded} MB";
        return $"{(megabytes / 1024.0).ToString("N1", format)} GB";
    }
}

/// <summary>SSH user and port recorded for one server in <see cref="ServerAccess"/>.</summary>
public sealed record ServerSsh(string? User = null, int? Port = null);

/// <summary>How the fleet reaches one server from <see cref="ServerEntry.Access"/> (the Mac's <c>ServerAccess</c>).</summary>
public sealed record ServerAccess(ServerSsh? Ssh, bool IsRead)
{
    /// <summary>Reads <see cref="ServerAccess"/> leniently: null when the field is absent or null;
    /// <c>IsRead == true</c> with <c>Ssh == null</c> when <c>{"ssh": null}</c>; <c>IsRead == false</c> for an unknown
    /// shape.</summary>
    public static ServerAccess? Read(JsonElement? value)
    {
        if (value is not { } given || given.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined) return null;
        if (given.ValueKind != JsonValueKind.Object || !given.TryGetProperty("ssh", out var ssh))
            return new ServerAccess(null, IsRead: false);
        if (ssh.ValueKind == JsonValueKind.Null) return new ServerAccess(null, IsRead: true);
        if (ssh.ValueKind != JsonValueKind.Object) return new ServerAccess(null, IsRead: false);
        string? user = null;
        int? port = null;
        if (ssh.TryGetProperty("user", out var userProp) && userProp.ValueKind != JsonValueKind.Null)
        {
            if (userProp.ValueKind != JsonValueKind.String) return new ServerAccess(null, IsRead: false);
            user = userProp.GetString();
        }
        if (ssh.TryGetProperty("port", out var portProp) && portProp.ValueKind != JsonValueKind.Null)
        {
            if (portProp.ValueKind != JsonValueKind.Number || !portProp.TryGetInt32(out var p))
                return new ServerAccess(null, IsRead: false);
            port = p;
        }
        return new ServerAccess(new ServerSsh(user, port), IsRead: true);
    }
}

/// <summary>The hub's own reading of its own server's hardening (the Mac's <c>HubHardening</c>).</summary>
public sealed record HubHardening(
    bool? SshKeysOnly,
    bool? NpmRule,
    double? At,
    double? ClaimedAt,
    bool? MemoryGuard = null,
    bool? RestartGuard = null)
{
    public bool IsCurrent(double time) => At is { } at && time - at >= -5 && time - at < 600;

    public static HubHardening? Read(JsonElement? value)
    {
        if (value is not { } given || given.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined) return null;
        if (given.ValueKind != JsonValueKind.Object) return new HubHardening(null, null, null, null, null, null);
        return new HubHardening(
            JsonRead.Bool(given, "ssh_keys_only"),
            JsonRead.Bool(given, "npm_rule"),
            JsonRead.FiniteDouble(given, "at"),
            JsonRead.FiniteDouble(given, "claimed_at"),
            JsonRead.Bool(given, "memory_guard"),
            JsonRead.Bool(given, "restart_guard"));
    }
}

/// <summary>Typed view of <see cref="MachineStatus.Os"/> (the Mac's <c>MachineStatus.System</c>).</summary>
public sealed record MachineOs(string? Name = null, string? Kernel = null)
{
    public static MachineOs Read(JsonElement value) =>
        value.ValueKind != JsonValueKind.Object
            ? new MachineOs()
            : new MachineOs(JsonRead.String(value, "name"), JsonRead.String(value, "kernel"));
}

/// <summary>Vault status reported inside <see cref="MachineSecurity"/>.</summary>
public sealed record MachineVaultSecurity(
    string? Mode = null,
    bool? Isolated = null,
    bool? Callers = null,
    bool? Creates = null)
{
    public static MachineVaultSecurity? Read(JsonElement? value) =>
        value is not { ValueKind: JsonValueKind.Object } obj
            ? null
            : new MachineVaultSecurity(
                JsonRead.String(obj, "mode"),
                JsonRead.Bool(obj, "isolated"),
                JsonRead.Bool(obj, "callers"),
                JsonRead.Bool(obj, "creates"));
}

/// <summary>Mac desktop status reported inside <see cref="MachineSecurity"/>.</summary>
public sealed record MachineDesktopSecurity(
    bool? Locked = null,
    bool? Chrome = null,
    bool? Extension = null,
    bool? Browser = null,
    bool? ChatGpt = null,
    bool? ChatGptApp = null)
{
    public static MachineDesktopSecurity? Read(JsonElement? value) =>
        value is not { ValueKind: JsonValueKind.Object } obj
            ? null
            : new MachineDesktopSecurity(
                JsonRead.Bool(obj, "locked"),
                JsonRead.Bool(obj, "chrome"),
                JsonRead.Bool(obj, "extension"),
                JsonRead.Bool(obj, "browser"),
                JsonRead.Bool(obj, "chatgpt"),
                JsonRead.Bool(obj, "chatgpt_app"));
}

/// <summary>Typed view of <see cref="MachineStatus.Security"/> (the Mac's <c>MachineStatus.Security</c>).</summary>
public sealed record MachineSecurity(
    bool? UnattendedUpgrades = null,
    long? PendingSecurity = null,
    bool? RebootRequired = null,
    string? Firewall = null,
    bool? Tailscale = null,
    MachineVaultSecurity? Vault = null,
    MachineDesktopSecurity? Desktop = null)
{
    public static MachineSecurity Read(JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.Object) return new MachineSecurity();
        return new MachineSecurity(
            JsonRead.Bool(value, "unattended_upgrades"),
            JsonRead.Int64(value, "pending_security"),
            JsonRead.Bool(value, "reboot_required"),
            JsonRead.String(value, "firewall"),
            JsonRead.Bool(value, "tailscale"),
            MachineVaultSecurity.Read(JsonRead.Property(value, "vault")),
            MachineDesktopSecurity.Read(JsonRead.Property(value, "desktop")));
    }
}

/// <summary>SSH access entry inside <see cref="MachineAccess"/>.</summary>
public sealed record MachineSshAccess(string User, int Port, bool? Available = null);

/// <summary>Screen sharing entry inside <see cref="MachineAccess"/>.</summary>
public sealed record MachineScreenSharingAccess(bool? Available = null);

/// <summary>Typed view of <see cref="MachineStatus.Access"/>.</summary>
public sealed record MachineAccess(MachineSshAccess? Ssh = null, MachineScreenSharingAccess? ScreenSharing = null)
{
    public static MachineAccess? Read(JsonElement? value)
    {
        if (value is not { ValueKind: JsonValueKind.Object } obj) return null;
        MachineSshAccess? ssh = null;
        if (JsonRead.Property(obj, "ssh") is { ValueKind: JsonValueKind.Object } sshObj &&
            JsonRead.String(sshObj, "user") is { } user &&
            JsonRead.Int32(sshObj, "port") is { } port)
            ssh = new MachineSshAccess(user, port, JsonRead.Bool(sshObj, "available"));
        MachineScreenSharingAccess? screen = null;
        if (JsonRead.Property(obj, "screen_sharing") is { ValueKind: JsonValueKind.Object } screenObj)
            screen = new MachineScreenSharingAccess(JsonRead.Bool(screenObj, "available"));
        return new MachineAccess(ssh, screen);
    }
}

/// <summary>Typed view of <see cref="MachineStatus.Needs"/>.</summary>
public sealed record MachineNeeds(bool Browser, bool ChatGpt)
{
    public static MachineNeeds? Read(JsonElement? value) =>
        value is { ValueKind: JsonValueKind.Object } obj &&
        JsonRead.Bool(obj, "browser") is { } browser &&
        JsonRead.Bool(obj, "chatgpt") is { } chatGpt
            ? new MachineNeeds(browser, chatGpt)
            : null;
}

/// <summary>CPU and memory used by one agent's own sessions (the Mac's <c>AgentUse</c>).</summary>
public sealed record AgentUse(double? CpuPercent, double? Memory)
{
    public double? Cpu => CpuPercent is { } cpu ? Math.Min(cpu, 100) : null;

    public static AgentUse? Read(JsonElement? value)
    {
        if (value is not { } given || given.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined) return null;
        if (given.ValueKind != JsonValueKind.Object) return new AgentUse(null, null);
        return new AgentUse(
            JsonRead.NonNegativeDouble(given, "cpu_percent"),
            JsonRead.NonNegativeDouble(given, "memory"));
    }
}

/// <summary>One item of a server's Security row.</summary>
public sealed record SecurityPart(string Name, bool? On, string Words);

/// <summary>One step in a server job's progress checklist.</summary>
public sealed record ServerStep(string Id, string Title);

/// <summary>The mark at the end of a server's card (the Mac's <c>ServerRules.Mark</c>): null for a connected server.</summary>
public enum ServerMark
{
    Update,
    Working,
    Attention,
    Unknown,
}

/// <summary>Layout mode of a server card row.</summary>
public enum ServerCardMode
{
    Wide,
    Compact,
}

/// <summary>Fixed measurements of a server card line, in points (the Mac's <c>ServerCardLayout.Parts</c>).</summary>
public sealed record ServerCardParts(
    double Percent,
    double Label,
    double Figures,
    double AccountLeast,
    double Tile = 34.0,
    double Glyph = 16.0,
    double Logo = 14.0,
    double Mark = 22.0,
    double Gap = 12.0,
    double Small = 6.0,
    double LogoGap = 8.0,
    double Meter = 44.0,
    double MeterGap = 8.0,
    double RoleLeast = 96.0)
{
    public double BeforeRole => Tile + Gap + Glyph + Small;
    public double RoleToAccount => Gap + Logo + LogoGap;
    public double End => Gap + Mark;
    public double WideCell => Meter + MeterGap + Percent;

    public double Cells(int windows, double cell) =>
        windows == 0 ? 0 : Gap + windows * cell + (windows - 1) * Gap;

    public double CompactCell(bool meters) =>
        Label + Small + (meters ? Meter + MeterGap : 0) + Percent;
}

/// <summary>Column widths and mode for server cards (the Mac's <c>ServerCardLayout</c>).</summary>
public sealed record ServerCardLayout(ServerCardMode Mode, double? Role, double? Account, bool Meters)
{
    /// <summary>Candidate layouts from widest to narrowest: wide full, wide shrunk (when wider than minimums), compact
    /// with meters, and compact without meters.</summary>
    public static IReadOnlyList<ServerCardLayout> Candidates(double role, double account, ServerCardParts parts)
    {
        var least = Math.Max(parts.Figures, parts.AccountLeast);
        var list = new List<ServerCardLayout>
        {
            new(ServerCardMode.Wide, role, Math.Max(account, least), Meters: true),
        };
        if (role > parts.RoleLeast || account > least)
            list.Add(new ServerCardLayout(ServerCardMode.Wide, Math.Min(role, parts.RoleLeast), least, Meters: true));
        list.Add(new ServerCardLayout(ServerCardMode.Compact, null, null, Meters: true));
        list.Add(new ServerCardLayout(ServerCardMode.Compact, null, null, Meters: false));
        return list;
    }
}

/// <summary>Helpers, names, words and card states for the Servers family (the Mac's <c>Servers</c>).</summary>
public static class ServerRules
{
    public const string Feature = "servers";
    public const string PrepareFeature = "server_prepare";
    public const string NamesFeature = "server_names";
    public const string MacSetupFeature = "mac_setup";
    public const string AiChoiceFeature = "server_ai_choice";

    public static readonly IReadOnlyList<string> Kinds = ["linux", "mac"];

    public const string LastReading = "Last reading";
    public const string Connected = "Connected";
    public const string UpdateAvailable = "Update available";
    public const string Stalled = "Stalled";
    public const double UpdatesStalled = 3 * 86_400;

    private static readonly IReadOnlyDictionary<string, string> EmptyNames = new Dictionary<string, string>(StringComparer.Ordinal);

    public static readonly IReadOnlyList<ServerStep> InstallSteps =
    [
        new("user", "User"),
        new("runtime", "AI provider"),
        new("checkout", "Checkout"),
        new("service", "Service"),
        new("sign_in", "Sign-in"),
    ];

    public static readonly IReadOnlyList<ServerStep> PrepareSteps =
    [
        new("runtime", "AI provider"),
        new("sign_in", "Sign-in"),
    ];

    public static readonly IReadOnlyList<ServerStep> RemoveSteps =
    [
        new("service", "Its service"),
        new("files", "Its files"),
        new("user", "Its account"),
    ];

    public static readonly IReadOnlyList<ServerStep> AccountInstallSteps =
    [
        new("user", "User"),
        new("checkout", "Checkout"),
        new("runtime", "AI provider"),
        new("service", "Service"),
    ];

    public static bool AsksName(IReadOnlyList<string>? features) => features?.Contains(NamesFeature) != true;
    public static bool SetsUpMacs(IReadOnlyList<string>? features) => features?.Contains(MacSetupFeature) == true;
    public static bool ChoosesAi(IReadOnlyList<string>? features) => features?.Contains(AiChoiceFeature) == true;

    /// <summary>Human-readable provider name for a runtime id (<c>claude</c>, <c>codex</c>, <c>grok</c>).</summary>
    public static string ProviderName(string runtime) => runtime switch
    {
        "claude" => "Claude Code",
        "codex" => "Codex",
        "grok" => "Grok Build",
        _ => AgentBook.Capitalized(runtime),
    };

    /// <summary>Normalizes the hub's AI label into the app's words.</summary>
    public static string ProviderLabel(string label) =>
        label == "Model server" ? ModelProvider.Own.Label() : label;

    /// <summary>A free name for the next server: <c>server-2</c>, <c>server-3</c>, …</summary>
    public static string SuggestedName(IReadOnlyCollection<string> taken)
    {
        var names = new HashSet<string>(taken, StringComparer.Ordinal);
        for (var i = 2; i <= names.Count + 2; i++)
        {
            var candidate = $"server-{i}";
            if (!names.Contains(candidate)) return candidate;
        }
        return "server-new";
    }

    /// <summary>Maps servers that returned under a new Tailscale name by their unchanged private address: old name to
    /// new name, only when unambiguous (one gone name and one new name sharing a non-empty address).</summary>
    public static IReadOnlyDictionary<string, string> Renames(
        IReadOnlyDictionary<string, string> before,
        IReadOnlyDictionary<string, string> after)
    {
        var now = new Dictionary<string, List<string>>(StringComparer.Ordinal);
        foreach (var (name, address) in after)
        {
            if (string.IsNullOrEmpty(address)) continue;
            if (!now.TryGetValue(address, out var list)) now[address] = list = [];
            list.Add(name);
        }
        var gone = new Dictionary<string, List<string>>(StringComparer.Ordinal);
        foreach (var (name, address) in before)
        {
            if (after.ContainsKey(name) || string.IsNullOrEmpty(address)) continue;
            if (!gone.TryGetValue(address, out var list)) gone[address] = list = [];
            list.Add(name);
        }
        var moves = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var (address, oldNames) in gone)
        {
            if (oldNames.Count != 1) continue;
            if (!now.TryGetValue(address, out var newNames) || newNames.Count != 1 || before.ContainsKey(newNames[0]))
                continue;
            moves[oldNames[0]] = newNames[0];
        }
        return moves;
    }

    /// <summary>Why <paramref name="name"/> cannot name a new server, or null.</summary>
    public static string? NameProblem(string name, IReadOnlyCollection<string> taken)
    {
        if (!ServerNames.IsServer(name))
            return "Use 2 to 31 characters: a-z, 0-9 and -, starting with a letter.";
        return taken.Contains(name) ? "A server has this name." : null;
    }

    /// <summary>What stops a new agent from being placed on a server, in plain words.</summary>
    public static string Reason(string code) => code switch
    {
        "hub_machine" => "It is the hub's server.",
        "has_agent" => "It takes another agent once Founderizer there is updated.",
        "no_service" => "It did not join with a join line, so it has no server service.",
        "no_reading" => "Its server service sent no reading yet.",
        "offline" => "Its server service sent no reading in the last 10 minutes.",
        "busy" => "It works on an agent now.",
        "fix_holder" => "An agent there has full control of it.",
        "door_caller" => "The agent there manages your servers, so it runs alone.",
        "manager_alone" => "The fleet manager runs there, and it runs alone.",
        _ => "It cannot take an agent now.",
    };

    /// <summary>One server's state text and attention flag for its list row, prioritizing active jobs then
    /// <see cref="MachineConnection.Of"/>.</summary>
    public static (string Words, bool Attention) State(
        ServerEntry server,
        IReadOnlyList<HealthHelper> helpers,
        double time,
        bool fresh,
        AgentBook? names = null)
    {
        if (!fresh) return (LastReading, false);
        var book = names ?? AgentBook.Empty;
        if (server.Job is { Kind: "install", Agent: { } installAgent } installJob)
        {
            var label = book.Label(installAgent);
            switch (installJob.State)
            {
                case "needs_owner": return ("Sign-in needed", true);
                case "queued" or "running": return ($"Installing {label}…", false);
                case "failed" when server.Agents.Contains(installAgent): return ($"Install of {label} failed", true);
            }
        }
        if (server.Job is { Kind: "remove", Agent: { } removeAgent } removeJob)
        {
            var label = book.Label(removeAgent);
            switch (removeJob.State)
            {
                case "queued" or "running": return ($"Removing {label}…", false);
                case "failed": return ($"Removal of {label} failed", true);
            }
        }
        if (server.Job is { Kind: "prepare", Agent: { } prepareAgent } prepareJob)
        {
            var label = book.Label(prepareAgent);
            switch (prepareJob.State)
            {
                case "needs_owner": return ("Sign-in needed", true);
                case "queued" or "running": return ($"Preparing {ProviderName(prepareJob.Runtime ?? "")} for {label}…", false);
            }
        }
        if (!MachineConnection.Of(server, helpers, time, fresh).IsConnected)
            return ("Not answering", true);
        if (server.Reading is { } reading && reading.IsCurrent(time) && reading.Current == false)
            return (UpdateAvailable, false);
        return (Connected, false);
    }

    /// <summary>The mark at the end of a server's card: null when connected, else the mark matching its state.</summary>
    public static ServerMark? Mark((string Words, bool Attention) state)
    {
        if (state.Words == Connected) return null;
        if (state.Attention) return ServerMark.Attention;
        if (state.Words == UpdateAvailable) return ServerMark.Update;
        if (state.Words != LastReading && state.Words.EndsWith("…", StringComparison.Ordinal)) return ServerMark.Working;
        return ServerMark.Unknown;
    }

    /// <summary>Words describing a server job's current state and step.</summary>
    public static string JobWords(ServerJob job, AgentBook? names = null)
    {
        var book = names ?? AgentBook.Empty;
        var agent = job.Agent is not null ? book.Label(job.Agent) : "The agent";
        if (job.Kind == "remove") return RemovalWords(job, agent);
        var prepare = job.Kind == "prepare";
        var provider = job.ProviderLabelText is { } label ? ProviderLabel(label) : ProviderName(job.Runtime ?? "");
        switch (job.State)
        {
            case "queued":
                return prepare
                    ? $"The server starts to prepare {provider} in a few seconds."
                    : $"The server starts the install of {agent} in a few seconds.";
            case "done":
                return job.Detail ?? (prepare ? $"{provider} is ready for {agent}." : $"{agent} runs on its server.");
            case "canceled":
                return prepare
                    ? $"The preparation of {provider} ended: the server left Founderizer."
                    : $"The install of {agent} ended: the server left Founderizer.";
        }
        if (ShownDetail(job) is { Length: > 0 } detail) return detail;
        return job.Step switch
        {
            "user" => $"The OS user of {agent} on the server.",
            "runtime" => prepare ? $"{provider} on the server." : $"The provider of {agent}.",
            "checkout" => $"The checkout of {agent}.",
            "service" => $"The service of {agent}.",
            "sign_in" => $"The sign-in of {(prepare ? provider : agent)}.",
            _ => prepare ? $"The preparation of {provider}." : $"The install of {agent}.",
        };
    }

    /// <summary>Words describing a deleted agent's removal job.</summary>
    public static string RemovalWords(ServerJob job, string agent)
    {
        switch (job.State)
        {
            case "queued": return $"The server starts to remove {agent} in a few seconds.";
            case "done": return job.Detail ?? $"{agent} is removed from its server.";
            case "canceled": return $"The removal of {agent} ended: the server left Founderizer.";
        }
        if (!string.IsNullOrEmpty(job.Detail)) return job.Detail;
        return job.Step switch
        {
            "service" => $"The service of {agent}.",
            "files" => $"The files of {agent}.",
            "user" => $"The OS user of {agent} on the server.",
            _ => $"The removal of {agent}.",
        };
    }

    /// <summary>Localized install line for an account-based agent's four named detail codes, or null for unknown codes.</summary>
    public static string? InstallLine(string code, IReadOnlyDictionary<string, string> names)
    {
        var provider = names.TryGetValue("provider", out var raw) ? ProviderLabel(raw) : "";
        var server = names.TryGetValue("server", out var srv) ? srv : "";
        return code switch
        {
            "install_looking" => $"Looking for {provider}.",
            "install_installing" => $"Installing {provider}.",
            "install_offline" => $"{provider} did not install: {server} could not reach the internet. Try again when it can.",
            "install_failed" => $"{provider} did not install. Try again.",
            _ => null,
        };
    }

    /// <summary>The job's detail formatted via <see cref="InstallLine"/> when its code matches, else the hub's raw detail.</summary>
    public static string? ShownDetail(ServerJob job) =>
        job.CodeName is { } code && InstallLine(code, job.NameMap ?? EmptyNames) is { } words ? words : job.Detail;

    /// <summary>Ordered steps of <paramref name="job"/>; omits the per-agent OS user step on a Mac.</summary>
    public static IReadOnlyList<ServerStep> Steps(ServerJob job, bool onMac = false)
    {
        if (job.Kind == "prepare") return PrepareSteps;
        if (job.HasNoSignIn && job.Kind is "install" or "rename")
        {
            IReadOnlyList<ServerStep> rows;
            if (job.StepList is { } ids)
            {
                var titles = AccountInstallSteps.ToDictionary(s => s.Id, s => s.Title, StringComparer.Ordinal);
                rows = ids.Where(titles.ContainsKey).Select(id => new ServerStep(id, titles[id])).ToList();
            }
            else
            {
                rows = AccountInstallSteps;
            }
            return onMac ? rows.Where(s => s.Id != "user").ToList() : rows;
        }
        var steps = job.Kind == "remove" ? RemoveSteps : InstallSteps;
        return onMac ? steps.Where(s => s.Id != "user").ToList() : steps;
    }

    /// <summary>Summary words for one provider runtime on a server.</summary>
    public static string ProviderWords(ReadingRuntime? runtime)
    {
        if (runtime is null || string.IsNullOrEmpty(runtime.Version)) return "Not installed";
        return runtime.SignedIn switch
        {
            true => $"{runtime.Version} · Signed in",
            false => $"{runtime.Version} · Not signed in",
            null => $"{runtime.Version} · Sign-in not reported",
        };
    }

    /// <summary>Mark state for one provider runtime on a server.</summary>
    public static MarkState ProviderMark(ReadingRuntime? runtime)
    {
        if (runtime is null || string.IsNullOrEmpty(runtime.Version)) return MarkState.Bad;
        return runtime.SignedIn switch
        {
            true => MarkState.Good,
            false => MarkState.Bad,
            null => MarkState.Unknown,
        };
    }

    public static string OnOffWords(bool? value) => value switch
    {
        true => "On",
        false => "Off",
        null => "Not reported",
    };

    public static string OffWords(IReadOnlyList<string> names) => $"{string.Join(", ", names)} off";

    /// <summary>Summarizes the failing parts of a server's Security row ("Firewall off, Security updates stalled").</summary>
    public static string OffWords(IReadOnlyList<SecurityPart> parts)
    {
        var off = parts.Where(p => p.On == false).ToList();
        var plain = off.Where(p => p.Words != Stalled).Select(p => p.Name).ToList();
        var segments = new List<string>();
        if (plain.Count > 0) segments.Add(OffWords(plain));
        foreach (var part in off)
            if (part.Words == Stalled) segments.Add($"{part.Name} stalled");
        return string.Join(", ", segments);
    }

    /// <summary>Security row parts for <paramref name="server"/>: Private network for all servers, plus Firewall and
    /// Security updates on Linux servers only. On a Mac, macOS updates itself and the firewall is the owner's choice, so
    /// neither is reported as a fault.</summary>
    public static IReadOnlyList<SecurityPart> SecurityParts(ServerEntry server, ReadingSecurity security, double time)
    {
        var parts = new List<SecurityPart>
        {
            new("Private network", security.Tailscale, OnOffWords(security.Tailscale)),
        };
        if (!server.IsMac)
        {
            parts.Add(new SecurityPart(
                "Firewall",
                security.Firewall is null ? null : security.Firewall == "active",
                security.Firewall is null ? "Not reported" : AgentBook.Capitalized(security.Firewall)));
            var stalled = security.UnattendedUpgrades == true &&
                          security.UpgradedAt is { } upgraded &&
                          time - upgraded > UpdatesStalled;
            var words = stalled
                ? Stalled
                : security.UnattendedUpgrades == true
                    ? "Automatic"
                    : security.UnattendedUpgrades == false ? "Off" : "Not reported";
            parts.Add(new SecurityPart("Security updates", stalled ? false : security.UnattendedUpgrades, words));
        }
        return parts;
    }

    /// <summary>How old a reading is, in singular/plural words ("1 second ago", "10 seconds ago", "1 minute ago", …).</summary>
    public static string Age(double at, double now)
    {
        var seconds = Math.Max(0, now - at);
        if (seconds < 90)
        {
            var count = (long)seconds;
            return count == 1 ? "1 second ago" : $"{count} seconds ago";
        }
        if (seconds < 5400)
        {
            var count = (long)(seconds / 60);
            return count == 1 ? "1 minute ago" : $"{count} minutes ago";
        }
        if (seconds < 172_800)
        {
            var count = (long)(seconds / 3600);
            return count == 1 ? "1 hour ago" : $"{count} hours ago";
        }
        var days = (long)(seconds / 86_400);
        return days == 1 ? "1 day ago" : $"{days} days ago";
    }

    /// <summary>Why Add agent cannot proceed, or null.</summary>
    public static string? AgentProblem(string name, ServerEntry? server, IReadOnlyCollection<string> existing)
    {
        if (server is null) return "Select a server.";
        if (!server.Available) return server.Why.Count > 0 ? Reason(server.Why[0]) : "It cannot take an agent now.";
        return AgentNameProblem(name, existing);
    }

    /// <summary>Why a candidate agent name cannot be used, or null.</summary>
    public static string? AgentNameProblem(string name, IReadOnlyCollection<string> existing)
    {
        if (!ServerNames.IsServer(name) || name == "owner")
            return "Use a name of 2 to 31 characters: a-z, 0-9 and -, starting with a letter.";
        return existing.Contains(name) ? "An agent with this name exists." : null;
    }

    /// <summary>Servers eligible for Add agent's server step: all open servers for a plan, only Linux servers taking
    /// model accounts for <paramref name="onAccount"/>, and only empty servers for <paramref name="alone"/>.</summary>
    public static IReadOnlyList<ServerEntry> Offered(IEnumerable<ServerEntry> open, bool onAccount, bool alone) =>
        open.Where(s => (!onAccount || s.TakesModelAccounts) && (!alone || s.Agents.Count == 0)).ToList();
}

/// <summary>Typed helper extensions on <see cref="ServerEntry"/> and <see cref="ServerJob"/>.</summary>
public static class ServerExtensions
{
    public static ServerLoad? ReadLoad(this ServerEntry server) => ServerLoad.Read(server.Load);
    public static ServerAccess? ReadAccess(this ServerEntry server) => ServerAccess.Read(server.Access);
    public static HubHardening? ReadHardening(this ServerEntry server) => HubHardening.Read(server.Hardening);
    public static IReadOnlyList<SecurityPart> SecurityParts(this ServerEntry server, ReadingSecurity security, double time) =>
        ServerRules.SecurityParts(server, security, time);
    public static string? ShownDetail(this ServerJob job) => ServerRules.ShownDetail(job);

    /// <summary>The Linux helpers on <paramref name="server"/> that run an older revision and cannot update through the
    /// hub's route (the Mac's <c>ServerEntry.behindHelpers</c>), in the server's order of agents.</summary>
    public static IReadOnlyList<MachineStatus> BehindHelpers(
        this ServerEntry server,
        IEnumerable<MachineStatus> readings,
        bool leads,
        double? updatedAt = null)
    {
        if (server.Kind != "linux") return [];
        var list = readings as IReadOnlyList<MachineStatus> ?? readings.ToList();
        var result = new List<MachineStatus>();
        foreach (var agent in server.Agents)
        {
            var reading = list.FirstOrDefault(r => r.Agent == agent);
            if (reading is null) continue;
            if (reading.IsBehind &&
                !reading.UpdatesThroughHub(leads) &&
                ServerNames.IsServer(reading.Agent) &&
                (updatedAt is null || (reading.ReportedAt ?? 0) > updatedAt.Value))
                result.Add(reading);
        }
        return result;
    }
}

/// <summary>Typed helper extensions on <see cref="MachineStatus"/>.</summary>
public static class MachineStatusExtensions
{
    public static MachineSecurity ReadSecurity(this MachineStatus machine) => MachineSecurity.Read(machine.Security);
    public static MachineOs ReadOs(this MachineStatus machine) => MachineOs.Read(machine.Os);
    public static MachineAccess? ReadAccess(this MachineStatus machine) => MachineAccess.Read(machine.Access);
    public static MachineNeeds? ReadNeeds(this MachineStatus machine) => MachineNeeds.Read(machine.Needs);
    public static AgentUse? ReadUse(this MachineStatus machine) => AgentUse.Read(machine.Use);
    public static bool? BrokerCallers(this MachineStatus machine, double time) =>
        machine.IsCurrent(time) ? machine.ReadSecurity().Vault?.Callers : null;
    public static bool? BrokerCreates(this MachineStatus machine, double time) =>
        machine.IsCurrent(time) ? machine.ReadSecurity().Vault?.Creates : null;
}

/// <summary>The kind of a <see cref="MachineConnection"/>.</summary>
public enum MachineConnectionKind
{
    Connected,
    NotConnected,
    Unknown,
    Waiting,
}

/// <summary>Whether a server is connected according to the hub's own live answer (the Mac's
/// <c>MachineConnection</c>).</summary>
public abstract record MachineConnection
{
    private MachineConnection() { }

    public abstract MachineConnectionKind Kind { get; }

    public bool IsConnected => this is Connected;

    /// <summary>The one-word state displayed on the server's row and page.</summary>
    public string Words => this switch
    {
        Connected => "Connected",
        NotConnected => "Not answering",
        Unknown => "Not known",
        Waiting => "Reading…",
        _ => "Not known",
    };

    /// <summary>The explanatory line under <see cref="Words"/>, using the hub's own detail when available.</summary>
    public string Says(string machine, double now, ScreenContext? context = null) => this switch
    {
        Connected(var lastSeen) => lastSeen is { } seen and > 0
            ? $"Founderizer on {machine} reported {TimeWords.Age(seen, now, context ?? ScreenContext.Local).ToLowerInvariant()}."
            : $"Founderizer on {machine} reports to the hub.",
        NotConnected(var detail) => detail ?? $"The hub has heard nothing from {machine}.",
        Unknown => $"Founderizer cannot reach your hub, so it cannot say whether {machine} is connected.",
        Waiting => $"Founderizer is asking the hub about {machine}.",
        _ => $"Founderizer cannot reach your hub, so it cannot say whether {machine} is connected.",
    };

    /// <summary>Computes the hub's connection answer for one server from helper health and server reading.</summary>
    public static MachineConnection Of(
        ServerEntry server,
        IReadOnlyList<HealthHelper> helpers,
        double time,
        bool fresh,
        IReadOnlyList<HealthWarning>? warnings = null)
    {
        if (!fresh) return new Unknown();
        var mine = new List<HealthHelper>();
        foreach (var agent in server.Agents)
        {
            var helper = helpers.FirstOrDefault(h => h.Agent == agent);
            if (helper is not null) mine.Add(helper);
        }
        if (mine.Count > 0)
        {
            var quiet = mine.Where(h => h.Offline).ToList();
            if (quiet.Count > 0) return new NotConnected(HubSaid(quiet.Select(h => h.Agent).ToList(), warnings));
            double? newest = null;
            foreach (var helper in mine)
                if (helper.LastSeen is { } seen && (newest is null || seen > newest.Value))
                    newest = seen;
            return new Connected(newest);
        }
        if (server.Hub && !server.Joined && server.Reading is null) return new Connected(time);
        if (server.Reading is not { } reading) return new NotConnected(null);
        if (!reading.IsCurrent(time)) return new NotConnected(HubSaid(server.Agents, warnings));
        return new Connected(reading.ReportedAt);
    }

    private static string? HubSaid(IReadOnlyList<string> agents, IReadOnlyList<HealthWarning>? warnings)
    {
        if (warnings is null || warnings.Count == 0 || agents.Count == 0) return null;
        return warnings.FirstOrDefault(w =>
            w.Kind is "helper_offline" or "machine_stale" && w.Agent is not null && agents.Contains(w.Agent))?.Detail;
    }

    public sealed record Connected(double? LastSeen = null) : MachineConnection
    {
        public override MachineConnectionKind Kind => MachineConnectionKind.Connected;
    }

    public sealed record NotConnected(string? Detail = null) : MachineConnection
    {
        public override MachineConnectionKind Kind => MachineConnectionKind.NotConnected;
    }

    public sealed record Unknown : MachineConnection
    {
        public override MachineConnectionKind Kind => MachineConnectionKind.Unknown;
    }

    public sealed record Waiting : MachineConnection
    {
        public override MachineConnectionKind Kind => MachineConnectionKind.Waiting;
    }
}

/// <summary>What one server's page says at a glance and what actions it offers (the Mac's <c>ServerStanding</c>).</summary>
public sealed record ServerStanding(
    string Words,
    string Says,
    string? Fix,
    bool Attention,
    bool Working,
    bool NeedsRestart,
    bool NeedsUpdate,
    IReadOnlyList<VerifyCheck> Failing,
    bool Settled)
{
    public string Symbol => Working
        ? "clock.arrow.circlepath"
        : Attention ? "exclamationmark.triangle.fill" : "checkmark.circle.fill";

    /// <summary>Returns <paramref name="checklist"/> only when the closer look was run in this session.</summary>
    public static VerifyChecklist? Found(VerifyChecklist? checklist, bool lookedNow) =>
        VerifyChecklist.Found(checklist, lookedNow);

    public static string RestartSays(long? pending)
    {
        if (pending is null or <= 0)
            return "Its system installed security updates that take effect after a restart.";
        return pending == 1
            ? "1 security update is installed and waiting for a restart."
            : $"{pending} security updates are installed and waiting for a restart.";
    }

    public static string UpdateSays(IReadOnlyList<string> agents, AgentBook? names = null)
    {
        if (agents.Count == 1)
            return $"Founderizer on it is behind for {(names ?? AgentBook.Empty).Label(agents[0])}.";
        return $"Founderizer on it is behind for {agents.Count} agents.";
    }

    public static ServerStanding Of(
        ServerEntry server,
        MachineConnection connected,
        double now,
        VerifyChecklist? checklist = null,
        bool lookedNow = false,
        bool looking = false,
        string? restarting = null,
        double? restartedAt = null,
        string? failure = null,
        IReadOnlyList<string>? behind = null,
        string? updating = null,
        ScreenContext? context = null)
    {
        var reported = server.Reading?.ReportedAt ?? 0;
        var restart = !server.IsMac &&
                      server.Reading?.Security?.RebootRequired == true &&
                      (restartedAt is null || reported > restartedAt.Value);
        var update = behind is { Count: > 0 };

        ServerStanding Made(
            string words,
            string says,
            string? fix = null,
            bool attention = false,
            bool working = false,
            IReadOnlyList<VerifyCheck>? failing = null,
            bool settled = false) =>
            new(words, says, fix, attention, working, restart, update, failing ?? [], settled);

        if (restarting is not null) return Made("Restarting", restarting, working: true);
        if (updating is not null) return Made("Updating", updating, working: true);
        if (looking) return Made(connected.Words, $"Founderizer is looking closer at {server.Name}…", working: true);
        if (connected is MachineConnection.Waiting)
            return Made(connected.Words, connected.Says(server.Name, now, context), working: true);

        var found = Found(checklist, lookedNow)?.Failing ?? [];
        if (connected.IsConnected)
        {
            if (found.Count == 1)
                return Made(connected.Words, found[0].Says, fix: found[0].Fix, attention: true);
            if (found.Count > 1)
                return Made(connected.Words, $"Founderizer looked closer and found {found.Count} things to put right.",
                    attention: true, failing: found);
            return Made(connected.Words, connected.Says(server.Name, now, context), settled: true);
        }

        var connectedSays = connected.Says(server.Name, now, context);
        var combined = failure is null ? connectedSays : $"{connectedSays} {failure}";
        return Made(connected.Words, combined, attention: true, failing: found);
    }

    public bool Equals(ServerStanding? other) =>
        other is not null &&
        Words == other.Words &&
        Says == other.Says &&
        Fix == other.Fix &&
        Attention == other.Attention &&
        Working == other.Working &&
        NeedsRestart == other.NeedsRestart &&
        NeedsUpdate == other.NeedsUpdate &&
        Settled == other.Settled &&
        Failing.SequenceEqual(other.Failing);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        hash.Add(Words);
        hash.Add(Says);
        hash.Add(Fix);
        hash.Add(Attention);
        hash.Add(Working);
        hash.Add(NeedsRestart);
        hash.Add(NeedsUpdate);
        hash.Add(Settled);
        foreach (var check in Failing) hash.Add(check);
        return hash.ToHashCode();
    }
}

/// <summary>Lenient property readers for <see cref="JsonElement"/> objects.</summary>
internal static class JsonRead
{
    public static JsonElement? Property(JsonElement obj, string name) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(name, out var value) ? value : null;

    public static string? String(JsonElement obj, string name) =>
        Property(obj, name) is { ValueKind: JsonValueKind.String } value ? value.GetString() : null;

    public static bool? Bool(JsonElement obj, string name) =>
        Property(obj, name) is { ValueKind: JsonValueKind.True or JsonValueKind.False } value ? value.GetBoolean() : null;

    public static int? Int32(JsonElement obj, string name) =>
        Property(obj, name) is { ValueKind: JsonValueKind.Number } value && value.TryGetInt32(out var number) ? number : null;

    public static long? Int64(JsonElement obj, string name) =>
        Property(obj, name) is { ValueKind: JsonValueKind.Number } value && value.TryGetInt64(out var number) ? number : null;

    public static double? FiniteDouble(JsonElement obj, string name) =>
        Property(obj, name) is { ValueKind: JsonValueKind.Number } value &&
        value.TryGetDouble(out var number) && double.IsFinite(number)
            ? number
            : null;

    public static double? NonNegativeDouble(JsonElement obj, string name) =>
        FiniteDouble(obj, name) is { } number and >= 0 ? number : null;
}
