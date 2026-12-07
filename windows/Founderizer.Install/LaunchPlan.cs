using System.IO;

namespace Founderizer.Install;

/// <summary>**The launcher's choice of a build at a start, and the setup's** (Founderizer.Launcher's Start and Setup; the
/// app runs as one copy for each store folder, <see cref="OneCopy"/>). The launcher's own project has no tests, so its
/// rules are here.</summary>
public static class LaunchPlan
{
    /// <summary>The waiting build that this start tries, or null: "next" when it differs from "current", did not fail,
    /// and has its program, and only while no app of this install runs (<paramref name="appRuns"/>). While one runs, the
    /// start goes to "current", which hands it to the copy that runs, and "next" waits for the update's own restart: a
    /// new build would meet the running copy's gate, hand the start over and end before its first good start.</summary>
    public static long? TriesNext(InstallFolder folder, bool appRuns)
    {
        if (appRuns) return null;
        var state = folder.ReadState();
        return state.Pointers.Next is { } next && next != state.Pointers.Current && !state.Failed.Contains(next) &&
               File.Exists(folder.AppOf(next))
            ? next
            : null;
    }

    /// <summary>**The build that a start goes to when it passes a launcher that waits for a new build's first good start**
    /// (the launcher's gate is held, and the holder waits): the build that the holder waits for, "next" when it differs from
    /// "current", did not fail and has its program; else "current". Never the older "current" while "next" waits: a slow
    /// first start (37 to 69 seconds measured) would meet that older build holding the store's gate, give its start to it
    /// and end, and the owner would stay on the older build. The passed start of "next" either gives its start to the copy
    /// that the holder started, or is the copy that has the first good start, which writes "current" itself.</summary>
    public static long? PassesTo(InstallFolder folder) => PassesTo(folder, folder.ReadState());

    private static long? PassesTo(InstallFolder folder, InstallFolder.PointerState state) =>
        state.Pointers.Next is { } next && next != state.Pointers.Current && !state.Failed.Contains(next) &&
        File.Exists(folder.AppOf(next))
            ? next
            : state.Pointers.Current;

    private static long? Installed(InstallFolder folder, long? named) =>
        named is { } b && File.Exists(folder.AppOf(b)) ? b : null;

    /// <summary>The installed build whose launcher belongs at the top of the folder after Setup places a build: never a
    /// build that is in <c>failed</c> when another working build stands as <c>current</c> (CLI-07, Z3 INV-19A).</summary>
    public static long? InstalledLauncher(InstallFolder folder)
    {
        var state = folder.ReadState();
        var target = PassesTo(folder, state);
        if (target is { } b && state.Failed.Contains(b)) return null;
        return Installed(folder, target);
    }

    /// <summary>A setup that keeps the installed builds (<see cref="SetupKeeps"/>), and the build whose launcher it puts at
    /// the top of the folder, or none.</summary>
    public readonly record struct SetupKeep(long? Launcher);

    /// <summary>**What a setup keeps**, or null when the setup installs its own checked build (the launcher's Setup, only
    /// while it holds the launcher's gate: a setup that passes a launcher which waits for a new build's first good start
    /// writes nothing at all). A build with its program counts as installed when "current" names it, and also when "next"
    /// names it and it did not fail: so a setup installs only a build that is newer than both, and it never removes a
    /// build folder that "next" names (the launcher starts that build, and a build that had its first good start but
    /// could not write "current" runs from it), never makes an older build "next" in the place of a newer waiting one,
    /// and does not install again a waiting build that failed here. On a keep, the launcher at the top of the folder is
    /// the one of the build that a start goes to (<see cref="PassesTo"/>), when it has its program: the waiting "next"
    /// when it did not fail, else "current". So a second setup of the waiting build does not put the older current
    /// build's launcher back (on a tester PC, that launcher had no rule to pass a launcher that waits), and no setup puts
    /// a failed build's launcher there.</summary>
    public static SetupKeep? SetupKeeps(InstallFolder folder, long build)
    {
        var state = folder.ReadState();
        var current = Installed(folder, state.Pointers.Current);
        var keeps = current >= build ||
                    Installed(folder, state.Pointers.Next) is { } next && next >= build &&
                    (next == build || !state.Failed.Contains(next));
        if (!keeps) return null;
        var target = PassesTo(folder, state);
        return new SetupKeep(target is { } b && !state.Failed.Contains(b) ? Installed(folder, b) : null);
    }

    /// <summary>Whether a new build failed: it ended before its first good start (<paramref name="goodStart"/> false),
    /// and not because it handed its start to the copy of the app that runs (exit code <see cref="OneCopy.HandedOver"/>).
    /// A failed build is never taken again.</summary>
    public static bool Failed(bool goodStart, int exitCode) => !goodStart && exitCode != OneCopy.HandedOver;
}
