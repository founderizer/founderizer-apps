# The Windows build machines at Azure

Three x64 Windows machines at Azure, one for each builder lane of the Windows app, so that no lane waits for another
lane's hold and no build runs on the Mac's shared test line. `cloud.sh` makes and drives them with the verbs of
`../vm.sh`, over SSH. The Mac's ARM64 VM (`../README.md`) stays for the ARM64 runs and for the pictures of the Windows
11 look (these machines run Windows Server, whose look, fonts and title bar are not Windows 11's).

## The machines

| Lane | Work | Machine | Resource group | Region | Size |
| --- | --- | --- | --- | --- | --- |
| 1 | setup pages | `fz-build-1` | `fz-build-1-rg` | `northeurope` | `Standard_D8s_v6`: 8 vCPUs, 32 GB, x64 |
| 2 | cards | `fz-build-2` | `fz-build-2-rg` | `francecentral` | `Standard_D8s_v6` |
| 3 | T1a | `fz-build-3` | `fz-build-3-rg` | `swedencentral` | `Standard_D8s_v6` |

One machine in each region, because the subscription's quota is 10 vCPUs in each region. Lane 2 was planned in
`westeurope`, which refused every resource of the deployment on 23 November 2026 ("The selected region is currently not
accepting new customers"); `spaincentral` then refused Azure's auto-shutdown (no `Microsoft.DevTestLab/schedules`
there), after its what-if had passed. Nothing was made in either. Each machine has: Windows Server 2025 Datacenter with
Desktop Experience (licence included, Gen2, Trusted launch with Secure Boot and a vTPM), a Premium SSD of 128 GB (P10),
a NIC, a static public IPv4 address (Standard), a network `10.71.<lane>.0/24` with a network security group, Azure's
auto-shutdown at 01:00 Madrid time (`Romance Standard Time`; it deallocates the machine), and one role assignment for
its idle rule (below). Every resource has the tags `temporary=false`, `build=windows` and `lane=<lane>`. `machine.json`
is the whole list.

## Cost

Azure's retail list prices in EUR, pay-as-you-go, read on 23 November 2026 (`prices.azure.com`): Windows licence
included. While a machine is deallocated, only its disk and its address cost.

| Lane | Region | While it runs, per hour | Disk, per month (always) | Address, per month (always) | A month at the expected hours (240 h: 8 hours a day) |
| --- | --- | --- | --- | --- | --- |
| 1 | northeurope | 0.7334 | 17.69 | 3.29 | 196.99 |
| 2 | francecentral | 0.7523 | 21.41 | 3.29 | 205.25 |
| 3 | swedencentral | 0.7146 | 19.46 | 3.29 | 194.25 |
| all | | 2.2003 | 58.56 | 9.86 | 596.49 |

The address is 0.0045 an hour (3.29 a month of 730 hours). The role assignment and the auto-shutdown cost nothing. A
machine that runs every hour of a month costs about 545 to 575; the night's shutdown and the idle rule keep it far from
that.

## Use it

```
export FZ_AZURE_TENANT=<the tenantId that `az account list --all` gives for the subscription that pays>
app/windows/vm/cloud/cloud.sh 1 start              # start lane 1's machine; wait for SSH and builder's desktop; read back that no crash report leaves it
app/windows/vm/cloud/cloud.sh 1 build              # from your worktree: send its app/ sources, then the x64 build, signed with the machine's test key
app/windows/vm/cloud/cloud.sh 1 test               # send the sources again, then Founderizer.Windows.Tests
app/windows/vm/cloud/cloud.sh 1 test --tester      # Core.Tests and Windows.Tests with -p:FounderizerTester=true: the tester code's tests
app/windows/vm/cloud/cloud.sh 1 build --proofs     # the proofs' build into C:\fz\out\x64-proofs
app/windows/vm/cloud/cloud.sh 1 desktop 'Start-Process explorer.exe -ArgumentList C:\fz\out\x64-proofs\Founderizer.App.exe'
app/windows/vm/cloud/cloud.sh 1 picture /tmp/window.png
app/windows/vm/cloud/cloud.sh 1 keys tab tab ret ctrl-a
app/windows/vm/cloud/cloud.sh 1 run 'dotnet --list-sdks'    # run reads first (no crash leaves the lane); fix runs with no read
FZ_VM_USER=<session> app/windows/vm/cloud/cloud.sh 1 hold      # the machine is this session's until release
FZ_VM_USER=<session> app/windows/vm/cloud/cloud.sh 1 release
app/windows/vm/cloud/cloud.sh 1 stop               # deallocate it when the work no longer needs it
app/windows/vm/cloud/cloud.sh list                 # each lane's machine and its power state
```

- `test` gives the tests `FOUNDERIZER_TPM_TESTS` from Azure's own fact of the machine (its vTPM, which `make` and
  `start` read into `tpm` in the machine's folder): 1 with a vTPM, 0 without. The owner key's tests that depend on the
  machine fail when it is not set, so a run elsewhere sets it by hand (the Mac's ARM64 VM has a TPM: 1).
- `FZ_AZURE_TENANT` is set in the session's shell, never in a file of the repository. `make`, `start`, `stop`,
  `status` and `list` need it (they call Azure); the SSH verbs do not.
- `sync` (and `build` and `test`, which sync first unless `--no-sync`) sends the files of the worktree of the current
  folder (or of the worktree that `sync <worktree>` names) as they are now, committed or not: the tracked and the new
  files that git does not ignore (each new one is named before it goes), under `app/windows`, `app/vectors`,
  `app/Localization`, `app/Sources`, `app/ios/Sources` and `app/Tests/FleetOwnerAPITests/Fixtures` (the owner API's
  catalog, which `Founderizer.Core.Tests` embeds). They go to `C:\fz\src` as `app/` has them
  (`C:\fz\src\windows\Founderizer.Windows`, the paths of the Mac's VM); a removed file goes.
  `C:\fz\src\SOURCE.txt` names the worktree, the commit and the count of changed files, and `build` and `test` print it
  first; `build` also prints `dotnet --version`, and `test` ends a test that hangs for 30 minutes
  (`--blame-hang-timeout`). The pictures' scripts (`../pictures/*.ps1`) also go to `C:\fz\setup`.
- **Which files compile again.** MSBuild compiles a project, or copies a file with `PreserveNewest`, only when the file
  is newer than its output. So `sync` does not take the times of the Mac: a file with the same bytes as the file in
  `C:\fz\src` keeps the time that it has there, and each other file (changed, put back or new) gets the machine's time
  at the sync. A changed file is then newer than each build before the sync: also a file with an old time (`cp -p`,
  `rsync -a`, a tarball, `mv`), a file that was edited while the machine compiled, and a file from another worktree. A
  project with no changed file does not compile again. `sync` prints the count of the changed and new files. A kept
  time that is after the time of the sync (from a clock that went back, or a time of the Mac from an older `cloud.sh`)
  becomes the time of the sync, and `sync` prints their count: else a later change, which gets the time of its sync,
  is older than the copy in `bin`, and `PreserveNewest` does not copy it. Such a time can be on a copy in `bin` too,
  so `sync` then also removes each `bin` and `obj`. A path over 260 characters goes through the
  prefix `\\?\`, which .NET in PowerShell 5.1 needs for it; on a machine whose PowerShell refuses that prefix, `sync`
  says so, and such a path stops the sync. The rule does not see three things: a build by `run` or `desktop` whose
  `dotnet` or `testhost` does not name `C:\fz\src` (below), a machine's clock that goes back by less than the time
  since the last sync, and a file that a command changed in `C:\fz\src` on the machine and then put back with its old
  time. After one of them, remove the mark (below) and sync again.
- **A sync and a build do not overlap.** `build` and `test` write `C:\fz\src\.building-<process>`, with the start of
  their PowerShell process, and remove it at their end, also after an error. A sync stops while that process lives
  ("a build of cloud.sh still runs on C:\fz\src ...: sync again after its end"), and gives the mark back. A file of a
  run that was killed names a process that is gone, or another process with the same id (another start, or a start
  that the sync cannot read: a run of `cloud.sh` is a process of builder, whose start it reads): the sync removes it
  and goes on. A sync also stops while `dotnet.exe` or `testhost.exe` runs with `C:\fz\src` (or `C:/fz/src`) in its
  command line: a compile or a test that went on after its PowerShell ended (an SSH connection that broke), or a
  command of `run` that names a path in `C:\fz\src` (`build` and `test` name their project by its full path). The
  nodes of MSBuild and `VBCSCompiler`, which stay after a build, name no source and do not stop it. One that a killed
  run left ends with `run 'Stop-Process -Id <id>'`. A process whose command line the sync cannot read does not stop
  it: a process of another user, or a task of `desktop` with a higher token while the SSH session has a lower one. In
  the other direction, `build` and `test` stop when the mark is not there ("the last sync did not end, or a sync runs
  now: sync again"): a sync removes the mark at its start and writes it at its end, so a sync that stopped can leave
  a mix of two worktrees in `C:\fz\src`, with no `SOURCE.txt`; and a sync by an older `cloud.sh` deletes the mark too.
  So `C:\fz\out\SOURCE.txt` never names an empty source. A sync removes the mark before it looks for runs, and a run
  writes its file before it looks for the mark, so a sync and a run that start at the same time do not both go on.
- **`bin` and `obj`** stay only when the mark `C:\fz\src\.synced-from` says that the last sync ended, set the times by
  this rule and came from the same worktree (its path on the Mac). Without it, `sync` first removes each `bin` and `obj`
  under `C:\fz\src\windows`, of all projects, through the prefix `\\?\`: a junction or a link in them goes, not what
  it points to, and a read-only file loses that mark first. The times alone do not cover two cases: a sync
  by an older `cloud.sh`, which takes the Mac's times, so that a DLL in `bin` can be newer than the sources that it was
  not built from (its robocopy deletes the mark), and a file that another worktree's build left in `bin` and that this
  worktree does not make (for example a file of `vectors/*.json` that only the other worktree has). To start clean
  from the same worktree: `run 'Remove-Item C:\fz\src\.synced-from'`, then `sync`. A removal that fails names
  `dotnet build-server shutdown` (MSBuild's nodes and VBCSCompiler) and a testhost that a killed test run left.
- **What also stays on a machine, from any worktree:** `C:\fz\out\x64` and `C:\fz\out\x64-proofs`
  (`C:\fz\out\SOURCE.txt` names the source of the last `build` of each, or says that it did not end),
  `C:\fz\setup\*.ps1` (a sync removes none), `%LOCALAPPDATA%\Founderizer` (the store of the app), and the TPM keys of a
  test run that was killed before it deleted them.
- **Two sessions on one lane** need `hold`, each of them, before the first `sync`: `sync`, `build`, `test` and `run` do
  not read the hold. Two syncs at once mix the sources of both (a sync does not stop for another sync), and a sync
  stops the other session's work only while that session's `build` or `test` runs.
- **Start the app through explorer**, as above: a command of `desktop` is a scheduled task with builder's full token
  (measured: High), so an app that it starts directly runs elevated, which no person's start does. Started through
  explorer, the app has builder's limited token (measured: "limited", Medium), as on a person's PC.
- `run`, `copy`, `desktop`, `picture`, `hold` and `release` are `vm.sh`'s own, with `FZ_VM_DIR`, `FZ_VM_HOST` and
  `FZ_VM_PORT` set for the machine. `screen` is `picture`: a machine at Azure has no QEMU display, and boot diagnostics
  (Azure's pictures of the screen) stay off. `keys` sends Windows' own key events in builder's desktop session
  (`keys.ps1`, as proof A's Azure typer does): QEMU's key names as `vm.sh keys` takes them, or a chord (`ctrl-a`,
  `alt-f4`, `shift-tab`). No value of a secret goes through `keys`: proof A's hidden prompt has its own path.
- A verb of SSH that finds the machine deallocated (its idle rule, the night, or `stop`) says so: run `start`.
- Each make, start, stop and change of address is a line of `$FZ_CLOUD_HOME/lane-<lane>/record.log` on the Mac.

## What a machine is

| Part | Value |
| --- | --- |
| User | `builder`: the built-in Administrator that Azure renames (its SID ends in -500), with Admin Approval Mode (`FilterAdministratorToken` 1), so builder's own desktop (explorer) and what it starts have a user's limited token; an administrator's rise has no question (`ConsentPromptBehaviorAdmin` 0, as on proof A's PC: nobody can press it). SSH has the full token, and so has a scheduled task of the desktop session (`desktop`): measured on `fz-build-2` after a restart, with no `LocalAccountTokenFilterPolicy` |
| Sign-in | Automatic, after each start, with a password that the setup made in the machine (an LSA secret); it never leaves the machine, and nothing needs it |
| SSH | Windows' own OpenSSH server, the key of this Mac only (`$HOME/.ssh/founderizer-windows-vm`, the key of the Mac's VM), from this Mac's public address only: the network security group's one inbound rule and Windows' firewall rule. No Remote Desktop: no rule for it, and Windows takes no such connection (`fDenyTSConnections` 1). When the Mac's address changes, `start` puts the new one in both rules, through Azure |
| Host key | New, made by the setup (the image's keys are the same on every machine of the image); the setup reads it and Azure's run command brings it back; `known_hosts` on the Mac holds it before the first SSH connection, and a key that is not there is refused (never taken on its first use) |
| .NET | SDK 10.0.404 for x64, the SDK of the release builds (T1a's `release/global.json`), checked against Microsoft's SHA-512 (`install-sdk.ps1`). `cloud.sh` stops when `release/global.json` names another SDK |
| Screen | 1920 x 1080 at 100 % (`display.ps1`; Azure's console starts at 1024 x 768). No graphics card: WARP draws, as in the Mac's VM |
| Updates | Windows applies none by itself (`patchMode` Manual, no automatic updates), so no restart comes in a run; `hold` also pauses Windows Update, as in the Mac's VM. They are applied by hand: below |
| Defender | No scan on each read in `C:\fz`, builder's NuGet folders and `C:\Program Files\dotnet`, for the builds' speed |
| Secrets | None. No GitHub key: the sources come from the builder's worktree on the Mac. No key or token is stored |
| Idle rule | `idle.ps1`, a task of SYSTEM every 10 minutes and at each start: the machine is in use while an SSH connection is open or `dotnet`, `MSBuild`, `testhost` or `VBCSCompiler` runs. After 2 hours with neither (counted from the last use or the last start), the machine deallocates itself through Azure's API with its own managed identity: the token comes from Azure's metadata service for that one call and is written nowhere, and the identity's one role is DevTest Labs User at the scope of this VM (read, start, restart and deallocate this VM; nothing else exists at that scope). A hold does not keep a machine up. Each deallocation is a line of `C:\ProgramData\fz-cloud\idle.log` |
| Night | Azure's auto-shutdown deallocates each machine at 01:00 Madrid time, also during a run: `start` brings it back |
| Crash reports | None leave the machine, and no dump stays: Windows Error Reporting and Windows' diagnostic data are off by Windows' own machine policies, and the two services of the diagnostic data are stopped and Disabled, which `setup.ps1` sets; `make` and each `start` read them, with the other ways out (`../no-reports.ps1`), and fail at a fault ("No crash reports", below) |

## No crash reports

No lane sends a crash of any test to Microsoft, and none keeps a dump of one: a test build or a test host can crash too.
From 25 to 28 November 2026 lane 3 uploaded the crash reports of the proofs' app, each about a second after its crash,
and lane 2 those of a test host (`testhost.exe` of `Founderizer.Core.Tests`, six on 28 November; one of them named
`bad_module_info`, whose `TargetAppId` and event 1026 name `testhost.exe`). The image's own consent is `DefaultConsent`
4, "all data", in `HKLM\SOFTWARE\Microsoft\Windows\Windows Error Reporting\Consent`, with no policy: so Windows Error
Reporting (WER) sent each report, and was set to send the dump when Microsoft's server asked for it, with no question.
These are our own build machines, so the settings are for the whole machine.

**What `setup.ps1` sets** (machine policies, each a REG_DWORD, under `HKLM\SOFTWARE\Policies\Microsoft`):

| Value | Set to | Why |
| --- | --- | --- |
| `Windows\Windows Error Reporting\Disabled` | 1 | "Disable Windows Error Reporting": **the one wall**. With it, WER makes no report at all (measured below) |
| `Windows\Windows Error Reporting\Consent\DefaultConsent` | 1 | "Always ask before sending data". **No second wall**: it did not stop an upload (phase B below). It stays as a harmless extra |
| `Windows\Windows Error Reporting\Consent\DefaultOverrideBehavior` | 1 | "Ignore custom consent settings", so that no other consent value comes before the one above. The same: no wall |
| `Windows\DataCollection\AllowTelemetry` | 0 | "Allow diagnostic data" at "Diagnostic data off": Windows' own diagnostic data (DiagTrack) can carry an app's crash event, which WER's policy does not cover. Windows Server takes 0 |
| `Windows Defender\Spynet\SubmitSamplesConsent` | 2 | Defender's "Send file samples when further analysis is required" at "Never send". Windows' default (1, "send safe samples automatically") lets Defender upload an unsigned test build that it does not know: the program's code. Cloud protection stays on for detection: it still sends file hashes and metadata, not files. "Never send" also turns off Defender's block at first sight, which needs samples |
| `Windows Defender\Features\DisableCoreService1DSTelemetry` | 1 | "Turn on telemetry for Defender core service" off. Defender's core service (`MDCoreSvc`, `MpDefenderCoreService.exe`) sends its own telemetry to `mobile.events.data.microsoft.com`, which `AllowTelemetry` and the two services below do not cover (lane 1, below). Its configuration service (ECS, `ecs.office.com`) stays on: it brings Defender's fixes |

And the two services of Windows' diagnostic data are stopped, with their start Disabled, on each edition: `DiagTrack`
(Connected User Experiences and Telemetry) and `dmwappushservice` (WAP Push Message Routing Service). A start that is
Disabled lets no program and no trigger start a service; only a change of the start can. With dmwappushservice off,
the sync of device management (MDM, such as Intune) stops: no machine here is enrolled. `AllowTelemetry` 0 alone did
not keep the diagnostic data off the network: DiagTrack still looked up its addresses (lanes 3 and 1, 29 November
2026: "The services of the diagnostic data", below).

**What each read holds** (`../no-reports.ps1`, over SSH; it changes nothing, and a statement that fails stops it with
no "clean" line), and a fault fails the verb:

- the values above, with `AllowTelemetry` at or below the edition's lowest level: 0 on Windows Server, Enterprise and
  Education (an edition that the read does not know gets 1, and a 0 there is kept). Other editions take 0 as 1
  ("Required"), which still holds app-crash events: there the level is 1 (the local VM, Windows 11 Pro: `../README.md`);
- `DiagTrack` and `dmwappushservice` are Stopped, each with its start Disabled, on each edition: either one running, or
  with another start (Automatic, Manual), is a fault; a service that the edition does not have is none;
- Defender's own `SubmitSamplesConsent` (`Get-MpPreference`) is 2 too, so that a policy that Defender does not take,
  or a read that fails while its service is there, is a fault (its command: `Set-MpPreference -SubmitSamplesConsent
  NeverSend`); and while its core service is there, Defender's own `DisableCoreServiceTelemetry` is True, the same way
  (its command: `Set-MpPreference -DisableCoreServiceTelemetry $true`, then a restart of the machine, so that the core
  service starts with its telemetry off: `cloud.sh <lane> stop`, then `start`, because a `start` of a machine that runs
  restarts nothing). A platform that has the core service and not that setting is older than it: its fault names an
  update of Defender's platform, and no command;
- no just-in-time debugger: `Auto` is not 1 in `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AeDebug`, and the
  same under `WOW6432Node` (with `Auto` 1, Windows starts that debugger at each crash, before WER);
- for our programs (`Founderizer*.exe`: the app, the launcher and the setup; `testhost*.exe`; `dotnet.exe`; the lanes'
  control `fz-wer-control.exe`): no key at all under `Image File Execution Options` (one key for both registry views: a
  value written in one shows in the other, measured on lane 1) and under `SilentProcessExit` (both views). Either can
  start another program or write a dump at the program's end, also through a subkey with a path (`UseFilter`,
  `FilterFullPath`), and our programs need no entry;
- no local dump: no key `LocalDumps` under `...\Windows Error Reporting` in `HKLM` and in builder's `HKCU`, and no
  `DOTNET_DbgEnableMiniDump`, `DOTNET_EnableCrashReport` or their `COMPlus_` forms in the machine's, the user's or the
  session's own environment (the last has no command: remove it at its source, for example sshd's service value
  `Environment`, then restart the machine). The commands name builder's hive by its SID (`HKU\<SID>\...`), so that
  they also work as SYSTEM, through Azure's run command. Such a dump is a copy of the program's
  memory on the machine, which another program can send. `test` asks for no hang dump either: its
  `--blame-hang-timeout 30m` still ends a test that hangs, with `--blame-hang-dump-type none`;
- no agent of Azure that can send the Application log, whose events 1000, 1025 and 1026 hold an exception's message
  and stack: no Azure Monitor Agent, no Log Analytics agent (`HealthService`), no diagnostics extension (its services,
  its processes, and Azure's extensions in `C:\Packages\Plugins`). `machine.json` installs none.

A start that finds a fault sets nothing. Its line names each fault and the one command that closes each fault that a
command can close (an agent is removed by hand). Run it, then `start` again. For a machine made before 28 November 2026
it is as below; a machine that took the values of 28 November 2026 needs only its last five commands, those of 29
November 2026 (Defender's core service and the two services):

```
cloud.sh <lane> fix 'reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting" /v Disabled /t REG_DWORD /d 1 /f; reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting\Consent" /v DefaultConsent /t REG_DWORD /d 1 /f; reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting\Consent" /v DefaultOverrideBehavior /t REG_DWORD /d 1 /f; reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection" /v AllowTelemetry /t REG_DWORD /d 0 /f; reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet" /v SubmitSamplesConsent /t REG_DWORD /d 2 /f; reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows Defender\Features" /v DisableCoreService1DSTelemetry /t REG_DWORD /d 1 /f; Set-Service -Name DiagTrack -StartupType Disabled; Stop-Service -Name DiagTrack -Force; Set-Service -Name dmwappushservice -StartupType Disabled; Stop-Service -Name dmwappushservice -Force'
```

**Each verb that can start a program reads first:** `make`, `start`, `sync`, `build`, `test`, `run`, `desktop`,
`picture`, `keys` and `hold` (the last five through `vm.sh`), also on a machine that an older `cloud.sh`, Azure's own
start or a person started, and after a deallocation by the idle rule or the night. At a fault they refuse, and name the
command. Only `fix` runs a command with no read, for that command, and `copy`, `release`, `status` and `stop` start no
program on the machine. The mark `$FZ_CLOUD_HOME/lane-<lane>/no-reports-clean` on this Mac is only the record of the
last clean read: `make`, `start` and `stop` remove it, a failed read removes it, and nothing opens a verb because of it.
`vm.sh` reads the same way, with the same record in the VM's folder (`../README.md`); proof A's tools go through it.

Lanes 1, 2 and 3 have all of it since 28 November 2026 (lane 1 by the block of `setup.ps1` and by the failure line's
command, lanes 2 and 3 by the failure line's command; then a start read clean on each). So do the local build VM and
proof A's clean base (`../README.md`). What the read holds since 29 November 2026 (the two services and the telemetry of
Defender's core service): lanes 1 and 2 since that day (the failure line's command, then a read clean, and on lane 1 a
start too); lane 3 and the local VMs take it at their next start, whose failure line names the command. Proof A's PC at
Azure (`../proof-a/azure-pc-setup.ps1`) gets the same values from its setup, and `azure-pc-make.sh forward` reads them
(`vm.sh no-reports`) before any tool reaches it; at a fault it stops its forward, and the failure line gives the command
through Azure's run command.

**Microsoft's documents** (Microsoft Learn, read on 28 November 2026):

- "ErrorReporting Policy CSP", `DisableWindowsErrorReporting` (the policy `WerDisable_2` of `ErrorReporting.admx`):
  the key and the value `Disabled`; with the policy on, WER sends no problem information to Microsoft, and the policy
  comes before the older "Turn off Windows Error Reporting" and the user's own settings. "Windows Error Reporting and
  Windows diagnostics enablement guidance" turns WER on with the same value at 0.
- "ADMX_ErrorReporting Policy CSP": `WerDefaultConsent_2` gives four consent levels, and no default level that never
  sends (only "Customize consent settings" has a 0, for named event types only); `WerConsentOverride_2` makes the
  default consent come before every other consent setting. `DontSendAdditionalData` is not set: it only refuses
  Microsoft's requests for more data about a report, and with `Disabled` 1 there is no report.
- "Configure Windows diagnostic data in your organization": the levels and their `AllowTelemetry` values; "Diagnostic
  data off" sends no Windows diagnostic data and is only for Windows Server, Enterprise and Education; at "Required",
  crash metadata goes; the settings cover only the parts of Windows, not other programs.
- "Microsoft Defender Core service overview" (read on 29 November 2026): the service is part of Defender Antivirus on
  Windows Server 2019 and later, and uses `ecs.office.com/config/v1/MicrosoftWindowsDefenderClient` (ECS, its
  configuration) and `*.events.data.microsoft.com` (`mobile.events.data.microsoft.com/OneCollector/1.0`, its
  telemetry). The policies `Features\DisableCoreService1DSTelemetry` and `Features\DisableCoreServiceECSIntegration`
  at 1 turn each off, as `Set-MpPreference -DisableCoreServiceTelemetry` and `-DisableCoreServiceECSIntegration` do.
  Microsoft recommends the defaults: with the telemetry off, Microsoft sees less of Defender's own faults on these
  machines. ECS stays on here, because without it Defender's fixes wait for its updates.
- Windows Server 2025 has these policies: lane 1's own `C:\Windows\PolicyDefinitions\ErrorReporting.admx` holds them,
  and Windows' own `Get-WindowsErrorReporting` says `Disabled` once the policy is there (`Enabled` before).

**Measured on lane 1** (28 November 2026), with a control: a .NET program of three lines with no data, which ends once
by an unhandled exception and once by `Environment.FailFast`. "Sent" is read from each `Report.wer` (UTF-16): sent when
its `UploadTime` is above 0 or a `Response.` field is there; queued when it lies in a `ReportQueue` with neither; else
"may have been sent". The folder alone never decides.

| Phase | Values | Report folders | WER's events 1001 | Sent |
| --- | --- | --- | --- | --- |
| A | the three WER values, `ForceQueue` 1 | none | none | none |
| B | the consent values only, no `Disabled`, `ForceQueue` 1 | 2, in the archive | 4 | **2**, about 1 s after each crash, each with a fault bucket from Microsoft and no CAB (`Cab Id` 0) |
| C | the three WER values again, put back by the failure line's command, `ForceQueue` 1 | none | none | none |
| D | `Disabled` alone, with the image's `DefaultConsent` 4, `ForceQueue` 1 | none | none | none |
| E | all four values, put back by the failure line's command, no `ForceQueue` | none | none (of any program) | none |

So `Disabled` 1 is the one wall: with it Windows makes no report, also with the image's `DefaultConsent` 4. The consent
values did not stop the upload of a report in an SSH session, and `ForceQueue` 1 did not hold it in the queue. With
`Disabled` 1 only the local events 1000 (Application Error) and 1025 or 1026 (.NET Runtime) stay in the Application
log. The two reports of phase B (the control's name, version and exception, no data of ours) went to Microsoft; their
two archive folders were removed then (an archive entry is the record of a send, and is no longer removed). No later
run removes `Disabled` again.

**A DNS lookup check is no proof of "no send".** The DNS cache, read after each phase, showed no lookup of WER's
addresses, also in phase B, when two reports went. So the proof stays on the report folders, their upload times and
the events 1001; DNS and connection lines are a second witness that never decides. No local record shows what
DiagTrack sends; the DNS client's log shows when it looks up its addresses (below).

**The services of the diagnostic data** (29 November 2026). On lane 3, with the DNS client's log on
(`Microsoft-Windows-DNS-Client/Operational`), Windows' own processes looked up `v20.events.data.microsoft.com` after a
crash of a test, and earlier `mobile.events.data.microsoft.com`, with `Disabled` 1 and `AllowTelemetry` 0; the app and
its browsers looked up no name. Microsoft's "Connection endpoints for Windows 11 Enterprise" (read on 29 November 2026)
names the Connected User Experiences and Telemetry component (DiagTrack) as the user of `v10.events.data.microsoft.com`
and `self.events.data.microsoft.com`. Measured on lane 1 with the same log. Each window: the log on and empty, a lookup
of `fz-dns-control.events.data.microsoft.com` by a PowerShell of the window (the read's own control: each window found
it), the test crash of the control of no data (an unhandled exception and `Environment.FailFast`; no WER report folder
and no event 1001 in any window), a read of `../no-reports.ps1`, and the DNS read at the window's end. The windows of 15
minutes or more also read that no other run reached the machine in them (its boot, the marks of a sync and of a build,
and the hold on this Mac); a first run of them was void, because another session's build and test ran on the lane in it.

| Window | DiagTrack; dmwappushservice | Lookups of `*.events.data.microsoft.com` (events 3006) |
| --- | --- | --- |
| 5.5 minutes, before the fix (started 2.5 minutes after the boot) | Running, Automatic; Stopped, Manual | none |
| 5.5 minutes, right after the fix (the failure line's command) | Stopped, Disabled; Stopped, Disabled | none |
| 5.5 minutes, after a stop and a start | Stopped, Disabled, from the boot; the same | none |
| 15 minutes, the image's own state (started 1.5 minutes after the boot) | Running, Automatic; Stopped, Manual | **DiagTrack's svchost (`svchost -k utcsvc`, its one service): `v10.events.data.microsoft.com` and `v20.events.data.microsoft.com`, 33 s after the test crash** |
| 15 minutes, after the fix | Stopped, Disabled; Stopped, Disabled | none by an svchost. **Defender's core service (`MpDefenderCoreService.exe`, the service `MDCoreSvc`): `mobile.events.data.microsoft.com`, 30 minutes after the boot**, with its configuration `ecs.office.com` in the same second: most probably the service's own cycle, not the test crash (13 minutes before) |
| 25 minutes from the boot (26 minutes in all: it ended before the core service's cycle, so it does not show the policy at work), after the core service's telemetry is off too (its policy alone: Defender took it) | Stopped, Disabled; Stopped, Disabled | after the test crash, none. At the boot, before it: Defender's core service, `mobile.events.data.microsoft.com`, once, 9 s after the boot, the first boot after the policy (no `ecs.office.com`) |
| 50 minutes from a boot (the window holds the boot), after the core service's fault: the policy and Defender's value off, the failure line's command, then the stop and the start that the fault names | Stopped, Disabled; Stopped, Disabled | **none, by any process**. The control is in it: the core service looked up its configuration `ecs.office.com` 6 minutes after the boot |

So the process that lane 3 saw (`v20.events.data.microsoft.com`) is DiagTrack, which does not look up at each crash
(none in the first window). With both services stopped and Disabled no svchost looked up `*.events.data.microsoft.com`
in the three windows after the fix. But Defender's core service did (`mobile.events.data.microsoft.com`, the name that
lane 3 saw earlier): its telemetry is not Windows' diagnostic data, and Microsoft documents its own policy (above). With
the policy `Features\DisableCoreService1DSTelemetry` 1, which Defender took (its own `DisableCoreServiceTelemetry`
True), no process looked up `*.events.data.microsoft.com` in the 25 minutes after the test crash; but that window ended
26 minutes after the boot, before the core service's own cycle (30 minutes after the boot in the window before it), and
held no `ecs.office.com`. The window from a boot to 50 minutes holds the core service's own `ecs.office.com` lookup (6
minutes after the boot) and no lookup of `*.events.data.microsoft.com` by any process: from a boot, the policy keeps the
core service's telemetry off the network. The other lookups of the windows were Windows Update (`wuauserv`, and Delivery
Optimization, `DoSvc`), the certificate lists (`CryptSvc`), the push notifications (`WpnService`,
`client.wns.windows.com`), the proxy search (`WinHttpAutoProxySvc`, `wpad`), Defender's cloud protection (`MsMpEng`:
`wdcp.microsoft.com`, `reflector.defender.microsoft.com`), the settings endpoint `settings-win.data.microsoft.com`
(`taskhostw`), the device sign-in `login.live.com` and `pti.store.microsoft.com` (short-lived processes), and at the
boot the time service, the network check, Edge's updater (`msedge.api.cdp.microsoft.com`, `config.edge.skype.com`) and
the Start menu (`officeclient.microsoft.com`, `odc.officeapps.live.com`): none is Windows' diagnostic data (below).

**Known limit.** The first start of the core service after the policy can still look up
`mobile.events.data.microsoft.com`: on Windows Server 2025 (Defender platform 4.18.26100.4) the first boot after the
policy did, once, 9 s after the boot; a later boot did not (the 50-minute window, where the policy was off for 25 s
only, in a boot whose core service had started with it). Most probably that lookup sends what the service held from a
boot with its telemetry on; the log cannot show whether a send follows (a lookup is no proof of a send). As a rule it
comes before any build or test of that boot, but not always: after an update of Defender's platform, the core service
can start again while the machine runs. Only a block of that service's network (a firewall rule for
`MpDefenderCoreService.exe`) would end it, and that also ends its configuration (ECS), which brings Defender's fixes:
not done here.

**How to read the DNS client's log.** The DNS client's own service (`Dnscache`, in an svchost) writes the events 3009
to 3020 and 1016 of each lookup, also of a lookup that another process makes; only the events 3006 ("DNS query is
called") and 3008 come from the process that looks up. So a count by process over all events names an svchost for
each lookup: count the events 3006 only, and name an svchost by the services in its process (`Win32_Service` by its
process id).

**What still goes out after these settings** (Microsoft's documents above, and "Manage connections from Windows
operating system components to Microsoft services"):

- Windows' own services that are not diagnostic data: Windows Update and Delivery Optimization (applied by hand,
  "Windows' updates" below), the push notifications (`client.wns.windows.com`), Microsoft Defender's cloud protection
  (file hashes and metadata, not files: its sample submission is "Never send", and `C:\fz` and the .NET folders are not
  scanned) and the configuration of its core service (ECS, `ecs.office.com`; its telemetry is off), SmartScreen, the
  time service, the network check, the certificate checks, the settings endpoint `settings-win.data.microsoft.com`
  (Microsoft: it uploads no diagnostic data), and the device sign-in `login.live.com`;
- what other programs send by their own settings, which Windows' policies do not cover: Microsoft Edge and its updater,
  and the .NET SDK's own telemetry (the SDK's commands, and the stack of a crash of the SDK itself, not of our
  program): `build` and `test` turn it off (`DOTNET_CLI_TELEMETRY_OPTOUT`), but a `dotnet` command of `run` does not
  unless it sets that variable; and what the app and the Windows App SDK send by themselves (the app's own piece);
- Azure's own VM agent talks to the Azure host (the run command), and the idle rule calls Azure's API to deallocate
  the machine; neither ships the event log.

**Not proved:** proof A's PC at Azure (none exists now), a crash of a program in builder's desktop session (the control
ran over SSH), a crash of the real test host or of the app with every value set, what DiagTrack sent at
`AllowTelemetry` 0 before the two services were off (no local record shows it, only its lookups), and a window of the
DNS client's log longer than 50 minutes from a boot.

## Make a machine

`cloud.sh <lane> make --what-if` reads and checks: the subscription by its name in `FZ_AZURE_TENANT`'s tenant (never
the CLI's default), the providers, the size in the region (x64, Gen2, Trusted launch, Premium SSD) and the quota of
its family, and Azure's what-if of the deployment; nothing is made. The what-if does not see every refusal (it passed
`spaincentral`, whose deployment then refused the auto-shutdown before it made anything). `cloud.sh <lane> make` does
the same checks, then the deployment (the admin password that Azure needs at the start is random and goes on the
deployment's standard input only), the setup (`setup.ps1`, by Azure's run command as SYSTEM), the wait for SSH after
its restart, the SDK and the screen. `--size <size>` takes another x64 size where `Standard_D8s_v6` is refused (for
example `Standard_D8as_v6`; the subscription has no quota for the Dsv5 family). Do not change `cloud.sh` while it
runs: bash reads a script while it runs it.

A machine is removed with `az group delete -n fz-build-<lane>-rg --subscription <the subscription's id> --yes` (its group
holds all of it), then its deployments at the subscription, which keep the Mac's address in their parameters:

```
for d in $(az deployment sub list --subscription <id> --query "[?starts_with(name, 'fz-build-<lane>-')].name" -o tsv); do
    az deployment sub delete -n "$d" --subscription <id>
done
```

and then its folder `$FZ_CLOUD_HOME/lane-<lane>` on the Mac.

## Windows' updates

Windows applies no update by itself, so that no restart comes in the middle of a build or a proof. The area session
applies them once a month, after Microsoft's monthly updates (the second Tuesday), on each machine that no session
holds: `cloud.sh <lane> start`, then Azure's one-time install of the critical and security updates, with a restart when
an update needs one, then `cloud.sh <lane> stop`:

```
az vm install-patches -g fz-build-<lane>-rg -n fz-build-<lane> --subscription <id> --maximum-duration PT2H \
    --reboot-setting IfRequired --classifications-to-include-win Critical Security
```

A machine that was deallocated for the whole month gets them at its next start, before its first build.

## Measured, 23 November 2026

| Step | Time |
| --- | --- |
| `make`: the deployment, the setup and its restart, the SDK, the screen | about 6 minutes (the deployment about 3.5, the setup about 1, the SDK about 1) |
| `build` (sync of about 4 MB, then the x64 publish and its signature; the first build of the machine, with NuGet's restore) | 56 to 61 s |
| `test --no-sync`: Founderizer.Windows.Tests | 27 to 28 s; 47 passed, 3 skipped (Tailscale's own tests: no Tailscale on the machine), 0 failed |
| `stop` / `start` (with the wait for SSH and builder's desktop) | 62 s / 74 s |
| the idle rule's deallocation (its call, as SYSTEM, with the machine's identity) | 25 s from its start to "VM deallocated"; Azure's activity log names the machine's identity as the caller |
| the tokens on `fz-build-2`, after a restart with no `LocalAccountTokenFilterPolicy` | SSH: full (High, `Get-Process -IncludeUserName` works); a task of `desktop`: full (High); builder's explorer: limited (Medium); the app started by a task of `desktop`: full; the app started through explorer: limited |

Two faults that the first make found, fixed in `setup.ps1`:

- **The image's SSH host keys are the same on every machine.** Windows Server 2025's image at Azure holds host keys made
  when Microsoft built it (12 November 2026): `fz-build-1` and `fz-build-3` gave the same fingerprint. So the setup makes
  new ones before it sends the key back through Azure's run command. The same fault was in proof A's
  `../proof-a/azure-pc-setup.ps1`, which has the same fix now.
- **Windows' page "Send diagnostic data to Microsoft"** covered the whole desktop at the first sign-in, over the app's
  window. Windows' own policy turns it off (`DisablePrivacyExperience` 1), with the diagnostic data "Required only"
  (`AllowTelemetry` 1), the smaller of the page's two choices; since 28 November 2026 `AllowTelemetry` is 0 ("No crash
  reports"). Nobody answered the page. Proof A's
  `../proof-a/azure-pc-setup.ps1` has the same policy now.

**The time with the image's host key, as it was.** Lanes 1 and 3 were made before that fix: lane 1 ran with the image's
host key from 20:40:43 to 20:52:36 UTC, lane 3 from 20:48:23 to 20:53:48 UTC (each got new keys through Azure's run
command then; lane 2 was made with the fix). In that time a host that holds the image's key could have stood in for the
machine on the network path from the Mac. What went over SSH then: on both, the make's own steps (the ready check,
`install-sdk.ps1` and its run, `display.ps1`); on lane 1 also the sources, twice (the folders of `sync` at origin/main
c04aee9ec with this piece's own files; among them `app/vectors/makers/agent_sharing.py`, which the public copy leaves out
because it imports an unpublished Teams file, and which holds only test keys from fixed labels), the output of one
build and one test run, two pictures of the privacy page, `keys.ps1` with Alt+F4, and the privacy policy's command. No
key, password or token went: SSH's sign-in proves the Mac's key with a signature that is good for that session only,
and the key stays on the Mac; the build's test signing key was made in the machine, not exportable, and stayed there.
A stand-in could have read those sources and given false outputs: lane 1's build and test results of that time came
again on lanes 2 and 3, each with its own new key.

**The machines against `setup.ps1`.** Lane 2 was made with it, then changed by hand on 23 November at 21:22 UTC to its
present form (no `LocalAccountTokenFilterPolicy`, `fDenyTSConnections` 1). Lanes 1 and 3 still have
`LocalAccountTokenFilterPolicy` 1 and Windows' Remote Desktop not refused (the network security group refuses it); at
their first start, before a build:

```
cloud.sh <lane> run "Remove-ItemProperty -Path HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System -Name LocalAccountTokenFilterPolicy; Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Type DWord -Value 1"
```

## Files

| File | What |
| --- | --- |
| `cloud.sh` | the tool: make, start, stop, status, list, sync, build, test, and vm.sh's run, copy, desktop, picture, screen, keys, hold, release |
| `machine.json` | the deployment of one machine (subscription scope: its resource group and all in it) |
| `setup.ps1` | the machine's setup, once, by Azure's run command: SSH, sign-in, UAC, power, Defender, the idle rule, no crash reports |
| `../no-reports.ps1` | the read of each `make` and `start` (and of `vm.sh`): whether a crash can leave the machine or leave a dump of it |
| `idle.ps1` | the idle rule |
| `install-sdk.ps1` | the exact .NET SDK for x64 |
| `display.ps1` | the screen of builder's desktop session |
| `keys.ps1` | keys in builder's desktop session |
