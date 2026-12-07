using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;

namespace Founderizer.Install;

/// <summary>The folder of Founderizer for one user (windows-app-release-design.md, section 5):
/// <code>
/// %LOCALAPPDATA%\Programs\Founderizer\
///   Founderizer.exe            the launcher of the Start menu: it starts the build that "current" names
///   builds\&lt;build&gt;\            each build, whole, never changed after its check
///   current, previous          one build number each, written to a new file and moved over the old one
///   next                       the checked build that starts at the next start, before its first good start
///   failed                     the builds that ended before their first good start: none is taken again
///   updates\&lt;build&gt;-&lt;id&gt;\      one download, the user's only, removed at its end
///   update.log                 what the launcher, the setup and the updater did, one line each
/// </code>
/// The store and the device key are not here: they are in %LOCALAPPDATA%\Founderizer, which the removal keeps.</summary>
public sealed class InstallFolder(string root)
{
    public const string LauncherName = "Founderizer.exe";
    public const string AppName = "Founderizer.App.exe";
    /// <summary>The launcher (or the setup, which runs the launcher's start for its own build) holds it while it chooses
    /// and starts a build, and while it waits for a new build's first good start; the setup holds it while it installs (a
    /// setup that passes a launcher which waits for a new build writes nothing); the app takes it before it replaces the
    /// launcher's file. It is always taken before <see cref="PointersGate"/>, never under it.</summary>
    public const string LauncherGate = @"Local\Founderizer.Launcher";

    /// <summary>The name of the event that a build sets at its first good start, which the launcher waits for.</summary>
    public static string GoodStartSignal(long build) => @"Local\Founderizer.GoodStart." + Number(build);

    /// <summary>The folder of this user's install.</summary>
    public static InstallFolder ForUser() => new(Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Founderizer"));

    /// <summary>The install that holds a build's folder (<c>&lt;root&gt;\builds\&lt;build&gt;</c>), or null for a build
    /// that runs from anywhere else: such a build takes no update.</summary>
    public static InstallFolder? Holding(string buildFolder)
    {
        var folder = Path.TrimEndingDirectorySeparator(Path.GetFullPath(buildFolder));
        if (!long.TryParse(Path.GetFileName(folder), NumberStyles.None, CultureInfo.InvariantCulture, out var build) || build < 1)
            return null;
        var builds = Path.GetDirectoryName(folder);
        if (builds is null || !Path.GetFileName(builds).Equals("builds", StringComparison.OrdinalIgnoreCase)) return null;
        return Path.GetDirectoryName(builds) is { Length: > 0 } root ? new InstallFolder(root) : null;
    }

    public string Root { get; } = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
    public string Builds => Path.Combine(Root, "builds");
    public string Updates => Path.Combine(Root, "updates");
    public string Launcher => Path.Combine(Root, LauncherName);
    public string LogFile => Path.Combine(Root, "update.log");
    public string BuildFolder(long build) => Path.Combine(Builds, Number(build));
    public string AppOf(long build) => Path.Combine(BuildFolder(build), AppName);

    /// <summary>The build that had its first good start last: the launcher starts it.</summary>
    public long? Current => UnderPointersGate(() => ReadNumber("current"));
    /// <summary>The build that was current before it.</summary>
    public long? Previous => UnderPointersGate(() => ReadNumber("previous"));
    /// <summary>A checked build that waits for its first start.</summary>
    public long? Next => UnderPointersGate(() => ReadNumber("next"));

    /// <summary>The builds that ended before their first good start on this PC.</summary>
    public IReadOnlySet<long> Failed => UnderPointersGate(ReadFailed);

    private SortedSet<long> ReadFailed()
    {
        var failed = new SortedSet<long>();
        foreach (var line in ReadText("failed")?.Split('\n') ?? [])
            if (long.TryParse(line.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out var build) && build > 0)
                failed.Add(build);
        return failed;
    }

    /// <summary>**The folder's three pointers as one state**: "current", "previous" and "next". Each move is a pure step
    /// from one state to the next (<see cref="Promoted"/>, <see cref="Waiting"/>, <see cref="Failed"/>), and
    /// <see cref="InstallFolder.Move"/> writes it.</summary>
    public readonly record struct Pointers(long? Current, long? Previous, long? Next)
    {
        /// <summary><paramref name="build"/> had its first good start: it is current, the build that was current before
        /// it is previous, and "next" goes when it named this build (a newer waiting build stays).</summary>
        public Pointers Promoted(long build) => new(
            build,
            Current is { } was && was != build ? was : Previous,
            Next <= build ? null : Next);

        /// <summary>A checked <paramref name="build"/> waits for its first start.</summary>
        public Pointers Waiting(long build) => this with { Next = build };

        /// <summary><paramref name="build"/> ended before its first good start: "next" goes when it named this build.</summary>
        public Pointers Failed(long build) => Next == build ? this with { Next = null } : this;
    }

    /// <summary>The pointers and failed-build set read together in one hold of <see cref="PointersGate"/> (CLI-07).</summary>
    public readonly record struct PointerState(Pointers Pointers, IReadOnlySet<long> Failed);

    /// <summary>The pointers as the files say now, the three in one hold of <see cref="PointersGate"/>.</summary>
    public Pointers Read() => UnderPointersGate(ReadPointers);

    /// <summary>The pointers and failed builds in one hold of <see cref="PointersGate"/> so launch decisions observe one
    /// consistent snapshot without TOCTOU between separate pointer reads.</summary>
    public PointerState ReadState() => UnderPointersGate(() => new PointerState(ReadPointers(), ReadFailed()));

    /// <summary>The pointers, read by a caller that holds <see cref="PointersGate"/>.</summary>
    private Pointers ReadPointers() => new(ReadNumber("current"), ReadNumber("previous"), ReadNumber("next"));

    /// <summary>This build had its first good start: it is current, and the build before it is previous.</summary>
    public void SetCurrent(long build) => Move(p => p.Promoted(build));

    public void SetNext(long build) => Move(p => p.Waiting(build));

    public void ClearNext() => Move(p => p with { Next = null });

    public void MarkFailed(long build) => Move(p => p.Failed(build), () =>
    {
        // "failed" first: a "next" that stays after a crash names a failed build, which no start takes.
        var failed = ReadFailed();
        failed.Add(build);
        WriteText("failed", string.Concat(failed.Select(b => Number(b) + "\n")));
    });

    /// <summary>**The one writer of the pointers**: under <see cref="PointersGate"/>, so that a read and its write are one
    /// step against every other writer (the app at its first good start writes "current" while the launcher holds
    /// <see cref="LauncherGate"/> and waits for it, so the launcher's gate cannot be this one). The gate is held only for
    /// the files' own writes, never across a wait. Each file is written whole (<see cref="WriteBytes"/>), and they change
    /// in one order, "previous", "current", "next": a crash between two leaves a state that every reader takes (a
    /// "previous" that is "current" too, or a "next" that is "current", which no start tries again). Its own reads are
    /// the held ones (<see cref="ReadPointers"/>, <see cref="ReadFailed"/>), so it takes the gate once.</summary>
    private void Move(Func<Pointers, Pointers> step, Action? first = null)
    {
        using var gate = TakePointersGate();
        try
        {
            first?.Invoke();
            var was = ReadPointers();
            var now = step(was);
            if (now.Previous != was.Previous) Point("previous", now.Previous);
            if (now.Current != was.Current) Point("current", now.Current);
            if (now.Next != was.Next) Point("next", now.Next);
        }
        finally
        {
            gate.ReleaseMutex();
        }
    }

    private void Point(string name, long? build)
    {
        if (build is { } b) WriteText(name, Number(b) + "\n");
        else Remove(name);
    }

    /// <summary>The gate of the pointers' files, one fixed name for this user's session as <see cref="LauncherGate"/>: a
    /// name made of the folder's path differed between a process that saw its short (8.3) path and one that saw its long
    /// one, and both wrote at once.</summary>
    public const string PointersGate = @"Local\Founderizer.Pointers";

    /// <summary>**One read of the pointers' files, under <see cref="PointersGate"/>**, as every write is: Windows refuses to
    /// move a new file over one that a reader holds open, also a reader that shares it for a delete (measured on Windows
    /// Server 2025: File.Move with overwrite threw UnauthorizedAccessException, "Access to the path is denied."), so a
    /// write while the launcher read "current" failed. The gate is held only for the files' own reads: a section under it
    /// takes no other gate and waits for nothing else, and <see cref="LauncherGate"/> is always taken before it, never
    /// after it.</summary>
    private static T UnderPointersGate<T>(Func<T> read)
    {
        using var gate = TakePointersGate();
        try
        {
            return read();
        }
        finally
        {
            gate.ReleaseMutex();
        }
    }

    /// <summary>Holds <see cref="PointersGate"/> (one whose holder died is taken as it is: a writer that died in its step left
    /// a state that every reader takes, by the order of <see cref="Move"/>); the caller releases and disposes it.</summary>
    private static Mutex TakePointersGate()
    {
        var gate = new Mutex(false, PointersGate);
        try
        {
            gate.WaitOne();
        }
        catch (AbandonedMutexException)
        {
        }
        return gate;
    }

    /// <summary>**A build's first good start** (the app's Updater, when its window drew and the store read its folder): the
    /// build becomes current, and the launcher that waits for it hears of it (<see cref="GoodStartSignal"/>) also when
    /// "current" could not be written, since that launcher waits for this signal or the build's end, and the build runs on
    /// (its next good start writes "current" again). True when "current" names the build.</summary>
    public bool FirstGoodStart(BuildInfo running, string who)
    {
        var written = false;
        try
        {
            var was = Current;
            if (was != running.Build)
            {
                SetCurrent(running.Build);
                Log(who, $"build {running.Line} had its first good start (its window drew, and the store read its folder): it " +
                         "is current" + (was is { } before ? $", and build {before} is previous" : ""));
            }
            written = true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Log(who, $"build {running.Build} could not write that it is current: {e.Message}");
        }
        try
        {
            if (EventWaitHandle.TryOpenExisting(GoodStartSignal(running.Build), out var signal))
                using (signal) signal.Set();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Log(who, $"build {running.Build} could not tell the launcher of its first good start: {e.Message}");
        }
        return written;
    }

    /// <summary>**The half-written files at the top of the folder go** (a write's ".new" that a crash left, a launcher that a
    /// newer one moved aside, ".old"), under <see cref="PointersGate"/>: a ".new" file there can be the pointer that another
    /// process is about to move into place, whose move would fail if it went first.</summary>
    public void RemoveHalfWritten()
    {
        if (!Directory.Exists(Root)) return;
        using var gate = TakePointersGate();
        try
        {
            foreach (var file in Directory.EnumerateFiles(Root, "*.new").Concat(Directory.EnumerateFiles(Root, "*.old")))
            {
                try
                {
                    File.Delete(file);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                }
            }
        }
        finally
        {
            gate.ReleaseMutex();
        }
    }

    /// <summary>Puts the launcher of <paramref name="build"/> at the top of the folder when it differs from the one there
    /// (section 5, step 7), with the new-file-and-move step. A launcher that runs cannot be replaced, but Windows lets its
    /// file be renamed: it moves aside, and the launcher's next start removes it. True when it changed.</summary>
    public bool PlaceLauncher(long build)
    {
        var source = Path.Combine(BuildFolder(build), LauncherName);
        if (!File.Exists(source) || File.Exists(Launcher) && SameBytes(source, Launcher)) return false;
        var fresh = Launcher + "." + Guid.NewGuid().ToString("N") + ".new";
        try
        {
            File.Copy(source, fresh);
            try
            {
                File.Move(fresh, Launcher, overwrite: true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                File.Move(Launcher, Launcher + "." + Guid.NewGuid().ToString("N") + ".old");
                File.Move(fresh, Launcher);
            }
        }
        finally
        {
            if (File.Exists(fresh)) File.Delete(fresh);
        }
        return true;
    }

    private static bool SameBytes(string one, string other)
    {
        using var a = File.OpenRead(one);
        using var b = File.OpenRead(other);
        if (a.Length != b.Length) return false;
        return System.Security.Cryptography.SHA256.HashData(a).AsSpan().SequenceEqual(System.Security.Cryptography.SHA256.HashData(b));
    }

    /// <summary>One line of the log, with the time and who wrote it. A log that cannot be written stops nothing.</summary>
    public void Log(string who, string line)
    {
        try
        {
            Directory.CreateDirectory(Root);
            var text = DateTimeOffset.UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fffZ", CultureInfo.InvariantCulture) + " " + who +
                       ": " + line.Replace('\n', ' ').Replace('\r', ' ') + "\r\n";
            using var file = new FileStream(LogFile, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
            file.Write(Encoding.UTF8.GetBytes(text));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>Keeps the log's newest half when it grew past a megabyte. Only the launcher's start calls it (in the
    /// launcher, or in the setup for its own build), while it holds <see cref="LauncherGate"/>.</summary>
    public void TrimLog()
    {
        try
        {
            var info = new FileInfo(LogFile);
            if (!info.Exists || info.Length <= 1 << 20) return;
            var bytes = File.ReadAllBytes(LogFile);
            var keep = bytes.AsSpan(bytes.Length - (1 << 19));
            var start = keep.IndexOf((byte)'\n') + 1;
            WriteBytes(LogFile, keep[start..].ToArray());
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    public static string Number(long build) => build.ToString(CultureInfo.InvariantCulture);

    /// <summary>Writes a file of the folder whole: to a new file first, which then moves over the old one, so a reader
    /// finds the old text or the new one, never a part.</summary>
    public static void WriteBytes(string path, byte[] bytes)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var fresh = path + "." + Guid.NewGuid().ToString("N") + ".new";
        try
        {
            using (var stream = new FileStream(fresh, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            File.Move(fresh, path, overwrite: true);
        }
        finally
        {
            if (File.Exists(fresh)) File.Delete(fresh);
        }
    }

    private void WriteText(string name, string text) => WriteBytes(Path.Combine(Root, name), Encoding.ASCII.GetBytes(text));

    private void Remove(string name) => File.Delete(Path.Combine(Root, name));

    /// <summary>A file of the pointers, read by a caller that holds <see cref="PointersGate"/>; null when it is not there,
    /// or when its delete waits for a handle of another program (Windows then refuses every open with
    /// UnauthorizedAccessException): that pointer goes.</summary>
    private string? ReadText(string name)
    {
        try
        {
            using var stream = new FileStream(Path.Combine(Root, name), FileMode.Open, FileAccess.Read,
                                              FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream, Encoding.ASCII);
            return reader.ReadToEnd();
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    private long? ReadNumber(string name) =>
        long.TryParse(ReadText(name)?.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out var build) && build > 0
            ? build : null;
}
