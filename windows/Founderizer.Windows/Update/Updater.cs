using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Install;
using Founderizer.Windows.Fleet;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace Founderizer.Windows.Update;

/// <summary>The update of an installed build, under the hood: no element on the owner's screen
/// (windows-app-release-design.md, sections 5 and 6, and the Mac's AppUpdatePolicy). At the build's first good start
/// (its window drew, and the store read its folder) it becomes current and tells the launcher. Then it reads the
/// channel at once and every hour, sooner after a read that failed; downloads a newer build that is offered into a
/// folder of its own; unpacks it with the path rules and its build.json; checks each .exe and .dll with the publisher
/// check; and puts it in builds\&lt;build&gt; as "next". When the owner has been away from the window for two minutes
/// and no write is on its way, the app ends and the launcher starts the new build. What it did is in update.log. Its
/// states: the window's life (<see cref="Stage"/>), the swap of a waiting build (<see cref="UpdateSwap"/>, on the window's
/// thread only), and the channel's loop, which owns its client and its own last build and ends at the window's close.</summary>
internal sealed class Updater
{
    /// <summary>The window's life as the updater sees it: before its first frame, after it (the loop runs), closed.</summary>
    private enum Stage
    {
        BeforeFirstFrame,
        Started,
        Closed,
    }

    private const string Who = "app";
    private readonly InstallFolder folder;
    private readonly BuildInfo running;
    private readonly IFleetSource source;
    private readonly Window window;
    private readonly DispatcherQueue ui;
    private readonly bool minimizeAtStart;
    /// <summary>The channel's client: the loop's own once it runs (it disposes it at its end), else the close's.</summary>
    private readonly HttpMessageInvoker http = ReleaseChannel.NewClient();
    /// <summary>Cancelled at the window's close: the loop's waits, reads and downloads end with it.</summary>
    private readonly CancellationTokenSource life = new();
    private readonly UpdateSwap swap = new();
    private DispatcherQueueTimer? swapTimer;
    // While a build waits and the owner does not count as away yet, this looks every 10 s whether the window is
    // minimized or behind another: Windows raises no event for those, and a fleet where nothing changes gives the store
    // no change to ask at. So a waiting build takes over at most about 10 s after the owner's away time ends.
    private DispatcherQueueTimer? awayTick;
    private Stage stage = Stage.BeforeFirstFrame;
    /// <summary>The last build that the loop took (the loop's own: one async flow, never the window's thread's).</summary>
    private long? taken;
    private readonly global::Windows.Foundation.TypedEventHandler<object, WindowActivatedEventArgs> activated;
    private readonly EventHandler<FleetChange> changed;
    private readonly global::Windows.Foundation.TypedEventHandler<object, WindowEventArgs> closedHandler;

    /// <summary>The install and the build of this process, or null when it does not run from an install (the VM's
    /// output folder, a developer's build): such a build takes no update.</summary>
    public static (InstallFolder Folder, BuildInfo Build)? ThisInstall()
    {
        var here = Path.TrimEndingDirectorySeparator(AppContext.BaseDirectory);
        if (InstallFolder.Holding(here) is not { } folder || BuildInfo.Read(here) is not { } build) return null;
        if (Path.GetFileName(here) != InstallFolder.Number(build.Build)) return null;
        if (!string.Equals(Environment.ProcessPath, Path.Combine(here, InstallFolder.AppName), StringComparison.OrdinalIgnoreCase))
            return null;
        return (folder, build);
    }

    /// <param name="afterUpdate">The launcher started this build after the build before it ended for this update
    /// (<c>--after-update</c>, and <c>--after-update=minimized</c> when its window was minimized): the owner is
    /// away.</param>
    public Updater(InstallFolder folder, BuildInfo running, IFleetSource source, Window window, string? afterUpdate)
    {
        this.folder = folder;
        this.running = running;
        this.source = source;
        this.window = window;
        ui = window.DispatcherQueue;
        minimizeAtStart = afterUpdate == "--after-update=minimized";
        if (afterUpdate is not null) swap.Away(DateTimeOffset.UtcNow);
        activated = (_, e) =>
        {
            if (stage == Stage.Closed) return;
            if (e.WindowActivationState == WindowActivationState.Deactivated) swap.Away(DateTimeOffset.UtcNow);
            else swap.Here();
            Readings.Note($"update: the window is {e.WindowActivationState}; away since {swap.AwaySince?.ToString("HH:mm:ss", CultureInfo.InvariantCulture) ?? "-"}");
            CheckSwap();
        };
        changed = (_, _) => ui.Enqueue(CheckSwap);
        // A window that closed is asked nothing more (its AppWindow throws), also by a change that comes after.
        closedHandler = (_, _) => Close();
        window.Activated += activated;
        source.Changed += changed;
        window.Closed += closedHandler;
        CompositionTarget.Rendering += FirstFrame;
    }

    /// <summary>**The window closed**: the swap ends, its timers stop, each handler of the updater leaves its event, and the
    /// loop's reads, downloads and waits are cancelled; the client goes with the loop's end, or here when no loop ran.</summary>
    private void Close()
    {
        if (stage == Stage.Closed) return;
        var started = stage == Stage.Started;
        stage = Stage.Closed;
        swap.Close();
        swapTimer?.Stop();
        awayTick?.Stop();
        CompositionTarget.Rendering -= FirstFrame;
        window.Activated -= activated;
        source.Changed -= changed;
        window.Closed -= closedHandler;
        life.Cancel();
        if (!started) http.Dispose();
        life.Dispose();
    }

    /// <summary>The window of a build that the launcher started after an update: shown, not activated, and behind the
    /// window that the owner uses, so that nothing comes to the front while he is away.</summary>
    public static void ShowWithoutActivation(Window window)
    {
        var handle = Win32Interop.GetWindowFromWindowId(window.AppWindow.Id);
        var front = GetForegroundWindow();
        window.AppWindow.Show(activateWindow: false);
        if (front != IntPtr.Zero && front != handle && (GetWindowLongPtr(front, -20 /* GWL_EXSTYLE */) & 0x8 /* WS_EX_TOPMOST */) == 0)
            SetWindowPos(handle, front, 0, 0, 0, 0, 0x1 | 0x2 | 0x10 /* SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE */);
    }

    private void FirstFrame(object? sender, object e)
    {
        CompositionTarget.Rendering -= FirstFrame;
        if (stage == Stage.BeforeFirstFrame) GoodStart();
    }

    /// <summary>The window drew, and the store read its folder before the window was made (OwnerStore reads it when
    /// it is made): this build becomes current, and the launcher that waits for it ends.</summary>
    private void GoodStart()
    {
        if (stage != Stage.BeforeFirstFrame) return;
        stage = Stage.Started;
        var handle = Win32Interop.GetWindowFromWindowId(window.AppWindow.Id);
        // A window that Windows did not bring to the front raised no Activated: the owner is away from it.
        if (GetForegroundWindow() != handle) swap.Away(DateTimeOffset.UtcNow);
        if (minimizeAtStart) ShowWindow(handle, 7 /* SW_SHOWMINNOACTIVE */);
        var written = false;
        try
        {
            var was = folder.Current;
            if (was != running.Build)
            {
                folder.SetCurrent(running.Build);
                folder.Log(Who, $"build {running.Line} had its first good start (its window drew, and the store read its " +
                                $"folder): it is current" + (was is { } before ? $", and build {before} is previous" : ""));
            }
            written = true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            folder.Log(Who, $"build {running.Build} could not write that it is current: {e.Message}");
        }
        // The launcher that waits for this start ends also when the write failed: it waits for this signal or this build's
        // end, and this build runs on (its next good start writes "current" again).
        try
        {
            if (EventWaitHandle.TryOpenExisting(InstallFolder.GoodStartSignal(running.Build), out var signal))
                using (signal) signal.Set();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            folder.Log(Who, $"build {running.Build} could not tell the launcher of its first good start: {e.Message}");
        }
        try
        {
            if (written && WindowsEntries.UninstallEntryIsOurs(folder)) WindowsEntries.WriteUninstallEntry(folder, running);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            folder.Log(Who, $"build {running.Build} could not write the entry of Windows' list of installed apps: {e.Message}");
        }
        _ = Task.Run(PlaceLauncher);
        // the token is taken here, before a close can dispose its source
        var cancel = life.Token;
        _ = Task.Run(() => LoopAsync(cancel));
    }

    /// <summary>The channel's loop until the window closes; it owns the client and disposes it at its end.</summary>
    private async Task LoopAsync(CancellationToken cancel)
    {
        try
        {
            await RunAsync(cancel);
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
        {
        }
        finally
        {
            http.Dispose();
        }
    }

    /// <summary>The loop took a build: the window's thread lets it wait for the swap.</summary>
    private void Took(long build, CancellationToken cancel)
    {
        taken = build;
        if (cancel.IsCancellationRequested) return;
        ui.Enqueue(() =>
        {
            if (stage == Stage.Closed || !swap.BuildReady(build)) return;
            CheckSwap();
        });
    }

    /// <summary>Puts this build's launcher at the top of the folder when it differs, after the launcher that started
    /// this build ended (its gate).</summary>
    private void PlaceLauncher()
    {
        try
        {
            using var gate = new Mutex(false, InstallFolder.LauncherGate);
            try
            {
                gate.WaitOne();
            }
            catch (AbandonedMutexException)
            {
            }
            try
            {
                if (folder.PlaceLauncher(running.Build))
                    folder.Log(Who, $"the launcher of build {running.Build} replaced the one at the top of the folder");
            }
            finally
            {
                gate.ReleaseMutex();
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            folder.Log(Who, $"the launcher at the top of the folder stays as it was: {e.Message}");
        }
    }

#if TESTER
    // A tester build (TESTER; windows-app-plan-v2.md, piece T1, "What a tester build checks", point 3) carries no
    // signature: it reads the tester channel, whose manifests the tester key signs, and takes a build that says
    // "tester": true, or the move to the signed build (TesterMark.UpdateRefusal). Publisher.cs is the same in both kinds.
    private async Task RunAsync(CancellationToken cancel)
    {
        var failures = 0;
        while (!cancel.IsCancellationRequested)
        {
            var answered = await ReadOnceAsync(cancel);
            failures = answered ? 0 : failures + 1;
            await Task.Delay(failures == 0 ? ReleaseChannel.Every : ReleaseChannel.Retry(failures), cancel);
        }
    }

    /// <summary>One read of the tester channel, and the download and the checks of a build that it offers. False when
    /// the read or the download failed, so the next read comes sooner.</summary>
    private async Task<bool> ReadOnceAsync(CancellationToken cancel)
    {
        UpdateReading reading;
        try
        {
            reading = await TesterManifest.ReadAsync(http, ReleaseChannel.Channel, running.Arch, ReleaseChannel.TesterKeys,
                                                     new InstalledBuild(running.Version, running.Build), Environment.OSVersion.Version,
                                                     cancel);
        }
        catch (Exception e) when (e is HttpRequestException or IOException or InvalidOperationException)
        {
            folder.Log(Who, $"read: {e.Message}");
            return false;
        }
        var offered = reading.Manifest;
        folder.Log(Who, $"read of the tester channel ({reading.Status}): {reading.Says}" +
                        (offered is { } m ? $" The channel offers {m.Version} (build {m.Build}, {m.Arch}); this PC runs build {running.Build}." : ""));
        if (reading.Unreachable) return false;
        if (!reading.Offered || offered is null) return true;
        if (folder.Failed.Contains(offered.Build))
        {
            folder.Log(Who, $"build {offered.Build} ended before its first good start on this PC, so it is not taken again");
            return true;
        }
        if (taken == offered.Build) return true;
        try
        {
            await TakeAsync(offered, cancel);
            return true;
        }
        catch (UpdateFailure e)
        {
            folder.Log(Who, $"build {offered.Build} is not taken: {e.Message} Its download folder is gone.");
            return false;
        }
        catch (BuildRefused e)
        {
            folder.Log(Who, $"build {offered.Build} is refused: {e.Message}. Its download folder is gone, and nothing on this PC changed.");
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            folder.Log(Who, $"build {offered.Build} is not taken: {e.Message}. Its download folder is gone.");
            return false;
        }
    }

    private async Task TakeAsync(WindowsManifest manifest, CancellationToken cancel)
    {
        folder.Log(Who, $"the download of {manifest.Version} (build {manifest.Build}, {manifest.Size} bytes) starts");
        var zip = await BuildDownload.FetchAsync(http, manifest, folder.Updates, cancel: cancel);
        var work = Path.GetDirectoryName(zip)!;
        try
        {
            var count = 0;
            var tester = false;
            await Task.Run(() =>
            {
                var unpacked = Path.Combine(work, "build");
                using (var file = File.OpenRead(zip))
                    BuildUnpack.Unpack(file, unpacked, new BuildInfo(manifest.Version, manifest.Build, manifest.Arch));
                File.Delete(zip);
                tester = TesterMark.Read(unpacked) is true;
                if (TesterMark.UpdateRefusal(unpacked, out count) is { } why) throw new BuildRefused(why);
                var target = folder.BuildFolder(manifest.Build);
                if (Directory.Exists(target)) Directory.Delete(target, recursive: true);
                Directory.Move(unpacked, target);
                folder.SetNext(manifest.Build);
            });
            folder.Log(Who, $"build {manifest.Build}: its size and SHA-256 are the ones that the tester key signed, its entries " +
                            "stay in their folder, its build.json names it, and " +
                            (tester ? "it says \"tester\": true"
                                    : $"its {count} .exe and .dll files carry the signature of its own app's signer (the move to " +
                                      "the signed build)") +
                            $"; it waits in builds\\{manifest.Build} until the owner has been away for " +
                            $"{ReleaseChannel.Away.TotalSeconds:F0} s and no write is on its way");
        }
        finally
        {
            try
            {
                if (Directory.Exists(work)) Directory.Delete(work, recursive: true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
            }
        }
        Took(manifest.Build, cancel);
    }
#else
    private async Task RunAsync(CancellationToken cancel)
    {
        using var signer = Publisher.ValidSigner(Environment.ProcessPath!);
        if (signer is null)
        {
            folder.Log(Who, $"build {running.Line} carries no signature that Windows finds valid, so it takes no update");
            return;
        }
        var failures = 0;
        while (!cancel.IsCancellationRequested)
        {
            var answered = await ReadOnceAsync(signer, cancel);
            failures = answered ? 0 : failures + 1;
            await Task.Delay(failures == 0 ? ReleaseChannel.Every : ReleaseChannel.Retry(failures), cancel);
        }
    }

    /// <summary>One read of the channel, and the download and the checks of a build that it offers. False when the read
    /// or the download failed, so the next read comes sooner.</summary>
    private async Task<bool> ReadOnceAsync(X509Certificate2 signer, CancellationToken cancel)
    {
        UpdateReading reading;
        try
        {
            reading = await WindowsUpdate.ReadAsync(http, ReleaseChannel.Channel, running.Arch, early: false,
                                                    ReleaseChannel.Keys(early: false), new InstalledBuild(running.Version, running.Build),
                                                    Environment.OSVersion.Version, cancel: cancel);
        }
        catch (Exception e) when (e is HttpRequestException or IOException or InvalidOperationException)
        {
            folder.Log(Who, $"read: {e.Message}");
            return false;
        }
        var offered = reading.Manifest;
        folder.Log(Who, $"read ({reading.Status}): {reading.Says}" +
                        (offered is { } m ? $" The channel offers {m.Version} (build {m.Build}, {m.Arch}); this PC runs build {running.Build}." : ""));
        if (reading.Unreachable) return false;
        if (!reading.Offered || offered is null) return true;
        if (folder.Failed.Contains(offered.Build))
        {
            folder.Log(Who, $"build {offered.Build} ended before its first good start on this PC, so it is not taken again");
            return true;
        }
        if (taken == offered.Build) return true;
        try
        {
            await TakeAsync(offered, signer, cancel);
            return true;
        }
        catch (UpdateFailure e)
        {
            folder.Log(Who, $"build {offered.Build} is not taken: {e.Message} Its download folder is gone.");
            return false;
        }
        catch (BuildRefused e)
        {
            folder.Log(Who, $"build {offered.Build} is refused: {e.Message}. Its download folder is gone, and nothing on this PC changed.");
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            folder.Log(Who, $"build {offered.Build} is not taken: {e.Message}. Its download folder is gone.");
            return false;
        }
    }

    private async Task TakeAsync(WindowsManifest manifest, X509Certificate2 signer, CancellationToken cancel)
    {
        folder.Log(Who, $"the download of {manifest.Version} (build {manifest.Build}, {manifest.Size} bytes) starts");
        var zip = await BuildDownload.FetchAsync(http, manifest, folder.Updates, cancel: cancel);
        var work = Path.GetDirectoryName(zip)!;
        try
        {
            var count = 0;
            await Task.Run(() =>
            {
                var unpacked = Path.Combine(work, "build");
                using (var file = File.OpenRead(zip))
                    BuildUnpack.Unpack(file, unpacked, new BuildInfo(manifest.Version, manifest.Build, manifest.Arch));
                File.Delete(zip);
                if (Publisher.Refusal(unpacked, signer, out count) is { } why) throw new BuildRefused(why);
                var target = folder.BuildFolder(manifest.Build);
                if (Directory.Exists(target)) Directory.Delete(target, recursive: true);
                Directory.Move(unpacked, target);
                folder.SetNext(manifest.Build);
            });
            folder.Log(Who, $"build {manifest.Build}: its size and SHA-256 are the signed ones, its entries stay in their folder, " +
                            $"its build.json names it, and its {count} .exe and .dll files carry the signature of this build's " +
                            $"signer; it waits in builds\\{manifest.Build} until the owner has been away for " +
                            $"{ReleaseChannel.Away.TotalSeconds:F0} s and no write is on its way");
        }
        finally
        {
            try
            {
                if (Directory.Exists(work)) Directory.Delete(work, recursive: true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
            }
        }
        Took(manifest.Build, cancel);
    }
#endif

    /// <summary>On the window's thread: ends the app for the waiting build once the owner has been away for
    /// <see cref="ReleaseChannel.Away"/> and no write is on its way (the Mac's shouldInstall). A write on its way
    /// is asked about again at the store's next change.</summary>
    private void CheckSwap()
    {
        if (stage == Stage.Closed) return;
        // A window that is minimized, or behind another window, has its owner away, also when Windows raised no
        // deactivation (Win+M and the shell's "minimize all" raise none).
        if (swap.AwaySince is null && swap.Now is UpdateSwap.Phase.Idle or UpdateSwap.Phase.Waiting)
        {
            var handle = Win32Interop.GetWindowFromWindowId(window.AppWindow.Id);
            if (window.AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } || GetForegroundWindow() != handle)
            {
                swap.Away(DateTimeOffset.UtcNow);
                Readings.Note($"update: the window is minimized or behind; away since {swap.AwaySince!.Value.ToString("HH:mm:ss", CultureInfo.InvariantCulture)}");
            }
        }
        // An answer that waits on its card with Undo is a write on its way too (OwnerStore.Hold): it goes, or he takes it
        // back, within 5 seconds, and its change asks again.
        var step = swap.Check(DateTimeOffset.UtcNow, ReleaseChannel.Away, () =>
        {
            var state = source.State;
            return state.Sending || state.Pending is not null || !state.HeldAnswers.IsEmpty;
        });
        if (step is not UpdateSwap.Step.WaitFor) swapTimer?.Stop();
        if (step is not UpdateSwap.Step.WatchAway) awayTick?.Stop();
        switch (step)
        {
            case UpdateSwap.Step.WatchAway watch:
                if (watch.FirstTime) Readings.Note($"update: build {watch.Build} waits until the owner is away from the window");
                if (awayTick is null)
                {
                    awayTick = ui.CreateTimer();
                    awayTick.Interval = TimeSpan.FromSeconds(10);
                    awayTick.IsRepeating = true;
                    awayTick.OnTick(() => CheckSwap());
                }
                if (!awayTick.IsRunning) awayTick.Start();
                break;
            case UpdateSwap.Step.WaitFor wait:
                if (swapTimer is null)
                {
                    swapTimer = ui.CreateTimer();
                    swapTimer.IsRepeating = false;
                    swapTimer.OnTick(() => CheckSwap());
                }
                swapTimer.Stop();
                swapTimer.Interval = wait.Left;
                swapTimer.Start();
                break;
            case UpdateSwap.Step.HoldForWrite hold:
                var state = source.State;
                Readings.Note($"update: build {hold.Build} waits for a write on its way (sending {state.Sending}, a request {state.Pending is not null}, " +
                              $"answers that wait {state.HeldAnswers.Count})");
                break;
            case UpdateSwap.Step.Swap go:
                Swap(go.Build, go.Away);
                break;
        }
    }

    /// <summary>The swap that <see cref="UpdateSwap.Check"/> began: the launcher starts the build after this process, and
    /// the window closes. A launcher that does not start puts the build back to waiting (<see cref="UpdateSwap.SwapFailed"/>).</summary>
    private void Swap(long build, TimeSpan away)
    {
        var minimized = window.AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized };
        var start = new ProcessStartInfo(folder.Launcher) { UseShellExecute = false, WorkingDirectory = folder.Root };
        start.ArgumentList.Add("--after");
        start.ArgumentList.Add(Environment.ProcessId.ToString(CultureInfo.InvariantCulture));
        start.ArgumentList.Add(minimized ? "--after-update=minimized" : "--after-update");
        try
        {
            Process.Start(start)?.Dispose();
        }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException)
        {
            if (swap.SwapFailed(DateTimeOffset.UtcNow))
                folder.Log(Who, $"the launcher did not start ({e.Message}): build {build} waits, and the next try comes after the " +
                                $"owner has been away for {ReleaseChannel.Away.TotalSeconds:F0} s again, or at the next start");
            else
                folder.Log(Who, $"the launcher did not start ({e.Message}), {UpdateSwap.MostLauncherFailures} times: build {build} " +
                                "takes over at the app's next start, and no more in this run");
            CheckSwap();
            return;
        }
        folder.Log(Who, $"build {build} waits, the owner has been away for {away.TotalSeconds:F0} s, and no write is on its " +
                        $"way: build {running.Build} ends, and the launcher starts build {build}");
        window.Close();
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern IntPtr GetWindowLongPtr(IntPtr window, int index);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ShowWindow(IntPtr window, int command);
}
