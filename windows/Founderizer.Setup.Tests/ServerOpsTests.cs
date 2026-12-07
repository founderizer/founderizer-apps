using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Owner.Reads;
using Founderizer.Remote;
using Founderizer.Setup.FirstRun;
using Founderizer.Setup.Install;
using Founderizer.Setup.RootJobs;
using Founderizer.Setup.Servers;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Setup.Tests;

/// <summary>**Server page SSH operations, persisted checklists, and host-key/port/user security guards** (Wave C, piece
/// L8b): faithful port of the Mac's <c>MachineChecksSection.swift</c> and <c>ServerPortWordTests.swift</c>. Each test
/// names the believable bug that makes it fail.</summary>
[TestClass]
public sealed class ServerOpsTests
{
    private static readonly Uri Hub = new("http://100.80.1.2:8765/");
    private static readonly Uri OtherHub = new("http://100.80.9.9:8765/");
    private const string AppPublicLine = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleKeyForServerOpsTests founderizer@pc";
    private const string FailingChecklist = "[{\"check\": \"services\", \"state\": \"fail\", \"says\": \"The helper stopped.\", \"fix\": \"Restart it.\"}]";

    private string folder = "";

    [TestInitialize]
    public void Make() => folder = Directory.CreateTempSubdirectory("server-ops-").FullName;

    [TestCleanup]
    public void Remove()
    {
        if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
    }

    private static JsonElement Json(string text)
    {
        using var document = JsonDocument.Parse(text);
        return document.RootElement.Clone();
    }

    private static ServerEntry Entry(string name, string? kind = "linux", string? address = "100.80.1.3",
                                     bool hub = false, string? accessJson = null) =>
        new(name, hub, Joined: !hub, Agents: ["atlas"], Available: true, Why: [],
            Kind: kind, Address: address, Access: accessJson is null ? null : Json(accessJson));

    private static MachineStatus MachineReading(string machine, string osName) =>
        new("atlas", machine, "engineer", new MachineUpdate(), Json("{}"), new MachineRuntime(),
            Json("{\"name\":\"" + osName + "\"}"));

    private static StandInRemote Answering(Func<RemoteCall, byte[]?, RemoteResult?>? first = null) =>
        new((call, input) =>
        {
            if (first?.Invoke(call, input) is { } given) return given;
            if (call.Program.Contains("verify --json", StringComparison.Ordinal))
                return StandInRemote.Said(Printed.Checklist);
            if (call.Program.Contains("touch /run/founderizer-restart", StringComparison.Ordinal))
                return StandInRemote.Said("marked");
            if (call.Program.Contains("systemctl reboot", StringComparison.Ordinal))
                return StandInRemote.Said("");
            if (call.Program.Contains("FLEET_BOOTED", StringComparison.Ordinal))
                return StandInRemote.Said("FLEET_BOOTED");
            if (call.Program.Contains("FLEET_CAN_UPDATE", StringComparison.Ordinal))
                return StandInRemote.Said("FLEET_CAN_UPDATE");
            if (call.Program.Contains("git merge -q --ff-only", StringComparison.Ordinal))
                return StandInRemote.Said("abcdef1");
            if (call.Program.Contains("FLEET_HELPER_UP", StringComparison.Ordinal))
                return StandInRemote.Said("FLEET_HELPER_UP");
            return StandInRemote.Said("ok");
        });

    /// <summary>An <see cref="IRemote"/> that holds the first call open until the test releases it, for deterministic
    /// concurrency and in-flight mutation checks with no timers.</summary>
    private sealed class BlockingRemote : IRemote
    {
        public TaskCompletionSource Started { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public TaskCompletionSource<RemoteResult> Release { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public List<RemoteCall> Calls { get; } = [];

        public async Task<RemoteResult> RunAsync(RemoteCall call, Action<string>? line, CancellationToken cancel)
        {
            RemoteRules.Check(call);
            Calls.Add(call);
            if (Calls.Count == 1)
            {
                Started.TrySetResult();
                return await Release.Task.WaitAsync(cancel).ConfigureAwait(false);
            }
            return StandInRemote.Said(Printed.Checklist);
        }

        public ValueTask DisposeAsync() => default;
    }

    // ------------------------------------------------------------ Check, Restart, Helper Update

    /// <summary>Bug: <see cref="ServerOpsModel.CheckAsync"/> runs another command than <see cref="InstallPlan.Check"/>,
    /// drops the checklist across restarts, or treats a cached checklist from an earlier launch as a live look
    /// (<see cref="ServerOpsModel.LookedNow"/>).</summary>
    [TestMethod]
    public async Task Check_runs_exact_verify_command_persists_checklist_and_marks_looked_now()
    {
        var clock = new StandInClock();
        var checks = new ServerChecksStore(folder);
        var kept = new KeptConnections(folder);
        var remote = Answering();

        var model = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remote, linux: true,
                                       keptConnections: kept, checksStore: checks, clock: clock);
        model.FleetSays(new MachineReach("100.80.1.3", "root", 22));

        var ok = await model.CheckAsync();
        Assert.IsTrue(ok);
        Assert.AreEqual(1, remote.Calls.Count);
        Assert.AreEqual(InstallPlan.Command(InstallPlan.VerifyCommand(MachineCheckout.LinuxWorker), model.Target, Runs.Root),
                        remote.Calls[0].Program, "CheckAsync must run the exact InstallPlan.Check verify command");
        Assert.IsNotNull(model.Checks);
        Assert.IsTrue(model.Checks.IsReady);
        Assert.IsTrue(model.LookedNow);
        Assert.IsNull(model.Failure);
        Assert.IsNull(model.UpdateFailure);
        Assert.IsNull(model.RestartedAt);
        Assert.IsNull(model.UpdatedAt);
        Assert.IsFalse(model.Busy);

        // A fresh model after relaunch restores the cached checklist with LookedNow = false.
        var relaunched = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remote, linux: true,
                                            keptConnections: kept, checksStore: checks, clock: clock);
        Assert.IsNotNull(relaunched.Checks);
        Assert.IsTrue(relaunched.Checks.IsReady);
        Assert.IsFalse(relaunched.LookedNow, "a cached checklist from disk must stay behind Details, not LookedNow");
        Assert.AreEqual(model.Checks.ReadAt, relaunched.Checks.ReadAt);

        // Hub checkout uses the hub's own verify command, and a failing verify (exit 1 with valid JSON) still saves.
        var hubRemote = Answering((call, _) =>
            call.Program.Contains("verify --json", StringComparison.Ordinal) ? StandInRemote.Said(FailingChecklist, status: 1) : null);
        var hubModel = new ServerOpsModel("hub-box", Hub, MachineCheckout.Hub, hubRemote, linux: true,
                                          checksStore: checks, clock: clock);
        hubModel.FleetSays(new MachineReach("100.80.1.2", "root", 22));
        Assert.IsTrue(await hubModel.CheckAsync());
        Assert.AreEqual(InstallPlan.Command(InstallPlan.VerifyCommand(MachineCheckout.Hub), hubModel.Target, Runs.Root),
                        hubRemote.Calls[0].Program);
        Assert.IsNotNull(hubModel.Checks);
        Assert.IsFalse(hubModel.Checks.IsReady);
        Assert.AreEqual(1, hubModel.Checks.Failing.Count);
    }

    /// <summary>Bug: <see cref="ServerOpsModel.RestartAsync"/> runs the wrong steps, records
    /// <see cref="ServerOpsModel.RestartedAt"/> after a failed restart (hiding the restart row), wipes the last
    /// checklist on failure, or misses a multi-line <c>sudo: a password is required</c> refusal.</summary>
    [TestMethod]
    public async Task Restart_runs_exact_plan_records_RestartedAt_only_on_success_and_preserves_prior_checks_on_failure()
    {
        var clock = new StandInClock();
        var checks = new ServerChecksStore(folder);
        var kept = new KeptConnections(folder);
        var waitReads = 0;
        var seenSteps = new List<string>();
        var remote = Answering((call, _) =>
            call.Program.Contains("FLEET_BOOTED", StringComparison.Ordinal) && ++waitReads <= 2
                ? StandInRemote.Failed(RemoteFailure.NoAnswer)
                : null);

        var model = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remote, linux: true,
                                       keptConnections: kept, checksStore: checks, clock: clock);
        model.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        model.Changed += (_, _) =>
        {
            if (model.Restarting is { } says && (seenSteps.Count == 0 || seenSteps[^1] != says)) seenSteps.Add(says);
        };

        var ok = await model.RestartAsync();
        Assert.IsTrue(ok);
        Assert.IsNotNull(model.RestartedAt);
        Assert.IsNull(model.UpdatedAt);
        Assert.IsNull(model.Failure);
        Assert.IsNull(model.UpdateFailure);
        Assert.IsFalse(model.Busy);
        Assert.IsNotNull(model.Checks);
        Assert.IsTrue(model.Checks.IsReady);

        // Verify the exact 4 plan commands ran in order (with the 3 polls on step "back").
        var expectedPlan = InstallPlan.Restart(model.Target, MachineCheckout.LinuxWorker);
        var expectedPrograms = new List<string>
        {
            ((StepAction.Run)expectedPlan.Steps[0].Action).Program,
            ((StepAction.Detach)expectedPlan.Steps[1].Action).Program,
            ((StepAction.WaitFor)expectedPlan.Steps[2].Action).Program,
            ((StepAction.WaitFor)expectedPlan.Steps[2].Action).Program,
            ((StepAction.WaitFor)expectedPlan.Steps[2].Action).Program,
            ((StepAction.Verify)expectedPlan.Steps[3].Action).Program,
        };
        CollectionAssert.AreEqual(expectedPrograms, remote.Calls.Select(c => c.Program).ToList());
        Assert.IsTrue(seenSteps.Count >= 4, "each restart step must report progress in order");

        // A failed restart (timeout waiting for boot) must NOT set RestartedAt and must preserve prior Checks.
        var failingRemote = Answering((call, _) =>
            call.Program.Contains("FLEET_BOOTED", StringComparison.Ordinal) ? StandInRemote.Failed(RemoteFailure.NoAnswer) : null);
        var failing = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, failingRemote, linux: true,
                                         keptConnections: kept, checksStore: checks, clock: new StandInClock());
        Assert.IsNotNull(failing.Checks, "prior checklist loaded from store");
        var beforeRestart = failing.Checks;

        var failedOk = await failing.RestartAsync();
        Assert.IsFalse(failedOk);
        Assert.IsNull(failing.RestartedAt, "a failed restart must never set RestartedAt");
        Assert.IsNotNull(failing.Failure);
        StringAssert.Contains(failing.Failure, "took too long", "a WaitFor timeout must report timeout, not stale NoAnswer");
        Assert.IsNull(failing.UpdateFailure);
        Assert.AreSame(beforeRestart, failing.Checks, "a failed restart must keep the previous checklist");
        Assert.IsFalse(failing.Busy);

        // Multi-line sudo refusal on a non-root Restart step sets LoginPromptKind.SudoPassword even when another line is last.
        var sudoRemote = Answering((_, _) =>
            new RemoteResult(1, "", "sudo: a password is required\nsudo: no tty present", null));
        var sudoModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, sudoRemote, linux: true);
        sudoModel.FleetSays(new MachineReach("100.80.1.3", "admin", 22));
        Assert.IsFalse(await sudoModel.RestartAsync());
        Assert.IsTrue(sudoModel.NeedsLogin);
        Assert.AreEqual(LoginPromptKind.SudoPassword, sudoModel.LoginNeeded);
    }

    /// <summary>Bug: <see cref="ServerOpsModel.UpdateAsync"/> skips steps of <see cref="InstallPlan.Update"/>, accepts
    /// an unsafe agent name, sets <see cref="ServerOpsModel.UpdatedAt"/> on failure, or writes update errors into
    /// <see cref="ServerOpsModel.Failure"/> instead of <see cref="ServerOpsModel.UpdateFailure"/>.</summary>
    [TestMethod]
    public async Task Update_runs_exact_plan_records_UpdatedAt_only_on_success_and_routes_errors_to_UpdateFailure()
    {
        var clock = new StandInClock();
        var checks = new ServerChecksStore(folder);

        // Failure case first: checkout refuses because it has local changes.
        var failingRemote = Answering((call, _) =>
            call.Program.Contains("FLEET_CAN_UPDATE", StringComparison.Ordinal)
                ? StandInRemote.Said("the checkout has its own changes, so it stays where it is", status: 1)
                : null);
        var failing = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, failingRemote, linux: true,
                                         checksStore: checks, clock: clock);
        failing.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        failing.Problem("prior check stop");

        Assert.IsFalse(await failing.UpdateAsync("atlas"));
        Assert.IsNull(failing.UpdatedAt, "a failed update must never set UpdatedAt");
        Assert.IsNotNull(failing.UpdateFailure);
        StringAssert.Contains(failing.UpdateFailure, "the checkout has its own changes");
        Assert.AreEqual("prior check stop", failing.Failure, "an update error must stay in UpdateFailure and leave Failure untouched");

        // Unsafe agent name must never touch SSH.
        var beforeCalls = failingRemote.Calls.Count;
        Assert.IsFalse(await failing.UpdateAsync("atlas; rm -rf /"));
        Assert.IsFalse(await failing.UpdateAsync(""));
        Assert.AreEqual(beforeCalls, failingRemote.Calls.Count, "invalid agent names must not open SSH");

        // Success case: all 4 steps of InstallPlan.Update run in exact order and set UpdatedAt.
        var okRemote = Answering();
        var model = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, okRemote, linux: true,
                                       checksStore: checks, clock: clock);
        model.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        model.UpdateFailure = "old update failure";

        Assert.IsTrue(await model.UpdateAsync("atlas"));
        Assert.IsNotNull(model.UpdatedAt);
        Assert.IsNull(model.RestartedAt);
        Assert.IsNull(model.UpdateFailure, "starting a new update clears the previous UpdateFailure");
        Assert.IsNull(model.Failure);
        Assert.IsNotNull(model.Checks);
        Assert.IsTrue(model.Checks.IsReady);

        var expectedPlan = InstallPlan.Update(model.Target, MachineCheckout.LinuxWorker, "atlas");
        var expectedPrograms = new List<string>
        {
            ((StepAction.Run)expectedPlan.Steps[0].Action).Program,
            ((StepAction.Run)expectedPlan.Steps[1].Action).Program,
            ((StepAction.Run)expectedPlan.Steps[2].Action).Program,
            ((StepAction.Verify)expectedPlan.Steps[3].Action).Program,
        };
        CollectionAssert.AreEqual(expectedPrograms, okRemote.Calls.Select(c => c.Program).ToList());
    }

    /// <summary>Bug: pressing Restart or Update while Check runs starts a second concurrent SSH step, a throwing
    /// <see cref="ServerOpsModel.Changed"/> subscriber wedges <see cref="ServerOpsModel.Busy"/> forever, or
    /// late/out-of-order step lines replace newer step text in <see cref="MachineOps"/>.</summary>
    [TestMethod]
    public async Task Concurrent_operations_are_refused_and_MachineOps_drops_stale_or_out_of_order_step_lines()
    {
        var remote = new BlockingRemote();
        var model = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remote, linux: true);
        model.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        model.UpdateFailure = "keep me while check runs";

        var checkTask = model.CheckAsync();
        await remote.Started.Task;
        Assert.IsTrue(model.Busy);
        Assert.IsTrue(model.Reading);
        Assert.AreEqual(ServerOp.Checking.Instance, model.RunningOp);

        // Concurrent Check, Restart, Update, and Enroll must all be refused without starting a second SSH call.
        Assert.IsFalse(await model.CheckAsync());
        Assert.IsFalse(await model.RestartAsync());
        Assert.IsFalse(await model.UpdateAsync("atlas"));
        var secret = "wrong-pass".ToCharArray();
        Assert.IsFalse(await model.EnrollWithPasswordAsync(secret, AppPublicLine));
        Assert.IsTrue(secret.All(c => c == '\0'), "refused enrollment must still wipe the caller's password array");
        Assert.AreEqual(1, remote.Calls.Count, "no second SSH call may start while an operation is busy");
        Assert.AreEqual("keep me while check runs", model.UpdateFailure, "refused concurrent presses must change nothing");

        remote.Release.SetResult(StandInRemote.Said(Printed.Checklist));
        Assert.IsTrue(await checkTask);
        Assert.IsFalse(model.Busy);
        Assert.AreEqual(ServerOp.Idle.Instance, model.RunningOp);

        // A throwing Changed subscriber on run start must never wedge Busy = true.
        var wedged = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, Answering(), linux: true);
        wedged.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        var throwOnce = true;
        wedged.Changed += (_, _) =>
        {
            if (!throwOnce) return;
            throwOnce = false;
            throw new InvalidOperationException("listener boom");
        };
        Assert.IsFalse(await wedged.CheckAsync());
        Assert.IsFalse(wedged.Busy, "throwing Changed handler on start must not wedge Busy");
        Assert.IsTrue(await wedged.CheckAsync(), "subsequent CheckAsync must still run cleanly");

        // MachineOps unit state machine (port of ServerSetupStatesTests.onlyAStepThatWentThroughSetsItsTimeAndLinesKeepTheirOrder).
        var ops = new MachineOps();
        var failed = ops.Begin(new ServerOp.Restarting("Restarting web-box…"));
        Assert.IsNotNull(failed);
        Assert.IsNull(ops.Begin(ServerOp.Checking.Instance));
        Assert.IsNull(ops.Begin(new ServerOp.Updating("atlas", "")));
        Assert.IsTrue(ops.End(failed.Value, ok: false, at: 100));
        Assert.AreEqual(ServerOp.Idle.Instance, ops.Current);
        Assert.IsNull(ops.RestartedAt);

        var run = ops.Begin(new ServerOp.Restarting("Restarting web-box…"));
        Assert.IsNotNull(run);
        Assert.IsTrue(ops.Step("Waiting for web-box", run.Value, 2));
        Assert.IsFalse(ops.Step("Restarting web-box", run.Value, 1), "late out-of-order line must be ignored");
        Assert.IsFalse(ops.Step("Checking a lost run", failed.Value, 3), "line from previous run must be ignored");
        Assert.AreEqual(new ServerOp.Restarting("Waiting for web-box"), ops.Current);
        Assert.IsTrue(ops.End(run.Value, ok: true, at: 200));
        Assert.IsFalse(ops.End(run.Value, ok: true, at: 300), "duplicate end must not overwrite RestartedAt");
        Assert.AreEqual(ServerOp.Idle.Instance, ops.Current);
        Assert.AreEqual((double?)200d, ops.RestartedAt);
        Assert.IsNull(ops.UpdatedAt);
    }

    // ------------------------------------------------------------ Persisted Checklists (ServerChecksStore)

    /// <summary>Bug: checklists fail to survive app restart, fail to follow a Tailscale rename, overwrite an existing
    /// valid checklist at the target name, leak across hubs, crash on corrupt/null JSON, follow symlinks/directories,
    /// or accept oversized files.</summary>
    [TestMethod]
    public void ServerChecksStore_saves_reads_moves_across_renames_and_guards_symlinks_directories_and_corrupt_files()
    {
        var store = new ServerChecksStore(folder, now: () => 5000);
        var oldChecklist = VerifyChecklist.Read(Printed.Checklist, readAt: 1234)!;
        var otherChecklist = VerifyChecklist.Read(FailingChecklist, readAt: 2345)!;

        store.Save(oldChecklist, "old-box", Hub);
        store.Save(otherChecklist, "old-box", OtherHub);
        Assert.AreEqual(0, Directory.GetFiles(folder, "*.new").Length, "atomic write must leave no temporary files behind");

        var readBack = new ServerChecksStore(folder).Read("old-box", Hub);
        Assert.IsNotNull(readBack);
        Assert.AreEqual((double?)1234d, readBack.ReadAt);
        Assert.IsTrue(readBack.IsReady);

        // Move on Tailscale rename moves only Hub's entry and leaves OtherHub untouched.
        store.Move("old-box", "new-box", Hub);
        Assert.IsNull(store.Read("old-box", Hub));
        var moved = store.Read("new-box", Hub);
        Assert.IsNotNull(moved);
        Assert.AreEqual((double?)1234d, moved.ReadAt);
        Assert.IsNotNull(store.Read("old-box", OtherHub), "rename on one hub must not touch another hub");

        // Move does NOT overwrite if newName already has a valid checklist (and keeps oldName intact too).
        store.Save(otherChecklist, "third-box", Hub);
        store.Move("new-box", "third-box", Hub);
        Assert.AreEqual((double?)1234d, store.Read("new-box", Hub)?.ReadAt, "refused move must keep old entry");
        Assert.AreEqual((double?)2345d, store.Read("third-box", Hub)?.ReadAt, "refused move must not overwrite existing target");

        // Move DOES replace a corrupt/invalid target entry, and refuses to move an invalid source entry.
        var badTargetJson = "{\"" + ServerChecksStore.Key("good-src", Hub) + "\":{\"checks\":[{\"check\":\"services\",\"state\":\"ok\",\"says\":\"Running.\"}],\"read_at\":1234}," +
                            "\"" + ServerChecksStore.Key("bad-dst", Hub) + "\":{\"checks\":[{\"check\":\"BAD!\",\"state\":\"ok\",\"says\":\"x\"}],\"read_at\":99}," +
                            "\"" + ServerChecksStore.Key("bad-src", Hub) + "\":{\"checks\":[{\"check\":\"BAD!\",\"state\":\"ok\",\"says\":\"x\"}],\"read_at\":99}}";
        File.WriteAllText(store.Path, badTargetJson);
        store.Move("good-src", "bad-dst", Hub);
        Assert.IsNull(store.Read("good-src", Hub));
        Assert.AreEqual((double?)1234d, store.Read("bad-dst", Hub)?.ReadAt, "corrupt target entry must not block valid rename");
        store.Move("bad-src", "fresh-dst", Hub);
        Assert.IsNull(store.Read("fresh-dst", Hub), "invalid source entry must not be moved");

        // Clear one machine, then one hub, then all.
        store.Save(oldChecklist, "new-box", Hub);
        store.Save(otherChecklist, "old-box", OtherHub);
        store.Clear("bad-dst", Hub);
        Assert.IsNull(store.Read("bad-dst", Hub));
        Assert.IsNotNull(store.Read("new-box", Hub));
        store.Clear(Hub);
        Assert.IsNull(store.Read("new-box", Hub));
        Assert.IsNotNull(store.Read("old-box", OtherHub));
        store.Clear();
        Assert.IsNull(store.Read("old-box", OtherHub));

        // Corrupt JSON and [null] element inside checks array both read safely as null without throwing.
        File.WriteAllText(store.Path, "{not valid json");
        Assert.IsNull(store.Read("new-box", Hub));
        File.WriteAllText(store.Path, "{\"" + ServerChecksStore.Key("new-box", Hub) + "\":{\"checks\":[null],\"read_at\":100}}");
        Assert.IsNull(store.Read("new-box", Hub));
        store.Save(oldChecklist, "new-box", Hub);
        Assert.AreEqual((double?)1234d, store.Read("new-box", Hub)?.ReadAt);

        // Oversized read (> LargestFile) returns empty without throwing.
        var huge = new ServerChecksStore(folder, null, null, _ => new byte[ServerChecksStore.LargestFile + 1]);
        Assert.IsNull(huge.Read("new-box", Hub));

        // Unreadable file (simulated AV/disk lock): logs once per streak and NEVER overwrites the file on disk.
        var logs = new List<string>();
        var beforeBytes = File.ReadAllBytes(store.Path);
        var locked = new ServerChecksStore(folder, logs.Add, now: () => 9999, _ => throw new IOException("file locked"));
        Assert.IsNull(locked.Read("new-box", Hub));
        locked.Save(otherChecklist, "new-box", Hub);
        locked.Move("new-box", "renamed-box", Hub);
        locked.Clear();
        Assert.AreEqual(1, logs.Count, "one log line per streak of disk faults");
        Assert.IsFalse(logs[0].Contains(folder, StringComparison.Ordinal), "log line must never leak the Windows user path");
        CollectionAssert.AreEqual(beforeBytes, File.ReadAllBytes(store.Path), "unreadable file must never be overwritten");

        // Directory at store path (MUST #5): FileInfo.Exists is false for directories, so store must STILL treat it as a fault and never overwrite.
        var dirFolder = Path.Combine(folder, "dir-case");
        Directory.CreateDirectory(Path.Combine(dirFolder, ServerChecksStore.FileName));
        var dirLogs = new List<string>();
        var dirStore = new ServerChecksStore(dirFolder, dirLogs.Add);
        Assert.IsNull(dirStore.Read("web-box", Hub));
        dirStore.Save(oldChecklist, "web-box", Hub);
        Assert.IsTrue(Directory.Exists(dirStore.Path), "directory at cache path must not be deleted or overwritten");
        Assert.AreEqual(1, dirLogs.Count);

        // Live symlink and dangling symlink at store path (MUST #5): both must be refused without overwriting target or link.
        var liveFolder = Path.Combine(folder, "live-link");
        Directory.CreateDirectory(liveFolder);
        var targetFile = Path.Combine(liveFolder, "real-target.json");
        File.WriteAllText(targetFile, "untouched");
        File.CreateSymbolicLink(Path.Combine(liveFolder, ServerChecksStore.FileName), targetFile);
        var liveLogs = new List<string>();
        var liveStore = new ServerChecksStore(liveFolder, liveLogs.Add);
        Assert.IsNull(liveStore.Read("web-box", Hub));
        liveStore.Save(oldChecklist, "web-box", Hub);
        Assert.AreEqual("untouched", File.ReadAllText(targetFile), "live symlink target must never be overwritten");
        Assert.IsNotNull(new FileInfo(liveStore.Path).LinkTarget, "live symlink itself must not be replaced");
        Assert.AreEqual(1, liveLogs.Count);

        var danglingFolder = Path.Combine(folder, "dangling-link");
        Directory.CreateDirectory(danglingFolder);
        File.CreateSymbolicLink(Path.Combine(danglingFolder, ServerChecksStore.FileName), Path.Combine(danglingFolder, "missing.json"));
        var danglingLogs = new List<string>();
        var danglingStore = new ServerChecksStore(danglingFolder, danglingLogs.Add);
        Assert.IsNull(danglingStore.Read("web-box", Hub));
        danglingStore.Save(oldChecklist, "web-box", Hub);
        Assert.IsNotNull(new FileInfo(danglingStore.Path).LinkTarget, "dangling symlink must be refused before FileInfo.Exists");
        Assert.IsFalse(File.Exists(Path.Combine(danglingFolder, "missing.json")), "dangling symlink must never be written through");
        Assert.AreEqual(1, danglingLogs.Count);
    }

    // ------------------------------------------------------------ Security Rule 1: macServer = !linux

    /// <summary>Security Rule 1 (<c>macServer: !linux</c>, commit <c>93d95edfb</c>). Bug: a Mac server or a server
    /// whose kind is not yet reported as Linux (null or empty) passes <see cref="HostKeyRule.TakeNew"/> on port 22 or
    /// on an owner-typed port, allowing an unprivileged process on macOS to bind port 22 and poison
    /// <see cref="HostKeys"/>.</summary>
    [TestMethod]
    public async Task SecurityRule1_non_Linux_server_never_passes_TakeNew_even_on_port_22_or_owner_port()
    {
        var remote = Answering();

        // 1. Mac server (kind == "mac"): port 22 AND owner-typed port 2200 must ALWAYS pass HostKeyRule.Known.
        var macEntry = Entry("mac-box", kind: "mac", address: "100.80.1.4");
        Assert.IsFalse(ServerOps.ReportsLinux(macEntry));
        Assert.AreEqual(MachineCheckout.MacWorker, ServerOps.CheckoutOf(macEntry));

        var mac = new ServerOpsModel("mac-box", Hub, MachineCheckout.MacWorker, remote, linux: false);
        mac.FleetSays(new MachineReach("100.80.1.4", "owner", 22));
        Assert.IsTrue(mac.MacServer);
        Assert.AreEqual(HostKeyRule.Known, mac.HostKeyRule);
        Assert.IsTrue(await mac.CheckAsync());
        Assert.IsTrue(await mac.RestartAsync());
        Assert.IsTrue(await mac.UpdateAsync("atlas"));

        // Even after owner explicitly types a port on a Mac server, HostKeyRule must stay Known.
        mac.AskForTheConnection();
        mac.TypedPort("2200");
        Assert.IsTrue(mac.Target.Remote.PortIsOwners);
        Assert.AreEqual(HostKeyRule.Known, mac.HostKeyRule);
        Assert.IsTrue(await mac.CheckAsync());
        Assert.IsTrue(remote.Calls.Count >= 9);
        Assert.IsTrue(remote.Calls.All(c => c.HostKey == HostKeyRule.Known),
                      "every SSH call to a non-Linux server must require HostKeyRule.Known");

        // 2. Server with unknown kind (null or "") and no reading: must also pass Known until Linux is reported.
        Assert.IsFalse(ServerOps.ReportsLinux(Entry("blank-box", kind: "", address: "100.80.1.7")));
        var unknownEntry = Entry("new-box", kind: null, address: "100.80.1.7");
        Assert.IsFalse(ServerOps.ReportsLinux(unknownEntry));
        Assert.IsFalse(ServerOps.ReportsLinux(unknownEntry, [MachineReading("new-box", "macOS 15.2")]));
        Assert.IsTrue(ServerOps.ReportsLinux(unknownEntry, [MachineReading("new-box", "Ubuntu 24.04")]));

        var unknownRemote = Answering();
        var unknown = new ServerOpsModel("new-box", Hub, MachineCheckout.LinuxWorker, unknownRemote,
                                         linux: ServerOps.ReportsLinux(unknownEntry));
        unknown.FleetSays(new MachineReach("100.80.1.7", "root", 22));
        Assert.IsTrue(unknown.MacServer);
        Assert.IsTrue(await unknown.CheckAsync());
        Assert.AreEqual(HostKeyRule.Known, unknownRemote.Calls[0].HostKey);

        // Once the hub's reading settles kind == "linux", port 22 may accept a first host key.
        unknown.UpdateServer(Entry("new-box", kind: "linux", address: "100.80.1.7"));
        Assert.IsFalse(unknown.MacServer);
        Assert.AreEqual(HostKeyRule.TakeNew, unknown.HostKeyRule);
        Assert.IsTrue(await unknown.CheckAsync());
        Assert.AreEqual(HostKeyRule.TakeNew, unknownRemote.Calls[1].HostKey);

        // 3. Unknown or changed host key on a Mac/Linux server surfaces firstRun: false words (never "start again").
        var refusedMacRemote = Answering((_, _) => StandInRemote.Failed(RemoteFailure.HostKeyUnknown));
        var refusedMac = new ServerOpsModel("mac-box", Hub, MachineCheckout.MacWorker, refusedMacRemote, linux: false);
        refusedMac.FleetSays(new MachineReach("100.80.1.4", "owner", 22));
        Assert.IsFalse(await refusedMac.CheckAsync());
        Assert.AreEqual(HostKeyRule.Known, refusedMacRemote.Calls[0].HostKey);
        Assert.AreEqual(ServerCheck.HostKeyUnknown("100.80.1.4", firstRun: false), refusedMac.Failure);
        Assert.IsFalse(refusedMac.NeedsPort);

        var changedRemote = Answering((_, _) => StandInRemote.Failed(RemoteFailure.HostKeyChanged));
        var changedLinux = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, changedRemote, linux: true);
        changedLinux.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        Assert.IsFalse(await changedLinux.CheckAsync());
        Assert.AreEqual(ServerCheck.HostKeyChanged("100.80.1.3", firstRun: false), changedLinux.Failure);
        Assert.IsFalse(changedLinux.Failure!.Contains("start again", StringComparison.OrdinalIgnoreCase));
        Assert.IsFalse(changedLinux.NeedsPort);
    }

    // ------------------------------------------------------------ Security Rule 2: Owner-given port rule

    /// <summary>Security Rule 2 (owner-given port rule, 22 November 2026 &amp; <c>ServerPortWordTests</c>). Bug: a
    /// hub-supplied non-22 port passes <see cref="HostKeyRule.TakeNew"/>, re-entering the hub's port unchanged makes it
    /// owner-given, <see cref="ServerOpsModel.ConnectionWords"/> exposes the hub's port beside the refusal, or a kept
    /// public-IP port regains owner trust after moving to a hub-reported private IP (even after a <c>Known</c> check).</summary>
    [TestMethod]
    public async Task SecurityRule2_hub_non_22_port_never_passes_TakeNew_including_when_re_entered_unchanged()
    {
        var kept = new KeptConnections(folder);
        var hostKeyRefused = true;
        var remote = Answering((_, _) => hostKeyRefused ? StandInRemote.Failed(RemoteFailure.HostKeyUnknown) : null);

        var model = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remote, linux: true,
                                       keptConnections: kept);
        model.FleetSays(new MachineReach("100.80.1.3", "root", 2222));

        Assert.IsNull(model.Target.PortGivenFor);
        Assert.IsTrue(model.AsksForItsPort);
        Assert.AreEqual(HostKeyRule.Known, model.HostKeyRule);
        Assert.IsNull(model.ConnectionWords, "must not display hub's non-22 port to copy");
        Assert.IsFalse(model.NeedsPort, "before a host-key refusal a working server on 2222 must not ask for its port");

        // Check on hub's 2222 passes Known and sets NeedsPort + TypeItsPort on HostKeyUnknown and HostKeyChanged alike.
        Assert.IsFalse(await model.CheckAsync());
        Assert.AreEqual(HostKeyRule.Known, remote.Calls[0].HostKey);
        Assert.AreEqual(ServerOps.TypeItsPort("100.80.1.3"), model.Failure);
        Assert.IsTrue(model.NeedsPort);
        Assert.IsTrue(model.PortStepIsDue());

        var changedOnHubPort = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker,
                                                  Answering((_, _) => StandInRemote.Failed(RemoteFailure.HostKeyChanged)),
                                                  linux: true);
        changedOnHubPort.FleetSays(new MachineReach("100.80.1.3", "root", 2222));
        Assert.IsFalse(await changedOnHubPort.CheckAsync());
        Assert.AreEqual(ServerOps.TypeItsPort("100.80.1.3"), changedOnHubPort.Failure);
        Assert.IsTrue(changedOnHubPort.NeedsPort);

        // Vault stops naming this server (wrapped or bare) trigger PortStepIsDue, but another server prefix does not.
        var quiet = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remote, linux: true);
        quiet.FleetSays(new MachineReach("100.80.1.3", "root", 2222));
        Assert.IsFalse(quiet.PortStepIsDue(["Founderizer could not read its vault key on web-box."]));
        Assert.IsTrue(quiet.PortStepIsDue(["The key swap is not switched on: " + ServerOps.TypeItsPort("web-box")]));
        Assert.IsFalse(quiet.PortStepIsDue([ServerOps.TypeItsPort("web-box-2")]));

        // Re-entering hub's port 2222 unchanged (or "02222" / " 2222 ") MUST STILL refuse TakeNew.
        model.AsksForTheMachine = true;
        model.TypedPort("2222");
        Assert.IsNull(model.Target.PortGivenFor);
        Assert.AreEqual(HostKeyRule.Known, model.HostKeyRule);
        Assert.IsFalse(await model.CheckAsync());
        Assert.AreEqual(HostKeyRule.Known, remote.Calls[1].HostKey);

        model.TypedPort(" 02222 ");
        Assert.IsNull(model.Target.PortGivenFor);
        Assert.AreEqual(HostKeyRule.Known, model.HostKeyRule);
        Assert.IsFalse(await model.CheckAsync());
        Assert.AreEqual(HostKeyRule.Known, remote.Calls[2].HostKey);

        // Typing a different port explicitly makes it owner-given and allows TakeNew on Linux.
        hostKeyRefused = false;
        model.TypedPort("2200");
        Assert.AreEqual("100.80.1.3", model.Target.PortGivenFor);
        Assert.AreEqual(HostKeyRule.TakeNew, model.HostKeyRule);
        Assert.IsNotNull(model.ConnectionWords);
        StringAssert.Contains(model.ConnectionWords, "2200");
        Assert.IsTrue(await model.CheckAsync());
        Assert.AreEqual(HostKeyRule.TakeNew, remote.Calls[3].HostKey);
        Assert.IsFalse(model.NeedsPort);
        Assert.AreEqual("100.80.1.3", kept.Target("web-box", Hub)?.PortGivenFor);

        // Switching back to UseTheFleetsConnection wipes PortGivenFor so hub's 2222 loses owner trust again.
        model.UseTheFleetsConnection();
        Assert.AreEqual(2222, model.Target.Port);
        Assert.IsNull(model.Target.PortGivenFor);
        Assert.AreEqual(HostKeyRule.Known, model.HostKeyRule);

        // AskForTheConnection at hub's 2222 opens the port field EMPTY; typing 2222 from scratch there makes it owner-given.
        model.AskForTheConnection();
        Assert.AreEqual("", model.Port);
        Assert.AreEqual(22, model.Target.Port);
        Assert.IsNull(model.Target.PortGivenFor);
        model.TypedPort("2222");
        Assert.AreEqual("100.80.1.3", model.Target.PortGivenFor);
        Assert.AreEqual(HostKeyRule.TakeNew, model.HostKeyRule);

        // AskForTheConnection at port 22 keeps "22" in the field.
        var plain = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remote, linux: true);
        plain.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        plain.AskForTheConnection();
        Assert.AreEqual("22", plain.Port);

        // MUST #3 regression: a kept connection on a public IP moved to a hub-reported private IP keeps recordPort
        // even after a Known-key check succeeds, so opening fields and re-typing "2222" unchanged STILL refuses TakeNew.
        var publicKept = new KeptConnections(Path.Combine(folder, "pub"));
        publicKept.Remember(new InstallTarget("203.0.113.10", "root", 2222) { PortGivenFor = "203.0.113.10" }, "web-box", Hub);
        var movedRemote = Answering();
        var moved = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, movedRemote, linux: true,
                                       keptConnections: publicKept);
        Assert.AreEqual(HostKeyRule.TakeNew, moved.HostKeyRule);
        moved.FleetSays(new MachineReach("100.80.1.3", "root", 2222));
        Assert.AreEqual("100.80.1.3", moved.Target.Host);
        Assert.AreEqual("203.0.113.10", moved.Target.PortGivenFor);
        Assert.IsFalse(moved.Target.Remote.PortIsOwners);
        Assert.AreEqual(HostKeyRule.Known, moved.HostKeyRule);
        Assert.IsTrue(await moved.CheckAsync());
        Assert.AreEqual(HostKeyRule.Known, movedRemote.Calls[0].HostKey);

        moved.AsksForTheMachine = true;
        moved.TypedPort("2222");
        Assert.IsFalse(moved.Target.Remote.PortIsOwners, "retyping 2222 after a Known check on moved IP must NOT promote port to owner-given");
        Assert.AreEqual(HostKeyRule.Known, moved.HostKeyRule);
        Assert.IsTrue(await moved.CheckAsync());
        Assert.AreEqual(HostKeyRule.Known, movedRemote.Calls[1].HostKey);
    }

    // ------------------------------------------------------------ Security Rule 3: Keeps(target)

    /// <summary>Security Rule 3 (<c>MachineChecksModel.keeps</c>, 23 November 2026 M1). Bug: a non-<c>root</c> SSH user
    /// from the hub's record (such as <c>fleet</c>) is persisted into <see cref="KeptConnections"/> after a successful
    /// check, allowing a compromised hub to poison saved credentials used by root jobs.</summary>
    [TestMethod]
    public async Task SecurityRule3_hub_non_root_user_is_never_persisted_into_KeptConnections()
    {
        var kept = new KeptConnections(folder);
        var checks = new ServerChecksStore(folder);
        var remote = Answering();

        var model = new ServerOpsModel("hub-box", Hub, MachineCheckout.Hub, remote, linux: true,
                                       keptConnections: kept, checksStore: checks);
        model.FleetSays(new MachineReach("100.80.1.2", "fleet", 22));

        Assert.IsFalse(model.Keeps(model.Target));
        Assert.IsFalse(ServerOps.Keeps(new InstallTarget("100.80.1.2", " fleet "), "fleet "), "whitespace must not bypass Keeps");
        Assert.IsTrue(await model.CheckAsync());
        Assert.IsNotNull(checks.Read("hub-box", Hub), "checklist contains no credential and is still cached");
        Assert.IsNull(kept.Target("hub-box", Hub), "hub-supplied non-root user must NEVER be saved to KeptConnections");

        // Re-entering the hub's non-root user "fleet" unchanged in open fields must STILL refuse to persist it.
        model.AskForTheConnection();
        model.User = "fleet";
        Assert.IsFalse(model.Keeps(model.Target));
        Assert.IsTrue(await model.CheckAsync());
        Assert.IsNull(kept.Target("hub-box", Hub));

        // Entering a different user chosen by the owner IS persisted.
        model.AskForTheConnection();
        model.User = "admin";
        Assert.IsTrue(model.Keeps(model.Target));
        Assert.IsTrue(await model.CheckAsync());
        Assert.AreEqual("admin", kept.Target("hub-box", Hub)?.User);

        // Switching back to the hub's connection restores the guard for "fleet".
        model.UseTheFleetsConnection();
        Assert.IsFalse(model.Keeps(model.Target));

        // A hub-supplied root user IS persisted.
        var rootModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remote, linux: true,
                                           keptConnections: kept, checksStore: checks);
        rootModel.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        Assert.IsTrue(rootModel.Keeps(rootModel.Target));
        Assert.IsTrue(await rootModel.CheckAsync());
        Assert.AreEqual("root", kept.Target("web-box", Hub)?.User);
    }

    /// <summary>MUST #2 regression: mutating the connection mid-flight (for example switching to
    /// <see cref="ServerOpsModel.UseTheFleetsConnection"/> while an owner-entered check runs, or editing the user while
    /// a hub-record check runs) must NEVER promote the hub's port to <see cref="HostKeyRule.TakeNew"/> and must NEVER
    /// persist a hub non-<c>root</c> user into <see cref="KeptConnections"/>.</summary>
    [TestMethod]
    public async Task In_flight_connection_mutation_never_bypasses_Security_Rules_2_or_3()
    {
        // Case A: start CheckAsync on owner-entered admin@100.80.1.3:2200, then switch to hub's fleet@100.80.1.3:2222 while in flight.
        var keptA = new KeptConnections(Path.Combine(folder, "inflight-a"));
        var remoteA = new BlockingRemote();
        var modelA = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remoteA, linux: true, keptConnections: keptA);
        modelA.FleetSays(new MachineReach("100.80.1.3", "fleet", 2222));
        modelA.AskForTheConnection();
        modelA.User = "admin";
        modelA.TypedPort("2200");
        Assert.AreEqual(HostKeyRule.TakeNew, modelA.HostKeyRule);

        var taskA = modelA.CheckAsync();
        await remoteA.Started.Task;
        modelA.UseTheFleetsConnection();
        Assert.AreEqual(2222, modelA.Target.Port);
        Assert.AreEqual(HostKeyRule.Known, modelA.HostKeyRule);

        remoteA.Release.SetResult(StandInRemote.Said(Printed.Checklist));
        Assert.IsTrue(await taskA);

        Assert.AreEqual(2222, modelA.Target.Port, "in-flight completion must not clobber the new fleet connection");
        Assert.IsNull(modelA.Target.PortGivenFor, "completion of 2200 must NEVER promote hub's 2222 to owner-given");
        Assert.AreEqual(HostKeyRule.Known, modelA.HostKeyRule, "hub's 2222 must remain Known");
        Assert.IsFalse(modelA.Keeps(modelA.Target), "hub's fleet user must stay unpersisted");
        Assert.AreEqual("admin", keptA.Target("web-box", Hub)?.User, "only the owner-entered target that ran may be kept");

        // Case B: start CheckAsync on hub's fleet@100.80.1.3:22 (mayKeep = false), edit User to "admin" mid-flight.
        var keptB = new KeptConnections(Path.Combine(folder, "inflight-b"));
        var remoteB = new BlockingRemote();
        var modelB = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, remoteB, linux: true, keptConnections: keptB);
        modelB.FleetSays(new MachineReach("100.80.1.3", "fleet", 22));
        var taskB = modelB.CheckAsync();
        await remoteB.Started.Task;
        modelB.AskForTheConnection();
        modelB.User = "admin";

        remoteB.Release.SetResult(StandInRemote.Said(Printed.Checklist));
        Assert.IsTrue(await taskB);
        Assert.IsNull(keptB.Target("web-box", Hub), "check launched with hub non-root user must NEVER persist into KeptConnections");
    }

    // ------------------------------------------------------------ ReachResolution

    /// <summary>Bug: <see cref="ReachResolution"/> lets a hub access record overwrite a kept connection, ignores the
    /// machine/row/vault lookup order in <see cref="ReachResolution.HeldRecord"/>, or fails to enforce the 3 security
    /// rules during resolution.</summary>
    [TestMethod]
    public void ReachResolution_precedence_prefers_kept_then_fleet_record_then_owner_entered()
    {
        var keptTarget = new InstallTarget("100.80.1.3", "admin", 2200, BecomeRoot: true) { PortGivenFor = "100.80.1.3" };
        var hubRecord = new MachineReach("100.80.1.3", "fleet", 2222);
        var ownerTarget = new InstallTarget("100.80.1.3", "deploy", 2201, BecomeRoot: true) { PortGivenFor = "100.80.1.3" };

        // 1. Kept wins over hub record and owner-entered.
        var fromKept = ReachResolution.Resolve("web-box", linux: true, kept: keptTarget, fleetRecord: hubRecord, ownerEntered: ownerTarget);
        Assert.AreEqual(ReachSource.Kept, fromKept.Source);
        Assert.AreEqual("admin", fromKept.Target.User);
        Assert.AreEqual(2200, fromKept.Target.Port);
        Assert.AreEqual(HostKeyRule.TakeNew, fromKept.HostKeyRule);
        Assert.IsTrue(fromKept.KeepsConnection);

        // 2. Without kept, hub record applies all 3 security rules.
        var fromFleet = ReachResolution.Resolve("web-box", linux: true, kept: null, fleetRecord: hubRecord, ownerEntered: ownerTarget);
        Assert.AreEqual(ReachSource.FleetRecord, fromFleet.Source);
        Assert.AreEqual("fleet", fromFleet.Target.User);
        Assert.AreEqual(2222, fromFleet.Target.Port);
        Assert.AreEqual(HostKeyRule.Known, fromFleet.HostKeyRule, "hub non-22 port must use Known");
        Assert.IsFalse(fromFleet.KeepsConnection, "hub non-root user must not be persisted");
        Assert.IsTrue(fromFleet.AsksForItsPort);
        Assert.IsNull(fromFleet.ConnectionWords);

        // 3. Without kept or hub record, owner-entered resolves while still respecting recordPort and recordUser.
        var fromOwnerUnchanged = ReachResolution.Resolve("web-box", linux: true, kept: null, fleetRecord: new MachineReach("100.80.1.3"),
                                                         ownerEntered: new InstallTarget("100.80.1.3", "fleet", 2222) { PortGivenFor = "100.80.1.3" },
                                                         recordPort: "2222", recordUser: "fleet");
        Assert.AreEqual(ReachSource.OwnerEntered, fromOwnerUnchanged.Source);
        Assert.IsNull(fromOwnerUnchanged.Target.PortGivenFor, "re-entering recordPort unchanged strips PortGivenFor");
        Assert.AreEqual(HostKeyRule.Known, fromOwnerUnchanged.HostKeyRule);
        Assert.IsFalse(fromOwnerUnchanged.KeepsConnection, "re-entering recordUser unchanged still refuses persistence");

        var fromOwnerFresh = ReachResolution.Resolve("web-box", linux: true, kept: null, fleetRecord: new MachineReach("100.80.1.3"),
                                                     ownerEntered: ownerTarget, recordPort: "2222", recordUser: "fleet");
        Assert.AreEqual(ReachSource.OwnerEntered, fromOwnerFresh.Source);
        Assert.AreEqual(HostKeyRule.TakeNew, fromOwnerFresh.HostKeyRule);
        Assert.IsTrue(fromOwnerFresh.KeepsConnection);

        // 4. Nothing on record says NothingOnRecord.
        var none = ReachResolution.Resolve("web-box", linux: true, fleetRecord: new MachineReach("100.80.1.3"));
        Assert.AreEqual(ReachSource.None, none.Source);
        Assert.AreEqual(ServerOps.NothingOnRecord("web-box"), none.ConnectionWords);

        // 5. HeldRecord lookup order: machines list first, then server row, then vault own server (only for hub).
        var hubRow = Entry("hub-box", hub: true, address: "100.80.1.2", accessJson: "{\"ssh\":{\"user\":\"root\",\"port\":2200}}");
        var fromMachines = ReachResolution.HeldRecord(hubRow, [new MachineAccess("hub-box", "100.80.1.2", "fleet", 2222)],
                                                      () => new OwnServer("hub-box", "100.80.1.2", "root", 22));
        Assert.AreEqual((int?)2222, fromMachines?.Port, "machines list takes precedence over server row");
        var fromRow = ReachResolution.HeldRecord(hubRow, [], () => new OwnServer("hub-box", "100.80.1.2", "root", 22));
        Assert.AreEqual((int?)2200, fromRow?.Port, "server row takes precedence over vault own record");
        var hubNoRow = Entry("hub-box", hub: true, address: "100.80.1.2");
        var fromOwn = ReachResolution.HeldRecord(hubNoRow, [], () => new OwnServer("hub-box", "100.80.1.2", "fleet", 22));
        Assert.AreEqual("fleet", fromOwn?.User, "hub server falls back to vault OwnServer");
        var workerNoRow = Entry("web-box", hub: false, address: "100.80.1.3");
        var ownCalled = false;
        var workerHeld = ReachResolution.HeldRecord(workerNoRow, [], () => { ownCalled = true; return new OwnServer("web-box", "100.80.1.3", "root", 22); });
        Assert.IsNull(workerHeld);
        Assert.IsFalse(ownCalled, "OwnServer must only be queried for the hub's own server");

        // 6. Live ServerOpsModel initialized from KeptConnections is not overwritten by a later FleetSays.
        var kept = new KeptConnections(folder);
        kept.Remember(keptTarget, "web-box", Hub);
        var model = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, Answering(), linux: true, keptConnections: kept);
        model.FleetSays(hubRecord);
        Assert.AreEqual(ReachSource.Kept, model.Resolution.Source);
        Assert.AreEqual("admin", model.Target.User);
        Assert.AreEqual(2200, model.Target.Port);
    }

    // ------------------------------------------------------------ Login refusal & PasswordOnce enrollment

    /// <summary>Bug: <see cref="RemoteFailure.LoginRefused"/> during <see cref="ServerOpsModel.CheckAsync"/> is
    /// swallowed as <see cref="InstallErrorKind.NoChecklist"/>, fails to distinguish keys-only vs password-accepting
    /// servers, loops forever when <c>sudo</c> keeps asking for a password (MUST #6), leaves caller passwords uncleared
    /// on validation/exception/cancellation (MUST #4), drops <see cref="HostKeyRule.Known"/>, or weakens Rule 3.</summary>
    [TestMethod]
    public async Task Login_refusal_sets_NeedsLogin_and_PasswordOnce_enrollment_clears_secrets_stops_sudo_loop_and_enforces_rules()
    {
        // Keys-only refusal.
        var keysOnlyRemote = Answering((_, _) => new RemoteResult(null, "", "", RemoteFailure.LoginRefused) { LoginWays = ["publickey"] });
        var keysOnly = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, keysOnlyRemote, linux: true);
        keysOnly.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        Assert.IsFalse(await keysOnly.CheckAsync());
        Assert.IsTrue(keysOnly.NeedsLogin);
        Assert.AreEqual(LoginPromptKind.KeysOnly, keysOnly.LoginNeeded);
        Assert.AreEqual(ServerCheck.KeysOnly("100.80.1.3"), keysOnly.Failure);

        // Password-accepting refusal, wrong password (keeps NeedsLogin), right password (clears NeedsLogin), and Rule 3 preserved for hub "fleet".
        var kept = new KeptConnections(Path.Combine(folder, "pw-rule3"));
        var keyEnrolled = false;
        var enrollRemote = new StandInRemote((call, _) =>
        {
            if (call.Login is RemoteLogin.PasswordOnce)
            {
                if (!keyEnrolled)
                {
                    keyEnrolled = true;
                    return StandInRemote.Failed(RemoteFailure.LoginRefused);
                }
                return StandInRemote.Said(PasswordOnce.KeyAdded + "\n" + PasswordOnce.SudoMark + "nopasswd");
            }
            if (call.Program == PasswordOnce.WorksProgram)
                return StandInRemote.Said(PasswordOnce.KeyWorks);
            if (!keyEnrolled)
                return new RemoteResult(null, "", "", RemoteFailure.LoginRefused) { LoginWays = ["publickey", "password"] };
            return StandInRemote.Said(Printed.Checklist);
        });

        var model = new ServerOpsModel("hub-box", Hub, MachineCheckout.Hub, enrollRemote, linux: true, keptConnections: kept);
        model.FleetSays(new MachineReach("100.80.1.2", "fleet", 22));
        Assert.IsFalse(await model.CheckAsync());
        Assert.IsTrue(model.NeedsLogin);
        Assert.AreEqual(LoginPromptKind.PasswordOrKey, model.LoginNeeded);
        Assert.AreEqual(ServerCheck.KeyRefused("100.80.1.2"), model.Failure);

        var wrong = "wrong-pw".ToCharArray();
        Assert.IsFalse(await model.EnrollWithPasswordAsync(wrong, AppPublicLine));
        Assert.IsTrue(wrong.All(c => c == '\0'), "wrong password buffer must be wiped");
        Assert.IsTrue(model.NeedsLogin, "wrong password must keep NeedsLogin true so the owner can retry");

        var right = "good-pw".ToCharArray();
        Assert.IsTrue(await model.EnrollWithPasswordAsync(right, AppPublicLine));
        Assert.IsTrue(right.All(c => c == '\0'), "accepted password buffer must be wiped");
        Assert.IsFalse(model.NeedsLogin);
        Assert.IsNull(model.Failure);
        Assert.IsTrue(await model.CheckAsync());
        Assert.IsNull(kept.Target("hub-box", Hub), "enrollment + check on hub non-root user must STILL enforce Rule 3");

        // MUST #6: Ready(KeepsPassword: true) stops with a clear message instead of claiming success and looping forever.
        var sudoLoopRemote = new StandInRemote((call, _) =>
            call.Program == PasswordOnce.WorksProgram
                ? StandInRemote.Said(PasswordOnce.KeyWorks)
                : StandInRemote.Said(PasswordOnce.KeyAdded + "\n" + PasswordOnce.SudoMark + "password"));
        var sudoLoopModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, sudoLoopRemote, linux: true);
        sudoLoopModel.FleetSays(new MachineReach("100.80.1.3", "admin", 22));
        var sudoPw = "sudo-pw".ToCharArray();
        Assert.IsFalse(await sudoLoopModel.EnrollWithPasswordAsync(sudoPw, AppPublicLine));
        Assert.IsTrue(sudoPw.All(c => c == '\0'));
        Assert.IsFalse(sudoLoopModel.NeedsLogin, "KeepsPassword=true must clear NeedsLogin to break infinite sudo loop");
        Assert.AreEqual(ServerOps.SudoRequiresPassword("admin", "100.80.1.3"), sudoLoopModel.Failure);

        // MUST #4: password wiped on validation refusal (appPublicLine == ""), exception, and cancellation.
        var badArgPw = "wipe-on-arg".ToCharArray();
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => model.EnrollWithPasswordAsync(badArgPw, ""));
        Assert.IsTrue(badArgPw.All(c => c == '\0'), "validation error must still wipe password");

        var throwingModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker,
                                               new StandInRemote((_, _) => throw new IOException("broken pipe")), linux: true);
        throwingModel.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        var excPw = "wipe-on-exc".ToCharArray();
        Assert.IsFalse(await throwingModel.EnrollWithPasswordAsync(excPw, AppPublicLine));
        Assert.IsTrue(excPw.All(c => c == '\0'));
        Assert.IsFalse(throwingModel.Busy);

        var cancelModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker,
                                             Answering((_, _) => StandInRemote.Failed(RemoteFailure.Canceled)), linux: true);
        cancelModel.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        using var cts = new CancellationTokenSource();
        cts.Cancel();
        var cancelPw = "wipe-on-cancel".ToCharArray();
        await Assert.ThrowsExactlyAsync<OperationCanceledException>(() => cancelModel.EnrollWithPasswordAsync(cancelPw, AppPublicLine, cts.Token));
        Assert.IsTrue(cancelPw.All(c => c == '\0'));
        Assert.IsFalse(cancelModel.Busy);

        // Policy consistency (SHOULD #9): NoAnswer on private IP during enrollment carries PolicyPlace.
        var policy = new ServerCheck.PolicyPlace("https://login.tailscale.com/admin/acls", Tool: false);
        var policyModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker,
                                             Answering((_, _) => StandInRemote.Failed(RemoteFailure.NoAnswer)),
                                             linux: true, policy: policy);
        policyModel.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        Assert.IsFalse(await policyModel.EnrollWithPasswordAsync("pw".ToCharArray(), AppPublicLine));
        Assert.IsNotNull(policyModel.Failure);
        StringAssert.Contains(policyModel.Failure, "https://login.tailscale.com/admin/acls");

        // Security check: PasswordOnce enrollment on hub non-22 port or non-Linux server STILL enforces HostKeyRule.Known.
        var guardedRemote = Answering((_, _) => StandInRemote.Failed(RemoteFailure.HostKeyUnknown));
        var hubPortModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, guardedRemote, linux: true);
        hubPortModel.FleetSays(new MachineReach("100.80.1.3", "root", 2222));
        var pw = "secret-pw".ToCharArray();
        Assert.IsFalse(await hubPortModel.EnrollWithPasswordAsync(pw, AppPublicLine));
        Assert.IsTrue(pw.All(c => c == '\0'));
        Assert.AreEqual(HostKeyRule.Known, guardedRemote.Calls[0].HostKey, "enrollment on hub non-22 port must use Known");
        Assert.AreEqual(ServerOps.TypeItsPort("100.80.1.3"), hubPortModel.Failure);
        Assert.IsTrue(hubPortModel.NeedsPort);

        var macEnrollRemote = Answering((_, _) => StandInRemote.Failed(RemoteFailure.HostKeyUnknown));
        var macEnrollModel = new ServerOpsModel("mac-box", Hub, MachineCheckout.MacWorker, macEnrollRemote, linux: false);
        macEnrollModel.FleetSays(new MachineReach("100.80.1.4", "owner", 22));
        var macPw = "secret-pw".ToCharArray();
        Assert.IsFalse(await macEnrollModel.EnrollWithPasswordAsync(macPw, AppPublicLine));
        Assert.IsTrue(macPw.All(c => c == '\0'));
        Assert.AreEqual(HostKeyRule.Known, macEnrollRemote.Calls[0].HostKey, "enrollment on non-Linux server must use Known");
        Assert.AreEqual(ServerCheck.HostKeyUnknown("100.80.1.4", firstRun: false), macEnrollModel.Failure);
        Assert.IsFalse(macEnrollModel.NeedsPort);
    }

    /// <summary>Bug: <see cref="ServerOpsModel.EnrollWithKeyAsync"/> leaks private key bytes, passphrase, or sudo
    /// password on success, refusal, validation failure, exception, or cancellation, fails to enforce
    /// <see cref="HostKeyRule.Known"/>, or loops when sudo requires a password on every command.</summary>
    [TestMethod]
    public async Task EnrollWithKeyAsync_wipes_all_secret_buffers_on_every_path_and_enforces_host_key_rule()
    {
        static RemoteLogin.KeyOnce MakeKey(out byte[] keyBytes, out char[] pass)
        {
            keyBytes = Encoding.UTF8.GetBytes("-----BEGIN OPENSSH PRIVATE KEY-----\nexample-key-material\n-----END OPENSSH PRIVATE KEY-----\n");
            pass = "key-passphrase".ToCharArray();
            return new RemoteLogin.KeyOnce(keyBytes, pass);
        }

        // 1. Success path: wipes keyBytes, pass, and sudoPassword; clears NeedsLogin and Failure.
        var okRemote = new StandInRemote((call, _) =>
            call.Program == PasswordOnce.WorksProgram
                ? StandInRemote.Said(PasswordOnce.KeyWorks)
                : StandInRemote.Said(PasswordOnce.KeyAdded + "\n" + PasswordOnce.SudoMark + "root"));
        var okModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, okRemote, linux: true);
        okModel.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        var key1 = MakeKey(out var kb1, out var p1);
        Assert.IsTrue(await okModel.EnrollWithKeyAsync(key1, null, AppPublicLine));
        Assert.IsTrue(kb1.All(b => b == 0), "key bytes must be zeroed on success");
        Assert.IsTrue(p1.All(c => c == '\0'), "passphrase must be cleared on success");
        Assert.IsFalse(okModel.NeedsLogin);
        Assert.IsNull(okModel.Failure);

        // 2. Refusal path (LoginRefused): keeps NeedsLogin true and wipes all secret buffers.
        var refusedModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker,
                                              Answering((_, _) => StandInRemote.Failed(RemoteFailure.LoginRefused)), linux: true);
        refusedModel.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        var key2 = MakeKey(out var kb2, out var p2);
        var sudo2 = "sudo-pw".ToCharArray();
        Assert.IsFalse(await refusedModel.EnrollWithKeyAsync(key2, sudo2, AppPublicLine));
        Assert.IsTrue(kb2.All(b => b == 0) && p2.All(c => c == '\0') && sudo2.All(c => c == '\0'));
        Assert.IsTrue(refusedModel.NeedsLogin);

        // 3. Non-root sudo refused without sudo password switches LoginNeeded to SudoPassword.
        var sudoNeededRemote = new StandInRemote((_, _) => StandInRemote.Said(PasswordOnce.SudoMark + "refused"));
        var sudoNeeded = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, sudoNeededRemote, linux: true);
        sudoNeeded.FleetSays(new MachineReach("100.80.1.3", "admin", 22));
        var key3 = MakeKey(out var kb3, out var p3);
        Assert.IsFalse(await sudoNeeded.EnrollWithKeyAsync(key3, null, AppPublicLine));
        Assert.IsTrue(kb3.All(b => b == 0) && p3.All(c => c == '\0'));
        Assert.AreEqual(LoginPromptKind.SudoPassword, sudoNeeded.LoginNeeded);

        // 4. Validation failure (appPublicLine == ""): throws ArgumentException AND still wipes all 3 buffers.
        var key4 = MakeKey(out var kb4, out var p4);
        var sudo4 = "wipe-me".ToCharArray();
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => okModel.EnrollWithKeyAsync(key4, sudo4, ""));
        Assert.IsTrue(kb4.All(b => b == 0) && p4.All(c => c == '\0') && sudo4.All(c => c == '\0'),
                      "validation refusal must still wipe key, passphrase, and sudoPassword");

        // 5. Exception from IRemote: wipes all 3 buffers and resets Busy.
        var excModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker,
                                          new StandInRemote((_, _) => throw new IOException("socket reset")), linux: true);
        excModel.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        var key5 = MakeKey(out var kb5, out var p5);
        var sudo5 = "wipe-exc".ToCharArray();
        Assert.IsFalse(await excModel.EnrollWithKeyAsync(key5, sudo5, AppPublicLine));
        Assert.IsTrue(kb5.All(b => b == 0) && p5.All(c => c == '\0') && sudo5.All(c => c == '\0'));
        Assert.IsFalse(excModel.Busy);

        // 6. Cancellation: rethrows OperationCanceledException, wipes all 3 buffers, and resets Busy.
        var cancelModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker,
                                             Answering((_, _) => StandInRemote.Failed(RemoteFailure.Canceled)), linux: true);
        cancelModel.FleetSays(new MachineReach("100.80.1.3", "root", 22));
        using var cts = new CancellationTokenSource();
        cts.Cancel();
        var key6 = MakeKey(out var kb6, out var p6);
        var sudo6 = "wipe-cancel".ToCharArray();
        await Assert.ThrowsExactlyAsync<OperationCanceledException>(() => cancelModel.EnrollWithKeyAsync(key6, sudo6, AppPublicLine, cts.Token));
        Assert.IsTrue(kb6.All(b => b == 0) && p6.All(c => c == '\0') && sudo6.All(c => c == '\0'));
        Assert.IsFalse(cancelModel.Busy);

        // 7. HostKeyRule.Known enforced on both non-Linux server and hub-supplied non-22 port.
        var macRemote = Answering((_, _) => StandInRemote.Failed(RemoteFailure.HostKeyUnknown));
        var macModel = new ServerOpsModel("mac-box", Hub, MachineCheckout.MacWorker, macRemote, linux: false);
        macModel.FleetSays(new MachineReach("100.80.1.4", "owner", 22));
        var key7 = MakeKey(out var kb7, out var p7);
        Assert.IsFalse(await macModel.EnrollWithKeyAsync(key7, null, AppPublicLine));
        Assert.IsTrue(kb7.All(b => b == 0) && p7.All(c => c == '\0'));
        Assert.AreEqual(HostKeyRule.Known, macRemote.Calls[0].HostKey);
        Assert.AreEqual(ServerCheck.HostKeyUnknown("100.80.1.4", firstRun: false), macModel.Failure);

        var hubPortRemote = Answering((_, _) => StandInRemote.Failed(RemoteFailure.HostKeyUnknown));
        var hubPortModel = new ServerOpsModel("web-box", Hub, MachineCheckout.LinuxWorker, hubPortRemote, linux: true);
        hubPortModel.FleetSays(new MachineReach("100.80.1.3", "root", 2222));
        var key8 = MakeKey(out var kb8, out var p8);
        Assert.IsFalse(await hubPortModel.EnrollWithKeyAsync(key8, null, AppPublicLine));
        Assert.IsTrue(kb8.All(b => b == 0) && p8.All(c => c == '\0'));
        Assert.AreEqual(HostKeyRule.Known, hubPortRemote.Calls[0].HostKey);
        Assert.AreEqual(ServerOps.TypeItsPort("100.80.1.3"), hubPortModel.Failure);
        Assert.IsTrue(hubPortModel.NeedsPort);
    }
}
