using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using Founderizer.Owner.Reads;
using Founderizer.Setup.Install;
using Founderizer.Setup.RootJobs;

namespace Founderizer.Setup.Servers;

/// <summary>One checklist kept on disk for one server: what <c>verify</c> answered and when, with no credential and
/// nothing the server did not say itself (the Mac's <c>MachineChecks.Kept</c>).</summary>
public sealed record KeptChecklist(List<VerifyCheck> Checks, double ReadAt);

/// <summary>The JSON form of <see cref="ServerChecksStore"/>: source-generated only, with zero reflection.</summary>
[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true,
    NumberHandling = JsonNumberHandling.Strict,
    GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(Dictionary<string, KeptChecklist>))]
internal sealed partial class ServerChecksJson : JsonSerializerContext;

/// <summary>**The last checklist this PC read from each server** (the Mac's <c>MachineChecks</c> in
/// <c>MachineChecksSection.swift</c>; PRODUCT.md 4.1), kept on disk keyed by <c>hub|machine</c> so that a server's page
/// shows its checks again after the app is closed. It holds what <c>verify</c> answered and when — no credential, and
/// nothing the server did not say itself.
///
/// One JSON file, written atomically (a new file beside it, flushed to disk, then moved over the old one via
/// <see cref="RecordFiles.Write"/>). An entry that does not match the frozen checklist shape, or a file that exceeds
/// <see cref="LargestFile"/> or does not parse, is read as empty and replaced on the next write. **A file that the PC
/// cannot read now** (a fault of the disk or of its rights, a scan that holds it, or a non-regular file) is not "no
/// checklist": nothing is written over it until it reads again, and <c>log</c> gets one line per streak of faults
/// (its type and code, never a path). Safe from any thread of this process.</summary>
public sealed class ServerChecksStore
{
    /// <summary>The file's name in the setup folder (<c>%LOCALAPPDATA%\Founderizer\setup</c>).</summary>
    public const string FileName = "server-checks.json";

    /// <summary>The largest file that is read: a server's checklist holds at most 32 checks. A larger file is treated
    /// as damaged and replaced on the next write.</summary>
    public const int LargestFile = 4 * 1024 * 1024;

    /// <summary>A read or write refused transiently by the disk is retried this many times in all,
    /// <see cref="RetryWait"/> apart, before it counts as a fault.</summary>
    public const int Tries = 5;

    public static readonly TimeSpan RetryWait = TimeSpan.FromMilliseconds(200);

    private static readonly ConcurrentDictionary<string, object> Gates = new(StringComparer.OrdinalIgnoreCase);

    private readonly string file;
    private readonly object gate;
    private readonly Action<string>? log;
    private readonly Func<double> now;
    private readonly Func<string, byte[]> readFile;
    private bool told;

    /// <summary>Creates a persisted checklist store in <paramref name="appFolder"/>. <paramref name="log"/> receives one
    /// line for each streak of disk faults; <paramref name="now"/> supplies the Unix timestamp when a checklist has no
    /// <see cref="VerifyChecklist.ReadAt"/>.</summary>
    public ServerChecksStore(string appFolder, Action<string>? log = null, Func<double>? now = null)
        : this(appFolder, log, now, File.ReadAllBytes)
    {
    }

    internal ServerChecksStore(string appFolder, Action<string>? log, Func<double>? now, Func<string, byte[]> readFile)
    {
        ArgumentException.ThrowIfNullOrEmpty(appFolder);
        file = System.IO.Path.Combine(System.IO.Path.GetFullPath(appFolder), FileName);
        gate = Gates.GetOrAdd(file, _ => new object());
        this.log = log;
        this.now = now ?? (() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0);
        this.readFile = readFile;
    }

    /// <summary>The full path of the cache file on disk.</summary>
    public string Path => file;

    /// <summary>The cache key for one server of one hub (<c>hub|machine</c>, matching the Mac's
    /// <c>MachineChecks.name</c>).</summary>
    public static string Key(string machine, Uri hub)
    {
        ArgumentNullException.ThrowIfNull(hub);
        return $"{hub.AbsoluteUri}|{machine}";
    }

    /// <summary>Reads the last saved checklist for <paramref name="machine"/> on <paramref name="hub"/>, or null when
    /// none is kept, the entry does not match the frozen shape, or the file cannot be read.</summary>
    public VerifyChecklist? Read(string machine, Uri hub)
    {
        ArgumentNullException.ThrowIfNull(hub);
        if (!IsName(machine)) return null;
        lock (gate)
            return ReadAll() is { } all ? Valid(all.GetValueOrDefault(Key(machine, hub))) : null;
    }

    /// <summary>Saves <paramref name="checklist"/> for <paramref name="machine"/> on <paramref name="hub"/>. An invalid
    /// server name or checklist shape saves nothing. If the file cannot be read now, nothing is written over it.</summary>
    public void Save(VerifyChecklist checklist, string machine, Uri hub)
    {
        ArgumentNullException.ThrowIfNull(checklist);
        ArgumentNullException.ThrowIfNull(hub);
        if (!IsName(machine) || !IsValidChecks(checklist.Checks)) return;
        var readAt = checklist.ReadAt is { } recorded && double.IsFinite(recorded) ? recorded : now();
        if (!double.IsFinite(readAt)) return;
        lock (gate)
        {
            if (ReadAll() is not { } all) return;
            all[Key(machine, hub)] = new KeptChecklist(checklist.Checks.ToList(), readAt);
            Write(all);
        }
    }

    /// <summary>Moves a server's cached checklist on Tailscale rename (owner feature <c>server_names</c>; the Mac's
    /// <c>MachineChecks.move</c>): its checks go from <paramref name="oldName"/> to <paramref name="newName"/> on
    /// <paramref name="hub"/>, unless checks are already kept under <paramref name="newName"/> (in which case neither
    /// entry is modified).</summary>
    public void Move(string oldName, string newName, Uri hub)
    {
        ArgumentNullException.ThrowIfNull(hub);
        if (!IsName(oldName) || !IsName(newName) || string.Equals(oldName, newName, StringComparison.Ordinal)) return;
        lock (gate)
        {
            if (ReadAll() is not { } all) return;
            var oldKey = Key(oldName, hub);
            var newKey = Key(newName, hub);
            if (!all.TryGetValue(oldKey, out var kept) || Valid(kept) is null) return;
            if (Valid(all.GetValueOrDefault(newKey)) is not null) return;
            all.Remove(oldKey);
            all[newKey] = kept;
            Write(all);
        }
    }

    /// <summary>Removes the cached checklist for one server on one hub, if present.</summary>
    public void Clear(string machine, Uri hub)
    {
        ArgumentNullException.ThrowIfNull(hub);
        if (!IsName(machine)) return;
        lock (gate)
        {
            if (ReadAll() is not { } all) return;
            if (!all.Remove(Key(machine, hub))) return;
            Write(all);
        }
    }

    /// <summary>Removes all cached checklists for <paramref name="hub"/> (for example on Start again).</summary>
    public void Clear(Uri hub)
    {
        ArgumentNullException.ThrowIfNull(hub);
        lock (gate)
        {
            if (ReadAll() is not { } all) return;
            var prefix = Key("", hub);
            var gone = all.Keys.Where(k => k.StartsWith(prefix, StringComparison.Ordinal)).ToList();
            if (gone.Count == 0) return;
            foreach (var key in gone) all.Remove(key);
            Write(all);
        }
    }

    /// <summary>Removes all cached checklists across every hub.</summary>
    public void Clear()
    {
        lock (gate)
        {
            if (ReadAll() is not { } all) return;
            if (all.Count == 0) return;
            all.Clear();
            Write(all);
        }
    }

    private static bool IsName(string? machine) =>
        !string.IsNullOrEmpty(machine) && (ServerNames.IsServer(machine) || ServerNames.IsMachine(machine));

    private static bool IsValidChecks(IReadOnlyList<VerifyCheck>? checks) =>
        checks is not null && checks.Count <= VerifyChecklist.Limit &&
        checks.All(c => c is { Check: not null, State: not null, Says: not null } && c.IsValid) &&
        checks.Select(c => c.Check).Distinct(StringComparer.Ordinal).Count() == checks.Count;

    private static VerifyChecklist? Valid(KeptChecklist? kept)
    {
        if (kept is null || !double.IsFinite(kept.ReadAt) || !IsValidChecks(kept.Checks)) return null;
        return new VerifyChecklist(kept.Checks, kept.ReadAt);
    }

    /// <summary>Reads every entry under the per-file lock. Returns an empty dictionary when no file exists, the file
    /// exceeds <see cref="LargestFile"/>, or its JSON is corrupt; returns null when the file cannot be read now so
    /// callers never overwrite an unreadable file.</summary>
    private Dictionary<string, KeptChecklist>? ReadAll()
    {
        byte[] bytes;
        try
        {
            var info = new FileInfo(file);
            // Check symlinks, directories, reparse points, and devices BEFORE info.Exists:
            // FileInfo.Exists returns false for both directories and dangling symlinks.
            if (info.LinkTarget is not null) return Fault("no regular file");
            var attrs = info.Attributes;
            if (attrs != (FileAttributes)(-1) &&
                (attrs & (FileAttributes.ReparsePoint | FileAttributes.Directory | FileAttributes.Device)) != 0)
                return Fault("no regular file");
            if (!info.Exists) return Good(new Dictionary<string, KeptChecklist>(StringComparer.Ordinal));
            if (info.Length > LargestFile) return Good(new Dictionary<string, KeptChecklist>(StringComparer.Ordinal));
            bytes = Retried(() => readFile(file));
            if (bytes.Length > LargestFile) return Good(new Dictionary<string, KeptChecklist>(StringComparer.Ordinal));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            return Fault($"{e.GetType().Name} 0x{e.HResult:X8}");
        }
        var all = new Dictionary<string, KeptChecklist>(StringComparer.Ordinal);
        try
        {
            if (JsonSerializer.Deserialize(bytes, ServerChecksJson.Default.DictionaryStringKeptChecklist) is { } read)
                foreach (var (name, kept) in read)
                    if (kept is not null) all[name] = kept;
        }
        catch (JsonException)
        {
            all.Clear();
        }
        return Good(all);
    }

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

    private Dictionary<string, KeptChecklist> Good(Dictionary<string, KeptChecklist> all)
    {
        told = false;
        return all;
    }

    private Dictionary<string, KeptChecklist>? Fault(string why)
    {
        Tell($"the server checklists do not read now ({why}): nothing in them changes");
        return null;
    }

    private void Tell(string line)
    {
        if (told) return;
        told = true;
        try { log?.Invoke(line); }
        catch (Exception e) when (e is not OutOfMemoryException) { }
    }

    private void Write(Dictionary<string, KeptChecklist> all)
    {
        try
        {
            var bytes = JsonSerializer.SerializeToUtf8Bytes(all, ServerChecksJson.Default.DictionaryStringKeptChecklist);
            Retried(() => { RecordFiles.Write(file, bytes); return true; });
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Tell($"the server checklists were not written ({e.GetType().Name} 0x{e.HResult:X8}): the file stays as it was");
        }
    }
}
