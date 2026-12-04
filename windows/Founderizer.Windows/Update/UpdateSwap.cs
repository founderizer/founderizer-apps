using System;

namespace Founderizer.Windows.Update;

/// <summary>**When a downloaded build takes over** (Updater.CheckSwap), as one closed state on the window's thread: no
/// build waits, a build waits for the owner's away time, the launcher is starting it, or the window closed. The owner's
/// presence beside it is here or away since a time. Only <see cref="Check"/> moves a waiting build to the swap, and a swap
/// whose launcher did not start goes back to waiting, so a later away time tries again (it was a flag that stayed set),
/// up to <see cref="MostLauncherFailures"/> times for one build in one run: then that build stops trying until the app's
/// next start (a launcher that can never start would else try, and write its line, after every away time for good).
/// It calls no WinUI, so the tests run it.</summary>
internal sealed class UpdateSwap
{
    /// <summary>The launcher's failed starts after which a build no longer swaps in this run.</summary>
    public const int MostLauncherFailures = 3;

    internal abstract record Phase
    {
        private Phase() { }

        /// <summary>No build waits.</summary>
        public sealed record Idle : Phase;

        /// <summary>A build waits in its folder as "next"; <paramref name="Noted"/>: its wait for the owner's away time is in
        /// the log; <paramref name="Failures"/>: the launcher's failed starts for it in this run.</summary>
        public sealed record Waiting(long Build, bool Noted, int Failures = 0) : Phase;

        /// <summary>The launcher is starting the build; the window closes next.</summary>
        public sealed record Swapping(long Build, int Failures) : Phase;

        /// <summary>The launcher failed <see cref="MostLauncherFailures"/> times for the build: it stays "next" for the app's
        /// next start, and swaps no more in this run (a newer build has tries of its own).</summary>
        public sealed record Stopped(long Build) : Phase;

        /// <summary>The window closed: nothing more moves.</summary>
        public sealed record Closed : Phase;
    }

    /// <summary>What the window does after a <see cref="Check"/>.</summary>
    internal abstract record Step
    {
        private Step() { }

        /// <summary>Nothing waits (or the window closed, or a swap runs): no timer runs.</summary>
        public sealed record Nothing : Step;

        /// <summary>A build waits and the owner is here: look again every few seconds whether the window went behind.
        /// <paramref name="FirstTime"/>: this build's wait is new to the log.</summary>
        public sealed record WatchAway(long Build, bool FirstTime) : Step;

        /// <summary>The owner is away, but not long enough yet: look again after <paramref name="Left"/>.</summary>
        public sealed record WaitFor(TimeSpan Left) : Step;

        /// <summary>The away time passed, and a write is on its way: the store's next change asks again.</summary>
        public sealed record HoldForWrite(long Build) : Step;

        /// <summary>The swap begins now (the phase is <see cref="Phase.Swapping"/>): start the launcher.</summary>
        public sealed record Swap(long Build, TimeSpan Away) : Step;
    }

    public Phase Now { get; private set; } = new Phase.Idle();

    /// <summary>Since when the owner is away from the window; null while he is here.</summary>
    public DateTimeOffset? AwaySince { get; private set; }

    public bool IsClosed => Now is Phase.Closed;

    /// <summary>The owner is away from <paramref name="at"/> on, unless he was away already (the earlier time stays).</summary>
    public void Away(DateTimeOffset at)
    {
        if (IsClosed) return;
        AwaySince ??= at;
    }

    /// <summary>The owner came back to the window.</summary>
    public void Here()
    {
        if (IsClosed) return;
        AwaySince = null;
    }

    /// <summary>A build is unpacked, checked and "next": it waits (a newer one replaces the one that waited). False while a
    /// swap runs or after the close, where nothing waits any more.</summary>
    public bool BuildReady(long build)
    {
        switch (Now)
        {
            case Phase.Idle:
                Now = new Phase.Waiting(build, Noted: false);
                return true;
            case Phase.Waiting waiting:
                if (waiting.Build != build) Now = new Phase.Waiting(build, Noted: false);
                return true;
            case Phase.Stopped stopped:
                if (stopped.Build == build) return false;
                Now = new Phase.Waiting(build, Noted: false);
                return true;
            default:
                return false;
        }
    }

    /// <summary>The one move to a swap: a build waits, the owner has been away for <paramref name="away"/>, and no write is on
    /// its way (asked only once the away time passed).</summary>
    public Step Check(DateTimeOffset now, TimeSpan away, Func<bool> writeOnItsWay)
    {
        if (Now is not Phase.Waiting waiting) return new Step.Nothing();
        if (AwaySince is not { } since)
        {
            Now = waiting with { Noted = true };
            return new Step.WatchAway(waiting.Build, FirstTime: !waiting.Noted);
        }
        var left = since + away - now;
        if (left > TimeSpan.Zero) return new Step.WaitFor(left);
        if (writeOnItsWay()) return new Step.HoldForWrite(waiting.Build);
        Now = new Phase.Swapping(waiting.Build, waiting.Failures);
        return new Step.Swap(waiting.Build, now - since);
    }

    /// <summary>The launcher did not start: the build waits again, and the owner's away time counts from
    /// <paramref name="now"/>, so the next try comes after another away time and not at the store's next change; after the
    /// <see cref="MostLauncherFailures"/>th failure it stops (<see cref="Phase.Stopped"/>). True while it still waits.</summary>
    public bool SwapFailed(DateTimeOffset now)
    {
        if (Now is not Phase.Swapping swapping) return false;
        var failures = swapping.Failures + 1;
        if (failures >= MostLauncherFailures)
        {
            Now = new Phase.Stopped(swapping.Build);
            return false;
        }
        Now = new Phase.Waiting(swapping.Build, Noted: true, failures);
        AwaySince = now;
        return true;
    }

    /// <summary>The window closed: from any phase.</summary>
    public void Close()
    {
        Now = new Phase.Closed();
        AwaySince = null;
    }
}
