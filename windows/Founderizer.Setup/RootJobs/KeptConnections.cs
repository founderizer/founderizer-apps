using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using Founderizer.Owner.Reads;
using Founderizer.Setup.Install;

namespace Founderizer.Setup.RootJobs;

/// <summary>One connection of the file: how this PC reached a server at the end of its install or its join. It has no
/// secret: no password, no key and no Tailscale key. The PC logs in with its one key, the app's own (the box's
/// <c>AppSshKey.BoxName</c>), so the file names no key at all.</summary>
public sealed record KeptConnection(string Host, string User, int Port, string? PortGivenFor = null);

/// <summary>The file form of <see cref="KeptConnections"/>: members in small letters with underscores.</summary>
[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
                             GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(Dictionary<string, KeptConnection>))]
internal sealed partial class KeptJson : JsonSerializerContext;

/// <summary>**The connections that this PC keeps from its installs and its joins** (the Mac's <c>InstallTargets</c>,
/// <c>MachineInstallView.swift</c>): where each server is and how this PC reached it over SSH, by the hub's address and the
/// server's name, so that a root job of a later start reaches it the same way. The hub records its own server as the hub's
/// own user (<c>hub.sh</c>: <c>fleet</c>), which is no connection of a root job (<see cref="ServerRecords.Target"/>), so
/// without this file a fleet whose owner has only a PC has no root connection to its hub's server.
///
/// **No secret is in it**: the host, the user, the port and the host for which the owner gave the port
/// (<see cref="InstallTarget.PortGivenFor"/>, the rule of the host key by port, which the SSH layer applies). A password
/// of an install (L4c) is never in an <see cref="InstallTarget"/>, and the Tailscale key is never kept.
///
/// **The hub's own install** is kept under <see cref="HubMark"/> of that hub, because this PC does not know the name of
/// the hub's server when its install ends. The hub's own row of a list takes it (<see cref="Of"/>) only where the row's
/// own address is the install's host, and then also in place of an older connection of that name only where that
/// connection's host is the install's host too (the same server's earlier install: the mark is always the newest one; a
/// broken hub that lists another server at the install's address never moves the install over its connection). A row that gives no address takes it only at the host of the
/// hub's address and only where its name holds no connection, so a fault of the hub that calls another server its own
/// never writes the hub's install over that server's connection.
/// Start again forgets each connection of the hub that it ends (<see cref="Forget"/>, the Mac's <c>StartAgain</c>). A kept
/// connection gives no wrong server: each root job uses it only where this PC's own Tailscale names its host as that
/// server (<see cref="ServerRecords.RootConnectionAsync"/>, <see cref="VaultPins.TrustAsync"/>,
/// <see cref="VaultInstall.HubMachineStop"/>).
///
/// One JSON file, written whole (a new file, then moved over the old one). An entry that is no connection, or a file that
/// does not parse, gives no connection: never a wrong one, and the next write replaces such a file. **A file that the PC
/// cannot read now** (a fault of the disk or of its rights, a scan that holds it, a link) is not "no connection": nothing
/// is written over it until it reads again, and <c>log</c> gets one line for each streak of such faults (its type and code,
/// never a path, which names the Windows user). Safe from any thread of this process.</summary>
public sealed class KeptConnections
{
    /// <summary>The file's name in the first run's folder (<c>%LOCALAPPDATA%\Founderizer\setup</c>).</summary>
    public const string FileName = "kept-connections.json";
    /// <summary>The name under which the hub's own install is kept until a list names the hub's row: no server's name has
    /// an "@".</summary>
    public const string HubMark = "@hub";
    /// <summary>The largest file that is read: an entry is about 150 bytes. A larger one is no record, and is replaced.</summary>
    public const int LargestFile = 1024 * 1024;
    /// <summary>A read or a write that the disk refuses (an anti-virus scan or another program that holds the file for a
    /// moment) is tried this many times in all, <see cref="RetryWait"/> apart, before it counts as a fault.</summary>
    public const int Tries = 5;
    public static readonly TimeSpan RetryWait = TimeSpan.FromMilliseconds(200);

    private static readonly object Gate = new();
    private readonly string file;
    private readonly Action<string>? log;
    private readonly Func<string, byte[]> readFile;
    private bool told;

    /// <summary>The file of the first run's folder. <paramref name="log"/>: where a fault of the file goes, one line for
    /// each streak of faults; null for none.</summary>
    public KeptConnections(string appFolder, Action<string>? log = null) : this(appFolder, log, File.ReadAllBytes)
    {
    }

    /// <summary>The same, with the read of the file's bytes given (a test gives one that fails as a scan that holds the file).</summary>
    internal KeptConnections(string appFolder, Action<string>? log, Func<string, byte[]> readFile)
    {
        file = System.IO.Path.Combine(System.IO.Path.GetFullPath(appFolder), FileName);
        this.log = log;
        this.readFile = readFile;
    }

    public string Path => file;

    /// <summary>**Keeps the connection that an install or a join reached** (the Mac's <c>remember</c>), in place of an
    /// earlier one of that server. <paramref name="machine"/>: the server's name in the fleet, or <see cref="HubMark"/> for
    /// the hub's own install. A target that is not a valid connection keeps nothing. A file that cannot be read now, or a
    /// write that the disk refuses, keeps nothing and stops nothing: the install has ended well.</summary>
    public void Remember(InstallTarget reached, string machine, Uri hub)
    {
        if (!reached.IsValid || !IsName(machine)) return;
        lock (Gate)
        {
            if (Read() is not { } all) return;
            all[Name(machine, hub)] = new KeptConnection(reached.Host, reached.User, reached.Port, reached.PortGivenFor);
            Write(all);
        }
    }

    /// <summary>The connection kept for a server of a hub, or null: none kept, an entry that is no connection, or a file
    /// that does not read. A kept user who is not root becomes root with <c>sudo -n</c> (<see cref="ServerRecords.Target"/>).</summary>
    public InstallTarget? Target(string machine, Uri hub)
    {
        lock (Gate) return Read() is { } all ? Valid(all.GetValueOrDefault(Name(machine, hub))) : null;
    }

    /// <summary>**The connection for one row of a hub's list** (<c>keptOf</c> of <see cref="ServerRecords"/>). For the
    /// hub's own row, the hub's own install (<see cref="HubMark"/>) first, where it binds (<see cref="Binds"/>) and where the
    /// row's name holds no connection of another host (a broken hub that lists another server at the install's address never
    /// moves the install over that server's own connection): it then moves to the row's name. Else the one kept under the
    /// row's name.</summary>
    public InstallTarget? Of(ServerEntry server, Uri hub)
    {
        lock (Gate)
        {
            if (Read() is not { } all) return null;
            var named = Valid(all.GetValueOrDefault(Name(server.Name, hub)));
            if (server.Hub && IsName(server.Name) && Valid(all.GetValueOrDefault(Name(HubMark, hub))) is { } own &&
                Binds(own, server, hub, named is not null) &&
                (named is null || string.Equals(named.Host, own.Host, StringComparison.OrdinalIgnoreCase)))
            {
                all[Name(server.Name, hub)] = all[Name(HubMark, hub)];
                all.Remove(Name(HubMark, hub));
                Write(all);
                return own;
            }
            return named;
        }
    }

    /// <summary>**Start again forgets the connections of the hub that it ends** (the Mac's <c>StartAgain</c>, which forgets
    /// each kept connection of that hub): each one of its address, the hub's own install too, so that a new install at the
    /// same address is the one that the root jobs use. A file that cannot be read now forgets nothing, and says so.</summary>
    public void Forget(Uri hub)
    {
        lock (Gate)
        {
            if (Read() is not { } all) return;
            var prefix = Name("", hub);
            var gone = all.Keys.Where(k => k.StartsWith(prefix, StringComparison.Ordinal)).ToList();
            if (gone.Count == 0) return;
            foreach (var name in gone) all.Remove(name);
            Write(all);
        }
    }

    /// <summary>**A server renamed in Tailscale keeps its connection** (owner feature <c>server_names</c>; the Mac's
    /// <c>FleetStore.followRenames</c> and <c>InstallTargets.move</c>): the hub renames it in the fleet by itself, and its
    /// private address stays. A kept name moves when it is not in the list, its host is the address of one row of the list
    /// now, that row's name has no connection kept, and no other kept name had that host (the Mac's
    /// <c>Servers.renames</c>). The hub's own install is no kept name here: <see cref="Of"/> places it. The caller is the
    /// round that reads the list of servers.</summary>
    public void FollowRenames(Uri hub, IReadOnlyList<ServerEntry> list)
    {
        lock (Gate)
        {
            if (Read() is not { } all) return;
            var prefix = Name("", hub);
            var before = all.Where(e => e.Key.StartsWith(prefix, StringComparison.Ordinal) && e.Key.Length > prefix.Length &&
                                        e.Key[prefix.Length..] != HubMark)
                            .ToDictionary(e => e.Key[prefix.Length..], e => e.Value.Host, StringComparer.Ordinal);
            var after = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (var server in list) after.TryAdd(server.Name, server.Address ?? "");
            var moves = Renames(before, after);
            if (moves.Count == 0) return;
            foreach (var (old, renamed) in moves)
            {
                all[Name(renamed, hub)] = all[Name(old, hub)];
                all.Remove(Name(old, hub));
            }
            Write(all);
        }
    }

    /// <summary>The Mac's <c>Servers.renames</c>: old name to new, for each name that is gone and whose address is one
    /// server's now, whose name is a new one, where no other gone name had that address.</summary>
    internal static Dictionary<string, string> Renames(IReadOnlyDictionary<string, string> before, IReadOnlyDictionary<string, string> after)
    {
        var now = after.Where(e => e.Value.Length > 0).GroupBy(e => e.Value, StringComparer.Ordinal)
                       .ToDictionary(g => g.Key, g => g.Select(e => e.Key).ToList(), StringComparer.Ordinal);
        var gone = before.Where(e => !after.ContainsKey(e.Key) && e.Value.Length > 0).GroupBy(e => e.Value, StringComparer.Ordinal);
        var moves = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var old in gone)
        {
            if (old.Count() != 1 || !now.TryGetValue(old.Key, out var renamed) || renamed.Count != 1 || before.ContainsKey(renamed[0])) continue;
            moves[old.Single().Key] = renamed[0];
        }
        return moves;
    }

    private static string Name(string machine, Uri hub) => $"{hub.AbsoluteUri}|{machine}";

    /// <summary>**Whether the hub's own install binds to a row that the hub calls its own.** A row that gives its address:
    /// only where that address is the install's host (the same server; an older connection of its name is then that
    /// server's earlier install, which the mark replaces). A row with no address: only at the host of the hub's address
    /// (the address that this PC claimed, which the installer makes from the install's own host) and only where the
    /// row's name holds no connection (<paramref name="nameHolds"/>), so the hub's word alone never writes the hub's install
    /// over another server's connection.</summary>
    private static bool Binds(InstallTarget own, ServerEntry server, Uri hub, bool nameHolds) =>
        server.Address is { Length: > 0 } address
            ? string.Equals(own.Host, address, StringComparison.OrdinalIgnoreCase)
            : !nameHolds && string.Equals(own.Host, hub.DnsSafeHost, StringComparison.OrdinalIgnoreCase);

    /// <summary>A name that an entry can be kept under: a server's or a machine's name of the fleet, or the hub's mark.</summary>
    private static bool IsName(string machine) =>
        machine == HubMark || ServerNames.IsServer(machine) || ServerNames.IsMachine(machine);

    /// <summary>The entry as a connection, or null when it is none: a host, a user and a port that SSH can take, and a host
    /// of the owner's port of the same shape.</summary>
    private static InstallTarget? Valid(KeptConnection? kept)
    {
        if (kept is null || kept.Host is null || kept.User is null) return null;
        var target = new InstallTarget(kept.Host, kept.User, kept.Port, BecomeRoot: kept.User != "root") { PortGivenFor = kept.PortGivenFor };
        if (!target.IsValid) return null;
        if (kept.PortGivenFor is { } given && !(new InstallTarget(given, kept.User, kept.Port)).IsValid) return null;
        return target;
    }

    /// <summary>The entries of the file, under the lock: none for a file that is not there, that is larger than
    /// <see cref="LargestFile"/>, or that does not parse (the next write replaces it); **null for a file that cannot be read
    /// now** (a fault of the disk or of its rights, or no regular file), over which nothing is written.</summary>
    private Dictionary<string, KeptConnection>? Read()
    {
        byte[] bytes;
        try
        {
            var info = new FileInfo(file);
            if (!info.Exists) return Good(new(StringComparer.Ordinal));
            if (info.LinkTarget is not null || (info.Attributes & (FileAttributes.ReparsePoint | FileAttributes.Directory | FileAttributes.Device)) != 0)
                return Fault("no regular file");
            if (info.Length > LargestFile) return Good(new(StringComparer.Ordinal));
            bytes = Retried(() => readFile(file));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            return Fault($"{e.GetType().Name} 0x{e.HResult:X8}");
        }
        var all = new Dictionary<string, KeptConnection>(StringComparer.Ordinal);
        try
        {
            if (JsonSerializer.Deserialize(bytes, KeptJson.Default.DictionaryStringKeptConnection) is { } read)
                foreach (var (name, kept) in read)
                    if (kept is not null) all[name] = kept;
        }
        catch (JsonException)
        {
            all.Clear();
        }
        return Good(all);
    }

    /// <summary>A step of the file, tried again <see cref="Tries"/> times in all while the disk refuses it: a file that is
    /// not there is no such refusal, and goes at once.</summary>
    private static T Retried<T>(Func<T> step)
    {
        for (var tried = 1; ; tried++)
        {
            try
            {
                return step();
            }
            catch (Exception e) when (tried < Tries && e is (IOException or UnauthorizedAccessException) and not
                                          (FileNotFoundException or DirectoryNotFoundException or PathTooLongException))
            {
                Thread.Sleep(RetryWait);
            }
        }
    }

    private Dictionary<string, KeptConnection> Good(Dictionary<string, KeptConnection> all)
    {
        told = false;
        return all;
    }

    private Dictionary<string, KeptConnection>? Fault(string why)
    {
        Tell($"the kept connections do not read now ({why}): nothing in them changes");
        return null;
    }

    /// <summary>One line for each streak of faults of the file.</summary>
    private void Tell(string line)
    {
        if (told) return;
        told = true;
        try { log?.Invoke(line); }
        catch (Exception e) when (e is not OutOfMemoryException) { }
    }

    /// <summary>The whole file: a new file first, which then moves over the old one, so a reader finds the old entries or
    /// the new ones, never a part. Under the lock. A write that fails leaves the old file, and says so.</summary>
    private void Write(Dictionary<string, KeptConnection> all)
    {
        try
        {
            var bytes = JsonSerializer.SerializeToUtf8Bytes(all, KeptJson.Default.DictionaryStringKeptConnection);
            Retried(() => { RecordFiles.Write(file, bytes); return true; });
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Tell($"the kept connections were not written ({e.GetType().Name} 0x{e.HResult:X8}): the file stays as it was");
        }
    }
}

/// <summary>The whole write of a small record file of the root jobs (the vault's pins of Mac servers, the kept
/// connections): a new file beside it, then one move over the old one. On macOS and Linux the file is the user's alone.</summary>
internal static class RecordFiles
{
    public static void Write(string path, byte[] bytes)
    {
        var folder = Path.GetDirectoryName(Path.GetFullPath(path))!;
        if (OperatingSystem.IsWindows()) Directory.CreateDirectory(folder);
        else Directory.CreateDirectory(folder, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var temporary = Path.Combine(folder, "." + Path.GetFileName(path) + "." + Guid.NewGuid().ToString("N") + ".new");
        var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write };
        if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
        try
        {
            using (var stream = new FileStream(temporary, options))
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporary, path, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    /// <summary>The bytes of a record file, or null when there is none. **A file that is there and is not a regular file of
    /// at most <paramref name="largest"/> bytes, or that cannot be read, throws** (<see cref="InvalidDataException"/>): for a
    /// record that guards a pin, a damaged file is not "no record".</summary>
    public static byte[]? ReadStrict(string path, int largest)
    {
        FileInfo info;
        try
        {
            info = new FileInfo(path);
            if (!info.Exists) return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new InvalidDataException("the record file cannot be read", e);
        }
        if (info.LinkTarget is not null || info.Length > largest ||
            (info.Attributes & (FileAttributes.ReparsePoint | FileAttributes.Directory | FileAttributes.Device)) != 0)
            throw new InvalidDataException("the record file is not a regular file of its size");
        try
        {
            return File.ReadAllBytes(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new InvalidDataException("the record file cannot be read", e);
        }
    }
}
