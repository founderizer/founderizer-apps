using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using Founderizer.Owner.Reads;
using Founderizer.Setup.Agents;
using Founderizer.Setup.Install;
using Founderizer.Setup.Network;
using Founderizer.Setup.RootJobs;

namespace Founderizer.Setup.Cloud;

/// <summary>**The words of the list in which the owner chooses a server he has at a provider, or a new one** (the Mac's
/// <c>CloudChoice.swift</c>; the owner's yes of 5 November 2026 to the list of existing servers and to the step that asks
/// before a server is made). From what the provider says of each server alone: the check of a chosen server says the rest,
/// as for any other VPS.</summary>
public sealed partial record CloudExisting
{
    /// <summary>**Why this server cannot take an install of <paramref name="job"/>**, in a few words, or null when it can
    /// as far as its provider says. <paramref name="fleet"/> holds the names of the fleet's own servers, in lower case.
    ///
    /// **A server that Founderizer made, and that the hub's list does not have by its name**, says where it stands to this
    /// fleet only as far as <paramref name="known"/> proves it (the owner's yes of 14 November 2026 to "Not in this fleet"):
    /// "In your fleet" when a device of this PC's network carrying its name (by Tailscale name or host name) has an address
    /// of the fleet; "Not in this fleet" only for a server for agents when an online device carries its name, no carrier has
    /// an address of the fleet, and no fleet server carries its name with a Tailscale number suffix ("worker-3-1"); otherwise
    /// "Used by Founderizer", words that tell nobody that a server is free to delete.</summary>
    public string? Unfit(InstallJob job, IReadOnlySet<string> fleet, FleetKnown? known = null)
    {
        var lower = Name.ToLowerInvariant();
        if (fleet.Any(f => string.Equals(f, lower, StringComparison.OrdinalIgnoreCase))) return "In your fleet";
        var hubUse = CloudServers.Use(CloudServerUse.Hub);
        var agentUse = CloudServers.Use(CloudServerUse.Agent);
        if (MadeFor == hubUse || MadeFor == agentUse)
        {
            // A provider that takes a server with no name gives nothing to find a device by.
            if (known is null || lower.Length == 0) return "Used by Founderizer";
            var carriers = known.Devices
                .Where(d => string.Equals(d.Name, lower, StringComparison.OrdinalIgnoreCase) ||
                            string.Equals(d.Host, lower, StringComparison.OrdinalIgnoreCase))
                .ToList();
            if (carriers.Any(d => known.Addresses.Contains(d.Address))) return "In your fleet";
            var second = fleet.Any(f =>
                f.Length > lower.Length + 1 &&
                f.StartsWith(lower + "-", StringComparison.OrdinalIgnoreCase) &&
                f[(lower.Length + 1)..].All(c => c is >= '0' and <= '9'));
            // An offline device of the name can be what a deleted server left on the network: it proves nothing.
            if (MadeFor != agentUse || second || !carriers.Any(d => d.Online)) return "Used by Founderizer";
            return "Not in this fleet";
        }
        if (!Running) return "Off";
        if (string.IsNullOrEmpty(Ipv4)) return "No IPv4 address";
        var need = job == InstallJob.Hub ? ServerCheck.HubMemoryMegabytes : ServerCheck.AgentMemoryMegabytes;
        if (MemoryMb is { } memory && memory < need) return $"{Size(memory)}: too small";
        if (System is { } system && Version is { } version && !Takes(job, system, version))
        {
            var display = InstallPlan.Systems(InstallJob.Hub).Concat(InstallPlan.Systems(InstallJob.Join))
                .FirstOrDefault(s => s.Id == system)?.Name ?? SystemName(system);
            return job == InstallJob.Hub && Takes(InstallJob.Join, system, version)
                ? $"{display} {version}: not yet for a hub"
                : $"{display} {version}: not supported";
        }
        return null;
    }

    /// <summary>**What the fleet can do again with a server of the account that it holds already**, or null when its row
    /// stays as it is (the owner's report of 14 November 2026: a server whose install stopped stood grey, so the one press
    /// left made a second paid server). Only for a server for agents (<see cref="InstallJob.Join"/>), and only from what the
    /// hub and this PC say now:
    /// <list type="bullet">
    /// <item>In the fleet, free, and offered by the hub: an install no client saw end (<paramref name="finished"/>) gets
    /// <see cref="CloudReuse.Install"/> again; one seen to end goes to a waiting agent (<paramref name="placing"/>) as
    /// <see cref="CloudReuse.Place"/>, or null with no waiting agent.</item>
    /// <item>Joined the fleet and its server service never reported (<c>no_reading</c>): <see cref="CloudReuse.Install"/> again.</item>
    /// <item>This PC made it for this hub (<paramref name="made"/>), the hub lists no server of its name or at its address,
    /// and it is online on this PC's network: <see cref="CloudReuse.Install"/> at that address. The provider's label alone is
    /// never enough: it names no fleet.</item>
    /// </list>
    /// <paramref name="servers"/> is the hub's own list read now (null gives null). <paramref name="finished"/> and
    /// <paramref name="made"/> hold names in lower case.</summary>
    public CloudReuse? Reuse(InstallJob job, IReadOnlyList<ServerEntry>? servers, IReadOnlyList<PcNetwork.Device> devices,
                             IReadOnlySet<string> finished, IReadOnlySet<string> made, bool placing)
    {
        if (job != InstallJob.Join || !Running || servers is null) return null;
        var lower = Name.ToLowerInvariant();
        if (servers.FirstOrDefault(s => string.Equals(s.Name, lower, StringComparison.OrdinalIgnoreCase)) is { } entry)
        {
            if (entry.Hub || entry.Agents.Count > 0 || entry.Why.Contains("busy", StringComparer.Ordinal)) return null;
            var address = string.IsNullOrEmpty(entry.Address)
                ? devices.FirstOrDefault(d => string.Equals(d.Name, lower, StringComparison.OrdinalIgnoreCase))?.Address
                : entry.Address;
            if (AgentSetupFlow.IsFree(entry))
            {
                if (!finished.Contains(lower)) return string.IsNullOrEmpty(address) ? null : new CloudReuse.Install(address);
                return placing ? new CloudReuse.Place(entry.Name) : null;
            }
            if (!entry.Joined || !entry.Why.Contains("no_reading", StringComparer.Ordinal) || string.IsNullOrEmpty(address)) return null;
            return new CloudReuse.Install(address);
        }
        // The fleet's own VPS is never a server for agents, whatever name it has.
        if (!made.Contains(lower) || MadeFor == CloudServers.Use(CloudServerUse.Hub)) return null;
        var device = devices.FirstOrDefault(d => string.Equals(d.Name, lower, StringComparison.OrdinalIgnoreCase) && d.Online);
        if (device is null || servers.Any(s => s.Address == device.Address)) return null;
        return new CloudReuse.Install(device.Address);
    }

    /// <summary>**The hub's install can run again on this server, in a first run's list of the fleet's own VPS**, or null
    /// when its row stays as it is (the owner's report of 14 November 2026): proven by the newest <see cref="BuildRecord"/>
    /// of this PC for a hub at <paramref name="provider"/> with this server's provider id, running at its provider, online
    /// on this PC's network now (at its joined address when the build saw it join, or as the unique online carrier with
    /// <see cref="BuildRecord.OnNetwork"/> and no rival build of the same name when it stopped before), and not in
    /// <paramref name="except"/>.</summary>
    public CloudReuse? HubAgain(CloudProvider provider, IReadOnlyList<BuildRecord> builds, IReadOnlyList<PcNetwork.Device> devices,
                                IReadOnlySet<string>? except = null)
    {
        if (!Running || !CloudServers.IsId(Id)) return null;
        var providerRaw = provider.Raw();
        var hubUse = CloudServers.Use(CloudServerUse.Hub);
        var build = builds
            .Where(b => b.Use == hubUse && b.Provider == providerRaw && b.ServerId == Id)
            .OrderByDescending(b => b.Began)
            .ThenByDescending(b => b.Id.ToString("D"), StringComparer.Ordinal)
            .FirstOrDefault();
        if (build is null) return null;
        var lower = build.Name.ToLowerInvariant();
        if (lower.Length == 0) return null;
        var carriers = devices
            .Where(d => d.Online && (string.Equals(d.Name, lower, StringComparison.OrdinalIgnoreCase) ||
                                     string.Equals(d.Host, lower, StringComparison.OrdinalIgnoreCase)))
            .ToList();
        PcNetwork.Device? device;
        if (build.Hub is { } joined)
        {
            if (!Uri.TryCreate(joined, UriKind.Absolute, out var uri) || string.IsNullOrEmpty(uri.DnsSafeHost)) return null;
            device = carriers.FirstOrDefault(d => d.Address == uri.DnsSafeHost);
        }
        else
        {
            var alone = !builds.Any(b => b.Id != build.Id && string.Equals(b.Name, lower, StringComparison.OrdinalIgnoreCase));
            device = build.OnNetwork && alone && carriers.Count == 1 ? carriers[0] : null;
        }
        if (device is null || except?.Contains(device.Address) == true) return null;
        return new CloudReuse.Install(device.Address);
    }

    /// <summary>Its row's detail: the type at Hetzner, the memory, the system, and the project at DigitalOcean
    /// ("CX23 · 4 GB · Ubuntu 24.04").</summary>
    public string Summary
    {
        get
        {
            var parts = new List<string>();
            if (Type.Length > 0 && !Type.Contains('-')) parts.Add(Type.ToUpperInvariant());
            if (MemoryMb is { } memory) parts.Add(Size(memory));
            if (System is { } system && Version is { } version) parts.Add(SystemName(system) + " " + version);
            if (Project is { } project) parts.Add(project);
            return string.Join(" · ", parts);
        }
    }

    internal static bool Takes(InstallJob job, string system, string version) =>
        InstallPlan.Systems(job).Any(s => s.Id == system && s.Version == version);

    /// <summary>A system's name as the installs say it: the Mac's table names Ubuntu and Debian as their ids written with
    /// a capital, and any other id is written so too.</summary>
    internal static string SystemName(string id) =>
        string.Join(" ", id.Split(' ').Select(w => w.Length == 0 ? w : char.ToUpperInvariant(w[0]) + w[1..].ToLowerInvariant()));

    /// <summary>"4 GB", "1.5 GB", "512 MB".</summary>
    public static string Size(int megabytes)
    {
        if (megabytes < 1024) return megabytes.ToString(CultureInfo.InvariantCulture) + " MB";
        if (megabytes % 1024 == 0) return (megabytes / 1024).ToString(CultureInfo.InvariantCulture) + " GB";
        // One decimal, rounded as printf rounds an exact binary value: half to even.
        var tenths = Math.DivRem((long)megabytes * 10, 1024L, out var rest);
        if (rest * 2 > 1024 || (rest * 2 == 1024 && tenths % 2 == 1)) tenths += 1;
        return (tenths / 10).ToString(CultureInfo.InvariantCulture) + "." + (tenths % 10).ToString(CultureInfo.InvariantCulture) + " GB";
    }
}

/// <summary>**What "Use this server" does with a server that the fleet holds already** (<see cref="CloudExisting.Reuse"/>),
/// and with the hub's server that this PC made in a first run's list (<see cref="CloudExisting.HubAgain"/>, which gives
/// <see cref="Install"/> only).</summary>
public abstract record CloudReuse
{
    private CloudReuse() { }

    /// <summary>The agent that waits for its first server takes this one, by its name in the fleet.</summary>
    public sealed record Place(string Server) : CloudReuse;

    /// <summary>Its install runs again, at this address on the private network.</summary>
    public sealed record Install(string Address) : CloudReuse;
}

/// <summary>**What the hub and this PC's network say of the fleet's servers**, for the words of a server that Founderizer
/// made and that the hub's list does not have by its name (<see cref="CloudExisting.Unfit"/>). There is one only when the
/// two agree: the hub's list, and a live reading of this PC's network (<see cref="PcNetwork.Live"/>) that holds at least
/// one address of the fleet.</summary>
public sealed record FleetKnown
{
    /// <summary>The addresses of the fleet's servers on the private network: the ones of the hub's list, and the address
    /// that this app reaches the hub at.</summary>
    public IReadOnlySet<string> Addresses { get; }
    /// <summary>The devices of this PC's private network.</summary>
    public IReadOnlyList<PcNetwork.Device> Devices { get; }

    private FleetKnown(HashSet<string> addresses, IReadOnlyList<PcNetwork.Device> devices)
    {
        Addresses = addresses;
        Devices = devices;
    }

    /// <summary>Builds a <see cref="FleetKnown"/> when <paramref name="devices"/> is a live reading that holds at least
    /// one address of <paramref name="servers"/> or <paramref name="hub"/>; otherwise null.</summary>
    public static FleetKnown? Of(IReadOnlyList<ServerEntry> servers, string? hub, IReadOnlyList<PcNetwork.Device>? devices)
    {
        if (devices is null) return null;
        var addresses = new HashSet<string>(StringComparer.Ordinal);
        foreach (var server in servers)
            if (!string.IsNullOrEmpty(server.Address)) addresses.Add(server.Address);
        if (!string.IsNullOrEmpty(hub)) addresses.Add(hub);
        if (!devices.Any(d => addresses.Contains(d.Address))) return null;
        return new FleetKnown(addresses, devices.ToList());
    }

    public bool Equals(FleetKnown? other) =>
        other is not null && Addresses.SetEquals(other.Addresses) && Devices.SequenceEqual(other.Devices);

    public override int GetHashCode() => HashCode.Combine(Addresses.Count, Devices.Count);
}

/// <summary>The file form of <see cref="MadeServers"/>.</summary>
internal sealed class MadeServersFile
{
    public Dictionary<string, Dictionary<string, string?>?>? Kept { get; set; }
    public Dictionary<string, Dictionary<string, string?>?>? Swept { get; set; }
}

/// <summary>The file form of <see cref="InstallEnds"/>.</summary>
internal sealed class InstallEndsFile
{
    public Dictionary<string, Dictionary<string, string?>?>? Ended { get; set; }
}

/// <summary>Source-generated JSON context for <see cref="MadeServers"/> and <see cref="InstallEnds"/> (zero reflection).</summary>
[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
                             GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(MadeServersFile))]
[JsonSerializable(typeof(InstallEndsFile))]
internal sealed partial class CloudChoiceJson : JsonSerializerContext;

/// <summary>Shared atomic JSON file helpers for <see cref="MadeServers"/> and <see cref="InstallEnds"/>: symlink and
/// directory checks, bounded size cap, transient-fault retries, and atomic whole-file replacement through
/// <see cref="RecordFiles.Write"/>.</summary>
internal static class ChoiceStoreFiles
{
    public const int LargestFile = 1024 * 1024;
    public const int Tries = 5;
    public static readonly TimeSpan RetryWait = TimeSpan.FromMilliseconds(200);

    /// <summary>Canonical key for a hub's address: scheme, host, and port in lower case with a trailing slash.</summary>
    public static string HubKey(Uri hub) =>
        hub.IsAbsoluteUri ? hub.GetLeftPart(UriPartial.Authority).ToLowerInvariant() + "/" : hub.OriginalString;

    /// <summary>Whether a recorded hub string names the same hub (scheme, host, port) as <paramref name="hub"/>.</summary>
    public static bool SameHub(string? recorded, Uri hub)
    {
        if (string.IsNullOrEmpty(recorded)) return false;
        if (hub.IsAbsoluteUri && Uri.TryCreate(recorded, UriKind.Absolute, out var parsed))
            return Uri.Compare(parsed, hub, UriComponents.SchemeAndServer, UriFormat.SafeUnescaped, StringComparison.OrdinalIgnoreCase) == 0;
        return string.Equals(recorded, hub.OriginalString, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>Reads at most <see cref="LargestFile"/> + 1 bytes from <paramref name="path"/> so an oversized or growing
    /// file cannot exhaust memory before the size check rejects it.</summary>
    public static byte[] ReadBounded(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        using var memory = new MemoryStream();
        var buffer = new byte[8192];
        var remaining = LargestFile + 1;
        while (remaining > 0)
        {
            var read = stream.Read(buffer, 0, Math.Min(buffer.Length, remaining));
            if (read == 0) break;
            memory.Write(buffer, 0, read);
            remaining -= read;
        }
        return memory.ToArray();
    }

    /// <summary>Reads a regular file up to <see cref="LargestFile"/> bytes, returning empty bytes when absent, and null
    /// (with <paramref name="onFault"/>) on a directory, live or dangling symlink, oversized file, truncated empty file, or
    /// I/O fault so callers do not clobber unread or damaged data.</summary>
    public static byte[]? ReadBytes(string path, Func<string, byte[]> readFile, Action<string>? onFault)
    {
        try
        {
            var info = new FileInfo(path);
            var attrs = info.Attributes;
            if (info.LinkTarget is not null ||
                (attrs != (FileAttributes)(-1) &&
                 (attrs & (FileAttributes.ReparsePoint | FileAttributes.Directory | FileAttributes.Device)) != 0))
            {
                onFault?.Invoke("no regular file");
                return null;
            }
            if (!info.Exists) return [];
            if (info.Length > LargestFile)
            {
                onFault?.Invoke("too large");
                return null;
            }
            var bytes = Retried(() => readFile(path));
            if (bytes.Length > LargestFile)
            {
                onFault?.Invoke("too large");
                return null;
            }
            if (bytes.Length == 0)
            {
                onFault?.Invoke("corrupt json");
                return null;
            }
            return bytes;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            onFault?.Invoke($"{e.GetType().Name} 0x{e.HResult:X8}");
            return null;
        }
    }

    public static void WriteBytes(string path, byte[] bytes, Action<string>? onFault)
    {
        try { Retried(() => { RecordFiles.Write(path, bytes); return true; }); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            onFault?.Invoke($"{e.GetType().Name} 0x{e.HResult:X8}");
        }
    }

    private static T Retried<T>(Func<T> step)
    {
        for (var tried = 1; ; tried++)
        {
            try { return step(); }
            catch (Exception e) when (tried < Tries && e is (IOException or UnauthorizedAccessException) and not
                                          (FileNotFoundException or DirectoryNotFoundException or PathTooLongException))
            {
                Thread.Sleep(RetryWait);
            }
        }
    }
}

/// <summary>**The servers that this PC made at a provider, by the hub that they were made for** (the Mac's
/// <c>MadeServers</c>): the one proof that a server of the account which its hub does not list is this fleet's own, whose
/// install never reached its join (<see cref="CloudExisting.Reuse"/>). Persisted per hub in one atomic JSON file with
/// source-generated serialization (no secrets: names and provider ids only).</summary>
public sealed class MadeServers
{
    /// <summary>The file's name in the setup folder (<c>%LOCALAPPDATA%\Founderizer\setup</c>).</summary>
    public const string FileName = "made-servers.json";

    private static readonly object Gate = new();
    private readonly string file;
    private readonly Action<string>? log;
    private readonly Func<string, byte[]> readFile;
    private bool told;

    public MadeServers(string appFolder, Action<string>? log = null) : this(appFolder, log, ChoiceStoreFiles.ReadBounded)
    {
    }

    internal MadeServers(string appFolder, Action<string>? log, Func<string, byte[]> readFile)
    {
        file = System.IO.Path.Combine(System.IO.Path.GetFullPath(appFolder), FileName);
        this.log = log;
        this.readFile = readFile;
    }

    public string Path => file;

    /// <summary>Keeps a server made for <paramref name="hub"/> by its name right before its provider is asked for it.</summary>
    public void Note(string name, Uri hub) => Note(name, null, hub);

    /// <summary>Keeps a server made for <paramref name="hub"/>: by its name right before its provider is asked for it (a
    /// call that fails can leave the server there), and with the provider's id once the provider gave one. A sweep mark of
    /// an earlier server of that name goes, and one of this exact entry stays.</summary>
    public void Note(string name, string? id, Uri hub)
    {
        var lower = name.Trim().ToLowerInvariant();
        if (lower.Length == 0) return;
        var value = id ?? "";
        var hubKey = ChoiceStoreFiles.HubKey(hub);
        lock (Gate)
        {
            if (Read() is not { } data) return;
            if (!data.Kept.TryGetValue(hubKey, out var kept))
            {
                kept = new Dictionary<string, string>(StringComparer.Ordinal);
                data.Kept[hubKey] = kept;
            }
            kept[lower] = value;
            if (data.Swept.TryGetValue(hubKey, out var swept) && swept.TryGetValue(lower, out var marked) &&
                (value.Length == 0 || marked != value))
            {
                swept.Remove(lower);
                if (swept.Count == 0) data.Swept.Remove(hubKey);
            }
            Write(data);
        }
    }

    /// <summary>The servers made for <paramref name="hub"/>: each name in lower case with the provider's id, or an empty
    /// string where the provider gave none.</summary>
    public IReadOnlyDictionary<string, string> Kept(Uri hub)
    {
        var hubKey = ChoiceStoreFiles.HubKey(hub);
        lock (Gate)
        {
            if (Read() is not { } data || !data.Kept.TryGetValue(hubKey, out var kept))
                return new Dictionary<string, string>(StringComparer.Ordinal);
            return new Dictionary<string, string>(kept, StringComparer.Ordinal);
        }
    }

    /// <summary>The servers of <see cref="Kept"/> with no sweep mark beside them (<see cref="Sweep"/>).</summary>
    public IReadOnlyDictionary<string, string> Unswept(Uri hub)
    {
        var hubKey = ChoiceStoreFiles.HubKey(hub);
        lock (Gate)
        {
            var result = new Dictionary<string, string>(StringComparer.Ordinal);
            if (Read() is not { } data || !data.Kept.TryGetValue(hubKey, out var kept)) return result;
            data.Swept.TryGetValue(hubKey, out var swept);
            foreach (var (name, id) in kept)
            {
                if (id.Length > 0 && swept is not null && swept.TryGetValue(name, out var marked) && marked == id)
                    continue;
                result[name] = id;
            }
            return result;
        }
    }

    /// <summary>Marks these entries of <paramref name="hub"/> (name and non-empty id matching what is kept) as swept;
    /// nothing else changes, so <see cref="Kept"/> still holds them.</summary>
    public void Sweep(IReadOnlyDictionary<string, string> made, Uri hub)
    {
        if (made.Count == 0) return;
        var hubKey = ChoiceStoreFiles.HubKey(hub);
        lock (Gate)
        {
            if (Read() is not { } data || !data.Kept.TryGetValue(hubKey, out var kept)) return;
            var changed = false;
            foreach (var (rawName, id) in made)
            {
                var lower = rawName.ToLowerInvariant();
                if (id.Length == 0 || !kept.TryGetValue(lower, out var held) || held != id) continue;
                if (!data.Swept.TryGetValue(hubKey, out var swept))
                {
                    swept = new Dictionary<string, string>(StringComparer.Ordinal);
                    data.Swept[hubKey] = swept;
                }
                if (swept.TryGetValue(lower, out var already) && already == id) continue;
                swept[lower] = id;
                changed = true;
            }
            if (changed) Write(data);
        }
    }

    /// <summary>Forgets the servers made for <paramref name="hub"/>, and their marks ("Start again").</summary>
    public void Forget(Uri hub)
    {
        var hubKey = ChoiceStoreFiles.HubKey(hub);
        lock (Gate)
        {
            if (Read() is not { } data) return;
            var removed = data.Kept.Remove(hubKey) | data.Swept.Remove(hubKey);
            if (removed) Write(data);
        }
    }

    /// <summary>**The provider's ids of the hub's own servers among the builds of this PC**, for Add server's list: a
    /// first run's hub server is never a server for agents to use again (<see cref="CloudExisting.Reuse"/>), also at a
    /// provider whose list has no label for it.</summary>
    public static HashSet<string> HubsOwn(Uri hub, IEnumerable<BuildRecord> builds)
    {
        var hubUse = CloudServers.Use(CloudServerUse.Hub);
        var ids = new HashSet<string>(StringComparer.Ordinal);
        foreach (var build in builds)
            if (build.Use == hubUse && !string.IsNullOrEmpty(build.ServerId) && ChoiceStoreFiles.SameHub(build.Hub, hub))
                ids.Add(build.ServerId);
        return ids;
    }

    /// <summary>This server of the account is one that this PC made for the hub of <paramref name="kept"/>: its name is
    /// kept, and the id kept with it, if any, is its own.</summary>
    public static bool Holds(CloudExisting server, IReadOnlyDictionary<string, string> kept) =>
        kept.TryGetValue(server.Name.ToLowerInvariant(), out var id) && (id.Length == 0 || id == server.Id);

    private (Dictionary<string, Dictionary<string, string>> Kept, Dictionary<string, Dictionary<string, string>> Swept)? Read()
    {
        var bytes = ChoiceStoreFiles.ReadBytes(file, readFile, Fault);
        if (bytes is null) return null;
        var kept = new Dictionary<string, Dictionary<string, string>>(StringComparer.Ordinal);
        var swept = new Dictionary<string, Dictionary<string, string>>(StringComparer.Ordinal);
        if (bytes.Length == 0)
        {
            told = false;
            return (kept, swept);
        }
        try
        {
            var parsed = JsonSerializer.Deserialize(bytes, CloudChoiceJson.Default.MadeServersFile);
            if (parsed is null || !CopyMap(parsed.Kept, kept) || !CopyMap(parsed.Swept, swept))
            {
                Fault("corrupt json");
                return null;
            }
            told = false;
            return (kept, swept);
        }
        catch (JsonException)
        {
            Fault("corrupt json");
            return null;
        }
    }

    private static bool CopyMap(Dictionary<string, Dictionary<string, string?>?>? source,
                                Dictionary<string, Dictionary<string, string>> target)
    {
        if (source is null) return true;
        foreach (var (hub, entries) in source)
        {
            if (entries is null) return false;
            var clean = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (var (name, id) in entries)
            {
                if (id is null) return false;
                if (!string.IsNullOrEmpty(name)) clean[name.ToLowerInvariant()] = id;
            }
            if (clean.Count > 0) target[hub] = clean;
        }
        return true;
    }

    private static Dictionary<string, Dictionary<string, string?>?> ToFileMap(Dictionary<string, Dictionary<string, string>> source)
    {
        var map = new Dictionary<string, Dictionary<string, string?>?>(source.Count, StringComparer.Ordinal);
        foreach (var (hub, entries) in source)
        {
            var inner = new Dictionary<string, string?>(entries.Count, StringComparer.Ordinal);
            foreach (var (name, id) in entries) inner[name] = id;
            map[hub] = inner;
        }
        return map;
    }

    private void Write((Dictionary<string, Dictionary<string, string>> Kept, Dictionary<string, Dictionary<string, string>> Swept) data)
    {
        var payload = new MadeServersFile { Kept = ToFileMap(data.Kept), Swept = ToFileMap(data.Swept) };
        var bytes = JsonSerializer.SerializeToUtf8Bytes(payload, CloudChoiceJson.Default.MadeServersFile);
        ChoiceStoreFiles.WriteBytes(file, bytes, why => Tell($"made servers were not written ({why}): the file stays as it was"));
    }

    private void Fault(string why) => Tell($"made servers do not read now ({why}): nothing in them changes");

    private void Tell(string line)
    {
        if (told) return;
        told = true;
        try { log?.Invoke(line); }
        catch (Exception e) when (e is not OutOfMemoryException) { }
    }
}

/// <summary>**The installs that this PC saw end, by server and hub**, with the address that the install reached (the Mac's
/// <c>InstallEnds</c>): written only where an install from this PC ran to its last step. A server of the hub's list is one
/// whose install ended only while the hub has it at that address (<see cref="CloudExisting.Reuse"/>'s <c>finished</c>): a
/// new server under the name of a removed one has another address. Persisted per hub in one atomic JSON file with
/// source-generated serialization.</summary>
public sealed class InstallEnds
{
    /// <summary>The file's name in the setup folder (<c>%LOCALAPPDATA%\Founderizer\setup</c>).</summary>
    public const string FileName = "install-ends.json";

    private static readonly object Gate = new();
    private readonly string file;
    private readonly Action<string>? log;
    private readonly Func<string, byte[]> readFile;
    private bool told;

    public InstallEnds(string appFolder, Action<string>? log = null) : this(appFolder, log, ChoiceStoreFiles.ReadBounded)
    {
    }

    internal InstallEnds(string appFolder, Action<string>? log, Func<string, byte[]> readFile)
    {
        file = System.IO.Path.Combine(System.IO.Path.GetFullPath(appFolder), FileName);
        this.log = log;
        this.readFile = readFile;
    }

    public string Path => file;

    /// <summary>Records that an install of <paramref name="server"/> for <paramref name="hub"/> ran to its last step at
    /// <paramref name="address"/>.</summary>
    public void Note(string server, string address, Uri hub)
    {
        var lower = server.Trim().ToLowerInvariant();
        if (lower.Length == 0 || string.IsNullOrWhiteSpace(address)) return;
        var hubKey = ChoiceStoreFiles.HubKey(hub);
        lock (Gate)
        {
            if (Read() is not { } all) return;
            if (!all.TryGetValue(hubKey, out var entries))
            {
                entries = new Dictionary<string, string>(StringComparer.Ordinal);
                all[hubKey] = entries;
            }
            entries[lower] = address.Trim();
            Write(all);
        }
    }

    /// <summary>The address that each ended install of <paramref name="hub"/> reached, by server name in lower case.</summary>
    public IReadOnlyDictionary<string, string> Ended(Uri hub)
    {
        var hubKey = ChoiceStoreFiles.HubKey(hub);
        lock (Gate)
        {
            if (Read() is not { } all || !all.TryGetValue(hubKey, out var entries))
                return new Dictionary<string, string>(StringComparer.Ordinal);
            return new Dictionary<string, string>(entries, StringComparer.Ordinal);
        }
    }

    /// <summary>Forgets the ended installs of <paramref name="hub"/> ("Start again").</summary>
    public void Forget(Uri hub)
    {
        var hubKey = ChoiceStoreFiles.HubKey(hub);
        lock (Gate)
        {
            if (Read() is not { } all) return;
            if (all.Remove(hubKey)) Write(all);
        }
    }

    /// <summary>**The servers of the hub's list whose install was seen to end**, by name in lower case: by this PC
    /// (<paramref name="ended"/>), or by another client of the fleet (<paramref name="hubMark"/> when supplied), each only
    /// at the address that the hub has for the server now. A new server under the name of a removed one has another
    /// address.</summary>
    public static HashSet<string> Finished(IEnumerable<ServerEntry> servers, IReadOnlyDictionary<string, string> ended,
                                           Func<ServerEntry, string?>? hubMark = null)
    {
        var found = new HashSet<string>(StringComparer.Ordinal);
        foreach (var server in servers)
        {
            if (string.IsNullOrEmpty(server.Address)) continue;
            var lower = server.Name.ToLowerInvariant();
            if ((ended.TryGetValue(lower, out var at) && at == server.Address) ||
                hubMark?.Invoke(server) == server.Address)
                found.Add(lower);
        }
        return found;
    }

    private Dictionary<string, Dictionary<string, string>>? Read()
    {
        var bytes = ChoiceStoreFiles.ReadBytes(file, readFile, Fault);
        if (bytes is null) return null;
        var all = new Dictionary<string, Dictionary<string, string>>(StringComparer.Ordinal);
        if (bytes.Length == 0)
        {
            told = false;
            return all;
        }
        try
        {
            var parsed = JsonSerializer.Deserialize(bytes, CloudChoiceJson.Default.InstallEndsFile);
            if (parsed is null)
            {
                Fault("corrupt json");
                return null;
            }
            if (parsed.Ended is { } ended)
            {
                foreach (var (hub, entries) in ended)
                {
                    if (entries is null)
                    {
                        Fault("corrupt json");
                        return null;
                    }
                    var clean = new Dictionary<string, string>(StringComparer.Ordinal);
                    foreach (var (name, address) in entries)
                    {
                        if (address is null)
                        {
                            Fault("corrupt json");
                            return null;
                        }
                        if (!string.IsNullOrEmpty(name) && address.Length > 0) clean[name.ToLowerInvariant()] = address;
                    }
                    if (clean.Count > 0) all[hub] = clean;
                }
            }
            told = false;
            return all;
        }
        catch (JsonException)
        {
            Fault("corrupt json");
            return null;
        }
    }

    private void Write(Dictionary<string, Dictionary<string, string>> all)
    {
        var map = new Dictionary<string, Dictionary<string, string?>?>(all.Count, StringComparer.Ordinal);
        foreach (var (hub, entries) in all)
        {
            var inner = new Dictionary<string, string?>(entries.Count, StringComparer.Ordinal);
            foreach (var (name, address) in entries) inner[name] = address;
            map[hub] = inner;
        }
        var payload = new InstallEndsFile { Ended = map };
        var bytes = JsonSerializer.SerializeToUtf8Bytes(payload, CloudChoiceJson.Default.InstallEndsFile);
        ChoiceStoreFiles.WriteBytes(file, bytes, why => Tell($"ended installs were not written ({why}): the file stays as it was"));
    }

    private void Fault(string why) => Tell($"ended installs do not read now ({why}): nothing in them changes");

    private void Tell(string line)
    {
        if (told) return;
        told = true;
        try { log?.Invoke(line); }
        catch (Exception e) when (e is not OutOfMemoryException) { }
    }
}

/// <summary>**The line that the first run's list says over its press for a server of an earlier try** (the Mac's
/// <c>EarlierServerLines</c>; the owner's yes of 18 November 2026, "A: say it at the press"): a server that this PC made
/// for a hub, and whose row cannot be taken, still costs money, so the press says its line first and rents a new server
/// only on a press over that same line.</summary>
public sealed record EarlierServerLines
{
    /// <summary>One line for each listed server that this PC's own record names as a hub's server that it made, in the
    /// list's order: by these the page knows such a line over its press.</summary>
    public IReadOnlyList<string> Lines { get; }
    /// <summary>The line that a press says: of the first such server whose row cannot be taken. Null when each can be.</summary>
    public string? Now { get; }

    public EarlierServerLines(IEnumerable<(string Line, bool Taken)> servers)
    {
        var list = servers.ToList();
        Lines = list.Select(s => s.Line).ToList();
        string? now = null;
        foreach (var (line, taken) in list)
        {
            if (!taken) { now = line; break; }
        }
        Now = now;
    }

    /// <summary>A line over the press is one of these.</summary>
    public bool Has(string? line) => line is not null && Lines.Contains(line, StringComparer.Ordinal);

    /// <summary>**What a press says in place of a new server**, or null when it makes one. <paramref name="shown"/> is
    /// the line over the press at the press. The press makes the server only over the line that it would say: with no line,
    /// with a line that went, and with another line over it, the press says the line.</summary>
    public string? Says(string? shown) => shown == Now ? null : Now;

    /// <summary>A reading of the network takes such a line away when a press would say it no more: that server's row can
    /// be taken now. The line that a press would say stays, through each reading.</summary>
    public bool Stale(string? shown) => Has(shown) && shown != Now;

    public bool Equals(EarlierServerLines? other) =>
        other is not null && Now == other.Now && Lines.SequenceEqual(other.Lines, StringComparer.Ordinal);

    public override int GetHashCode() => HashCode.Combine(Now, Lines.Count);
}

public sealed partial record CloudOffer
{
    /// <summary>"CX23 · 2 vCPU · 4 GB · 40 GB": the type at Hetzner, then what it is made of.</summary>
    public string Size
    {
        get
        {
            var parts = new List<string>();
            if (Provider == CloudProvider.Hetzner) parts.Add(Type.ToUpperInvariant());
            if (Cores is { } cores) parts.Add(cores.ToString(CultureInfo.InvariantCulture) + " vCPU");
            if (MemoryGb is { } memory) parts.Add(CloudExisting.Size(CloudServers.Megabytes(memory)));
            if (DiskGb is { } disk) parts.Add(disk.ToString(CultureInfo.InvariantCulture) + " GB");
            return string.Join(" · ", parts);
        }
    }

    /// <summary>**One row of the list of a provider's types**: "CX23 · 2 cores · 4 GB · Nuremberg", and the price beside it
    /// (<see cref="Amount"/>). Another provider's row has no type.</summary>
    public string Choice
    {
        get
        {
            var parts = new List<string>();
            if (Provider == CloudProvider.Hetzner) parts.Add(Type.ToUpperInvariant());
            if (Cores is { } cores) parts.Add(CoresWords(cores, Dedicated));
            if (MemoryGb is { } memory) parts.Add(CloudExisting.Size(CloudServers.Megabytes(memory)));
            parts.Add(City);
            return string.Join(" · ", parts);
        }
    }

    /// <summary>"€5.49 a month", in this PC's own way of writing an amount.</summary>
    public string Monthly(CultureInfo? culture = null) => Amount(culture) + " a month";

    /// <summary>"€5.49": a month's price alone, with two decimals, in the currency that the provider gave.</summary>
    public string Amount(CultureInfo? culture = null)
    {
        var format = (NumberFormatInfo)(culture ?? CultureInfo.CurrentCulture).NumberFormat.Clone();
        format.CurrencySymbol = Currency switch { "EUR" => "€", "USD" => "$", "GBP" => "£", _ => Currency };
        format.CurrencyDecimalDigits = 2;
        return MonthlyPrice.ToString("C", format);
    }

    /// <summary>The new server's row in the list: "CX23 · 4 GB · Nuremberg · €5.49 a month".</summary>
    public string Row(CultureInfo? culture = null)
    {
        var parts = new List<string>();
        if (Provider == CloudProvider.Hetzner) parts.Add(Type.ToUpperInvariant());
        if (MemoryGb is { } memory) parts.Add(CloudExisting.Size(CloudServers.Megabytes(memory)));
        parts.Add(City);
        parts.Add(Monthly(culture));
        return string.Join(" · ", parts);
    }

    /// <summary>The line under a server on the first run's page "Your fleet": "CX23 · €5.49 a month"; another provider's
    /// gives the server's memory in place of the type.</summary>
    public string Brief(CultureInfo? culture = null)
    {
        var parts = new List<string>();
        if (Provider == CloudProvider.Hetzner) parts.Add(Type.ToUpperInvariant());
        else if (MemoryGb is { } memory) parts.Add(CloudExisting.Size(CloudServers.Megabytes(memory)));
        parts.Add(Monthly(culture));
        return string.Join(" · ", parts);
    }

    /// <summary>The capsule under a server on "Your fleet": "Hetzner · CX23 · €5.49 a month".</summary>
    public string Pick(CultureInfo? culture = null) => Provider.Name() + " · " + Brief(culture);

    /// <summary>The city of its location, without its country.</summary>
    private string City => Place.Split(',')[0];

    /// <summary>"2 cores", or "2 own cores" for a type whose cores no other server shares.</summary>
    internal static string CoresWords(int count, bool dedicated) => (count, dedicated) switch
    {
        (1, false) => "1 core",
        (1, true) => "1 own core",
        (_, false) => count.ToString(CultureInfo.InvariantCulture) + " cores",
        _ => count.ToString(CultureInfo.InvariantCulture) + " own cores",
    };
}
