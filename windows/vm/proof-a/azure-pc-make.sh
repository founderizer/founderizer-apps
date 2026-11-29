#!/bin/bash
# azure-pc-make.sh: the x64 clean PC of proof A's run 2 at Azure (azure-pc.json): Windows Server 2025 Datacenter with
# Desktop Experience, licence included, x64, Trusted launch with Secure Boot and a vTPM, a Standard SSD, in North
# Europe. The only way in is SSH with this Mac's key from this Mac's public address; no RDP rule exists. It costs money
# by the hour until azure-pc-delete.sh: the owner's yes comes first, and only at the run.
#
#   azure-pc-make.sh what-if [options]   reads and checks only: the subscription, the providers, the size in the region
#                                        and its quota, and Azure's what-if of the deployment. Nothing is made.
#   azure-pc-make.sh create [options]    the same checks, then the deployment, the VM's setup (azure-pc-setup.ps1 with
#                                        Azure's run command), a wait for SSH after its restart, and forward
#   azure-pc-make.sh forward             SSH's forward from 127.0.0.1:52260 on this Mac to the PC's SSH, and the copy
#                                        "azure" for the other tools (FZ_PROOF_A_COPY=azure): vm.sh run, copy, desktop
#                                        and picture reach the PC through it, and secret.sh types through its pipe. It
#                                        first reads that no crash leaves the PC (vm.sh no-reports), and stops at a fault
#   azure-pc-make.sh elevated <since>    the starts with a full administrator's token of the user builder since that
#                                        time (UTC), from Windows' audit of process creation: the run's record. On this
#                                        PC an administrator's rise has no question (run 1 on the ARM VM proves it)
#   azure-pc-make.sh now                 the PC's own clock (UTC, to the second): the run's start time for elevated,
#                                        taken after the self-test
#   azure-pc-make.sh probe               the first step of the run on this PC: one elevated start on purpose, asked
#                                        from a limited process (probe.cmd, which explorer starts, asks for whoami.exe
#                                        as an administrator); the list's line probe=<n> must have n of 1 or more.
#                                        With --from-full-token, the self-test: probe.cmd from a task with builder's
#                                        full token, whose whoami.exe is no rise. It exits 0 only when the list ran, a
#                                        whoami.exe was refused as no rise and the list says probe=0; 1 in every other
#                                        case. It never writes elevated-probe. Run it before the run's start time
#
# Options: --size Standard_D2s_v6 (an x64 size with Trusted launch; never an Arm "p" size), --location northeurope,
# --group proof-a-pc-rg, --name proof-a-pc. FZ_AZURE_SUBSCRIPTION_NAME names the subscription that pays
# (Pay-As-You-Go): its id is read from `az account list`, and every call names it, never the CLI's default.
# FZ_AZURE_FROM is this Mac's public IPv4 address (read from api.ipify.org when it is not set).
#
# Each resource that create makes is a line of FZ_PROOF_A_FILES/azure/record.log (the time, "made", its id). The admin
# password that Azure needs at the start is random, goes on the deployment's standard input (no argument, no file), and
# the setup replaces it with a password made in the VM. The address goes to FZ_PROOF_A_FILES/azure/address.
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
umask 077

size="Standard_D2s_v6"
location="northeurope"
group="proof-a-pc-rg"
name="proof-a-pc"
command="${1:-}"
[ $# -gt 0 ] && shift
since=""
from_full=""
if [ "$command" = elevated ] && [ $# -gt 0 ]; then since="$1"; shift; fi
while [ $# -gt 0 ]; do
    case "$1" in
        --size) size="$2"; shift 2 ;;
        --location) location="$2"; shift 2 ;;
        --group) group="$2"; shift 2 ;;
        --name) name="$2"; shift 2 ;;
        --from-full-token) [ "$command" = probe ] || proof_die "--from-full-token is an option of probe"; from_full=yes; shift ;;
        *) proof_die "unknown option $1" ;;
    esac
done
case "$command" in what-if|create|forward|elevated|probe|now) ;; *) sed -n '2,/^set /p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 2 ;; esac
key_file="${FZ_VM_KEY:-$HOME/.ssh/founderizer-windows-vm}"

# The forward and the copy "azure": a PC that vm.sh's SSH parts and the other tools reach as they reach a VM's copy.
forward() {
    local address dir port
    address="$(cat "$proof_files/azure/address" 2>/dev/null)" || proof_die "no address: azure-pc-make.sh create first"
    dir="$(copy_dir azure)"
    mkdir -p "$dir"
    port="$(cat "$dir/port" 2>/dev/null || echo $((base_port + 20)))"
    printf '%s\n' "$port" > "$dir/port"
    printf '%s\n' "$address" > "$dir/remote"
    pkill -f "ssh .*-L 127.0.0.1:$port:127.0.0.1:22 " 2>/dev/null || true
    ssh -f -N -F /dev/null -i "$key_file" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes \
        -o UserKnownHostsFile="$proof_files/azure/known_hosts" -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes \
        -o ServerAliveInterval=15 -o LogLevel=ERROR -L "127.0.0.1:$port:127.0.0.1:22" "builder@$address" ||
        proof_die "no SSH forward to $address"
    # vm.sh's SSH goes to 127.0.0.1:<port>: the same host key under that name.
    sed -n "s|^[^ ]* |[127.0.0.1]:$port |p" "$proof_files/azure/known_hosts" > "$dir/known_hosts"
    use_copy azure
    # No crash leaves the PC (../cloud/README.md, "No crash reports"): vm.sh's read of ../no-reports.ps1 stops here at a
    # fault, before any tool reaches the PC. Then the forward stops too, so the one command that closes the fault goes by
    # Azure's run command (as SYSTEM: a key in builder's own HKCU stays, and its next read says so). Only a clean read
    # writes the copy's mark, which vm.sh's desktop, picture and hold need.
    if ! "$vm_sh" no-reports "run azure-pc-make.sh forward again (the forward is stopped until then)" \
        "az vm run-command invoke --subscription <the subscription's id> -g $group -n $name --command-id RunPowerShellScript --scripts"; then
        pkill -f "ssh .*-L 127.0.0.1:$port:127.0.0.1:22 " 2>/dev/null || true
        proof_die "the forward to $address is stopped: no tool reaches the PC until its read is clean (the line above)"
    fi
    "$vm_sh" run 'New-Item -ItemType Directory -Force -Path C:\fz\proof-a, C:\fz\setup | Out-Null'
    "$vm_sh" copy "$proof_here/focus.ps1" "$proof_here/watch.ps1" "$proof_here/team-read.ps1" "$proof_here/type-pipe.ps1" \
        "$proof_here/elevation.ps1" "$proof_here/probe.cmd" vm:C:/fz/proof-a/
    "$vm_sh" copy "$proof_here/../pictures/ui.ps1" "$proof_here/../pictures/pick.ps1" "$proof_here/../pictures/rest.ps1" \
        "$proof_here/../pictures/click.ps1" "$proof_here/../pictures/elements.ps1" "$proof_here/../pictures/window.ps1" vm:C:/fz/setup/
    proof_say "copy azure: $address through 127.0.0.1:$port; the tools take FZ_PROOF_A_COPY=azure"
}
if [ "$command" = forward ]; then forward; exit 0; fi
# The PC's own clock, to the second: the times that the list compares with the PC's events come from it, never from a
# clock of this Mac.
pc_now() { "$vm_sh" run '(Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")' 2>/dev/null | tr -d '\r' | tail -1 || true; }
if [ "$command" = now ]; then
    use_copy azure
    now="$(pc_now)"
    [[ "$now" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || proof_die "the PC's clock could not be read: $now"
    printf '%s\n' "$now"
    exit 0
fi
if [ "$command" = probe ]; then
    # The list's own proof: a start that Windows elevates must be in it (its user is in the event's TargetUserName).
    # The rise is asked from a limited process, as a person's program asks it: on this PC a task of vm.sh desktop has
    # the full token, and a RunAs from it starts whoami.exe with that token at once, with no rise. So explorer starts
    # probe.cmd with builder's limited token, and probe.cmd asks for the elevated whoami.exe.
    use_copy azure
    "$vm_sh" copy "$proof_here/probe.cmd" vm:C:/fz/proof-a/
    # The PC's own clock, to the second, just before the step: the list reads from there, so a rise from before it (a
    # real probe two minutes before a self-test, say) is not in this one.
    since="$(pc_now)"
    [[ "$since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || proof_die "the PC's clock could not be read: $since"
    if [ -n "$from_full" ]; then
        # The self-test: the rig's own proof that the probe fails closed. probe.cmd from a task with builder's full
        # token, whose RunAs gives whoami.exe that token at once, with no rise: the list must refuse it. It never writes
        # elevated-probe, and its task goes at any end. The task's name holds this run's process id, so that it never
        # replaces another run's task; a removal that fails is said, and never turns the self-test's exit into 1.
        full_task="fz-probe-full-token-$$"
        full_exe="fz-selftest-$$.exe"
        # The task's name and its program's name hold this run's process id. The program is a copy of cmd.exe, so that
        # the list marks only this run's chain ("[from the self-test's task <pid>]"), never another task whose action
        # is cmd.exe. A task of that name that is there (a dead run's, with the same process id) stops the self-test
        # before it makes anything, and the self-test never replaces or removes it.
        "$vm_sh" run "\$a = New-ScheduledTaskAction -Execute \"C:\\fz\\proof-a\\$full_exe\" -Argument \"/c C:\\fz\\proof-a\\probe.cmd\"; \$p = New-ScheduledTaskPrincipal -UserId \"builder\" -LogonType Interactive -RunLevel Highest; Register-ScheduledTask -TaskName \"$full_task\" -Action \$a -Principal \$p -ErrorAction Stop | Out-Null; \"registered $full_task\"" ||
            proof_die "self-test: its task $full_task could not be made (one of that name is there, from a dead run with the same process id?); nothing was made or removed"
        # From here the task is this run's: it and its program go at any end. The removal reads both again, and when one
        # stays it says so (it never turns the self-test's exit into 1).
        unregister_full() {
            "$vm_sh" run "Unregister-ScheduledTask -TaskName \"$full_task\" -Confirm:\$false -ErrorAction SilentlyContinue; Remove-Item -Path \"C:\\fz\\proof-a\\$full_exe\" -Force -ErrorAction SilentlyContinue; if ((Get-ScheduledTask -TaskName \"$full_task\" -ErrorAction SilentlyContinue) -or (Test-Path \"C:\\fz\\proof-a\\$full_exe\")) { exit 1 }" >/dev/null 2>&1 ||
                proof_say "$full_task or C:\\fz\\proof-a\\$full_exe is still on the PC: remove them (the Task Scheduler, the folder)"
        }
        trap unregister_full EXIT
        "$vm_sh" run "Copy-Item -Path \"\$env:WINDIR\\System32\\cmd.exe\" -Destination \"C:\\fz\\proof-a\\$full_exe\" -Force -ErrorAction Stop; Start-ScheduledTask -TaskName \"$full_task\" -ErrorAction Stop; \"probe.cmd started by the task $full_task, with the full token, through $full_exe\"" ||
            proof_die "self-test: its task $full_task did not start"
    else
        "$vm_sh" desktop 'Start-Process explorer.exe -ArgumentList "C:\fz\proof-a\probe.cmd"; "probe.cmd started through explorer"'
    fi
    list=""
    # The self-test names its own run to the list, which marks only that run's chain.
    list_args=("since=$since")
    [ -n "$from_full" ] && list_args+=("selftest=$$")
    for _ in $(seq 1 12); do
        sleep 5
        list="$(run_ps azure-pc-elevated.ps1 "${list_args[@]}" | tr -d '\r')" || proof_die "the list of elevated starts did not run (SSH or the PC)"
        if [ -n "$from_full" ]; then
            # Once its own task's whoami.exe is in the list, one more read: a rise in the self-test's time must be seen
            # too. A stray whoami.exe of another start does not end the wait.
            printf '%s\n' "$list" | grep -q "^whoami.exe .*\[from the self-test's task $$\]" || continue
            sleep 5
            list="$(run_ps azure-pc-elevated.ps1 "${list_args[@]}" | tr -d '\r')" || proof_die "the list of elevated starts did not run (SSH or the PC)"
            break
        fi
        printf '%s\n' "$list" | grep -qE '^probe=[1-9]' && break
    done
    printf '%s\n' "$list"
    if [ -n "$from_full" ]; then
        printf '%s\n' "$list" | grep -qE '^probe=[1-9]' &&
            proof_die "self-test: a rise counted in its time, so it proves nothing: run it again when nothing else starts"
        printf '%s\n' "$list" | grep -qx 'probe=0' || proof_die "self-test: the list gave no line probe=0"
        # The refused whoami.exe must be the one of this run's own task (its fz-selftest-<pid>.exe), not a stray one of
        # another start in its time.
        printf '%s\n' "$list" | grep -q "^whoami.exe .*refused: not a rise .*\[from the self-test's task $$\]" ||
            proof_die "self-test: no whoami.exe of its own task was refused as no rise (did the task run?)"
        proof_say "self-test passed: the whoami.exe of a full token was refused and the list says probe=0; no elevated-probe was written"
        exit 0
    fi
    printf '%s\n' "$list" | grep -qE '^probe=[1-9]' ||
        proof_die "the list does not hold the elevated start on purpose: on this PC the record of elevated starts proves nothing"
    # elevated reads only on a PC whose probe passed; the time (the PC's own clock) says from when the list holds the
    # probe's own start.
    probe_at="$(pc_now)"
    [[ "$probe_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || proof_die "the PC's clock could not be read: $probe_at"
    printf '%s\n' "$probe_at" > "$FZ_VM_DIR/elevated-probe"
    proof_say "the list holds the elevated start on purpose: the run's record of elevated starts can be read"
    exit 0
fi
if [ "$command" = elevated ]; then
    [[ "${since:-}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2})?Z$ ]] || proof_die "elevated needs a time such as 2026-11-22T10:00Z"
    use_copy azure
    [ -f "$FZ_VM_DIR/elevated-probe" ] ||
        proof_die "no probe passed on this PC: azure-pc-make.sh probe first (else an empty list can be a list that sees nothing)"
    probe_at="$(cat "$FZ_VM_DIR/elevated-probe")"
    since_s="$since"; [[ "$since_s" =~ T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || since_s="${since_s%Z}:00Z"
    [[ "$since_s" < "$probe_at" ]] &&
        proof_say "note: the probe's own elevated start of whoami.exe ($probe_at) is in this list, because it starts before it"
    mkdir -p "$proof_files/logs"
    out="$proof_files/logs/azure-elevated-$(date -u +%Y%m%dT%H%M%SZ).txt"
    run_ps azure-pc-elevated.ps1 "since=$since" "probeAt=$probe_at" | tee "$out"
    proof_say "the record: $out"
    exit 0
fi
[[ "$group" =~ ^[a-z0-9-]{1,40}$ && "$name" =~ ^[a-z0-9-]{1,15}$ && "$location" =~ ^[a-z0-9]+$ ]] ||
    proof_die "the group, the name (at most 15 letters) and the place have small letters, digits and \"-\""
# An Arm size has "p" in its family (Dpsv6, Dplsv6, Dpdsv6, Epsv6 ...): this PC is for x64.
[[ "$size" =~ ^Standard_[A-Z]+[0-9]+([a-oq-z]*)_v[0-9]+$ ]] || proof_die "not an x64 size of the form Standard_D2s_v6: $size"

record="$proof_files/azure/record.log"
mkdir -p "$proof_files/azure"
note() { printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >> "$record"; }

# The subscription that pays, by its name, in its own tenant: never the CLI's default.
subscription_name="${FZ_AZURE_SUBSCRIPTION_NAME:-Pay-As-You-Go}"
# The tenant too: the CLI's profile holds several tenants, and a subscription of that name can be in more than one.
tenant="${FZ_AZURE_TENANT:-}"
[[ "$tenant" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] ||
    proof_die "set FZ_AZURE_TENANT to the tenant id of the subscription that pays (outside the repository; README.md, Proof A)"
ids="$(az account list --all --query "[?name=='$subscription_name' && state=='Enabled' && tenantId=='$tenant'].id" -o tsv)"
[ "$(printf '%s\n' "$ids" | grep -c .)" = 1 ] || proof_die "not one enabled subscription named $subscription_name in tenant FZ_AZURE_TENANT (found: $(printf '%s' "$ids" | grep -c .))"
subscription="$ids"
az_sub() { az "$@" --subscription "$subscription"; }

for provider in Microsoft.Compute Microsoft.Network; do
    state="$(az_sub provider show -n "$provider" --query registrationState -o tsv)"
    [ "$state" = Registered ] || proof_die "$provider is $state in $subscription_name, not Registered"
done
proof_say "subscription $subscription_name: Microsoft.Compute and Microsoft.Network are Registered"

# The size: offered in the region with no restriction, x64, Gen2, Trusted launch; and the quota of its family.
sku="$(az_sub vm list-skus -l "$location" --size "$size" --resource-type virtualMachines -o json)"
facts="$(printf '%s' "$sku" | python3 -I -c '
import json, sys
size = sys.argv[1]
skus = [s for s in json.load(sys.stdin) if s.get("name") == size]
if not skus:
    sys.exit(f"{size} is not offered in this region")
s = skus[0]
if s.get("restrictions"):
    sys.exit(f"{size} is restricted for this subscription here: " + json.dumps(s["restrictions"])[:300])
c = {x["name"]: x["value"] for x in s.get("capabilities", [])}
if c.get("CpuArchitectureType") != "x64":
    sys.exit(size + " is " + str(c.get("CpuArchitectureType")) + ", not x64")
if "V2" not in c.get("HyperVGenerations", ""):
    sys.exit(f"{size} takes no Gen2 image")
if c.get("TrustedLaunchDisabled") == "True":
    sys.exit(f"{size} has no Trusted launch")
print(s.get("family", ""), c.get("vCPUs", "0"), "NVMe" if "SCSI" not in c.get("DiskControllerTypes", "SCSI") else "SCSI")
' "$size")" || proof_die "the size does not fit: see above"
read -r family vcpus controller <<<"$facts"
quota="$(az_sub vm list-usage -l "$location" -o json | python3 -I -c '
import json, sys
family, need = sys.argv[1], int(sys.argv[2])
rows = {u["name"]["value"]: u for u in json.load(sys.stdin)}
for name in (family, "cores"):
    u = rows.get(name)
    if u is None:
        sys.exit(f"no quota line {name}")
    free = int(u["limit"]) - int(u["currentValue"])
    if free < need:
        sys.exit(f"the quota {name} has {free} vCPUs free, and {need} are needed")
free = {n: int(rows[n]["limit"]) - int(rows[n]["currentValue"]) for n in (family, "cores")}
print("%s: %d vCPUs free; regional: %d free" % (family, free[family], free["cores"]))
' "$family" "$vcpus")" || proof_die "no quota for $size in $location"
proof_say "$size in $location: offered, x64, Gen2, Trusted launch, $vcpus vCPUs, disk controller $controller; $quota"

if [ "$(az_sub group exists -n "$group")" = true ]; then
    proof_die "the resource group $group exists already: azure-pc-delete.sh first, or another --group"
fi
from="${FZ_AZURE_FROM:-$(curl -fsS -4 --max-time 10 https://api.ipify.org)}"
[[ "$from" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || proof_die "this Mac's public IPv4 address was not read"
[ -f "$key_file.pub" ] || proof_die "no SSH key at $key_file.pub"

# The parameters, with a random admin password on standard input only.
parameters() {
    python3 -I -c '
import json, secrets, string, sys
letters = string.ascii_letters + string.digits
word = "".join(secrets.choice(letters) for _ in range(28))
print(json.dumps({"adminPassword": {"value": "Fz-" + word + "-9a"}}))
'
}
deployment="proof-a-pc-$(date -u +%Y%m%d%H%M%S)"
arguments=(--location "$location" --template-file "$proof_here/azure-pc.json"
           --parameters group="$group" location="$location" name="$name" size="$size" from="$from" diskController="$controller")

if [ "$command" = what-if ]; then
    parameters | az_sub deployment sub what-if --name "$deployment" "${arguments[@]}" --parameters @/dev/stdin \
        --result-format ResourceIdOnly --no-pretty-print -o json | python3 -I -c '
import json, sys
r = json.load(sys.stdin)
if r.get("error"):
    sys.exit("what-if refused it: " + json.dumps(r["error"])[:600])
changes = r.get("changes", [])
for c in changes:
    print("  %-8s %s" % (c["changeType"], c["resourceId"].split("/providers/")[-1]))
print("what-if: %d changes; status %s; nothing was made" % (len(changes), r.get("status")))
'
    exit 0
fi

# The groups of the subscription before: azure-pc-delete.sh compares at its end (Azure can make NetworkWatcherRG with the
# first virtual network of a region).
az_sub group list --query '[].name' -o tsv | sort > "$proof_files/azure/groups-before.txt"
note start "deployment $deployment in $subscription_name, $location, $size"
if ! parameters | az_sub deployment sub create --name "$deployment" "${arguments[@]}" --parameters @/dev/stdin -o none; then
    note failed "deployment $deployment"
    proof_say "the deployment failed; what it made is listed next, for azure-pc-delete.sh"
fi
if [ "$(az_sub group exists -n "$group")" = true ]; then
    note made "$(az_sub group show -n "$group" --query id -o tsv)"
    az_sub resource list -g "$group" --query '[].id' -o tsv | while IFS= read -r id; do note made "$id"; done
fi
state="$(az_sub vm show -g "$group" -n "$name" --query provisioningState -o tsv 2>/dev/null || true)"
[ "$state" = Succeeded ] || proof_die "the VM is not made ($state). Remove what was made: azure-pc-delete.sh --group $group"
address="$(az_sub network public-ip show -g "$group" -n "$name-ip" --query ipAddress -o tsv)"
printf '%s\n' "$address" > "$proof_files/azure/address"
proof_say "the VM $name is made at $address; its setup (Azure's run command, some minutes)"

b64() { base64 < "$1" | tr -d '\n'; }
from64="$(printf '%s' "$from" | base64 | tr -d '\n')"
said="$(az_sub vm run-command invoke -g "$group" -n "$name" --command-id RunPowerShellScript \
    --scripts @"$proof_here/azure-pc-setup.ps1" \
    --parameters "Key64=$(b64 "$key_file.pub")" "From64=$from64" "Cer64=$(b64 "$proof_files/founderizer-test-signing.cer")" \
    --query 'value[].message' -o tsv)"
printf '%s\n' "$said" | grep -v '^hostkey ' >&2
# The PC's SSH host key, as its own setup read it and Azure's run command brought it back: the first connection
# checks it (no key is taken on trust from that connection).
hostkey="$(printf '%s\n' "$said" | sed -n 's/^hostkey \(ssh-ed25519 [A-Za-z0-9+\/=]*\).*/\1/p' | head -1)"
[ -n "$hostkey" ] || proof_die "the setup gave no SSH host key; the VM costs until azure-pc-delete.sh"
known="$proof_files/azure/known_hosts"
printf '%s %s\n' "$address" "$hostkey" > "$known"
note made "the SSH host key of $name: $(printf '%s' "$hostkey" | ssh-keygen -lf - | awk '{print $2}')"
# Whether the admin user is the built-in Administrator (-500): the setup gives it Admin Approval Mode either way.
printf '%s\n' "$said" | grep '^account: ' | while IFS= read -r line; do note setup "$line"; done
for _ in $(seq 1 60); do
    sleep 10
    if ssh -n -F /dev/null -i "$key_file" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes \
        -o UserKnownHostsFile="$known" -o StrictHostKeyChecking=yes -o ConnectTimeout=5 -o LogLevel=ERROR \
        "builder@$address" 'powershell -NoProfile -Command "if (Test-Path C:\ProgramData\fz-proof-a\done) { (Get-Process explorer -IncludeUserName | Select-Object -First 1).UserName }"' 2>/dev/null |
        grep -q builder; then
        note ready "$name at $address: SSH by key, builder signed in"
        proof_say "ready: SSH as builder with the key, from this address only. Delete it after the run: azure-pc-delete.sh"
        forward
        exit 0
    fi
done
proof_die "no SSH answer with a desktop session of builder in 10 minutes; the VM costs until azure-pc-delete.sh"
