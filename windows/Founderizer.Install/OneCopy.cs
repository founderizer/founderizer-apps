using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

namespace Founderizer.Install;

/// <summary>**The app runs as one copy for each store folder** (as the Mac app runs once; the Windows coordinator's piece
/// "one copy" of 29 November 2026): a second start of the app on the same store gives its activation to the copy that runs
/// and ends before it writes anything, so that one store, one outbox and one set of files have one writer. The window's
/// Main asks the Windows App SDK's AppInstance for <see cref="Key"/>, which it scopes by the program's own path (its
/// ComputeAppId hashes the module's file name), so it sees the copies of the same build; and it takes the store's
/// <see cref="Gate"/>, a mutex of this session, which another build of the same store holds too (a new build that the
/// launcher starts while the old one runs). The proofs' sample writes no store, and has a key and a gate of its own.</summary>
public static class OneCopy
{
    /// <summary>The key of the app on <paramref name="storeFolder"/>: one for each folder, by any spelling of it (its
    /// case, a separator at its end, a relative part).</summary>
    public static string Key(string storeFolder) => "founderizer-store-" + Hash(Normal(storeFolder));

    /// <summary>The name of the store's gate: a mutex in this session's own namespace.</summary>
    public static string Gate(string storeFolder) => @"Local\Founderizer.Store." + Hash(Normal(storeFolder));

    /// <summary>The app's own store of this user (%LOCALAPPDATA%\Founderizer\store; the window's AppFolders.Store is this
    /// one), whose gate the launcher reads (<see cref="GateHeld"/>).</summary>
    public static string UserStore =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Founderizer", "store");

    /// <summary>Whether a copy of the app holds the gate of <paramref name="storeFolder"/> in this session: the one copy
    /// keeps its gate open for its whole life, so the gate exists while it runs, also while it ends (its ending mark set):
    /// a copy that went on without the gate can run behind it, whose key another build cannot see. An app from before this
    /// piece holds no gate, and does not count.</summary>
    public static bool GateHeld(string storeFolder)
    {
        try
        {
            if (!Mutex.TryOpenExisting(Gate(storeFolder), out var gate)) return false;
            gate.Dispose();
            return true;
        }
        catch (UnauthorizedAccessException)
        {
            return true;
        }
    }

    /// <summary>The name of the mark that the one copy sets once its window closed (it ends): a start that meets its
    /// gate then waits for its end in place of a front of a window that closes.</summary>
    public static string Ending(string gate) => gate + ".Ending";

    /// <summary>The exit code of a start that gave its start to the copy that runs and ended (the app's Main): no
    /// failure, so the launcher keeps a new build that ended so (<see cref="LaunchPlan.Failed"/>). It is none of the
    /// launcher's own codes (0 to 3) and not <see cref="CrashReports.FaultExit"/>.</summary>
    public const int HandedOver = 75;

    /// <summary>The key and the gate of the proofs' sample, which reads and writes no store.</summary>
    public const string SampleKey = "founderizer-sample";
    public const string SampleGate = @"Local\Founderizer.Sample";

    /// <summary>A folder as one text: its full path, with no separator at its end, in capitals, as Windows compares paths.</summary>
    public static string Normal(string folder) =>
        Path.GetFullPath(folder).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar).ToUpperInvariant();

    private static string Hash(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)))[..32].ToLowerInvariant();
}
