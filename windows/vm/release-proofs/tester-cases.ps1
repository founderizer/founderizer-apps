# tester-cases.ps1: the lane's part of tester-cases.py (README.md of this folder's parent, "The release in the VM"):
# a tester build whose tester key is a key of the run (-p:FounderizerTesterKeyFile, which only this check sets), its
# zips, the two guards that must refuse such a build, and the cases of its setup. Its folder is C:\fz\tc, made new;
# tester-cases.py removes it, with the key's public half, at its end.
#   tester-cases.ps1 -Mode build -KeyLine <base64>   the sources, the build for x64 and arm64, the zips of the cases, and
#                                                     build-release.ps1's guard; prints 'sum <name> <sha256> <size>'
#   tester-cases.ps1 -Mode run                       the cases of the setup (the manifests are in C:\fz\tc\cases), with
#                                                     the user's install folder and WER values kept before and put back
#   tester-cases.ps1 -Mode clean                     C:\fz\tc goes
param([string]$Mode, [string]$KeyLine = '')
$ErrorActionPreference = 'Stop'
$d = "$env:ProgramFiles\dotnet\dotnet.exe"
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'; $env:DOTNET_NOLOGO = '1'
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$top = 'C:\fz\tc'
$src = "$top\src\windows"
$keyFile = "$top\key\tester-key.pub"
$v = '0.0.1-tester-cases'; $b = '101'
$release = "$top\release\$v-$b-tester"
$cases = "$top\cases"
$root = "$env:LOCALAPPDATA\Programs\Founderizer"
$setupName = 'Founderizer-Tester-Setup-x64.exe'
$werKey = 'HKCU:\Software\Microsoft\Windows\Windows Error Reporting\ExcludedApplications'
$werReg = 'HKCU\Software\Microsoft\Windows\Windows Error Reporting\ExcludedApplications'
# The file names of the app's own programs: the app, the launcher, the setup of a release and the fixed tester setup,
# with a browser's copy of either setup ("... (1).exe"). The end state reads WER's values of these names only.
$ourNames = @('Founderizer.App.exe', 'Founderizer.exe', 'Founderizer-Setup-*.exe', 'Founderizer-Tester-Setup-*.exe')

function Native([scriptblock]$command) {
    # A line of a program on standard error is what it said, not an error of this run.
    $ErrorActionPreference = 'Continue'
    $said = & $command 2>&1 | Out-String
    [pscustomobject]@{ Code = $LASTEXITCODE; Said = $said }
}

function Sum([string]$name, [string]$path) {
    'sum ' + $name + ' ' + (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant() + ' ' + (Get-Item $path).Length
}

# The build of one kind of PC with the run's key: the app and the launcher, then the zip as build-release.ps1 makes it.
function Build([string]$a, [string]$stage, [string[]]$more) {
    $platform = if ($a -eq 'arm64') { 'ARM64' } else { 'x64' }
    if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
    $common = @('-c', 'Release', '-r', "win-$a", '-nologo', '--no-restore', '-p:FounderizerTester=true', "-p:FounderizerTesterKeyFile=$keyFile") + $more
    $r = Native { & $d publish ..\Founderizer.Windows\Founderizer.Windows.csproj "-p:Platform=$platform" -o "$stage\app" @common }
    if ($r.Code -ne 0) { throw "the app's publish for $a failed: $($r.Said)" }
    $r = Native { & $d publish ..\Founderizer.Launcher\Founderizer.Launcher.csproj -o "$stage\launcher" @common }
    if ($r.Code -ne 0) { throw "the launcher's publish for $a failed: $($r.Said)" }
}

function Pack([string]$a, [string]$stage, [string]$zip) {
    $files = "$stage\build"
    if (Test-Path $files) { Remove-Item -Recurse -Force $files }
    Copy-Item -Recurse -Path "$stage\app" -Destination $files
    Get-ChildItem -Path $files -Recurse -Filter '*.pdb' | Remove-Item -Force
    Copy-Item -Path "$stage\launcher\Founderizer.exe" -Destination "$files\Founderizer.exe"
    [IO.File]::WriteAllText("$files\build.json", '{"version":"' + $v + '","build":' + $b + ',"arch":"' + $a + '","tester":true}' + "`n",
                            (New-Object Text.UTF8Encoding $false))
    if (Test-Path $zip) { Remove-Item -Force $zip }
    $archive = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $at = (Resolve-Path $files).Path.TrimEnd('\') + '\'
        foreach ($file in (Get-ChildItem -Path $files -Recurse -File | Sort-Object FullName)) {
            [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $file.FullName.Substring($at.Length).Replace('\', '/'),
                                                                    [IO.Compression.CompressionLevel]::Optimal) | Out-Null
        }
    } finally { $archive.Dispose() }
}

# A copy of the x64 zip whose build.json is $json: a case of the setup.
function Rezip([string]$name, [string]$json) {
    $target = "$cases\$name.zip"
    Copy-Item -Force "$release\Founderizer-$v-x64.zip" $target
    $archive = [IO.Compression.ZipFile]::Open($target, [IO.Compression.ZipArchiveMode]::Update)
    try {
        $archive.GetEntry('build.json').Delete()
        $stream = $archive.CreateEntry('build.json').Open()
        try { $bytes = (New-Object Text.UTF8Encoding $false).GetBytes($json); $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
    } finally { $archive.Dispose() }
    Sum $name $target
}

if ($Mode -eq 'build') {
    if ($KeyLine -notmatch '^[A-Za-z0-9+/]{43}=$') { throw 'the run gives no Ed25519 key line' }
    if (-not (Test-Path C:\fz\src\windows\release\build-release.ps1)) { throw 'no sources in C:\fz\src: cloud.sh <lane> sync first' }
    if (Test-Path $top) { Remove-Item -Recurse -Force $top }
    New-Item -ItemType Directory -Force -Path "$top\key", $release, $cases, $src, "$top\src\vectors" | Out-Null
    [IO.File]::WriteAllText($keyFile, $KeyLine + "`n", (New-Object Text.UTF8Encoding $false))
    foreach ($name in 'Directory.Build.props', 'global.json', 'nuget.config', 'Founderizer.Core', 'Founderizer.Install',
                      'Founderizer.Launcher', 'Founderizer.Owner', 'Founderizer.Remote', 'Founderizer.Setup', 'Founderizer.Windows', 'release') {
        $from = "C:\fz\src\windows\$name"
        if (Test-Path -LiteralPath $from -PathType Container) {
            $r = Native { & robocopy.exe $from "$src\$name" /E /XD bin obj TestResults /NFL /NDL /NJH /NJS /NP }
            if ($r.Code -ge 8) { throw "robocopy of $name failed: $($r.Code)" }
        } else { Copy-Item -LiteralPath $from -Destination "$src\$name" }
    }
    Copy-Item C:\fz\src\vectors\agent-marks.json "$top\src\vectors\agent-marks.json"
    Copy-Item C:\fz\src\vectors\soft-foundry-icons.json "$top\src\vectors\soft-foundry-icons.json"
    'sources: ' + (Get-Content C:\fz\src\SOURCE.txt)
    Set-Location "$src\release"
    foreach ($project in '..\Founderizer.Windows\Founderizer.Windows.csproj', '..\Founderizer.Launcher\Founderizer.Launcher.csproj') {
        $r = Native { & $d restore $project --locked-mode --force -nologo }
        if ($r.Code -ne 0) { throw "the locked restore of $project failed: $($r.Said)" }
    }
    foreach ($a in 'x64', 'arm64') {
        Build $a "$top\release\stage-tester-$a" @('-p:FounderizerWelcome=true', '-p:FounderizerProofs=false')
        Pack $a "$top\release\stage-tester-$a" "$release\Founderizer-$v-$a.zip"
        Sum $a "$release\Founderizer-$v-$a.zip"
    }
    Rezip 'nomark' ('{"version":"' + $v + '","build":' + $b + ',"arch":"x64"}' + "`n")
    Rezip 'other' ('{"version":"' + $v + '","build":102,"arch":"x64","tester":true}' + "`n")
    # Guard 1: build-release.ps1 takes no build that another key made. Its -Reuse (with -Proofs, which a tester build
    # needs for it) packs a stage that the run's key made; the check of the built bytes must refuse it.
    Build 'x64' "$top\guard\stage-tester-x64" @('-p:FounderizerWelcome=true', '-p:FounderizerProofs=true')
    $r = Native { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$src\release\build-release.ps1" -Source $src -Version $v `
                    -Build $b -Arch x64 -Out "$top\guard" -Tester -Proofs -Reuse }
    $words = ($r.Said -split "`r?`n" | Where-Object { $_ -match 'tester-key.pub|first line' } | Select-Object -First 1)
    'guard build-release.ps1: ' + $(if ($r.Code -ne 0 -and $words) { 'refused: ' + $words.Trim() } else { "NOT REFUSED (exit $($r.Code))" })
    # The guard's exit is its answer, not this step's.
    $global:LASTEXITCODE = 0
    'built'
    return
}

# The setup of one case: the launcher with the zip and the manifest inside, published new, under the fixed setup's name.
function MakeSetup([string]$zip, [string]$manifest) {
    foreach ($f in "$src\Founderizer.Launcher\obj\case", "$src\Founderizer.Launcher\bin\case", "$cases\out") {
        if (Test-Path $f) { Remove-Item -Recurse -Force $f }
    }
    Push-Location "$src\release"
    try {
        $r = Native { & $d publish ..\Founderizer.Launcher\Founderizer.Launcher.csproj -c Release -r win-x64 '-p:FounderizerTester=true' `
            "-p:FounderizerTesterKeyFile=$keyFile" "-p:BuildZip=$zip" "-p:BuildManifest=$manifest" '-p:IntermediateOutputPath=obj\case\x64\' `
            '-p:OutputPath=bin\case\x64\' -o "$cases\out" -nologo --no-restore }
        if ($r.Code -ne 0) { throw "the setup's publish failed: $($r.Said)" }
    } finally { Pop-Location }
    Copy-Item -Force "$cases\out\Founderizer.exe" "$cases\$setupName"
    "$cases\$setupName"
}

# WER's values of this user for the app's own names: 'name=value', sorted.
function OurValues {
    $k = Get-Item $werKey -ErrorAction SilentlyContinue
    if (-not $k) { return @() }
    @($k.GetValueNames() | Where-Object { $n = $_; @($ourNames | Where-Object { $n -like $_ }).Count } | Sort-Object |
      ForEach-Object { "$_=" + $k.GetValue($_) })
}

# Each file of the install folder (path, size, SHA-256), each WER value of this user, and the two entries.
function Listing {
    if (Test-Path $root) {
        $at = (Resolve-Path $root).Path.TrimEnd('\') + '\'
        foreach ($f in (Get-ChildItem $root -Recurse -Force | Sort-Object FullName)) {
            $rel = $f.FullName.Substring($at.Length)
            if ($f.PSIsContainer) { "folder $rel" } else { "file $rel $($f.Length) " + (Get-FileHash -Algorithm SHA256 -LiteralPath $f.FullName).Hash.ToLowerInvariant() }
        }
    } else { 'no install folder' }
    $k = Get-Item $werKey -ErrorAction SilentlyContinue
    if ($k) { foreach ($n in ($k.GetValueNames() | Sort-Object)) { "wer $n $($k.GetValueKind($n)) $($k.GetValue($n))" } } else { 'no wer key' }
    'start menu entry ' + (Test-Path "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Founderizer.lnk")
    'uninstall entry ' + (Test-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Founderizer')
}

# What a refused case may leave: the folder of update.log only. The values of WER stay, for the end state to read.
function ClearFolder {
    if (Test-Path "$root\Founderizer.exe") { throw "a case left a launcher in $root" }
    if (Test-Path $root) { Remove-Item -Recurse -Force $root }
}

function Case([string]$name, [string]$zip, [string]$manifest, [string]$want) {
    ClearFolder
    $setup = MakeSetup $zip $manifest
    $run = Start-Process -FilePath $setup -ArgumentList '--no-start' -Wait -PassThru
    $builds = @(Get-ChildItem "$root\builds" -Directory -ErrorAction SilentlyContinue)
    $refusal = @(Get-Content "$root\update.log" -ErrorAction SilentlyContinue | Where-Object { $_ -match 'setup: refused: ' } | Select-Object -Last 1)
    $ok = $run.ExitCode -ne 0 -and $builds.Count -eq 0 -and $refusal -and ("$refusal").Contains($want)
    "case ${name}: $(if ($ok) { 'refused, as it must' } else { 'NOT AS IT MUST' }) (exit $($run.ExitCode), builds $($builds.Count)): " +
        ("$refusal" -replace '^.*setup: ', '')
    $script:failed += @(if (-not $ok) { $name })
}

if ($Mode -eq 'run') {
    $script:failed = @()
    $keep = "$top\keep"
    # Another run's install folder and this user's WER values: kept, and put back exactly at the end.
    New-Item -ItemType Directory -Force -Path $keep | Out-Null
    if (Test-Path $root) { Copy-Item -Recurse -Force $root "$keep\install" }
    if (Get-Item $werKey -ErrorAction SilentlyContinue) {
        $r = Native { & reg.exe export $werReg "$keep\wer.reg" /y }
        if ($r.Code -ne 0) { throw "reg export failed: $($r.Code)" }
    }
    $before = @(Listing)
    $before | ForEach-Object { 'before ' + $_ }
    $ours = @(OurValues)
    'our values before: ' + $(if ($ours) { $ours -join ', ' } else { 'none' })
    try {
        if (Test-Path $root) { Remove-Item -Recurse -Force $root }
        $x64 = "$release\Founderizer-$v-x64.zip"
        Case 'held' $x64 "$cases\held.json" 'is held by us'
        Case 'arch' "$release\Founderizer-$v-arm64.zip" "$cases\arch.json" 'another kind of PC'
        Case 'move' "$cases\nomark.zip" "$cases\move.json" 'does not say "tester": true'
        Case 'nomark' "$cases\nomark.zip" "$cases\nomark.json" 'does not say "tester": true'
        Case 'other' "$cases\other.zip" "$cases\other.json" 'where the signed manifest names'
        ClearFolder
        $setup = MakeSetup $x64 "$cases\good.json"
        $run = Start-Process -FilePath $setup -ArgumentList '--no-start' -Wait -PassThru
        $installed = (Get-Content "$root\current" -ErrorAction SilentlyContinue) -eq $b -and (Test-Path "$root\Founderizer.exe")
        "good: $(if ($run.ExitCode -eq 0 -and $installed) { 'installed' } else { "NOT INSTALLED (exit $($run.ExitCode))" })"
        if (-not ($run.ExitCode -eq 0 -and $installed)) { $script:failed += 'good' }
        $run = Start-Process -FilePath "$root\Founderizer.exe" -ArgumentList '--uninstall' -Wait -PassThru
        foreach ($i in 1..30) { if (-not (Test-Path $root)) { break }; Start-Sleep -Seconds 2 }
        $gone = -not (Test-Path $root) -and -not (Test-Path "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Founderizer.lnk") -and
                -not (Test-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Founderizer')
        "removal: $(if ($gone) { 'the folder and both entries are gone' } else { 'NOT GONE' })"
        if (-not $gone) { $script:failed += 'removal' }
        # The end state: no WER value that the cases' runs set, and each one that was there before the first setup.
        $after = @(OurValues)
        $same = ($after -join "`n") -ceq ($ours -join "`n")
        'our values after the removal: ' + $(if ($after) { $after -join ', ' } else { 'none' }) + $(if ($same) { ': as before' } else { ': NOT AS BEFORE' })
        if (-not $same) { $script:failed += 'wer' }
    } finally {
        if (Test-Path $root) { Remove-Item -Recurse -Force $root }
        if (Test-Path "$keep\install") { Copy-Item -Recurse -Force "$keep\install" $root }
        if (Get-Item $werKey -ErrorAction SilentlyContinue) { Remove-Item -Recurse -Force $werKey }
        if (Test-Path "$keep\wer.reg") {
            $r = Native { & reg.exe import "$keep\wer.reg" }
            if ($r.Code -ne 0) { throw "reg import failed: $($r.Code)" }
        }
        Remove-Item -Force -ErrorAction SilentlyContinue "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Founderizer.lnk"
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Founderizer'
        $after = @(Listing)
        $equal = ($after -join "`n") -ceq ($before -join "`n")
        if ($equal) { 'put back: equal to before' } else { 'put back: NOT EQUAL'; $after | ForEach-Object { 'after ' + $_ } }
        if (-not $equal) { $script:failed += 'put-back' }
    }
    if ($script:failed) { "failed: $($script:failed -join ', ')" } else { 'cases done' }
    $global:LASTEXITCODE = 0
    return
}

if ($Mode -eq 'clean') {
    if (Test-Path $top) { Remove-Item -Recurse -Force $top }
    'cleaned: ' + -not (Test-Path $top)
    return
}
throw "tester-cases.ps1 -Mode build | run | clean"
