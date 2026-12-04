# Builds one release of Founderizer for Windows on the Windows computer (~/dev/founderizer-plans/
# windows-app-release-design.md, sections 4 and 5; README.md in this folder): for each kind of PC, the zip of the
# build and its setup file, with the version and the build number in the build's build.json and in the version resource
# of each of our .exe and .dll files and of the setup (the product version "<version>+<build>", and the file version from
# the numbers at the start of the version: 0.2.0-beta gives 0.2.0.0), and every .exe and .dll signed. Self-contained
# with JIT, not Native AOT (that needs Visual Studio's C++ build tools).
#
#   build-release.ps1 -Source C:\fz\src\windows -Version 0.2.3 -Build 23 [-Arch arm64,x64] [-Out C:\fz\release]
#                     [-Thumbprint <certificate>] [-Proofs] [-Reuse] [-Tester [-Manifests <folder>]]
#
# -Source      the folder app/windows of the repository: Founderizer.Windows, Founderizer.Install,
#              Founderizer.Launcher, Founderizer.Core, Founderizer.Owner, Founderizer.Remote, Founderizer.Setup,
#              Directory.Build.props, nuget.config and the folder release (its global.json, tester-key.pub and
#              read-constants.cs).
# -Thumbprint  the code signing certificate, in Cert:\CurrentUser\My or Cert:\LocalMachine\My. Without it, the build
#              VM's test certificate (vm/setup/build-window.ps1 makes it). Azure Artifact Signing (plan decision D2)
#              takes this step's place, with a timestamp.
# -Proofs      the proofs' build (-p:FounderizerProofs=true, Founderizer.Windows/Proofs.cs); never a release.
# -Reuse       only with -Proofs, for every kind of build: takes the app and the launcher from the last publish in
#              <Out>\stage-<arch> instead of publishing again: only build.json, the signatures, the zip and the setup
#              are new. The proofs make builds N+1 and N+2 of the same code with it. A release takes no -Reuse: it
#              would pack an older stage under a new number. The setup of a -Reuse build carries the new version in
#              its version resource, and the files in its zip keep the version of the publish that made them.
# -Tester      a tester build (windows-app-plan-v2.md, section 4, rule 20, and piece T1): -p:FounderizerTester=true in
#              each of its three publishes, no signature on any file, "tester": true in build.json, its own stage
#              folders (stage-tester-<arch>). Every other build says -p:FounderizerTester=false. Not with -Thumbprint.
#              It is made in two passes, because the tester signer signs the manifest of each zip between them
#              (app/release-windows-tester.py): pass 1 (-Tester alone) makes the zips and builds.json, and no setup,
#              because a tester setup with no manifest installs nothing.
# -Manifests   pass 2 of a tester build, with the same -Source, -Version, -Build, -Arch and -Out as pass 1, and no
#              -Reuse: the folder of the signed channel's files, windows-<arch>.json for each kind of PC, as the web
#              host serves them. It makes only the setups: each one carries the zip of pass 1, unchanged, and that
#              zip's manifest. It publishes, zips and removes no build, and stops when a zip of pass 1 is not there.
#
# One exact SDK makes each release: the one of release\global.json, with no roll forward. Every dotnet command runs in
# that folder, so the SDK of another global.json never builds a release (this Mac's tests run another SDK). It stops
# when that SDK's .NET runtime, which each build carries, is not the one of Directory.Build.props
# (FounderizerReleaseRuntime, which the lock files name) or is before 10.0.14 (GHSA-p3jp-9v83-76w9). Before any publish
# it restores the app and the launcher, with all of their projects, in locked mode (dotnet restore --locked-mode --force),
# and no publish restores again (--no-restore): a lock file that does not match its project, or a package whose hash is
# not the one of its lock file, stops the build, also in a folder that an earlier build restored.
#
# It writes <Out>\<version>-<build>\ (<Out>\<version>-<build>-tester\ for a tester build):
#   Founderizer-<version>-<arch>.zip          the build: Founderizer.App.exe and its files, Founderizer.exe (the
#                                             launcher), build.json
#   Founderizer-Setup-<version>-<arch>.exe    the setup: the launcher with that zip inside (a tester build's: with its
#                                             signed manifest too, from pass 2)
#   builds.json                               each file's name, size and SHA-256, for the release job, and the kind,
#                                             the welcome page and the proofs as the built files say them
#
# Every build has the first run's welcome page (windows-app-plan-v2.md, section 13: from T1 on, each build says so on the
# command line, through one variable below). The kind is checked by the built bytes (test 2 of T1): read-constants.cs
# reads the constants that the compiler put into Founderizer.App.dll (BuildKind.Tester, FirstRunSwitch.Welcome,
# Proofs.On), and the build stops when one is not what its command line asked; the Founderizer.App.dll of a build with
# no proofs names no GetEnvironmentVariable. No file of a signed build holds the tester manifest's first line, the tester
# key or the tester channel's folder (downloads/tester/), in UTF-8 or UTF-16, and its launcher holds no BouncyCastle and
# no type of Founderizer.Core (the names of $coreNames, which a tester launcher must hold, so that the check cannot go
# stale); a tester build's Founderizer.Core.dll, its launcher and its setup hold the first line and the key of
# tester-key.pub, and none of our own files has a signature. No build starts while a variable whose name starts with Founderizer, or one
# named DefineConstants, is in the machine's, the user's or this process's environment: MSBuild takes its properties
# from there (the names are compared with no case, so the proofs' FOUNDERIZER_UPDATE_* count).

param(
    [Parameter(Mandatory = $true)][string]$Source,
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][long]$Build,
    [string[]]$Arch = @('arm64', 'x64'),
    [string]$Out = 'C:\fz\release',
    [string]$Thumbprint = '',
    [switch]$Proofs,
    [switch]$Reuse,
    [switch]$Tester,
    [string]$Manifests = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_NOLOGO = '1'
$dotnet = "$env:ProgramFiles\dotnet\dotnet.exe"
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

function Step([string]$name) { Write-Output ("== {0} {1}" -f (Get-Date -Format o), $name) }

if ($Version -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]{0,40}\z') { throw "the version $Version is not a version name" }
if ($Build -lt 1 -or $Build -gt 2000000000) { throw "the build number $Build is not between 1 and 2000000000" }
# The version that Windows shows for each of our programs and libraries (a file's Properties, a crash report, the
# Details of Task Manager), so that it agrees with Settings and the log, which read build.json. The product version is
# "<version>+<build>", as the version and the build number are given (any text). The file version is four numbers of 0
# to 65535: the numbers at the start of the version, with 0 for each that is not there (0.2.0-beta gives 0.2.0.0). The
# build number is not one of them, because it can be above 65535. A version that starts with no number, or with a
# number above 65535, gives 0.0.0.0, and the build goes on. The three publishes take them ($stamp), and the build stops
# when one of its own files, or a setup, says another (CheckVersion).
$fileVersion = '0.0.0.0'
if ($Version -match '^[0-9]+(\.[0-9]+){0,3}') {
    $numbers = @($Matches[0].Split('.'))
    if (-not @($numbers | Where-Object { $_.Length -gt 5 -or [int]$_ -gt 65535 }).Count) {
        $fileVersion = (@($numbers | ForEach-Object { "$([int]$_)" }) + @('0', '0', '0'))[0..3] -join '.'
    }
}
$productVersion = "$Version+$Build"
# IncludeSourceRevisionInInformationalVersion=false: the SDK adds no "+<commit>" when the sources are a git checkout.
$stamp = @("-p:FileVersion=$fileVersion", "-p:InformationalVersion=$productVersion", '-p:IncludeSourceRevisionInInformationalVersion=false')
Write-Output "file version $fileVersion, product version $productVersion"
# powershell -File gives a list as one word: "arm64,x64".
$Arch = @($Arch | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
foreach ($a in $Arch) { if ($a -notin 'arm64', 'x64') { throw "the kind of PC $a is not arm64 or x64" } }
if (@($Arch | Select-Object -Unique).Count -ne $Arch.Count) { throw "a kind of PC is named twice: $($Arch -join ',')" }

if ($Tester -and $Thumbprint) { throw 'a tester build signs nothing: -Tester and -Thumbprint do not go together' }
if ($Reuse -and -not $Proofs) {
    throw 'a build takes -Reuse only for the proofs (-Proofs): it would pack an older stage, with its older version, under a new number'
}
$pass2 = [bool]$Manifests
if ($pass2 -and -not $Tester) { throw '-Manifests is pass 2 of a tester build: give -Tester too' }
if ($pass2 -and $Reuse) { throw 'pass 2 (-Manifests) publishes nothing and takes the zips of pass 1: no -Reuse' }

# Full paths before the working folder changes (below): a relative -Source, -Out or -Manifests is the caller's.
$Source = (Resolve-Path -LiteralPath $Source).Path
$Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
if ($pass2) {
    if (-not (Test-Path -LiteralPath $Manifests -PathType Container)) { throw "the folder of the manifests $Manifests is not there" }
    $Manifests = (Resolve-Path -LiteralPath $Manifests).Path
}

$found = foreach ($scope in 'Machine', 'User', 'Process') {
    [Environment]::GetEnvironmentVariables($scope).Keys | Where-Object { $_ -like 'Founderizer*' -or $_ -eq 'DefineConstants' } |
        ForEach-Object { "$_ ($scope)" }
}
if ($found) { throw ('variables that change a build are set: ' + ($found -join ', ') + '. Remove them, then build again.') }
# A reused MSBuild node keeps the environment of the build that started it.
$env:MSBUILDDISABLENODEREUSE = '1'

if ($Tester) {
    $certificate = $null
    Write-Output $(if ($pass2) { 'a tester build, pass 2: the setups, with no signature' } else { 'a tester build: no file is signed' })
} else {
    if ($Thumbprint) {
        $certificate = Get-ChildItem -Path Cert:\CurrentUser\My, Cert:\LocalMachine\My -CodeSigningCert |
            Where-Object Thumbprint -eq $Thumbprint | Select-Object -First 1
    } else {
        $certificate = Get-ChildItem -Path Cert:\LocalMachine\My -CodeSigningCert |
            Where-Object Subject -eq 'CN=Founderizer Test Signing (build VM)' | Select-Object -First 1
    }
    if (-not $certificate) { throw 'no code signing certificate: give -Thumbprint, or run vm/setup/build-window.ps1 once' }
    Write-Output "signs with $($certificate.Subject) ($($certificate.Thumbprint))"
}

$app = Join-Path $Source 'Founderizer.Windows\Founderizer.Windows.csproj'
$launcher = Join-Path $Source 'Founderizer.Launcher\Founderizer.Launcher.csproj'

# The release SDK (see the top): its folder is the working folder of every dotnet command below.
$sdkFolder = Join-Path $Source 'release'
$pinned = (Get-Content -Raw (Join-Path $sdkFolder 'global.json') | ConvertFrom-Json).sdk
if ($pinned.version -notmatch '^\d+\.\d+\.\d+$' -or $pinned.rollForward -ne 'disable') {
    throw 'release\global.json does not name one exact SDK with "rollForward": "disable"'
}
Set-Location $sdkFolder
$sdk = & $dotnet --version
if ($LASTEXITCODE -ne 0 -or "$sdk".Trim() -ne $pinned.version) {
    throw "the release SDK $($pinned.version) of release\global.json is not installed on this computer (vm/setup/install-dotnet.ps1 -Version $($pinned.version))"
}
# After Set-Location: the release SDK ends the servers, not the SDK of the caller's folder.
& $dotnet build-server shutdown | Out-Null
$runtime = "$(& $dotnet msbuild $launcher -nologo -getProperty:BundledNETCoreAppPackageVersion)".Trim()
$wanted = "$(& $dotnet msbuild $launcher -nologo -getProperty:FounderizerReleaseRuntime)".Trim()
if ($runtime -notmatch '^\d+\.\d+\.\d+$' -or [version]$runtime -lt [version]'10.0.14') {
    throw "SDK $sdk carries the .NET runtime $runtime, before 10.0.14 (GHSA-p3jp-9v83-76w9)"
}
if ($runtime -ne $wanted) {
    throw "SDK $sdk carries the .NET runtime $runtime, and Directory.Build.props (FounderizerReleaseRuntime) names $wanted"
}
Write-Output "SDK $sdk, .NET runtime $runtime"
# One restore, in locked mode, at the runtimes that each project declares (the app's, the launcher's and Install's
# win-arm64 and win-x64), before the publishes. A publish's own restore is not it: its -r gives its one runtime to every
# project of the graph, the libraries among them, whose lock files name no runtime. --force: NuGet reads each lock file
# again also in a folder that an earlier build restored (no "no-op" restore).
Step 'restore in locked mode'
foreach ($project in $app, $launcher) {
    & $dotnet restore $project --locked-mode --force -nologo
    if ($LASTEXITCODE -ne 0) {
        throw "the locked restore of $(Split-Path $project -Leaf) failed: a lock file does not match its project, or a package does not match its lock file"
    }
}
$restore = '--no-restore'
# The first run's welcome page is in every build (windows-app-plan-v2.md, section 13: U3, U4 and U5 are in it from T1
# on). This one variable gives the property its value (Founderizer.Windows/Fleet/FirstRunSwitch.cs), and the check of
# the built bytes below compares the built file with it. Nor the proofs' parts (the stand-ins of the providers and of
# the manager's setup): a build without -Proofs says that too.
$welcome = $true
$extra = @("-p:FounderizerWelcome=$("$welcome".ToLowerInvariant())") +
         @(if ($Proofs) { '-p:FounderizerProofs=true' } else { '-p:FounderizerProofs=false' })
# The kind, in all three publishes (the app's, the launcher's and the setup's).
$kind = if ($Tester) { '-p:FounderizerTester=true' } else { '-p:FounderizerTester=false' }
$prefix = 'founderizer-windows-tester-1'
$testerFolder = 'downloads/tester/'
# Type names that only Founderizer.Core.dll holds (its Ed25519 check and its refusal): the launcher takes Core in both
# kinds, and the trimmer takes it out of a signed launcher. The deps.json in the launcher's file can name the project
# itself, so the check reads type names, not the project's name.
$coreNames = @('Ed25519Check', 'ReleaseUntrusted')
$keyLine = (Get-Content -Raw (Join-Path $sdkFolder 'tester-key.pub')).Trim()
if ($keyLine -notmatch '^[A-Za-z0-9+/]{43}=$') { throw 'release\tester-key.pub does not hold one Ed25519 key line' }
$reader = Join-Path $sdkFolder 'read-constants.cs'
$latin = [Text.Encoding]::GetEncoding(28591)

# The texts of $texts that $bytes (a file's bytes, one character for each byte) holds, in UTF-8 or in UTF-16 (a .NET
# string), at any byte.
function HoldsText([string]$bytes, [string[]]$texts) {
    foreach ($text in $texts) {
        foreach ($form in [Text.Encoding]::UTF8, [Text.Encoding]::Unicode) {
            if ($bytes.IndexOf($latin.GetString($form.GetBytes($text)), [StringComparison]::Ordinal) -ge 0) { $text; break }
        }
    }
}
function Holds([string]$file, [string[]]$texts) { HoldsText ($latin.GetString([IO.File]::ReadAllBytes($file))) $texts }

# The constants that the compiler put into a built file, by read-constants.cs (name -> value).
function Constants([string]$file, [string[]]$names) {
    # Its own scope: a line on standard error is part of what it said, not an error that stops the script.
    $ErrorActionPreference = 'Continue'
    $said = & $dotnet run --file $reader -- $file @names 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "read-constants.cs could not read $file`: $said" }
    $values = @{}
    foreach ($line in ($said -split "`r?`n")) { if ($line -match '^([A-Za-z0-9_.]+)=(.*)$') { $values[$Matches[1]] = $Matches[2] } }
    foreach ($name in $names) { if (-not $values.ContainsKey($name)) { throw "read-constants.cs gave no $name for $file`: $said" } }
    $values
}

# The checks of a build's files by their bytes (test 2): the kind, the welcome page and the proofs that
# Founderizer.App.dll says, against this command line; no read of a variable in a build with no proofs; and the tester's
# lines where the kind wants them and nowhere else. $files is the folder of the build: the stage of pass 1, or the zip of
# pass 1 opened again in pass 2. It gives the kinds as the built file says them.
function CheckBuild([string]$files, [string]$a) {
    $built = Constants (Join-Path $files 'Founderizer.App.dll') @('Founderizer.Windows.BuildKind.Tester',
        'Founderizer.Windows.Fleet.FirstRunSwitch.Welcome', 'Founderizer.Windows.Proofs.On')
    $saysTester = $built['Founderizer.Windows.BuildKind.Tester'] -eq 'true'
    $saysWelcome = $built['Founderizer.Windows.Fleet.FirstRunSwitch.Welcome'] -eq 'true'
    $saysProofs = $built['Founderizer.Windows.Proofs.On'] -eq 'true'
    Write-Host "Founderizer.App.dll for ${a}: Tester $saysTester, Welcome $saysWelcome, Proofs $saysProofs"
    if ($saysTester -ne [bool]$Tester) {
        throw "Founderizer.App.dll for $a is $(if ($saysTester) { 'a tester' } else { 'a signed' }) build, and its build.json says $(if ($Tester) { 'tester' } else { 'signed' })"
    }
    if ($saysWelcome -ne $welcome) { throw "Founderizer.App.dll for $a says Welcome $saysWelcome, and its command line $welcome" }
    if ($saysProofs -ne [bool]$Proofs) { throw "Founderizer.App.dll for $a says Proofs $saysProofs, and its command line $([bool]$Proofs)" }
    if (-not $Proofs -and @(Holds (Join-Path $files 'Founderizer.App.dll') @('GetEnvironmentVariable')).Count) {
        throw "Founderizer.App.dll for $a names GetEnvironmentVariable, and a build with no proofs reads no variable"
    }
    $one = Join-Path $files 'Founderizer.exe'
    $ours = @(Get-ChildItem -Path $files -Recurse -File | Where-Object { $_.Name -like 'Founderizer*' -and $_.Extension -in '.exe', '.dll' })
    if ($Tester) {
        $core = Join-Path $files 'Founderizer.Core.dll'
        foreach ($file in $core, $one) {
            $held = @(Holds $file @($prefix, $keyLine))
            if ($held.Count -ne 2) {
                throw "$(Split-Path $file -Leaf) of the tester build for $a does not hold the tester manifest's first line and the key of tester-key.pub"
            }
        }
        if (@(Holds $one $coreNames).Count -ne $coreNames.Count) {
            throw "the launcher of the tester build for $a does not hold $($coreNames -join ' and ') of Founderizer.Core: the check of a signed launcher reads names that are not there"
        }
        $tested = Constants $core @('Founderizer.Core.TesterManifest.SignedPrefix', 'Founderizer.Core.TesterManifest.KeyLine')
        if ($tested['Founderizer.Core.TesterManifest.SignedPrefix'] -cne $prefix -or $tested['Founderizer.Core.TesterManifest.KeyLine'] -cne $keyLine) {
            throw "Founderizer.Core.dll of the tester build for $a has another first line or key than tester-key.pub"
        }
        $withSignature = @($ours | Where-Object { (Get-AuthenticodeSignature -FilePath $_.FullName).Status -ne 'NotSigned' })
        if ($withSignature) { throw "a tester build signs none of its files, and these have a signature: $($withSignature.Name -join ', ')" }
        Write-Host "tester build for ${a}: Founderizer.Core.dll and the launcher hold the first line and the key of tester-key.pub; $($ours.Count) of our files, none signed"
    } else {
        $all = @(Get-ChildItem -Path $files -Recurse -File)
        foreach ($file in $all) {
            $held = @(Holds $file.FullName @($prefix, $keyLine, $testerFolder))
            if ($held) { throw "$($file.Name) of the signed build for $a holds $($held -join ' and ')" }
        }
        $held = @(Holds $one (@('Org.BouncyCastle') + $coreNames))
        if ($held) { throw "the launcher of the signed build for $a holds $($held -join ' and '): BouncyCastle or Founderizer.Core" }
        Write-Host "signed build for ${a}: none of its $($all.Count) files holds the tester's first line, key or folder; its launcher holds no BouncyCastle and no Founderizer.Core"
    }
    [ordered]@{ tester = $saysTester; welcome = $saysWelcome; proofs = $saysProofs }
}

# The version that Windows reads in each of $files (their version resource): the file version, as its text and as its
# four numbers, and the product version must be this build's ($fileVersion and $productVersion, at the top).
function CheckVersion([string[]]$files, [string]$what) {
    if (-not $files) { throw "$what has none of our .exe and .dll files" }
    foreach ($file in $files) {
        $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($file)
        $numbers = '{0}.{1}.{2}.{3}' -f $info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart, $info.FilePrivatePart
        if ($info.FileVersion -cne $fileVersion -or $numbers -cne $fileVersion -or $info.ProductVersion -cne $productVersion) {
            throw "$(Split-Path $file -Leaf) of $what says file version '$($info.FileVersion)' ($numbers) and product version '$($info.ProductVersion)', and this build's are '$fileVersion' and '$productVersion'"
        }
    }
    Write-Host "$what`: $($files.Count) of our files, each with file version $fileVersion and product version $productVersion"
}

# The fields of a channel's file (pass 2), as the web host serves it and the tester signer signs them: one JSON object
# with the nine fields and the signature (the signed text is those nine under its first line), for this version, build
# and kind of PC, the zip's size and SHA-256, no hold, and a signature of the Ed25519 form. The signature itself is the
# tester setup's own check, and release-windows-tester.py's before it.
function CheckManifest([string]$file, [string]$a, [long]$size, [string]$sha256) {
    $bytes = [IO.File]::ReadAllBytes($file)
    if ($bytes.Length -eq 0 -or $bytes.Length -gt 65536 -or $bytes[0] -ne 0x7B) {
        throw "$file is no channel's file: one JSON object of at most 64 KB, in UTF-8 with no byte order mark"
    }
    $fields = (New-Object Text.UTF8Encoding $false, $true).GetString($bytes) | ConvertFrom-Json
    $names = (@($fields.PSObject.Properties | ForEach-Object Name) | Sort-Object) -join ','
    if ($names -cne 'arch,build,hold,minimum,notes,sha256,signature,size,url,version') {
        throw "$file does not have the nine fields and the signature of a channel's file: $names"
    }
    foreach ($name in 'version', 'arch', 'url', 'sha256', 'minimum', 'notes', 'signature') {
        if ($fields.$name -isnot [string]) { throw "the field $name of $file is not a text" }
    }
    foreach ($name in 'build', 'size') {
        if (-not ($fields.$name -is [int] -or $fields.$name -is [long])) { throw "the field $name of $file is not a whole number" }
    }
    if ($fields.version -cne $Version -or [long]$fields.build -ne $Build -or $fields.arch -cne $a) {
        throw "$file is the manifest of $($fields.version) (build $($fields.build), $($fields.arch)), not of $Version (build $Build, $a)"
    }
    if ([long]$fields.size -ne $size -or $fields.sha256 -cne $sha256) {
        throw "$file names another zip than the zip of pass 1 for $a (its size and SHA-256)"
    }
    if ($fields.hold -isnot [bool] -or $fields.hold) { throw "$file holds its build: a setup carries no held build" }
    if ($fields.signature -cnotmatch '^[A-Za-z0-9+/]{86}==$') { throw "$file carries no Ed25519 signature" }
    $fields.signature
}

$release = Join-Path $Out ("$Version-$Build" + $(if ($Tester) { '-tester' } else { '' }))
$buildsFile = Join-Path $release 'builds.json'
if ($pass2) {
    # The zips of pass 1, as its builds.json names them.
    if (-not (Test-Path -LiteralPath $buildsFile -PathType Leaf)) { throw "pass 2 takes the zips of pass 1, and $buildsFile is not there: run pass 1 first" }
    $before = Get-Content -Raw -LiteralPath $buildsFile | ConvertFrom-Json
    if ($before.version -cne $Version -or [long]$before.build -ne $Build -or $before.tester -ne $true) {
        throw "$buildsFile is not of the tester build $Version (build $Build)"
    }
    $zipsBefore = @($before.files | Where-Object { $_.name -like '*.zip' })
    $others = @($zipsBefore | Where-Object { $_.arch -notin $Arch } | ForEach-Object arch)
    if ($others) { throw "pass 1 made zips for $($others -join ', ') too: pass 2 takes the same -Arch as pass 1" }
} else {
    New-Item -ItemType Directory -Force -Path $release | Out-Null
}

function Sign([string[]]$files) {
    foreach ($file in $files) {
        $result = Set-AuthenticodeSignature -FilePath $file -Certificate $certificate -HashAlgorithm SHA256
        if ($result.Status -ne 'Valid') { throw "signing $file failed: $($result.Status) $($result.StatusMessage)" }
    }
}

# The setup of one kind of PC: the launcher, published with the zip inside (and the manifest of a tester build's pass 2),
# in intermediate folders of its own, made new, so that the launcher without a build is never built from the setup's
# objects and no setup keeps the zip or the manifest of an earlier run.
function MakeSetup([string]$a, [string]$stage, [string]$zip, [string]$manifest) {
    $setupStage = Join-Path $stage 'setup'
    if (Test-Path $setupStage) { Remove-Item -Recurse -Force $setupStage }
    $setupFolder = if ($Tester) { 'setup-tester' } else { 'setup' }
    foreach ($made in "obj\$setupFolder\$a", "bin\$setupFolder\$a") {
        $path = Join-Path (Split-Path $launcher) $made
        if (Test-Path $path) { Remove-Item -Recurse -Force $path }
    }
    $carried = @("-p:BuildZip=$zip") + @(if ($manifest) { "-p:BuildManifest=$manifest" })
    # Its output to the screen: what this function gives is the setup's path alone.
    & $dotnet publish $launcher -c Release -r "win-$a" @carried "-p:IntermediateOutputPath=obj\$setupFolder\$a\" `
        "-p:OutputPath=bin\$setupFolder\$a\" -o $setupStage -nologo -clp:NoSummary $restore $kind @stamp | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "the setup's publish for $a failed: exit $LASTEXITCODE" }
    $setup = Join-Path $release "Founderizer-Setup-$Version-$a.exe"
    Copy-Item -Force -Path (Join-Path $setupStage 'Founderizer.exe') -Destination $setup
    CheckVersion @($setup) "the setup for $a"
    $setup
}

# Pass 2 reads every zip of pass 1 and every channel's file before it makes the first setup, so a pass 2 that refuses
# leaves no setup of one kind of PC beside the zips.
$taken = @{}
if ($pass2) {
    foreach ($a in $Arch) {
        $stage = Join-Path $Out "stage-tester-$a"
        $zip = Join-Path $release "Founderizer-$Version-$a.zip"
        Step "the zip of pass 1 for $a, by its bytes"
        if (-not (Test-Path -LiteralPath $zip -PathType Leaf)) {
            throw "pass 2 takes the zip of pass 1, and $zip is not there: run pass 1 first (the same -Source, -Version, -Build, -Arch and -Out, with no -Manifests)"
        }
        $zipItem = Get-Item -LiteralPath $zip
        $zipSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash.ToLowerInvariant()
        $named = @($zipsBefore | Where-Object { $_.arch -eq $a -and $_.name -eq $zipItem.Name })
        if ($named.Count -ne 1 -or [long]$named[0].size -ne $zipItem.Length -or $named[0].sha256 -cne $zipSha) {
            throw "the zip for $a is not the one that builds.json of pass 1 names (its size and SHA-256): it changed after pass 1"
        }
        $opened = Join-Path $stage 'opened'
        if (Test-Path $opened) { Remove-Item -Recurse -Force $opened }
        [IO.Compression.ZipFile]::ExtractToDirectory($zip, $opened)
        $mark = Get-Content -Raw -LiteralPath (Join-Path $opened 'build.json') | ConvertFrom-Json
        if ($mark.version -cne $Version -or [long]$mark.build -ne $Build -or $mark.arch -cne $a -or $mark.tester -ne $true) {
            throw "the build.json in the zip for $a does not say $Version, build $Build, $a and tester true"
        }
        $saidKinds = CheckBuild $opened $a
        $manifest = Join-Path $Manifests "windows-$a.json"
        if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) { throw "pass 2 needs the channel's file $manifest" }
        $signature = CheckManifest $manifest $a $zipItem.Length $zipSha
        $taken[$a] = @{ sha256 = $zipSha; manifest = $manifest; signature = $signature; kinds = $saidKinds }
    }
}

$listed = @()
$kinds = @()
foreach ($a in $Arch) {
    $platform = if ($a -eq 'arm64') { 'ARM64' } else { 'x64' }
    $stage = Join-Path $Out $(if ($Tester) { "stage-tester-$a" } else { "stage-$a" })
    $zip = Join-Path $release "Founderizer-$Version-$a.zip"
    $setup = Join-Path $release "Founderizer-Setup-$Version-$a.exe"

    if ($pass2) {
        $zipSha = $taken[$a].sha256
        $signature = $taken[$a].signature
        $manifest = $taken[$a].manifest
        $kinds += $taken[$a].kinds
        Step "the setup for $a, with the zip of pass 1 and its manifest"
        $setup = MakeSetup $a $stage $zip $manifest
        if ((Get-AuthenticodeSignature -FilePath $setup).Status -ne 'NotSigned') { throw "the tester setup for $a has a signature" }
        # The zip once, as it is (no compression in the single file), and outside it the manifest's signature and the
        # launcher's first line and key: else the zip's own Founderizer.Core.dll could stand in for the launcher's.
        $setupText = $latin.GetString([IO.File]::ReadAllBytes($setup))
        $zipText = $latin.GetString([IO.File]::ReadAllBytes($zip))
        $at = $setupText.IndexOf($zipText, [StringComparison]::Ordinal)
        if ($at -lt 0 -or $setupText.IndexOf($zipText, $at + 1, [StringComparison]::Ordinal) -ge 0) {
            throw "the setup for $a does not carry the zip of pass 1 exactly once, as it is"
        }
        $rest = $setupText.Remove($at, $zipText.Length)
        $held = @(HoldsText $rest @($signature, $prefix, $keyLine))
        if ($held.Count -ne 3) {
            throw "the setup for $a, outside its zip, does not hold the signature of its manifest, the first line and the key of tester-key.pub"
        }
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash.ToLowerInvariant() -cne $zipSha) { throw "the zip for $a changed in pass 2" }
        Write-Host "setup for ${a}: the zip of pass 1 once, and outside it the manifest's signature, the first line and the key"
    } else {
        $published = Join-Path $stage 'app'
        $launched = Join-Path $stage 'launcher'
        $fresh = -not $Reuse -or -not (Test-Path (Join-Path $published 'Founderizer.App.exe'))
        if ($fresh) {
            Step "publish the app for $a"
            if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
            & $dotnet publish $app -c Release -r "win-$a" "-p:Platform=$platform" -o $published -nologo -clp:NoSummary $restore $kind @extra @stamp
            if ($LASTEXITCODE -ne 0) { throw "the app's publish for $a failed: exit $LASTEXITCODE" }
            Step "publish the launcher for $a"
            & $dotnet publish $launcher -c Release -r "win-$a" -o $launched -nologo -clp:NoSummary $restore $kind @stamp
            if ($LASTEXITCODE -ne 0) { throw "the launcher's publish for $a failed: exit $LASTEXITCODE" }
        }
        $one = Join-Path $launched 'Founderizer.exe'
        if ((Get-Item $one).Length -gt 40MB) { throw "the launcher for $a is $((Get-Item $one).Length) bytes: does it carry a build?" }

        Step "the build $Version ($Build) for $a"
        $files = Join-Path $stage 'build'
        if (Test-Path $files) { Remove-Item -Recurse -Force $files }
        Copy-Item -Recurse -Path $published -Destination $files
        Get-ChildItem -Path $files -Recurse -Filter '*.pdb' | Remove-Item -Force
        Copy-Item -Path $one -Destination (Join-Path $files 'Founderizer.exe')
        $json = '{"version":"' + $Version + '","build":' + $Build + ',"arch":"' + $a + '"' + $(if ($Tester) { ',"tester":true' } else { '' }) + '}' + "`n"
        [IO.File]::WriteAllText((Join-Path $files 'build.json'), $json, (New-Object Text.UTF8Encoding $false))

        Step "the kind of the build for $a, by its bytes"
        $kinds += CheckBuild $files $a
        # Pass 2 takes this zip by its SHA-256: when this pass published its files, this check covers them for pass 2 too.
        if ($fresh) {
            Step "the version of the build's own files for $a"
            CheckVersion @(Get-ChildItem -Path $files -Recurse -File |
                Where-Object { $_.Name -like 'Founderizer*' -and $_.Extension -in '.exe', '.dll' } | ForEach-Object FullName) "the build for $a"
        } else {
            Write-Output "-Reuse: the files of the last publish for $a keep the file version and the product version of that publish"
        }

        if ($Tester) {
            Step "no signature for the tester build for $a"
        } else {
            $signed = Get-ChildItem -Path $files -Recurse -File | Where-Object { $_.Extension -in '.exe', '.dll' }
            Step "sign $($signed.Count) .exe and .dll files for $a"
            Sign ($signed | ForEach-Object FullName)
        }

        if (Test-Path $zip) { Remove-Item -Force $zip }
        Step "zip for $a"
        $archive = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
        try {
            $top = (Resolve-Path $files).Path.TrimEnd('\') + '\'
            foreach ($file in (Get-ChildItem -Path $files -Recurse -File | Sort-Object FullName)) {
                $name = $file.FullName.Substring($top.Length).Replace('\', '/')
                [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $name, [IO.Compression.CompressionLevel]::Optimal) | Out-Null
            }
        } finally {
            $archive.Dispose()
        }

        if ($Tester) {
            # Pass 1 of a tester build makes no setup: a tester setup with no manifest installs nothing. A setup of an
            # earlier run does not stay beside the new zip.
            if (Test-Path -LiteralPath $setup) { Remove-Item -Force -LiteralPath $setup }
        } else {
            Step "the setup for $a"
            $setup = MakeSetup $a $stage $zip ''
            $held = @(Holds $setup @($prefix, $keyLine, $testerFolder))
            if ($held) { throw "the signed setup for $a holds $($held -join ' and ')" }
            Sign @($setup)
        }
    }
    if ((Test-Path -LiteralPath $setup) -and (Get-Item $setup).Length -le (Get-Item $zip).Length) { throw "the setup for $a does not carry its build" }

    foreach ($file in @($zip) + @(if (Test-Path -LiteralPath $setup) { $setup })) {
        $item = Get-Item $file
        $listed += [ordered]@{ name = $item.Name; arch = $a; size = $item.Length; sha256 = (Get-FileHash -Algorithm SHA256 $file).Hash.ToLowerInvariant() }
    }
    Write-Output ("{0}: zip {1:F1} MB{2}" -f $a, ((Get-Item $zip).Length / 1MB),
        $(if (Test-Path -LiteralPath $setup) { ", setup {0:F1} MB" -f ((Get-Item $setup).Length / 1MB) } else { ', no setup (pass 1 of a tester build)' }))
}

# The kind, the welcome page and the proofs as the built files say them (each arch's equal the command line's).
$builds = [ordered]@{ version = $Version; build = $Build; tester = $kinds[0].tester; welcome = $kinds[0].welcome
                      proofs = $kinds[0].proofs; files = $listed }
[IO.File]::WriteAllText($buildsFile, ($builds | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
Step "done: $release"
