using System.IO;

namespace Founderizer.Install;

/// <summary>**The launcher's choice of a build at a start** (Founderizer.Launcher's Start; the app runs as one copy for
/// each store folder, <see cref="OneCopy"/>). The launcher's own project has no tests, so its two rules are here.</summary>
public static class LaunchPlan
{
    /// <summary>The waiting build that this start tries, or null: "next" when it differs from "current", did not fail,
    /// and has its program, and only while no app of this install runs (<paramref name="appRuns"/>). While one runs, the
    /// start goes to "current", which hands it to the copy that runs, and "next" waits for the update's own restart: a
    /// new build would meet the running copy's gate, hand the start over and end before its first good start.</summary>
    public static long? TriesNext(InstallFolder folder, bool appRuns) =>
        !appRuns && folder.Next is { } next && next != folder.Current && !folder.Failed.Contains(next) &&
        File.Exists(folder.AppOf(next))
            ? next
            : null;

    /// <summary>Whether a new build failed: it ended before its first good start (<paramref name="goodStart"/> false),
    /// and not because it handed its start to the copy of the app that runs (exit code <see cref="OneCopy.HandedOver"/>).
    /// A failed build is never taken again.</summary>
    public static bool Failed(bool goodStart, int exitCode) => !goodStart && exitCode != OneCopy.HandedOver;
}
