# no-reports.ps1: read only. Whether a crash on this Windows machine can leave it, or leave a dump of the program's
# memory on it (cloud/README.md, "No crash reports"). cloud/cloud.sh (make and each start) and vm.sh (create, each start
# and no-reports) send it over SSH and read its lines: "edition: ...", one "fault: ..." for each way that is open, then
# "fix: <one PowerShell command>" for the faults that a command can close, or "clean" when there is no fault. The other
# lines are facts for the log. It changes nothing.
# A statement that fails stops the read (no "clean" line then): each read that may find nothing says so itself, with
# -ErrorAction SilentlyContinue.
$ErrorActionPreference = 'Stop'
# The user's own hive by its SID, so that a command also works as SYSTEM (proof A's PC through Azure's run command).
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$faults = New-Object System.Collections.Generic.List[string]
$fix = New-Object System.Collections.Generic.List[string]
$cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
# "Diagnostic data off" (AllowTelemetry 0) is for Windows Server, Enterprise and Education only. Other editions take 0 as
# "Required" (1), which still sends app-crash events: there the lowest level is 1, and DiagTrack must be stopped and off.
$lowest = if ("$($cv.EditionID)" -match '^(Server|Enterprise|Education)') { 0 } else { 1 }
"edition: $($cv.EditionID) ($($cv.ProductName)), lowest diagnostic data level $lowest"
$wer = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting'
foreach ($want in @(@($wer, 'Disabled', 1), @("$wer\Consent", 'DefaultConsent', 1), @("$wer\Consent", 'DefaultOverrideBehavior', 1),
                    @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection', 'AllowTelemetry', $lowest),
                    @('HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet', 'SubmitSamplesConsent', 2))) {
    $key = Get-Item -LiteralPath $want[0] -ErrorAction SilentlyContinue
    $found = if ($key -and $null -ne $key.GetValue($want[1])) { '{0} {1}' -f $key.GetValueKind($want[1]), $key.GetValue($want[1]) } else { 'not set' }
    # AllowTelemetry may be below the edition's lowest level too (an edition that this file does not know gets 1, and a
    # value of 0 there is kept, never raised).
    $ok = if ($want[1] -eq 'AllowTelemetry') { $found -match '^DWord (\d+)$' -and [int]$Matches[1] -le $want[2] } else { $found -eq "DWord $($want[2])" }
    if (-not $ok) {
        $faults.Add("the machine policy $($want[0].Replace('HKLM:\', 'HKLM\'))\$($want[1]) is $found, not a DWORD $($want[2])")
        $fix.Add("reg.exe add ""$($want[0].Replace('HKLM:\', 'HKLM\'))"" /v $($want[1]) /t REG_DWORD /d $($want[2]) /f")
        if ($want[1] -eq 'AllowTelemetry' -and $lowest -eq 0) { $fix.Add('Restart-Service -Name DiagTrack -Force') }
    }
}
# Defender's own value, which a policy that it does not take (Tamper Protection) leaves as it was: 2 is "Never send". A
# read that fails is a fault too while Defender's service is there.
$defender = Get-Service -Name WinDefend -ErrorAction SilentlyContinue
try { $samples = (Get-MpPreference -ErrorAction Stop).SubmitSamplesConsent } catch { $samples = $null }
"Defender: " + $(if ($defender) { "the service $($defender.Status)" } else { 'no service' }) + ", SubmitSamplesConsent " + $(if ($null -eq $samples) { 'not read' } else { "$samples" })
if (($null -eq $samples -and $defender) -or ($null -ne $samples -and "$samples" -ne '2' -and "$samples" -ne 'NeverSend')) {
    $faults.Add("Microsoft Defender can upload a test build that it does not know: its SubmitSamplesConsent is " + $(if ($null -eq $samples) { 'not read' } else { "$samples" }) + ", not 2 (Never send)")
    $fix.Add('Set-MpPreference -SubmitSamplesConsent NeverSend')
}
$diag = Get-Service -Name DiagTrack -ErrorAction SilentlyContinue
"DiagTrack: " + $(if ($diag) { "$($diag.Status), start $($diag.StartType)" } else { 'no such service' })
if ($lowest -eq 1 -and $diag -and ("$($diag.Status)" -ne 'Stopped' -or "$($diag.StartType)" -ne 'Disabled')) {
    $faults.Add("this edition takes no AllowTelemetry 0, and DiagTrack is $($diag.Status) with start $($diag.StartType), not Stopped and Disabled")
    $fix.Add('Set-Service -Name DiagTrack -StartupType Disabled; Stop-Service -Name DiagTrack -Force')
}
# A just-in-time debugger with Auto 1 starts at each unhandled exception, before Windows Error Reporting.
foreach ($path in 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AeDebug', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\AeDebug') {
    $key = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    $auto = if ($key) { $key.GetValue('Auto') } else { $null }
    $debugger = if ($key) { $key.GetValue('Debugger') } else { $null }
    "$($path.Replace('HKLM:\', 'HKLM\')): Auto " + $(if ($null -eq $auto) { 'not set' } else { "$auto" }) + ', Debugger ' + $(if ($debugger) { "$debugger" } else { 'none' })
    if ("$auto".Trim() -eq '1') {
        $faults.Add("a just-in-time debugger starts at each crash: $($path.Replace('HKLM:\', 'HKLM\'))\Auto is 1 (Debugger: $debugger)")
        $fix.Add("reg.exe add ""$($path.Replace('HKLM:\', 'HKLM\'))"" /v Auto /t REG_SZ /d 0 /f")
    }
}
# Image File Execution Options and SilentProcessExit of our programs: either can start another program or write a dump
# at a program's end, also through a subkey with a path (UseFilter and FilterFullPath). Our programs need no entry at
# all, so any key of theirs is a fault, and its command removes it whole. Our programs: the app, the launcher and the
# setup (Founderizer*), the test host (testhost*), dotnet, and the lanes' control.
$names = '^(Founderizer.*|testhost.*|dotnet|fz-wer-control)\.exe$'
# Image File Execution Options is one key for both registry views (a value written in the native view shows under
# WOW6432Node too: measured on lane 1), so the native view is read once. For SilentProcessExit the WOW6432Node view is
# read too, for a name that the native view does not hold.
$seen = @{}
foreach ($root in 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options', 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SilentProcessExit', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\SilentProcessExit') {
    foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match $names })) {
        $what = (Split-Path -Leaf $root) + '\' + $key.PSChildName
        if ($seen.ContainsKey($what)) { continue }
        $seen[$what] = $true
        $values = @($key.GetValueNames() | ForEach-Object { "$_=" + $key.GetValue($_) }) + @($key.GetSubKeyNames() | ForEach-Object { "subkey $_" })
        $faults.Add("$($key.Name) is there ($(if ($values) { $values -join ', ' } else { 'empty' })): it can start another program or write a dump at the program's end")
        $fix.Add("reg.exe delete ""$($key.Name)"" /f")
    }
}
# Local dumps: a file on the machine, but a copy of the program's memory, which another program can send.
foreach ($pair in @(@('HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps', 'HKLM\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps'),
                    @('HKCU:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps', "HKU\$sid\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps"))) {
    if (Test-Path -LiteralPath $pair[0]) {
        $faults.Add("Windows Error Reporting keeps a dump of each crash: the key $($pair[1]) is there")
        $fix.Add("reg.exe delete ""$($pair[1])"" /f")
    }
}
foreach ($scope in 'Machine', 'User', 'Process') {
    foreach ($name in 'DOTNET_DbgEnableMiniDump', 'DOTNET_EnableCrashReport', 'COMPlus_DbgEnableMiniDump', 'COMPlus_EnableCrashReport') {
        $value = [Environment]::GetEnvironmentVariable($name, $scope)
        # A Process value that the Machine or User environment gives is that value's fault already.
        if ($null -eq $value -or ($scope -eq 'Process' -and ($null -ne [Environment]::GetEnvironmentVariable($name, 'Machine') -or $null -ne [Environment]::GetEnvironmentVariable($name, 'User')))) { continue }
        if ($scope -eq 'Process') {
            $faults.Add("the .NET runtime keeps a dump of each crash: $name=$value in the environment of this session's processes, from neither the machine's nor the user's (a source can be sshd's own service value HKLM\SYSTEM\CurrentControlSet\Services\sshd\Environment, or a value set at boot): remove it at its source, then restart the machine (a lane: cloud.sh <lane> stop, then start; else Restart-Computer)")
        } elseif ($scope -eq 'User') {
            $faults.Add("the .NET runtime keeps a dump of each crash: $name=$value in the user's environment")
            $fix.Add("reg.exe delete ""HKU\$sid\Environment"" /v $name /f")
        } else {
            $faults.Add("the .NET runtime keeps a dump of each crash: $name=$value in the machine's environment")
            $fix.Add("[Environment]::SetEnvironmentVariable(""$name"", `$null, ""Machine"")")
        }
    }
}
# An agent of Azure that can send the Application log, whose events 1000, 1025 and 1026 hold an exception's message and
# stack: Azure Monitor Agent, the Log Analytics agent (HealthService), the diagnostics extension. No command here
# removes one: its fault names it.
$plugins = @(Get-ChildItem -LiteralPath 'C:\Packages\Plugins' -Directory -ErrorAction SilentlyContinue | ForEach-Object Name)
"Azure's extensions on the machine: " + $(if ($plugins) { $plugins -join ', ' } else { 'none' })
$agents = @(Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(HealthService|AzureMonitorAgent|AMAExtHealthMonitor)$' } | ForEach-Object { "the service $($_.Name)" })
$agents += @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^(MonAgent.*|HealthService|DiagnosticsPlugin)$' } | ForEach-Object { "the process $($_.ProcessName)" } | Sort-Object -Unique)
$agents += @($plugins | Where-Object { $_ -match 'Monitor|Diagnostics|Insights' } | ForEach-Object { "Azure's extension $_" })
foreach ($agent in $agents) { $faults.Add("an agent that can send the Application log is on the machine: $agent (remove it by hand: no command here does)") }
foreach ($f in $faults) { "fault: $f" }
if ($faults.Count) { if ($fix.Count) { 'fix: ' + ($fix -join '; ') } } else { 'clean' }
