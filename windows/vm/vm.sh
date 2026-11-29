#!/bin/bash
# The Windows build VM on a Mac (README.md in this folder): Windows 11 for ARM64
# in UTM's own QEMU, run with no window, driven over SSH with a key.
#
#   vm.sh create              make the VM from the downloads and install Windows (once)
#   vm.sh start               start the VM, wait until SSH answers, and read that no crash leaves it (no-reports.ps1):
#                             the start fails at a fault, and sets nothing
#   vm.sh no-reports [<then> [<run>]]   the same read on any machine that vm.sh reaches; <then> is the step that the
#                             failure line names after its command, and <run> how that command runs (proof-a/
#                             azure-pc-make.sh forward gives Azure's run command). run, desktop, picture and hold read
#                             first too, and refuse at a fault. The mark no-reports-clean in FZ_VM_DIR is only the
#                             record of the last clean read
#   vm.sh stop                shut Windows down and wait until QEMU has ended
#   vm.sh status              say whether the VM runs, and its uptime
#   vm.sh run <command>       run a PowerShell command in the VM (an SSH session), after the read of no-reports.ps1
#   vm.sh fix <command>       the same with no read: only for the command of a failed read
#   vm.sh copy <from> <to>    copy files with scp; write the VM's side as vm:<path>
#   vm.sh desktop <command>   run a PowerShell command in the signed-in user's desktop
#                             session, wait for it, and print its output
#   vm.sh picture [file.png]  a picture of the Windows desktop, taken in the VM
#   vm.sh screen [file.png]   a picture of the VM's display, taken by QEMU (also before Windows runs)
#                             (both refuse while the mark "value-on-screen" is in the VM's folder: proof-a/secret.sh
#                             writes it before it types a value, and removes it once the value's field is empty or gone;
#                             so does desktop with pictures/frames.ps1, notify.ps1 or toastpress.ps1)
#   vm.sh keys <key...>       press keys through QEMU (QEMU key names: ret, spc, esc, ...)
#   vm.sh type                types one line that it reads on its input (letters, digits, "-", "_" and "#", the last
#                             two with Shift on the VM's US keyboard) through QEMU's keyboard, into what has the
#                             focus: a code goes in as a person types it, in no argument, no file and no log
#   vm.sh hold                before a proof run: take the VM for FZ_VM_USER (refused while another user has it), pause
#                             Windows' updates for a day and make the next 18 hours its active hours, so that Windows
#                             restarts in none of them; refuse while a restart waits
#   vm.sh release             after the run: Windows' updates and active hours as they were, and the VM free again; only
#                             for the FZ_VM_USER that holds it (hold and release refuse with no FZ_VM_USER)
#
# Settings, each with a default:
#   FZ_VM_DIR       the VM's folder, outside any repository ($HOME/VMs/founderizer-windows)
#   FZ_VM_KEY       the SSH key of this Mac for the VM ($HOME/.ssh/founderizer-windows-vm)
#   FZ_VM_PORT      the port on 127.0.0.1 that reaches the VM's SSH (52222)
#   FZ_VM_HOST      the address of a Windows machine that SSH reaches directly, with no QEMU (127.0.0.1: the VM through
#                   QEMU's forward). cloud/cloud.sh sets it, FZ_VM_DIR and FZ_VM_PORT for a build machine at Azure; then
#                   only run, copy, desktop, picture, hold and release apply (QEMU's create, start, stop, status, screen,
#                   keys and type refuse), and known_hosts in FZ_VM_DIR must hold the machine's key: a key that is not
#                   there is refused, never taken on its first use
#   FZ_VM_UTM       UTM's app (/Applications/UTM.app); vm.sh runs only with UTM 5.0.8
#   FZ_VM_CPUS, FZ_VM_MEMORY_MB, FZ_VM_DISK      6, 16384, 100G
#   FZ_VM_SCREEN    the size of the VM's screen, as the display driver offers it (2880x1800: 1440 x 900 at 200%,
#                   the size of the approved pictures of the Windows app)
#   FZ_VM_WINDOWS_ISO, FZ_VM_TOOLS_ISO           the downloads that create uses
#   FZ_VM_USER      who takes the VM with hold, until release: a session's name (no default: hold and release
#                   refuse with none)
set -euo pipefail
# Every file, folder and socket that vm.sh or QEMU makes is the user's alone.
umask 077

here="$(cd "$(dirname "$0")" && pwd)"
dir="${FZ_VM_DIR:-$HOME/VMs/founderizer-windows}"
key="${FZ_VM_KEY:-$HOME/.ssh/founderizer-windows-vm}"
port="${FZ_VM_PORT:-52222}"
host="${FZ_VM_HOST:-127.0.0.1}"
remote=""
[ -n "${FZ_VM_HOST:-}" ] && remote=yes
utm="${FZ_VM_UTM:-/Applications/UTM.app}"
# The UTM whose QEMU, swtpm and firmware this VM was made and tested with.
utm_version="5.0.8"
cpus="${FZ_VM_CPUS:-6}"
memory="${FZ_VM_MEMORY_MB:-16384}"
disk_size="${FZ_VM_DISK:-100G}"
screen="${FZ_VM_SCREEN:-2880x1800}"
windows_iso="${FZ_VM_WINDOWS_ISO:-$dir/downloads/windows/Windows11_Client_arm64_en-us_26300_9457.iso}"
tools_iso="${FZ_VM_TOOLS_ISO:-$dir/downloads/guest-tools/utm-guest-tools-0.1.271.iso}"
user="builder"

launcher="$dir/bin/fz-qemu-launcher"
frameworks="$utm/Contents/Frameworks"
firmware="$utm/Contents/Resources/qemu"
run_dir="$dir/run"
qmp_socket="$run_dir/qmp.sock"
tpm_socket="$run_dir/swtpm.sock"

say() { printf '%s\n' "$*" >&2; }
die() { say "vm.sh: $*"; exit 1; }

ssh_options() {
    printf '%s\n' -F /dev/null -i "$key" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes \
        -o UserKnownHostsFile="$dir/known_hosts" -o StrictHostKeyChecking="$([ -z "$remote" ] && echo accept-new || echo yes)" \
        -o ConnectTimeout=5 -o ServerAliveInterval=15 -o LogLevel=ERROR
}

vm_ssh() {
    local options=()
    while IFS= read -r line; do options+=("$line"); done < <(ssh_options)
    ssh "${options[@]}" -p "$port" "$user@$host" "$@"
}

# Runs a PowerShell script (stdin) in the VM with -EncodedCommand, so no quoting reaches the shells between.
# PowerShell writes the errors of an encoded command as CLIXML; the wrapper writes them to stderr as text.
vm_powershell() {
    local wrapped
    wrapped="$(python3 -I -c '
import base64, sys
script = sys.stdin.read()
wrapped = """$ProgressPreference = "SilentlyContinue"
try {
    & {
%s
    } 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) { [Console]::Error.WriteLine(($_ | Out-String).TrimEnd()) } else { $_ }
    }
} catch {
    [Console]::Error.WriteLine(($_ | Out-String).TrimEnd())
    exit 1
}
if ($LASTEXITCODE) { exit $LASTEXITCODE }
""" % script
sys.stdout.write(wrapped)
')"
    local encoded
    encoded="$(printf '%s' "$wrapped" | python3 -I -c 'import base64,sys; print(base64.b64encode(sys.stdin.read().encode("utf-16-le")).decode())')"
    if [ "${#encoded}" -lt 7000 ]; then
        vm_ssh "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded"
        return
    fi
    # cmd.exe, the SSH shell, takes at most 8,191 characters: a longer script goes over as a file.
    local name local_file code=0
    name="fz-script-$(date +%s)-$$-$RANDOM.ps1"
    local_file="$(mktemp "${TMPDIR:-/tmp}/fz-script.XXXXXX")"
    printf '%s' "$wrapped" > "$local_file"
    vm_ssh "if not exist C:\\fz\\run mkdir C:\\fz\\run" >/dev/null
    copy_files "$local_file" "vm:C:/fz/run/$name"
    rm -f "$local_file"
    vm_ssh "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\\fz\\run\\$name" || code=$?
    vm_ssh "del C:\\fz\\run\\$name" >/dev/null 2>&1 || true
    return "$code"
}

# Runs one PowerShell command text in the VM, as vm_powershell does.
vm_ps() {
    printf '%s' "$*" | vm_powershell
}

check_utm() {
    local found
    found="$(plutil -extract CFBundleShortVersionString raw "$utm/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$found" != "$utm_version" ]; then
        die "UTM at $utm is version ${found:-unknown}, not $utm_version. This VM runs only with the UTM it was made with. Install UTM $utm_version again, or test the new version and change utm_version in vm.sh."
    fi
}

running() {
    [ -f "$run_dir/qemu.pid" ] && kill -0 "$(cat "$run_dir/qemu.pid")" 2>/dev/null
}

ssh_answers() {
    vm_ssh 'exit 0' >/dev/null 2>&1
}

wait_for_ssh() {
    local limit="${1:-600}" waited=0
    until ssh_answers; do
        running || die "QEMU ended; see $run_dir/qemu.log"
        [ "$waited" -ge "$limit" ] && die "no SSH answer after $limit seconds"
        sleep 5
        waited=$((waited + 5))
    done
}

# No crash leaves the machine (README.md, "What Windows Setup and the first-logon script change in Windows"): the read
# of no-reports.ps1 (the machine policy Disabled of Windows Error Reporting at 1, the one that stops its reports; the
# consent policies; AllowTelemetry at the edition's lowest level; DiagTrack and dmwappushservice stopped and Disabled;
# no just-in-time debugger, no local dump, no agent that sends the event log). setup/first-logon.ps1 sets the values in
# the VM, proof-a/azure-pc-setup.ps1 on proof A's PC at Azure; create, each start and no-reports read them, and stop at a
# fault. run, desktop, picture and hold read first too. They never set a value: the failure line names the one
# command that closes each fault that a command can close, with vm.sh fix (a machine made before 28 November 2026
# needs it once). A caller names the machine and its fix verb in FZ_VM_NAME and FZ_VM_FIX (cloud/cloud.sh: "lane 1's
# machine", "cloud.sh 1 fix"); they change the words only. check_no_error_reports <what the caller does after it> [<run>]
check_no_error_reports() {
    local again="$1" run="${2:-${FZ_VM_FIX:-}}" who="${FZ_VM_NAME:-the machine of $dir}" said faults fix then="" base
    # The mark is only the record of the last clean read: each verb that can start a program reads again.
    rm -f "$dir/no-reports-clean"
    said="$(vm_ps "$(cat "$here/no-reports.ps1")" | tr -d '\r')" ||
        die "the read of crash reports on $who did not run, or stopped at an error (above); it runs"
    if printf '%s\n' "$said" | grep -qx clean && ! printf '%s\n' "$said" | grep -q '^fault: '; then
        printf '%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(printf '%s\n' "$said" | sed -n 's/^edition: //p')" > "$dir/no-reports-clean"
        say "no crash reports: $(printf '%s\n' "$said" | sed -n 's/^edition: //p'); Disabled, DefaultConsent and DefaultOverrideBehavior 1, AllowTelemetry at that level, DiagTrack and dmwappushservice stopped and Disabled, Defender's samples never sent and its core service's telemetry off, no debugger, no IFEO or SilentProcessExit of our programs, no local dump, no agent of the event log"
        return 0
    fi
    faults="$(printf '%s\n' "$said" | sed -n 's/^fault: //p' | sed '$!s/$/;/' | tr '\n' ' ' | sed 's/ $//')"
    fix="$(printf '%s\n' "$said" | sed -n 's/^fix: //p')"
    [ -n "$faults" ] || die "the read of crash reports on $who gave no verdict: $(printf '%s' "$said" | tr '\n' ' ')"
    [ -n "$run" ] || run="FZ_VM_DIR='$dir' FZ_VM_PORT=$port app/windows/vm/vm.sh fix"
    [ -n "$fix" ] && then=" Close it once, then $again: $run '$fix'"
    # A copy of proof A's clean PC (proof-a/clean-pc.sh) takes its state from the base: the command goes to the base.
    case "$(basename "$dir")" in
        founderizer-windows-proof-a-copy-*)
            base="${dir%-copy-*}"
            [ -f "$dir/remote" ] || then="$then (this is a copy of proof A's clean PC: give the command to its base, $base, started on its own port, so that each later copy has it)" ;;
    esac
    die "$who can send a crash to Microsoft or keep a dump of it: $faults. It runs; run, desktop, picture and hold refuse until a clean read.$then"
}

# Starts a program in a new session, detached from this shell, and writes its pid.
detach() {
    local log="$1" pidfile="$2"
    shift 2
    python3 -I -c '
import subprocess, sys
log = open(sys.argv[1], "ab")
process = subprocess.Popen(sys.argv[3:], stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
open(sys.argv[2], "w").write(str(process.pid))
' "$log" "$pidfile" "$@"
}

qmp() {
    python3 -I - "$qmp_socket" "$1" <<'PY'
import json, socket, sys
path, command = sys.argv[1], json.loads(sys.argv[2])
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(path)
f = s.makefile("rw")
json.loads(f.readline())
f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush()
json.loads(f.readline())
f.write(json.dumps(command) + "\n"); f.flush()
while True:
    reply = json.loads(f.readline())
    if "return" in reply or "error" in reply:
        break
print(json.dumps(reply))
sys.exit(1 if "error" in reply else 0)
PY
}

build_launcher() {
    [ -x "$launcher" ] && return 0
    "$here/launcher/build.sh" "$launcher" "$utm" >/dev/null
}

# start_vm [install|setup]: "install" boots the Windows disc and the setup disc, and QEMU ends at the guest's
# first restart (-no-reboot); "setup" boots the disk with the setup disc only; no word boots the disk alone.
start_vm() {
    local mode="${1:-}"
    running && { say "the VM runs already"; return 0; }
    [ -f "$dir/disk.qcow2" ] || die "no VM at $dir: run vm.sh create"
    check_utm
    build_launcher
    mkdir -p "$run_dir" "$dir/tpm"
    chmod 700 "$dir" "$run_dir" "$dir/tpm"
    rm -f "$qmp_socket" "$tpm_socket"

    detach "$run_dir/swtpm.log" "$run_dir/swtpm.pid" "$launcher" "$frameworks/swtpm.0.framework/swtpm.0" \
        --ctrl "type=unixio,path=$tpm_socket,terminate" --tpmstate "dir=$dir/tpm" --tpm2
    local i
    for i in $(seq 1 50); do [ -S "$tpm_socket" ] && break; sleep 0.1; done
    [ -S "$tpm_socket" ] || die "swtpm did not start; see $run_dir/swtpm.log"
    chmod 600 "$tpm_socket"

    local media=()
    if [ "$mode" = install ]; then
        media=(-no-reboot
               -device usb-storage,drive=cd0,removable=true,bootindex=0,bus=usb-bus.0
               -drive "if=none,media=cdrom,id=cd0,readonly=on,file.locking=off,file.filename=$windows_iso")
    fi
    if [ "$mode" = install ] || [ "$mode" = setup ]; then
        media+=(-device usb-storage,drive=cd1,removable=true,bus=usb-bus.0
                -drive "if=none,media=cdrom,id=cd1,readonly=on,file.locking=off,file.filename=$dir/setup.iso")
    fi
    detach "$run_dir/qemu.log" "$run_dir/qemu.pid" "$launcher" \
        "$frameworks/qemu-aarch64-softmmu.framework/qemu-aarch64-softmmu" \
        -L "$firmware" -name founderizer-windows \
        -machine virt,gic-version=3 -accel hvf -cpu host \
        -smp "cpus=$cpus,sockets=1,cores=$cpus,threads=1" -m "$memory" \
        -nodefaults -vga none -display none -device "virtio-ramfb,xres=${screen%x*},yres=${screen#*x}" \
        -drive "if=pflash,format=raw,unit=0,readonly=on,file.locking=off,file.filename=$firmware/edk2-aarch64-secure-code.fd" \
        -drive "if=pflash,unit=1,file.filename=$dir/efi_vars.fd" \
        -device nec-usb-xhci,id=usb-bus -device usb-tablet,bus=usb-bus.0 -device usb-kbd,bus=usb-bus.0 \
        -device nvme,drive=disk0,serial=fzdisk0,bootindex=1 \
        -drive "if=none,media=disk,id=disk0,discard=unmap,detect-zeroes=unmap,file.filename=$dir/disk.qcow2" \
        "${media[@]+"${media[@]}"}" \
        -device virtio-net-pci,netdev=net0,mac=52:54:00:46:5a:01 \
        -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:$port-:22" \
        -device virtio-rng-pci -device virtio-balloon-pci \
        -chardev "socket,id=chrtpm0,path=$tpm_socket" -tpmdev emulator,id=tpm0,chardev=chrtpm0 \
        -device tpm-crb-device,tpmdev=tpm0 \
        -qmp "unix:$qmp_socket,server=on,wait=off"
    for i in $(seq 1 100); do [ -S "$qmp_socket" ] && break; running || break; sleep 0.1; done
    running || die "QEMU did not start; see $run_dir/qemu.log"
    [ -S "$qmp_socket" ] || die "QEMU did not open its monitor; see $run_dir/qemu.log"
    chmod 600 "$qmp_socket"
}

stop_vm() {
    running || { say "the VM is not running"; return 0; }
    # The monitor presses the VM's power button, and Windows shuts down.
    qmp '{"execute":"system_powerdown"}' >/dev/null 2>&1 || true
    local waited=0
    while running && [ "$waited" -lt 120 ]; do sleep 2; waited=$((waited + 2)); done
    if running; then
        say "Windows did not answer the power button in 120 seconds; asking it over SSH"
        vm_ps 'Stop-Computer -Force' >/dev/null 2>&1 || true
        waited=0
        while running && [ "$waited" -lt 120 ]; do sleep 2; waited=$((waited + 2)); done
    fi
    if running; then
        say "Windows did not shut down; QEMU quits"
        qmp '{"execute":"quit"}' >/dev/null 2>&1 || kill "$(cat "$run_dir/qemu.pid")"
        sleep 3
    fi
    if [ -f "$run_dir/swtpm.pid" ] && kill -0 "$(cat "$run_dir/swtpm.pid")" 2>/dev/null; then
        sleep 2
        kill "$(cat "$run_dir/swtpm.pid")" 2>/dev/null || true
    fi
    rm -f "$run_dir/qemu.pid" "$run_dir/swtpm.pid" "$qmp_socket" "$tpm_socket"
    say "the VM is stopped"
}

desktop() {
    local command="$*" id encoded
    [ -n "$command" ] || die "desktop needs a command"
    id="fz-desktop-$(date +%s)-$$"
    encoded="$(printf '%s' "$command" | base64 | tr -d '\n')"
    {
        printf "\$id = '%s'\n\$encoded = '%s'\n\$user = '%s'\n" "$id" "$encoded" "$user"
        cat <<'PS'
$ErrorActionPreference = 'Stop'
$folder = 'C:\fz\desktop'
New-Item -ItemType Directory -Force -Path $folder | Out-Null
$command = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded))
$out = Join-Path $folder "$id.out"
$exit = Join-Path $folder "$id.exit"
$wrapper = Join-Path $folder "$id.ps1"
$body = @"
`$code = 0
try { & {
$command
} *>&1 | Out-File -FilePath '$out' -Encoding utf8; if (`$LASTEXITCODE) { `$code = `$LASTEXITCODE } }
catch { `$_ | Out-File -FilePath '$out' -Append -Encoding utf8; `$code = 1 }
Set-Content -Path '$exit' -Value `$code
"@
Set-Content -Path $wrapper -Value $body -Encoding utf8
$action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$wrapper`""
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 2)
Register-ScheduledTask -TaskName $id -Action $action -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $id
$deadline = (Get-Date).AddHours(2)
while (-not (Test-Path $exit)) {
    if ((Get-Date) -gt $deadline) { throw "no end after two hours: $id" }
    Start-Sleep -Milliseconds 500
}
Start-Sleep -Milliseconds 200
Unregister-ScheduledTask -TaskName $id -Confirm:$false
if (Test-Path $out) { Get-Content -Path $out -Encoding utf8 }
$code = [int](Get-Content -Path $exit)
Remove-Item -Path $wrapper, $out, $exit -ErrorAction SilentlyContinue
exit $code
PS
    } | vm_powershell
}

picture() {
    local out="${1:-$PWD/windows-desktop-$(date +%Y%m%d-%H%M%S).png}" name
    name="picture-$(date +%s)-$$.png"
    desktop "\$path = 'C:\\fz\\desktop\\$name'
$(cat <<'PS'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class FzDpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }'
[FzDpi]::SetProcessDPIAware() | Out-Null
$bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
$bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$graphics.CopyFromScreen($bounds.Left, $bounds.Top, 0, 0, $bitmap.Size)
$bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
$graphics.Dispose(); $bitmap.Dispose()
Write-Output ("{0}x{1}" -f $bounds.Width, $bounds.Height)
PS
)" >&2
    copy_files "vm:C:/fz/desktop/$name" "$out"
    vm_ps "Remove-Item -Path 'C:\\fz\\desktop\\$name'" >/dev/null
    printf '%s\n' "$out"
}

copy_files() {
    local options=() arguments=() item
    while IFS= read -r line; do options+=("$line"); done < <(ssh_options)
    for item in "$@"; do
        case "$item" in
            vm:*) arguments+=("$user@$host:${item#vm:}") ;;
            *) arguments+=("$item") ;;
        esac
    done
    scp -q -r "${options[@]}" -P "$port" "${arguments[@]}"
}

create_vm() {
    [ -f "$dir/disk.qcow2" ] && die "a VM exists at $dir already"
    [ -f "$windows_iso" ] || die "no Windows ISO at $windows_iso"
    [ -f "$tools_iso" ] || die "no UTM guest tools disc at $tools_iso"
    [ -f "$key.pub" ] || die "no public key at $key.pub"
    check_utm
    mkdir -p "$dir/tpm" "$run_dir"
    chmod 700 "$dir" "$dir/tpm" "$run_dir"
    build_launcher
    "$launcher" "$frameworks/qemu-img.framework/qemu-img" create -q -f qcow2 "$dir/disk.qcow2" "$disk_size"
    cp "$firmware/edk2-arm-secure-vars.fd" "$dir/efi_vars.fd"
    "$here/make-setup-iso.sh" "$tools_iso" "$key.pub" "$dir/setup.iso" >/dev/null
    rm -f "$dir/known_hosts"
    start_vm install
    # The Windows disc asks for a key before it boots from CD: press one, a few times, early.
    local i
    for i in $(seq 1 12); do sleep 1; qmp '{"execute":"send-key","arguments":{"keys":[{"type":"qcode","data":"spc"}]}}' >/dev/null 2>&1 || true; done
    # Windows Setup's first restart ends this QEMU run (-no-reboot). The next run boots the disk with the setup
    # disc only: in one of two installs, Windows hung at a Setup restart with both USB discs attached and the CD
    # first in the boot order, and booted at once without them.
    say "Windows Setup copies Windows to the disk (about 10 minutes)"
    local waited=0
    while running; do
        [ "$waited" -ge 3600 ] && die "Windows Setup did not restart in 60 minutes; see vm.sh screen"
        sleep 5
        waited=$((waited + 5))
    done
    local used
    used="$(du -k "$dir/disk.qcow2" | cut -f1)"
    [ "$used" -gt 4000000 ] || die "QEMU ended before Windows Setup copied Windows (disk ${used} KB); see $run_dir/qemu.log"
    waited=0
    while [ -f "$run_dir/swtpm.pid" ] && kill -0 "$(cat "$run_dir/swtpm.pid")" 2>/dev/null && [ "$waited" -lt 30 ]; do
        sleep 1
        waited=$((waited + 1))
    done
    start_vm setup
    say "Windows Setup goes on from the disk; it ends with the first sign-in, the setup script and a restart (about 20 minutes)"
    wait_for_ssh 5400
    local code
    waited=0
    while true; do
        code=0
        vm_ps 'if (Test-Path C:\ProgramData\fz-setup\done) { exit 0 } elseif (Test-Path C:\ProgramData\fz-setup\failed) { exit 2 } else { exit 1 }' >/dev/null 2>&1 || code=$?
        [ "$code" -eq 0 ] && break
        [ "$code" -eq 2 ] && die "the first-logon script failed: vm.sh run 'Get-Content C:\ProgramData\fz-setup\first-logon.log'"
        [ "$waited" -ge 1800 ] && die "the first-logon script did not end in 30 minutes"
        sleep 10
        waited=$((waited + 10))
    done
    # The script restarts Windows 15 seconds after it writes its done file. Wait for a boot after that file,
    # and for the desktop session that the automatic sign-in started after that boot.
    waited=0
    until vm_ps "\$done = (Get-Item C:\\ProgramData\\fz-setup\\done).LastWriteTimeUtc; \$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime; if (\$boot.ToUniversalTime() -gt \$done -and (Get-Process explorer -IncludeUserName -ErrorAction SilentlyContinue | Where-Object { \$_.UserName -like '*\\$user' -and \$_.StartTime -ge \$boot })) { exit 0 } else { exit 1 }" >/dev/null 2>&1; do
        [ "$waited" -ge 900 ] && die "no restart with a desktop session of $user after the first-logon script"
        sleep 5
        waited=$((waited + 5))
    done
    check_no_error_reports "go on with vm.sh start"
    say "Windows is installed, and $user is signed in"
}

# A proof run must not lose Windows in its middle: Windows Update restarted the VM at 02:28 UTC on 14 November 2026
# (MoUsoCoreWorker, then TrustedInstaller), with the user signed in, past NoAutoRebootWithLoggedOnUsers. The hold
# uses Windows' own pause of updates (what Settings > Windows Update > Pause writes) and its active hours, in which
# Windows restarts for no update. It never restarts Windows itself: a restart also ends a Tailscale sign-in that waits.
# Who uses the VM, since when: one line in the VM's folder on the Mac, which hold writes and release removes. A second
# user's hold reads it and refuses, so that two sessions do not run builds or pictures in the VM at once. Both take
# FZ_VM_USER and refuse with none, and a release frees only the hold of its own user: a release under another name took
# Windows' update pause off under that session's run (U2, 22 November 2026). A release restores Windows first and frees
# the VM after: a restore that fails keeps the hold, so that no other session takes a VM whose updates stay paused.
in_use="$dir/in-use"
# A value of the hidden prompt (a token) shows character by character in a text field until the page takes it: no
# picture of the VM is taken while proof-a/secret.sh's mark says that one can be on the screen. That covers picture,
# screen, and a desktop command that runs one of the scripts that take the screen (pictures/frames.ps1, notify.ps1,
# toastpress.ps1).
no_value_on_screen() {
    [ ! -f "$dir/value-on-screen" ] || die "a value of the hidden prompt can be on the VM's screen: no picture. Do both steps: empty its field (pictures/pick.ps1 -Field), and close the window that took the keys, if any, with no save and no picture (in Founderizer's own window: empty that element). A password box shows no character: for it, only the window step. proof-a's logs/secret.log names where the focus is and what the field holds; after a failure or a Ctrl-C, read them with proof-a/focus.ps1. Only then remove $dir/value-on-screen"
}
vm_user() {
    [ -n "${FZ_VM_USER:-}" ] || die "say who holds the VM: FZ_VM_USER=<your session's name> vm.sh $1"
    printf '%s' "$FZ_VM_USER"
}
# The hold is FZ_VM_USER's own, or the release stops here and changes nothing.
own_vm() {
    local who
    who="$(vm_user release)" || exit 1
    [ -f "$in_use" ] || die "no session holds the VM; nothing is released"
    if [ "$(cut -f1 "$in_use")" != "$who" ]; then
        die "the VM is held by $(cut -f1 "$in_use") since $(cut -f2 "$in_use"), not by $who; only that session releases it"
    fi
}
take_vm() {
    local who
    who="$(vm_user hold)" || exit 1
    if [ -f "$in_use" ] && [ "$(cut -f1 "$in_use")" != "$who" ]; then
        die "the VM is in use by $(cut -f1 "$in_use") since $(cut -f2 "$in_use"); release it there first (vm.sh release)"
    fi
    printf '%s\t%s\n' "$who" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$in_use"
}
hold_updates() {
    take_vm
    vm_ps "$(cat <<'PS'
$ux = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
$mark = 'HKLM:\SOFTWARE\Founderizer\UpdateHold'
$waits = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired',
           'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') | Where-Object { Test-Path $_ }
if ($waits) { 'a restart of Windows waits for an update (' + ($waits -join ', ') + '): restart the VM before the run, then hold'; exit 3 }
New-Item -Path $ux -Force | Out-Null
if (-not (Test-Path $mark)) {
    New-Item -Path $mark -Force | Out-Null
    $before = Get-ItemProperty $ux -ErrorAction SilentlyContinue
    foreach ($name in 'ActiveHoursStart', 'ActiveHoursEnd') {
        if ($null -ne $before.$name) { Set-ItemProperty $mark $name $before.$name -Type DWord }
    }
}
$now = (Get-Date).ToUniversalTime()
$from = $now.ToString('yyyy-MM-ddTHH:mm:ssZ'); $until = $now.AddDays(1).ToString('yyyy-MM-ddTHH:mm:ssZ')
foreach ($name in 'PauseUpdatesStartTime', 'PauseFeatureUpdatesStartTime', 'PauseQualityUpdatesStartTime') { Set-ItemProperty $ux $name $from }
foreach ($name in 'PauseUpdatesExpiryTime', 'PauseFeatureUpdatesEndTime', 'PauseQualityUpdatesEndTime') { Set-ItemProperty $ux $name $until }
$hour = (Get-Date).Hour
Set-ItemProperty $ux ActiveHoursStart $hour -Type DWord
Set-ItemProperty $ux ActiveHoursEnd (($hour + 18) % 24) -Type DWord
'updates paused until ' + $until + '; active hours ' + $hour + ':00 to ' + (($hour + 18) % 24) + ':00 (the VM''s time)'
PS
)"
}
release_updates() {
    own_vm
    # A restore that fails stops the script (an error of Set-ItemProperty alone does not stop PowerShell), so the hold
    # stays with the pause still on; and a VM that is off cannot be restored: it is started first. A machine with no QEMU
    # (FZ_VM_HOST) has no pid here: one that is off fails at its SSH below, with the same hold kept.
    if [ -z "$remote" ] && ! running; then
        die "the VM is off, so Windows' updates and active hours cannot be restored; the VM stays held by $FZ_VM_USER: start the VM (vm.sh start), then release again"
    fi
    vm_ps "$(cat <<'PS'
$ErrorActionPreference = 'Stop'
$ux = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
$mark = 'HKLM:\SOFTWARE\Founderizer\UpdateHold'
foreach ($name in 'PauseUpdatesStartTime', 'PauseFeatureUpdatesStartTime', 'PauseQualityUpdatesStartTime',
                  'PauseUpdatesExpiryTime', 'PauseFeatureUpdatesEndTime', 'PauseQualityUpdatesEndTime') {
    Remove-ItemProperty $ux $name -ErrorAction SilentlyContinue
}
$before = Get-ItemProperty $mark -ErrorAction SilentlyContinue
foreach ($name in 'ActiveHoursStart', 'ActiveHoursEnd') {
    if ($null -ne $before.$name) { Set-ItemProperty $ux $name $before.$name -Type DWord } else { Remove-ItemProperty $ux $name -ErrorAction SilentlyContinue }
}
Remove-Item $mark -ErrorAction SilentlyContinue
'updates and active hours as before the hold'
PS
)" || die "Windows' updates and active hours were not restored; the VM stays held by $FZ_VM_USER: start the VM if it is off (vm.sh start), then release again"
    rm -f "$in_use"
}

command="${1:-}"
[ $# -gt 0 ] && shift
if [ -n "$remote" ]; then
    case "$command" in
        create|start|stop|status|screen|keys|type)
            die "$command is QEMU's, and FZ_VM_HOST names a machine with no QEMU ($host): cloud/cloud.sh drives that machine" ;;
    esac
fi
case "$command" in
    create) rm -f "$dir/no-reports-clean"; create_vm ;;
    start) rm -f "$dir/no-reports-clean"; start_vm; wait_for_ssh 600; check_no_error_reports "start again"; say "the VM runs; SSH answers on 127.0.0.1:$port" ;;
    no-reports) check_no_error_reports "${1:-run vm.sh no-reports again}" "${2:-}" ;;
    stop) rm -f "$dir/no-reports-clean"; stop_vm ;;
    status)
        if running; then
            printf 'running, pid %s\n' "$(cat "$run_dir/qemu.pid")"
            [ -f "$in_use" ] && printf 'in use by %s since %s\n' "$(cut -f1 "$in_use")" "$(cut -f2 "$in_use")"
            vm_ps '"Windows up since " + (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString("u")' 2>/dev/null || echo "SSH does not answer yet"
        else
            echo "stopped"
        fi ;;
    run) [ $# -gt 0 ] || die "run needs a command"; check_no_error_reports "run it again"; vm_ps "$*" ;;
    fix) [ $# -gt 0 ] || die "fix needs a command"; vm_ps "$*" ;;
    copy) [ $# -ge 2 ] || die "copy needs a source and a destination"; copy_files "$@" ;;
    desktop)
        check_no_error_reports "run it again"
        case "$*" in *frames.ps1*|*notify.ps1*|*toastpress.ps1*) no_value_on_screen ;; esac
        desktop "$@" ;;
    picture) check_no_error_reports "take it again"; no_value_on_screen; picture "${1:-}" ;;
    screen)
        no_value_on_screen
        out="${1:-$PWD/windows-screen-$(date +%Y%m%d-%H%M%S).png}"
        # UTM's QEMU writes no PNG, so it writes a PPM, and Python turns it into a PNG.
        ppm="$run_dir/screen-$$.ppm"
        qmp "{\"execute\":\"screendump\",\"arguments\":{\"filename\":\"$ppm\"}}" >/dev/null
        python3 -I - "$ppm" "$out" <<'PY'
import struct, sys, zlib
data = open(sys.argv[1], "rb").read()
fields, position = [], 0
while len(fields) < 4:
    while data[position:position + 1].isspace():
        position += 1
    if data[position:position + 1] == b"#":
        position = data.index(b"\n", position) + 1
        continue
    end = position
    while not data[end:end + 1].isspace():
        end += 1
    fields.append(data[position:end])
    position = end
assert fields[0] == b"P6" and fields[3] == b"255", fields
width, height = int(fields[1]), int(fields[2])
pixels = data[position + 1:]
rows = b"".join(b"\x00" + pixels[y * width * 3:(y + 1) * width * 3] for y in range(height))
def chunk(kind, body):
    return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) \
    + chunk(b"IDAT", zlib.compress(rows, 6)) + chunk(b"IEND", b"")
open(sys.argv[2], "wb").write(png)
PY
        rm -f "$ppm"
        printf '%s\n' "$out" ;;
    keys)
        [ $# -gt 0 ] || die "keys needs QEMU key names"
        for name in "$@"; do
            qmp "{\"execute\":\"send-key\",\"arguments\":{\"keys\":[{\"type\":\"qcode\",\"data\":\"$name\"}]}}" >/dev/null
            sleep 0.2
        done ;;
    type)
        # The line comes on the input and goes from here to QEMU's socket; the program's own text is in its argument.
        python3 -I -c '
import json, socket, sys
line = sys.stdin.readline().strip()
# "_" and "#" are Shift with "-" and "3" on the US keyboard of the VM: a sign-in code can have them.
shifted = {"_": "minus", "#": "3"}
if not all(c.isascii() and (c.isalnum() or c == "-" or c in shifted) for c in line):
    sys.exit("type takes letters, digits, \"-\", \"_\" and \"#\" only")
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1])
f = s.makefile("rw")
json.loads(f.readline())
def send(command):
    f.write(json.dumps(command) + "\n"); f.flush()
    while True:
        reply = json.loads(f.readline())
        if "return" in reply or "error" in reply:
            return reply
send({"execute": "qmp_capabilities"})
for c in line:
    keys = [{"type": "qcode", "data": shifted.get(c) or ("minus" if c == "-" else c.lower())}]
    if c.isupper() or c in shifted:
        keys.insert(0, {"type": "qcode", "data": "shift"})
    if "error" in send({"execute": "send-key", "arguments": {"keys": keys}}):
        sys.exit("QEMU refused a key")
    __import__("time").sleep(0.12)
print(f"typed {len(line)} characters")
' "$qmp_socket" ;;
    hold) check_no_error_reports "hold again"; hold_updates ;;
    release) release_updates ;;
    *) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
