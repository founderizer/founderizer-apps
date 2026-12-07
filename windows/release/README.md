# The release of Founderizer for Windows: the build, the install and the update

Slice 1.6 of `~/dev/founderizer-plans/windows-app-plan.md`, the lane "Windows screens" of
`~/dev/founderizer-plans/windows-app-release-design.md` (its sections 4, 5 and 8). The library's part, the manifest
and the download, is `Founderizer.Core/ReleaseManifests.cs` and `Founderizer.Core/WindowsUpdate.cs`.

Nothing here draws an element on the owner's screen: the setup and the launcher have no window, the update runs under
the hood, and what they did is in `update.log`.

## The build: `build-release.ps1`

The Windows computer runs it on `main`'s tip, for ARM64 and x64:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File build-release.ps1 -Source C:\fz\src\windows -Version 0.2.3 -Build 23
```

For each kind of PC it publishes the app (`Founderizer.App.exe`, self-contained with JIT, not packaged) and the
launcher (`Founderizer.exe`, one trimmed file of about 14 MB), writes `build.json` with the version, the build number
and the kind of PC, signs every `.exe` and `.dll`, and writes:

| File | What it is |
| --- | --- |
| `Founderizer-<version>-<arch>.zip` | the build, for the channel: the app's files, the launcher and `build.json` |
| `Founderizer-Setup-<version>-<arch>.exe` | the setup: the launcher with that zip inside (`-p:BuildZip=`); a tester build's, from pass 2, with the zip's signed manifest too |
| `builds.json` | each file's name, size and SHA-256, for the Mac's release job |

It signs with the build VM's test certificate (`vm/setup/build-window.ps1` makes it) or with `-Thumbprint`. Azure
Artifact Signing (plan decision D2) takes that step's place, with a timestamp, once the owner's identity check is done.
`-Proofs` makes the proofs' build; `-Reuse` packs the last publish again with a new version and build number, only
with `-Proofs`, for every kind of build (a release would pack an older stage under a new number). The setup of a
`-Reuse` build carries the new version in its version resource, and the files in its zip keep the version of the
publish that made them. Every build has the first run's welcome page: one variable of the script gives
`FounderizerWelcome` its value, and the build stops when the built `Founderizer.App.dll` says another one.

Each of our `.exe` and `.dll` files and each setup carries the version in its version resource, which Windows shows
in the file's Properties, a crash report and Task Manager: the product version `<version>+<build>` (`0.2.0-beta+70000`),
and the file version from the numbers at the start of the version, four numbers of 0 to 65535 (`0.2.0.0`; the build
number is not one of them, because it can be above 65535). A version with no such start, or with a number above 65535
or of six digits or more, gives `0.0.0.0`. The build stops when one of the files that it published, or a setup, says
another version.

## The two kinds: signed and tester

A tester build is a build made with `-Tester` (`-p:FounderizerTester=true`, rule 20 of
`~/dev/founderizer-plans/windows-app-plan-v2.md`, section 4, and its piece T1); every other build is a signed build
and says `-p:FounderizerTester=false`, in all three publishes. A tester build signs no file, its `build.json` says
`"tester": true`, its stages are `stage-tester-<arch>` and its files go to `<Out>\<version>-<build>-tester\`. Each
of its projects compiles with `TESTER`, which only that switch gives (`../Directory.Build.props`: a variable
`FounderizerTester` makes no tester build, and `TESTER` from anywhere else stops the build). Only a tester build has
`Founderizer.Core.TesterManifest`: the first line of a tester manifest, `founderizer-windows-tester-1`, the line of
`tester-key.pub` as the constant `KeyLine` (`Founderizer.Core.csproj` makes it from the file when the build is made),
and the tester channel's folder, `downloads/tester/`.

**Two passes.** The tester signer signs the manifest of each zip between them (`app/release-windows-tester.py`, which
runs both):

```powershell
build-release.ps1 -Source C:\fz\src\windows -Version 0.2.0 -Build 101 -Tester                              # pass 1
build-release.ps1 -Source C:\fz\src\windows -Version 0.2.0 -Build 101 -Tester -Manifests C:\fz\manifests   # pass 2
```

- **Pass 1** makes the zips and `builds.json`, and no setup: a tester setup with no manifest installs nothing.
- **Pass 2** has the same `-Source`, `-Version`, `-Build`, `-Arch` and `-Out`, and no `-Reuse`. It publishes, zips and
  removes no build: it takes each zip of pass 1 as it is (the size and the SHA-256 that pass 1's `builds.json` names),
  opens it again for the checks of its bytes, and stops when a zip is not there or changed. `<folder>\windows-<arch>.json`
  is the channel's file as the web host serves it (one JSON object, with the nine fields and the signature); its
  version, build, kind of PC, size and SHA-256 must be the zip's, and its `hold` false. The setup carries the zip
  exactly once, as it is (an embedded resource, and no compression in the single file), and the channel's file beside
  it (`-p:BuildManifest`, the resource `manifest.json`). Pass 2 writes `builds.json` again: each zip with the same size
  and SHA-256, and the setups.

The build checks the kind by the built bytes (T1's test 2). `read-constants.cs` (a .NET file-based program, which the
release SDK runs) reads `BuildKind.Tester`, `FirstRunSwitch.Welcome` and `Proofs.On` from `Founderizer.App.dll`, and
the build stops when one is not what its command line asked; `builds.json` says the three as the built file says them.
The `Founderizer.App.dll` of a build with no proofs names no `GetEnvironmentVariable`. No file of a signed build, and
not its setup, holds the tester's first line, its key or `downloads/tester/`, in UTF-8 or UTF-16, and its launcher
holds no BouncyCastle and no type of `Founderizer.Core` (the launcher takes `Founderizer.Core` in both kinds, and the
trimmer takes it out of a signed one; the script reads two of Core's type names, `$coreNames`, and a tester launcher
must hold both, so the check cannot go stale). A tester build's `Founderizer.Core.dll` and its launcher hold the first line and the key of `tester-key.pub`, its
setup holds them and its manifest's signature outside the zip, and none of our own files or its setup has a signature.
No build starts while a variable whose name starts with `Founderizer` (with no regard to case, so the proofs'
`FOUNDERIZER_UPDATE_*` too) or one named `DefineConstants` is set for the machine, the user or the build's process.

**What a tester build checks** (T1, "What a tester build checks", points 2 and 3). Its setup has no signature to
check, so `Setup.Run` under `TESTER` checks the tester manifest that it carries (`manifest.json`, from
`-p:BuildManifest`): the signature of the tester key, this kind of PC and no hold, the zip's size and SHA-256, the
unpack with the manifest's version, build and kind of PC, and `"tester": true` in the build
(`Founderizer.Install/TesterMark.cs`). A tester setup with no manifest installs nothing. It installs nothing where a
folder of `builds\` is no tester build, and asks that again just before it writes a pointer. Its update reads
`downloads/tester/windows-<arch>.json` with the same key (`Updater` under `TESTER`), and takes a tester build, or a
build with no mark only when each of its `.exe` and `.dll` files carries the signature of its own `Founderizer.App.exe`
(the move to the signed build, by `Publisher.Refusal`). `Publisher.cs`, `BuildFiles.cs` and the signed kind's methods
do not change.

**The cases of the tester setup** (`../vm/release-proofs/tester-cases.py --lane <n>`, on a lane that its caller holds
and synced). It makes an Ed25519 key pair of its run in a temporary folder, which no commit holds, and builds a tester
build with `-p:FounderizerTesterKeyFile` (the public half in place of `tester-key.pub`; only this check sets it, and a
variable of that name stops the build). Both guards must refuse that build: this script's check of the built bytes
(`-Tester -Proofs -Reuse` over its stage) and `app/release-windows-tester.py`'s `check_constants` and `check_zip`. Then
five setups must refuse (a held manifest; another kind of PC; a move manifest with a build that has no mark; a build
with no mark; a `build.json` that names another build), each with its line in `update.log` and no build in `builds\`;
the good setup installs, and the removal takes it away; and WER's values of this user for the app's own names are as
before the first setup: a setup that installs nothing takes back the value that its own start set
(`CrashReports.TakeBack`), the removal takes the recorded ones, and a value that was there before stays. The user's
install folder and WER values of another run are kept before and put back after. At its end the key's two halves go.

**The tests of the tester code run only in a tester build.** The compiler leaves the `TESTER` code out of every other
build, so `TesterManifestTests` (`Founderizer.Core.Tests`) and `TesterMarkTests` (`Founderizer.Windows.Tests`) compile
only with `-p:FounderizerTester=true`, and no run of `ship.py` runs a C# test. So a change of a file that has `TESTER`
code, or of what that code calls, runs both test projects with the switch on a Windows lane before its push
(`../README.md`, "Build and test"; `../vm/cloud/README.md`, `cloud.sh <lane> test --tester`).

## The SDK and the lock files

- **One exact SDK on each release machine:** the one of `global.json` in this folder (10.0.404, with no roll forward;
  its .NET runtime, 10.0.15, is the one that each self-contained build carries). `build-release.ps1` runs every
  `dotnet` command in this folder, so the muxer takes that SDK or none. It stops when the SDK is not installed, when
  its runtime is before 10.0.14 (GHSA-p3jp-9v83-76w9), or when its runtime is not `FounderizerReleaseRuntime` of
  `../Directory.Build.props`. A new release SDK changes both lines and the lock files in one commit, and
  `vm/setup/install-dotnet.ps1 -Version <SDK>` installs it.
- **This Mac's tests are not a release.** They run with the Mac's own .NET 10 SDK, under `../global.json` (any 10.0
  SDK) or none, and restore without locked mode.
- **One locked restore before the publishes** (`dotnet restore --locked-mode --force` of the app and the launcher,
  with all of their projects): a lock file that does not match its project, or a package whose hash is not the one of
  its lock file, stops the build. The publishes then restore nothing (`--no-restore`): a publish's own restore gives
  its one runtime (`-r`) to every project of the graph, and the libraries' lock files name none, so each project
  declares its runtimes itself (the app, the launcher and `Founderizer.Install`: `win-arm64;win-x64`). `--force`, so
  that NuGet reads each lock file again also in a folder that an earlier build restored (no "no-op" restore).
- **The lock files are the same on each SDK.** The SDK adds its own package, Microsoft.NET.ILLink.Tasks, to each
  project that it trims or checks for trimming, at the version of its own runtime, and a lock file names it.
  `../Directory.Build.props` gives every SDK the release SDK's version of it (`FounderizerReleaseRuntime`). So a
  restore on this Mac, which has another SDK, changes no lock file, and a lock file that it writes for a new package
  is the release machine's too.

## The install: `Founderizer.Install`, `Founderizer.Launcher`

```
%LOCALAPPDATA%\Programs\Founderizer\
  Founderizer.exe            the launcher: the Start menu entry starts it
  builds\<build>\            each build, whole, never changed after its check
  current, previous          one build number each, written to a new file and moved over the old one
  next                       a checked build that waits for its first start
  failed                     the builds that ended before their first good start: none is taken again
  updates\<build>-<id>\      one download, removed at its end
  update.log                 one line for each step of the setup, the launcher and the update
```

- **The setup** checks its build as an update is checked, puts it in `builds\<build>`, writes `current`, the
  launcher, the Start menu entry (with the app's identity `Founderizer.Founderizer`, which the running app takes too,
  so that a pin of its window pins the launcher) and the entry of Windows' list of installed apps (under
  `HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\Founderizer`), and starts the app with the launcher's
  start, in its own process, so that the right to come to the front that Windows gave it for the press that started it
  (Run anyway) goes on to the app's first window, while no click or key goes to another window. When its build is not
  the one that a start goes to (a newer build stays, or waits for its first start), and when it passes a launcher that
  waits for a new build (it then writes nothing), it starts the launcher at the top of the folder, and passes the right
  to it. Its manifest asks for the user's own rights (`asInvoker`): no step needs an administrator.
- **The launcher** starts the build of `current`, or a waiting `next` build. It waits for the new build's first good
  start (its window drew, and the store read its folder: the event `Local\Founderizer.GoodStart.<build>`) or for its
  end, and when it ended first, keeps it in `failed` and starts the build of `current` again. Each wait ends on an
  event, never on a clock. At a start with no build running, it removes the download folders and every build folder
  that `current` and `next` do not name.
- **The removal** (`Founderizer.exe --uninstall`, the entry's `UninstallString`) ends the app, removes both entries,
  the builds, the downloads and the files of the folder, and, once it has ended, its own file and the folder (Windows
  PowerShell waits for its end). It keeps `%LOCALAPPDATA%\Founderizer`, the store and the device key: a setup run
  later reads with the same key and no new code, as the iPhone keeps its key in its keychain when the app is deleted,
  and Remove on the owner's Mac is what ends the PC's access.

## The update: `Founderizer.Windows/Update`

The app of an installed build reads the channel at its first good start and every hour after, sooner after a read
that failed (60, 300 and 900 seconds), with the library's `WindowsUpdate.ReadAsync`. A newer build that is offered and
not in `failed` goes through four checks, each of which removes its download folder and changes nothing else when it
refuses:

1. The library: the manifest's fields, its Ed25519 signature by a key of this build, the kind of PC, a newer build
   number, the Windows version; then the download's size and SHA-256.
2. The unpack (`BuildUnpack`): each entry's name is checked before the first byte is written (no `..`, no root, no
   `:`, no device name, no part that ends with a dot or a space), the build holds one `Founderizer.App.exe`, at its
   top, and its `build.json` names the manifest's version, build and kind of PC.
3. The publisher check (`Publisher`): each `.exe` and `.dll` has a signature that Windows finds valid
   (`WinVerifyTrust`), by the same certificate as the running build. A build with no valid signature takes no update.
   The rule of Artifact Signing (the same subject and identity EKU, with revocation and a timestamp) comes with it.
4. The folder moves to `builds\<build>`, and `next` names it.

The app then ends once the owner has been away from its window for 120 seconds and no write is on its way (the Mac's
`AppUpdatePolicy`), and starts the launcher with `--after <pid>`. The new build starts without coming to the front
(`--after-update`, minimized again when the old window was).

**The keys.** A release build trusts only the lines of `release-key.pub` (`Update/ReleaseChannel.cs`, as the Mac's
`AppUpdate.swift` holds them) and reads the approved track, since the hub gives the PC no setting for early releases
yet; the Mac's early key, the first key line of `early-key.pub`, is there for that day (the file's second key line,
the release server's key, signs no build). A build with the proofs' switch takes a test channel, its certificate's
SHA-256, a test key and a shorter clock from the proofs' variables (`FOUNDERIZER_UPDATE_*`); a release build holds
none of them, not even their names (`vm/README.md`, "The release in the VM").
