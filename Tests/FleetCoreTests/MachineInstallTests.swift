import Foundation
import Testing
@testable import FleetCore

/// The app installs a Linux machine of a fleet over the owner's own SSH connection (PRODUCT.md P3). The whole path
/// is proved here against a stand-in `ssh`: every command the app sends, every line it keeps, and the two things
/// that must never be written down — the Tailscale auth key and the one-time join code.
struct MachineInstallTests {
    /// A stand-in `ssh`: it records each remote program and its standard input, and answers as a machine would.
    private final class StandInSSH {
        let folder: URL
        var path: String { folder.appendingPathComponent("ssh").path }

        init(_ answers: String) throws {
            folder = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("fleet-install-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let script = """
            #!/bin/sh
            dir="$(dirname "$0")"
            program=""; destination=""
            for a in "$@"; do destination="$program"; program="$a"; printf '%s\\n' "$a" >> "$dir/argv"; done
            printf '%s\\n' "$program" >> "$dir/programs"
            printf '%s\\n' "$destination" >> "$dir/destinations"
            n=$(cat "$dir/count" 2>/dev/null || echo 0)
            n=$((n + 1))
            printf '%s\\n' "$n" > "$dir/count"
            cat > "$dir/stdin-$n"
            \(answers)
            """
            try script.write(to: folder.appendingPathComponent("ssh"), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                 ofItemAtPath: folder.appendingPathComponent("ssh").path)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        private func read(_ name: String) -> String {
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        var programs: [String] { read("programs").split(separator: "\n").map(String.init) }
        /// The `user@host` of each connection, in order.
        var destinations: [String] { read("destinations").split(separator: "\n").map(String.init) }
        var arguments: String { read("argv") }
        var inputs: String { (1...12).map { read("stdin-\($0)") }.joined() }
    }

    private static let checklist = """
    [{"check": "tailnet", "state": "ok", "says": "100.90.1.2, as team.json gives it", "fix": null},
     {"check": "services", "state": "ok", "says": "fleet-writer is active", "fix": null},
     {"check": "runtime_signed_in", "state": "fail", "says": "claude is not signed in",
      "fix": "Machines, this machine, Sign in."}]
    """

    /// What the check of a server (`ServerCheck.script`) prints on a server that can take the install. The check reads
    /// its script on standard input, so its program is `/bin/sh -s`.
    static let ready = ["user=root", "uid=0", "sudo=root", "os_id=ubuntu", "os_version=24.04", "os_name=Ubuntu",
                        "arch=x86_64", "memory_mb=3911", "disk_free_mb=70000", "systemd=yes", "ipv4_route=yes",
                        "reach=github.com yes", "reach=tailscale.com yes", "reach=claude.ai yes", "reach=chatgpt.com yes",
                        "cloud_init=done", "dpkg_lock=no", "listen=tcp/22/sshd", "listen=tcp/443/caddy", "ufw=inactive",
                        "tailscale=none", "end=yes"]

    /// The stand-in's answer to the check: `ready`, with `changes` in place of the keys they name.
    static func checked(_ changes: [String] = []) -> String {
        let keys = Set(changes.map { $0.split(separator: "=").first.map(String.init) ?? $0 })
        let lines = ready.filter { line in !keys.contains(line.split(separator: "=").first.map(String.init) ?? "") } + changes
        return "*\"/bin/sh -s\"*) printf '%s\\n' " + lines.map { "'\($0)'" }.joined(separator: " ") + " ;;"
    }

    private static let ubuntu = checked()

    private func join(_ standIn: StandInSSH, key: String = "tskey-auth-kNMMmP9-secret",
                      code: String = "7KMQ2PRJ4TVW") async throws -> (VerifyChecklist, [InstallProgress]) {
        let target = InstallTarget(host: "198.51.100.7", user: "root", identityFile: "/Users/me/.ssh/id_ed25519")
        let plan = InstallPlan.join(target: target, line: "curl -fsS http://100.64.0.1:8765/join | FLEET_JOIN=\(code) sh",
                                    code: code, authKey: key)
        let installer = MachineInstaller(plan: plan, authKey: key, ssh: standIn.path)
        let seen = Progressed()
        let checklist = try await installer.run { seen.add($0) }
        return (checklist, seen.all)
    }

    private final class Progressed: @unchecked Sendable {
        private let lock = NSLock()
        private var steps: [InstallProgress] = []
        func add(_ one: InstallProgress) { lock.lock(); steps.append(one); lock.unlock() }
        var all: [InstallProgress] { lock.lock(); defer { lock.unlock() }; return steps }
    }

    @Test func aMachineJoinsAndAnswersItsOwnChecklist() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *tailscale*) echo "100.90.1.2" ;;
          *FLEET_JOIN*) echo "Fleet: this machine is the server writer-box"; echo "Fleet: the server service runs" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let (checklist, progress) = try await join(standIn)
        // The three answers the machine gave, in the order of 4.1, and the eight ids it did not answer are absent.
        #expect(checklist.checks.map(\.check) == ["services", "tailnet", "runtime_signed_in"])
        #expect(checklist.isReady == false)
        #expect(checklist.line == "NOT READY: runtime_signed_in")
        #expect(checklist.failing.first?.fix == "Machines, this machine, Sign in.")
        // Every step ran, in the order of the plan, and each one is reported twice: running, then done.
        #expect(progress.filter { $0.state == .done }.map(\.step) == ["read", "network", "join", "verify"])
        #expect(progress.contains { $0.state == .failed } == false)
        // The checks run once: the join line is told to leave them to the plan's own step, with hub.sh's word, which
        // join.sh reads (FLEET_VERIFY=caller; its test holds the same word).
        let joined = standIn.programs.filter { $0.contains("FLEET_JOIN=") }
        #expect(joined.count == 1 && joined.allSatisfy { $0.hasPrefix("export FLEET_VERIFY=caller; ") })
    }

    /// Both installers let SSH in over the private network only (`hubsetup.py firewall`), so every step after the
    /// network step goes to the address the machine got there, and that is the connection kept for it.
    @Test func afterTheNetworkStepTheInstallReachesTheMachineOnItsPrivateAddress() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *tailscale*) echo "100.90.1.2" ;;
          *FLEET_JOIN*) echo "Fleet: this machine is the server writer-box" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let key = "tskey-auth-kNMMmP9-secret"
        let target = InstallTarget(host: "198.51.100.7", user: "root", identityFile: "/Users/me/.ssh/id_ed25519")
        let plan = InstallPlan.join(target: target, line: "curl -fsS http://100.64.0.1:8765/join | FLEET_JOIN=CODE sh",
                                    code: "CODE12345678", authKey: key)
        let installer = MachineInstaller(plan: plan, authKey: key, ssh: standIn.path)
        _ = try await installer.run { _ in }
        #expect(standIn.destinations == ["root@198.51.100.7", "root@198.51.100.7", "root@100.90.1.2", "root@100.90.1.2"])
        let reached = await installer.reached
        #expect(reached == InstallTarget(host: "100.90.1.2", user: "root", identityFile: "/Users/me/.ssh/id_ed25519"))
        #expect(standIn.arguments.contains("/Users/me/.ssh/id_ed25519"))
        // An installer runs one time: a second run reaches no machine (it would go on from the first run's address,
        // with a password that the first run let go of).
        let reads = standIn.destinations.count
        await #expect(throws: InstallError.self) { _ = try await installer.run { _ in } }
        #expect(standIn.destinations.count == reads)
    }

    @Test func aNetworkStepThatGaveNoAddressLeavesTheAddressThatWasGiven() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *tailscale*) echo "Tailscale is up" ;;
          *FLEET_JOIN*) echo "Fleet: this machine is the server writer-box" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        _ = try await join(standIn)
        #expect(Set(standIn.destinations) == ["root@198.51.100.7"])
        #expect(InstallPlan.privateAddress(in: ["fleet-on-network", "100.90.1.2"]) == "100.90.1.2")
        #expect(InstallPlan.privateAddress(in: ["203.0.113.9", "10.0.0.4", "100.128.0.1"]) == nil)
    }

    @Test func aCleanInstallEndsInItsChecklistAndNotInAFailure() async throws {
        // Both installers end in `verify`, and `verify` fails `runtime_signed_in` on every fresh machine, because
        // the installer signs in to nothing. So the join line ends in failure on a clean install, and the owner
        // must not be told that it failed.
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *tailscale*) echo "100.90.1.2" ;;
          *FLEET_JOIN*)
            echo "Fleet: this machine is the server writer-box"
            echo "fail  runtime_signed_in: claude is installed and not signed in"
            echo "NOT READY: runtime_signed_in"
            exit 1 ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let (checklist, progress) = try await join(standIn)
        #expect(progress.contains { $0.state == .failed } == false, "a clean install was reported as a failure")
        #expect(progress.filter { $0.state == .done }.map(\.step) == ["read", "network", "join", "verify"])
        #expect(checklist.onlyNeedsSignIn)
        #expect(checklist.summary.contains("not signed in to your provider yet"))
    }

    @Test func aJoinThatNeverReachedTheChecksIsAFailure() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *tailscale*) echo "100.90.1.2" ;;
          *FLEET_JOIN*) echo "Fleet join stopped: the hub refused this code" >&2; exit 1 ;;
        esac
        """)
        let (checklist, progress) = await attempt(standIn)
        #expect(checklist == nil)
        let failed = progress.last { $0.state == .failed }
        #expect(failed?.step == "join")
        #expect(failed?.detail == "Join the fleet: Fleet join stopped: the hub refused this code")
        #expect(standIn.programs.contains { $0.contains("verify --json") } == false)
    }

    @Test func theTailscaleKeyTravelsOnStandardInputAndNowhereElse() async throws {
        let key = "tskey-auth-kNMMmP9-neverInAnArgument"
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *tailscale*) echo "100.90.1.2" ;;
          *FLEET_JOIN*) echo "Fleet: the server service runs" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let (_, progress) = try await join(standIn, key: key)
        #expect(standIn.arguments.contains(key) == false)
        #expect(standIn.inputs.contains(key))
        for step in progress {
            #expect(step.lines.allSatisfy { !$0.contains(key) })
        }
    }

    @Test func theOneTimeJoinCodeIsInNoLineTheAppKeeps() async throws {
        let code = "7KMQ2PRJ4TVW"
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *tailscale*) echo "100.90.1.2" ;;
          *FLEET_JOIN*) echo "Fleet: joined with FLEET_JOIN=\(code)" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let (_, progress) = try await join(standIn, code: code)
        for step in progress {
            #expect(step.lines.allSatisfy { !$0.contains(code) }, "a kept line carried the join code")
        }
        // The code is in the one place it must be: the line the hub itself wrote, which the app runs unchanged.
        #expect(standIn.programs.contains { $0.contains("FLEET_JOIN=\(code)") })
    }

    @Test func theOwnersKeyIsPassedToSSHAndNeverReadHere() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *) echo "" ;;
        esac
        exit 1
        """)
        _ = try? await join(standIn)
        let arguments = standIn.arguments
        #expect(arguments.contains("/Users/me/.ssh/id_ed25519"))
        #expect(arguments.contains("IdentitiesOnly=yes"))
        #expect(arguments.contains("BatchMode=yes"))
        #expect(arguments.contains("NumberOfPasswordPrompts=0"))
    }

    /// **One builder of `ssh`'s arguments, in two modes** (the build spec of the app's SSH key, step 2). A server whose
    /// `Host` entry gives its address, user, port and the app's own key is read into the target through `ssh -G`
    /// (`InstallTarget.named`), so a call with `-F /dev/null` still goes to that address, user and port. Bugs: an
    /// app-mode call with no `-F /dev/null` offers the keys of `Host *` beside the app's, so a proof of the app's key
    /// is false; an account that no run with the app's key alone got in to, or one with the owner's own key, gets
    /// `-F /dev/null`, loses what his configuration gives it, and stops working.
    @Test func theAppsKeyGoesAloneOnceItGotInAndEveryOtherCallKeepsTodaysArguments() {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ssh-ledger-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = SSHKeyLedger(folder: folder), app = AppSSHKey.path()
        let general = SSHOptions(hostname: "x.invalid", user: "me", port: 22, identityFiles: ["~/.ssh/id_ed25519"])
        func entry(_ key: String) -> InstallTarget {
            InstallTarget.named("shop-app", options: SSHOptions(hostname: "100.84.1.2", user: "deploy", port: 2222,
                                                                identityFiles: [key, "~/.ssh/id_ed25519"]),
                                general: general, localUser: "me", home: NSHomeDirectory(), exists: { _ in true })
        }
        func today(_ key: String) -> [String] {
            ["-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=20",
             "-o", "ServerAliveInterval=30", "-o", "NumberOfPasswordPrompts=0", "-p", "2222",
             "-o", "IdentitiesOnly=yes", "-i", key, "--", "deploy@100.84.1.2", "/bin/sh -s"]
        }
        func arguments(_ target: InstallTarget, _ ledger: SSHKeyLedger, runs: InstallPlan.Runs = .login) -> [String] {
            InstallPlan(job: .join, target: target, steps: [], redactions: []).arguments(for: "/bin/sh -s", runs: runs,
                                                                                         ledger: ledger)
        }
        let target = entry("~/.ssh/founderizer_ed25519")
        #expect(target == InstallTarget(host: "100.84.1.2", user: "deploy", port: 2222, identityFile: app, becomeRoot: true,
                                        portGivenFor: "100.84.1.2"))
        // no run with the app's key alone got in yet, or a ledger with no file: today's arguments
        #expect(arguments(target, ledger) == today(app) && arguments(target, SSHKeyLedger()) == today(app))
        #expect(ledger.recordPlain(SSHKeyLedger.Account(address: "100.84.1.2", user: "deploy", port: 2222), now: 1_794_000_000))
        #expect(arguments(target, ledger) == [
            "-F", "/dev/null", "-a", "-x", "-o", "IdentitiesOnly=yes", "-i", app,
            "-o", "PreferredAuthentications=publickey", "-o", "BatchMode=yes", "-o", "NumberOfPasswordPrompts=0",
            "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no",
            "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ProxyCommand=none",
            "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=20", "-o", "ServerAliveInterval=30",
            "-p", "2222", "--", "deploy@100.84.1.2", "/bin/sh -s"])
        #expect(arguments(target, ledger, runs: .root).last == "sudo -n -i -- /bin/sh -c '/bin/sh -s'")
        // the owner's own key of the same entry, and the app's key at another port of that server: today's arguments
        #expect(arguments(entry("~/.ssh/shop_deploy"), ledger) == today(NSHomeDirectory() + "/.ssh/shop_deploy"))
        var other = target
        other.port = 22
        #expect(!arguments(other, ledger).contains("-F"))
    }

    // MARK: the host key at a connection's first use

    /// The host key options of the install's own calls (a check, a restart, an update of a server's page, an install)
    /// and of the one login with a password, for `target`.
    private static func hostKeyRule(_ target: InstallTarget) -> (install: [String], password: [String]) {
        let install = InstallPlan(job: .join, target: target, steps: [], redactions: []).arguments(for: "true", runs: .login,
                                                                                                    ledger: SSHKeyLedger())
        func rule(_ all: [String]) -> [String] {
            all.filter { $0.hasPrefix("StrictHostKeyChecking=") || $0.hasPrefix("HostKeyAlias=") }
        }
        return (rule(install), rule(PasswordOnce.passwordLogin(target)))
    }

    /// **A port of the hub's record never meets a new host key** (the hole of 22 November 2026,
    /// `mac-server-pin-validation.md` (B)(b)): a hub that is broken into names a high port in its record, where an
    /// agent's own small SSH server, or the hub's own user on the hub's own server, answers. Bug: a closer look of a
    /// server's page takes `accept-new` at that port (as every call did until this day) and keeps that program's host
    /// key, and each strict step after it trusts it. Bug: a strict check that reads the `[host]:port` line, which such
    /// a run kept before the fix, so that the fake key still opens it: a port other than 22 that the owner did not
    /// give is checked with the line of the host's port 22 alone (`HostKeyAlias`). A connection kept before 22
    /// November 2026 says nowhere where its port came from, and is read so too.
    @Test func aPortOfTheHubsRecordNeverMeetsANewHostKey() throws {
        let record = InstallTarget(host: "100.80.1.2", user: "root", port: 2222)
        let rule = Self.hostKeyRule(record)
        #expect(rule.install == ["StrictHostKeyChecking=yes", "HostKeyAlias=100.80.1.2"])
        #expect(rule.password == ["StrictHostKeyChecking=yes", "HostKeyAlias=100.80.1.2"])
        // the fleet's record as the steps that run by themselves take it (`ServerRecords.target`)
        let entry = try JSONDecoder().decode(ServerEntry.self, from: Data(#"""
            {"name": "web-box", "hub": false, "joined": true, "agents": [], "available": true, "why": [],
             "kind": "linux", "address": "100.80.1.2"}
            """#.utf8))
        let fromRecord = try #require(ServerRecords.target(entry, kept: nil,
                                                           record: MachineReach(address: "100.80.1.2", user: "root",
                                                                                port: 2222)))
        #expect(Self.hostKeyRule(fromRecord).install == ["StrictHostKeyChecking=yes", "HostKeyAlias=100.80.1.2"])
        // the door's round with a kept connection of no word, at the device's address
        let door = try #require(DoorAccess.sshArguments(kept: record, address: "100.80.1.2", program: "true",
                                                        ledger: SSHKeyLedger()))
        #expect(door.contains("StrictHostKeyChecking=yes") && door.contains("HostKeyAlias=100.80.1.2"))
        #expect(!door.contains(where: { $0.contains("accept-new") }))
    }

    /// **Port 22 and a port that the owner gave for that host meet a new host key once, as before.** On a Linux server
    /// only root's `sshd` holds port 22, and a port that he typed on this Mac (Add server, a server's fields) or that
    /// his own `~/.ssh/config` names is his word. Bugs: the fix makes every port other than 22 strict, so a server
    /// whose SSH he put on 2222 can never be added or checked; the door's round loses the `[host]:2222` line of a
    /// business's server that his configuration names (the case of 19 November 2026).
    @Test func port22AndAPortThatTheOwnerGaveMeetANewHostKey() throws {
        #expect(Self.hostKeyRule(InstallTarget(host: "100.80.1.2")).install == ["StrictHostKeyChecking=accept-new"])
        let typed = InstallTarget(host: "203.0.113.5", user: "root", port: 2222, portGivenFor: "203.0.113.5")
        #expect(Self.hostKeyRule(typed).install == ["StrictHostKeyChecking=accept-new"])
        #expect(Self.hostKeyRule(typed).password == ["StrictHostKeyChecking=accept-new"])
        let configured = InstallTarget.named("shop-app", options: SSHOptions(hostname: "100.84.1.2", user: "root", port: 2222),
                                             localUser: "me", home: "/Users/me", exists: { _ in false })
        #expect(Self.hostKeyRule(configured).install == ["StrictHostKeyChecking=accept-new"])
        // a strict step keeps its own `[host]:2222` line for a port that the owner gave, and adds no new key
        let strict = CentralVaultRemote.arguments(target: typed, program: "true", ledger: SSHKeyLedger())
        #expect(strict.contains("StrictHostKeyChecking=yes") && !strict.contains(where: { $0.hasPrefix("HostKeyAlias") }))
        let door = try #require(DoorAccess.sshArguments(kept: nil, address: "100.96.20.60", program: "true", port: 2222))
        #expect(door.contains("StrictHostKeyChecking=yes") && !door.contains(where: { $0.hasPrefix("HostKeyAlias") }))
    }

    /// **The owner's port is his for the host that he gave it for, and for no other.** Bug: the word follows the
    /// target when it goes to the private address that the hub reports for a kept public one (`MachineReach.reaching`),
    /// so a hub that is broken into names the address of a machine where its own program listens on that very port,
    /// and the owner's word lets that program's key in. The install's own move to the address that the machine itself
    /// printed over his connection keeps it (bug: an install of a server whose SSH he put on 2222 stops at the step
    /// after the network, which knows no key of that address's port 22), and gives no word to a port that had none.
    @Test func theOwnersPortIsHisForTheHostHeGaveItFor() {
        let typed = InstallTarget(host: "203.0.113.5", user: "root", port: 2222, portGivenFor: "203.0.113.5")
        let moved = MachineReach(address: "100.80.9.9").reaching(typed)
        #expect(moved.host == "100.80.9.9" && !moved.portIsOwners)
        #expect(Self.hostKeyRule(moved).install == ["StrictHostKeyChecking=yes", "HostKeyAlias=100.80.9.9"])
        // the door's round at the device's address, with a kept connection that names another address
        let door = DoorAccess.sshTarget(kept: typed, address: "100.80.9.9")
        #expect(door?.portIsOwners == false)
        // the install's own move to the machine's private address
        let reached = MachineInstaller.moved(typed, to: "100.90.1.2")
        #expect(reached.host == "100.90.1.2" && reached.portIsOwners)
        #expect(Self.hostKeyRule(reached).install == ["StrictHostKeyChecking=accept-new"])
        let record = MachineInstaller.moved(InstallTarget(host: "203.0.113.5", port: 2222), to: "100.90.1.2")
        #expect(!record.portIsOwners)
        // A move that is the hub's word is a plain change of the address: his word stays with the old address.
        #expect(typed.portAuthority == .owners && typed.moved(to: "100.80.9.9", keepingOwnersPort: false) == moved)
        #expect(moved.portAuthority == .hubs && InstallTarget(host: "100.80.9.9").portAuthority == .plain)
    }

    /// **A Mac's first host key is the owner's own step, at every port** (the Door area's read of 22 November 2026):
    /// macOS lets every user bind a port below 1024, a program can bind the Tailscale address beside `sshd`, and
    /// `tailscale serve --tcp 22` can answer there. Bug: a Mac's page takes the Linux rule, so its first check keeps
    /// the key of an agent's own program at port 22 as the Mac's, and each strict step after it (the root-signed line
    /// that `mac-server-pin-design.md` plans among them) trusts it. A port that he typed for the Mac is strict too, and
    /// so is a server that the hub has not reported as Linux yet (bug: a new Mac with no agent takes the Linux rule).
    /// Bug: Run on a card or a Mac's Screen Sharing, which reach only Macs at the hub's record, take the owner's own
    /// `~/.ssh/config` rule or a `[mac]:port` line that an earlier run kept, so an agent's program there gets the
    /// command, or his Mac password.
    @Test func aMacServersFirstHostKeyIsTheOwnersOwnStep() throws {
        for target in [InstallTarget(host: "100.90.1.20", user: "owner-example", macServer: true),
                       InstallTarget(host: "100.90.1.20", user: "owner-example", port: 2222, portGivenFor: "100.90.1.20",
                                     macServer: true)] {
            let rule = Self.hostKeyRule(target)
            #expect(rule.install.first == "StrictHostKeyChecking=yes" && rule.password.first == "StrictHostKeyChecking=yes",
                    "\(target.port)")
            #expect(!(rule.install + rule.password).contains(where: { $0.contains("accept-new") }), "\(target.port)")
        }
        // the Linux rule stays as it was
        #expect(Self.hostKeyRule(InstallTarget(host: "100.90.1.21")).install == ["StrictHostKeyChecking=accept-new"])
        // only a kind of linux, or a reading of a system that is not macOS, says Linux
        func entry(_ kind: String?) throws -> ServerEntry {
            var row: [String: Any] = ["name": "studio-1", "hub": false, "joined": true, "agents": [], "available": true,
                                      "why": []]
            if let kind { row["kind"] = kind }
            return try JSONDecoder().decode(ServerEntry.self, from: JSONSerialization.data(withJSONObject: row))
        }
        #expect(try entry("linux").reportsLinux(readings: []))
        #expect(try !entry("mac").reportsLinux(readings: []) && !entry(nil).reportsLinux(readings: []))
        // Run on a card, and a Mac's Screen Sharing, at a port of the hub's record: the line of the Mac's port 22 alone
        let place = NeedRun.Place.machine(name: "studio-1", address: "100.90.1.20", user: "owner-example", port: 2222)
        let run = NeedRunJob(command: "true", place: place).program().arguments
        #expect(run.contains("StrictHostKeyChecking=yes") && run.contains("HostKeyAlias=100.90.1.20"))
        let screen = try #require(ScreenSharingConnection(address: "100.90.1.20", user: "owner-example", port: 2222)
            .masterArguments(controlPath: "/tmp/fleet-vnc-x/c", ledger: SSHKeyLedger()))
        #expect(screen.contains("StrictHostKeyChecking=yes") && screen.contains("HostKeyAlias=100.90.1.20"))
        // an agent's screen on a Linux server keeps the rule of its connection: a port that he gave stays his
        let linux = try #require(ScreenSharingConnection.linux(
            target: InstallTarget(host: "100.80.1.2", port: 2222, portGivenFor: "100.80.1.2"), port: 5901, agent: "writer"))
        let tunnel = try #require(linux.masterArguments(controlPath: "/tmp/fleet-vnc-x/c", ledger: SSHKeyLedger()))
        #expect(tunnel.contains("StrictHostKeyChecking=yes") && !tunnel.contains(where: { $0.hasPrefix("HostKeyAlias") }))
    }

    /// **A key that `ssh` refused says the owner's step** (`InstallTarget.refusedHostKey`, from ssh's own lines), at a
    /// server page's check, restart and update, and in the vault's rows. Bugs: the page says only that the server "did
    /// not answer its checks" (`noChecklist`), or a restart's title before ssh's line, which name no step; at a port
    /// that he did not give, it tells him to connect from Terminal, which writes a `[host]:port` line that the check
    /// never reads, or to remove a key with `ssh-keygen -R`, which takes away the good key of port 22 when the cause
    /// is another program at the hub's port. The way out there is to type the port on the server's page. At a port
    /// other than 22 that he gave, a changed key names its own `"[host]:port"` line (bug: `-R host` there removes the
    /// good key of port 22 and leaves the changed one).
    @Test func aRefusedHostKeySaysTheOwnersStep() async throws {
        let unknown = ["No ED25519 host key is known for 100.90.1.2 and you have requested strict checking.",
                       "Host key verification failed."]
        let changed = ["@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@",
                       "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @", "Host key verification failed."]
        let host = "100.90.1.2"
        let firstStep = String(l10n: "This Mac does not know the host key of \(host) yet. Connect to it once with ssh from Terminal.")
        let typePort = InstallTarget.typeItsPort(host), line = "\"[\(host)]:2222\""
        let changedThere = String(l10n: "\(host) answers with another host key than this Mac knows. If the server was rebuilt, run ssh-keygen -R \(line) on this Mac, then check again.")
        let linux = InstallTarget(host: host), mac = InstallTarget(host: host, macServer: true)
        let record = InstallTarget(host: host, port: 2222), given = InstallTarget(host: host, port: 2222, portGivenFor: host)
        #expect(linux.refusedHostKey(in: unknown, server: host) == firstStep)
        #expect(mac.refusedHostKey(in: unknown, server: host) == firstStep)
        #expect(given.refusedHostKey(in: unknown, server: host) == firstStep)
        #expect(record.refusedHostKey(in: unknown, server: host) == typePort)
        #expect(record.refusedHostKey(in: changed, server: host) == typePort)
        #expect(linux.refusedHostKey(in: changed, server: host) == ServerCheck.hostKeyChanged(host))
        #expect(given.refusedHostKey(in: changed, server: host) == changedThere)
        #expect(record.asksForItsPort && !given.asksForItsPort && !linux.asksForItsPort && !mac.asksForItsPort)
        #expect(linux.refusedHostKey(in: ["ssh: connect to host 100.90.1.2 port 22: Connection refused"], server: host) == nil)
        // the page's own check of a Mac, and a restart at a port of the hub's record, through `ssh` that refused the key
        let standIn = try StandInSSH("""
        printf '%s\\n' \(unknown.map { "'\($0)'" }.joined(separator: " ")) >&2; exit 255
        """)
        let check = MachineInstaller(plan: InstallPlan.check(target: mac, machine: .macWorker), authKey: "",
                                     ssh: standIn.path, verifyPause: 0.05)
        await #expect(throws: InstallError.checkStopped(firstStep)) { try await check.run { _ in } }
        let restart = MachineInstaller(plan: InstallPlan.restart(target: record, machine: .linuxWorker), authKey: "",
                                       ssh: standIn.path, verifyPause: 0.05)
        await #expect(throws: InstallError.checkStopped(typePort)) { try await restart.run { _ in } }
    }

    @Test func aMachineThatIsNotRootStopsBeforeAnythingIsChanged() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.checked(["user=deploy", "uid=1000", "sudo=password"]))
        esac
        """)
        await #expect(throws: InstallError.notRoot("root")) { try await join(standIn) }
        #expect(standIn.programs.count == 1, "a step ran after the machine said it is not root")
    }

    @Test func anotherSystemStopsWithItsOwnLine() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.checked(["os_id=fedora", "os_version=41", "os_name=Fedora Linux"]))
        esac
        """)
        await #expect(throws: InstallError.checkStopped(InstallPlan.joinSystems)) {
            try await join(standIn)
        }
        #expect(standIn.programs.count == 1, "a step ran after the check stopped the install")
        #expect(InstallError.checkStopped(InstallPlan.joinSystems).plain(host: "h") == InstallPlan.joinSystems)
        // The join and the hub's own installer take the same systems (hub.sh and join.sh).
        #expect(InstallPlan.joinSystems == "This install needs Ubuntu 22.04, 24.04 or 26.04, or Debian 12 or 13.")
        #expect(InstallPlan.hubSystems == InstallPlan.joinSystems)
    }

    @Test func aFailedStepStopsTheInstallAndSaysWhatTheMachineSaid() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *tailscale*) echo "tailscale up: the key is not valid" >&2; exit 1 ;;
        esac
        """)
        let (_, progress) = await attempt(standIn)
        let failed = progress.last { $0.state == .failed }
        #expect(failed?.step == "network")
        #expect(failed?.detail == "The private network: tailscale up: the key is not valid")
        #expect(standIn.programs.contains { $0.contains("FLEET_JOIN") } == false)
    }

    /// **A cancelled install starts no further step.** Bug: a join that the owner cancelled while its first step ran
    /// went on to the next steps, sent the network key and joined the server all the same.
    @Test func aCancelledInstallStartsNoFurtherStep() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *tailscale*) echo "100.90.1.2" ;;
          *FLEET_JOIN*) echo "Fleet: this machine is the server writer-box" ;;
        esac
        """)
        let key = "tskey-auth-kNMMmP9-secret"
        let plan = InstallPlan.join(target: InstallTarget(host: "198.51.100.7"),
                                    line: "curl -fsS http://100.64.0.1:8765/join | FLEET_JOIN=CODE sh",
                                    code: "CODE12345678", authKey: key)
        let installer = MachineInstaller(plan: plan, authKey: key, ssh: standIn.path)
        let seen = Progressed()
        let run = Task {
            try await installer.run { progress in
                seen.add(progress)
                // The owner's Cancel, as the first step ends.
                if progress.step == "read", progress.state == .done { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await run.value }
        #expect(seen.all.contains { $0.step == "read" && $0.state == .done })
        #expect(!seen.all.contains { $0.step != "read" })
        #expect(!standIn.programs.contains { $0.contains("tailscale") || $0.contains("FLEET_JOIN") })
    }

    /// **A step that this Mac ended at its limit took too long**, whatever its status (Door's reads of T06 and of this
    /// piece): 0 where the program answers SIGTERM so, or the signal's, as `ssh` ends. Bugs: the installer read the
    /// status alone, so a step that its limit cut off was done; or a killed `ssh` that printed nothing read as a server
    /// out of reach ("answered 255."), which InstallRetry runs again for a hub's `code` and `plan`.
    @Test func aStepThatThisMacEndedAtItsLimitNeverPasses() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          *slowstep*) trap 'exit 0' TERM; sleep 6 </dev/null >/dev/null 2>&1 & wait ;;
          *deadstep*) exec sleep 6 ;;
        esac
        """)
        let plan = InstallPlan.join(target: InstallTarget(host: "198.51.100.7"),
                                    line: "curl -fsS http://100.64.0.1:8765/join | FLEET_JOIN=CODE sh",
                                    code: "CODE12345678", authKey: "tskey-auth-kNMMmP9-secret")
        let installer = MachineInstaller(plan: plan, authKey: "tskey-auth-kNMMmP9-secret", ssh: standIn.path)
        let started = Date()
        await #expect(throws: InstallError.timedOut("The slow step")) {
            _ = try await installer.read("slowstep", title: "The slow step", timeout: 2)
        }
        #expect(Date().timeIntervalSince(started) < 10, "the limit of 2 s ends the step")
        await #expect(throws: InstallError.timedOut("The dead step")) {
            _ = try await installer.read("deadstep", title: "The dead step", timeout: 2)
        }
    }

    /// **A check's answer that this Mac cut is no reading** (`LocalShell.Answer.cut`; the readers of 4 December 2026).
    /// Past the limit the answer keeps its first and last lines, `user=` and `end=yes` with them, and not the middle,
    /// where a server's `listen=` lines are. Bug: the install's check reads the rest as a whole reading, and its line
    /// names fewer of the ports that stay open than the server has.
    @Test func aCheckAnswerThatThisMacCutStopsTheInstall() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          *"/bin/sh -s"*)
            printf '%s\\n' \(Self.ready.dropLast().map { "'\($0)'" }.joined(separator: " "))
            awk 'BEGIN { for (i = 0; i < 20000; i++) printf "pad=%060d\\n", i }'
            echo end=yes ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let plan = InstallPlan(job: .join, target: InstallTarget(host: "198.51.100.7"), steps: [
            InstallStep(id: "read", title: ServerCheck.title, says: "", action: .check(every: 0.01, within: 30)),
            InstallStep(id: "verify", title: "Check the server", says: "", action: .verify("verify")),
        ], redactions: [])
        await #expect(throws: InstallError.self) {
            _ = try await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { _ in }
        }
        #expect(standIn.programs == ["/bin/sh -s"], "the install went on after a cut answer of its check")
    }

    private func attempt(_ standIn: StandInSSH) async -> (VerifyChecklist?, [InstallProgress]) {
        let seen = Progressed()
        let key = "tskey-auth-kNMMmP9-secret"
        let plan = InstallPlan.join(target: InstallTarget(host: "198.51.100.7"),
                                    line: "curl -fsS http://100.64.0.1:8765/join | FLEET_JOIN=CODE sh",
                                    code: "CODE12345678", authKey: key)
        let installer = MachineInstaller(plan: plan, authKey: key, ssh: standIn.path)
        let checklist = try? await installer.run { seen.add($0) }
        return (checklist, seen.all)
    }

    // ---- the hub: the first machine, which has no hub to ask for a line

    @Test func theFirstMachineIsClaimedByThisMacAndNoConsole() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"git clone"*|*"rev-parse"*) echo 4f1c0ab; echo /root/fleet-kit/hub.sh ;;
          *"hub.sh --check"*) echo "Fleet step 1 of 13: base packages" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*)
            if [ "$n" -gt 5 ]; then
              echo 'Fleet: FLEET_CLAIM=7KMQ-2PRJ-4TVW sh -c "$(curl -fsS http://100.64.0.9:8765/claim)"'
            else
              echo "Fleet step 8 of 13: the owner claim"
            fi ;;
          *"tail -n 40"*) echo "READY" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let claimed = Claimed()
        let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"),
                                   source: "https://founderizer.com/fleet.git", authKey: "tskey-auth-secret-00")
        let installer = MachineInstaller(plan: plan, authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { code, url in claimed.set(code: code, url: url) },
                                         readHub: { _ in .silent })
        let seen = Progressed()
        let checklist = try await installer.run { seen.add($0) }
        #expect(claimed.code == "7KMQ2PRJ4TVW")
        #expect(claimed.url?.absoluteString == "http://100.64.0.9:8765/claim")
        #expect(checklist.checks.count == 3)
        #expect(seen.all.filter { $0.state == .done }.map(\.step)
                == ["read", "network", "code", "plan", "start", "wait_claim", "claim", "wait_ready", "verify"])
        // The installer lets SSH in over the private network only, so the hub is installed and read over it.
        #expect(standIn.destinations.first == "root@198.51.100.7")
        #expect(Set(standIn.destinations.dropFirst(2)) == ["root@100.64.0.9"])
        #expect(await installer.reached.host == "100.64.0.9")
        #expect(standIn.programs.contains { $0.contains("hub.sh < /dev/null") })
        // The app gives the manager a server of its own, and says so to the plan and to the install.
        #expect(standIn.programs.contains { $0.contains("FLEET_MANAGER_SERVER=later FLEET_VERIFY=caller sh /root/fleet-kit/hub.sh --check") })
        #expect(standIn.programs.contains { $0.contains("'FLEET_MANAGER_SERVER=later FLEET_VERIFY=caller sh /root/fleet-kit/hub.sh < /dev/null") })
        #expect(standIn.inputs.contains("tskey-auth-secret-00"), "the key went on standard input to the network step")
    }

    private final class Claimed: @unchecked Sendable {
        private let lock = NSLock()
        private var pair: (String, URL)?
        func set(code: String, url: URL) { lock.lock(); pair = (code, url); lock.unlock() }
        var code: String? { lock.lock(); defer { lock.unlock() }; return pair?.0 }
        var url: URL? { lock.lock(); defer { lock.unlock() }; return pair?.1 }
    }

    @Test func anInstallerIsReadWhicheverBrandItPrints() async throws {
        // The installers are renamed in their own repository, so this app reads both wordings until they are not
        // needed. The side that moves first widens; this side follows.
        for line in ["Fleet install stopped: this machine has no /etc/os-release",
                     "Founderizer install stopped: this machine has no /etc/os-release",
                     "Fleet join stopped: the hub cannot be reached",
                     "Founderizer join stopped: the hub cannot be reached"] {
            #expect(InstallPlan.stopLine(in: ["Fleet step 3 of 13", line]) == line)
        }
        #expect(InstallPlan.stopLine(in: ["Fleet step 3 of 13", "Founderizer: the server service runs"]) == nil)
    }

    @Test func anInstallerThatStoppedIsNotWaitedForToTheEnd() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"rev-parse"*) echo 4f1c0ab ;;
          *"hub.sh --check"*) echo "Fleet step 1 of 13" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*) echo "Fleet install stopped: this machine has no /etc/os-release" ;;
        esac
        """)
        let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: "https://founderizer.com/fleet.git",
                                   authKey: "tskey-auth-secret-00")
        let installer = MachineInstaller(plan: plan, authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { _, _ in }, readHub: { _ in .silent })
        await #expect(throws: InstallError.step("Wait for the link code",
                                                "Fleet install stopped: this machine has no /etc/os-release")) {
            try await installer.run { _ in }
        }
    }

    // ---- a hub install that is run again after its claim (a user's report of 15 November 2026)

    /// What the tests of the wait for the link code give the installer in place of a read of a real hub.
    private final class HubAsked: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        private let answers: [MachineInstaller.HubRead]
        /// The answers of the reads, in order; the last one stands for every later read.
        init(_ answers: MachineInstaller.HubRead...) { self.answers = answers }
        func read(_ hub: URL) -> MachineInstaller.HubRead {
            lock.lock(); defer { lock.unlock() }
            urls.append(hub)
            return answers[min(urls.count, answers.count) - 1]
        }
        var asked: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
    }

    /// The hub's plan with a wait for the link code that reads every 50 ms, so that a test waits no 10 seconds.
    private func hubPlan(waitsWithin within: Double = 20) -> InstallPlan {
        let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: "https://founderizer.com/fleet.git",
                                   authKey: "tskey-auth-secret-00")
        let steps = plan.steps.map { step -> InstallStep in
            guard case .waitForClaim(let program, _, _) = step.action else { return step }
            return InstallStep(id: step.id, title: step.title, says: step.says,
                               action: .waitForClaim(program, every: 0.05, within: within))
        }
        return InstallPlan(job: plan.job, target: plan.target, steps: steps, redactions: plan.redactions,
                           installs: plan.installs)
    }

    /// **A hub that this Mac owns already makes no link code**, and its installer says so and goes on. The install
    /// asks the hub itself, finds that it serves this Mac, sends no claim, and ends as a first install ends: with the
    /// hub's address in the claim step's line, where the app reads it for its connection.
    @Test func aHubInstallThatIsRunAgainAfterItsClaimGoesOnWithNoCode() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"git clone"*|*"rev-parse"*) echo 4f1c0ab; echo /root/fleet-kit/hub.sh ;;
          *"hub.sh --check"*) echo "Founderizer step 1 of 13: base packages" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*)
            echo "Founderizer step 8 of 13: the owner claim"
            echo "Founderizer: this hub belongs to the Mac at 100.64.0.5 already, so no code was made and nothing changed." ;;
          *"tail -n 40"*) echo "READY" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let claimed = Claimed(), hub = HubAsked(.serves)
        // The real plan, with its real times: a hub that serves this Mac ends the wait at its first read.
        let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"),
                                   source: "https://founderizer.com/fleet.git", authKey: "tskey-auth-secret-00")
        let installer = MachineInstaller(plan: plan, authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { code, url in claimed.set(code: code, url: url) },
                                         readHub: { hub.read($0) })
        let seen = Progressed()
        let checklist = try await installer.run { seen.add($0) }
        #expect(checklist.checks.count == 3)
        #expect(claimed.code == nil, "no code was made, so none is sent")
        #expect(hub.asked.map(\.absoluteString) == ["http://100.64.0.9:8765"])
        #expect(seen.all.filter { $0.state == .done }.map(\.step)
                == ["read", "network", "code", "plan", "start", "wait_claim", "claim", "wait_ready", "verify"])
        #expect(seen.all.first { $0.step == "claim" && $0.state == .done }?.lines == ["This Mac claimed the hub at 100.64.0.9."])
        #expect(standIn.programs.filter { $0.contains("tail -n 60") }.count == 1)
    }

    /// **A hub that has its owner and does not serve this Mac**: the installer's own line says that it made no code,
    /// and the hub refuses this Mac at two reads in a row. The install then stops with the app's own sentence, and
    /// waits no twenty minutes for a code that never comes.
    @Test func aHubThatHasItsOwnerAndRefusesThisMacStopsTheInstall() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"rev-parse"*) echo 4f1c0ab ;;
          *"hub.sh --check"*) echo "Founderizer step 1 of 13" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*)
            reads=$(cat "$dir/reads" 2>/dev/null || echo 0); reads=$((reads + 1)); printf '%s' "$reads" > "$dir/reads"
            if [ "$reads" -eq 1 ]; then
              echo "Founderizer: this hub belongs to the Mac at 100.64.0.5 already, so no code was made and nothing changed."
            else
              echo "Founderizer step 9 of 13: the services"
            fi ;;
        esac
        """)
        let claimed = Claimed(), hub = HubAsked(.refuses)
        let installer = MachineInstaller(plan: hubPlan(), authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { code, url in claimed.set(code: code, url: url) },
                                         readHub: { hub.read($0) })
        let stop = InstallError.step("Wait for the link code", "Your hub answered, and it does not serve its pages to this Mac.")
        await #expect(throws: stop) { try await installer.run { _ in } }
        // The second refusal stops it, also when the installer's line has left the end of its log by then.
        #expect(claimed.code == nil && hub.asked.count == 2)
        #expect(standIn.programs.filter { $0.contains("tail -n 60") }.count == 2)
        // The page says the sentence itself, and the kept record has it as the app's own words.
        #expect(stop.plain(host: "100.64.0.9", place: nil) == "Your hub answered, and it does not serve its pages to this Mac.")
        // The record has a kind of its own for it: another try from this Mac ends the same way.
        #expect(InstallRecord.Stop.of(stop) == .hubNotOurs && InstallRecord.Stop.hubNotOurs.rawValue == "hub_not_ours")
        #expect(InstallRecord.words(of: stop, host: "100.64.0.9") == "Your hub answered, and it does not serve its pages to this Mac.")
    }

    /// **One refusal decides nothing**: the first read of this Mac's own hub can carry a key from before, and the next
    /// read carries the key that waits. The install goes on when the hub then serves this Mac.
    @Test func aHubThatRefusesOneReadAndThenServesIsThisMacs() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"git clone"*|*"rev-parse"*) echo 4f1c0ab; echo /root/fleet-kit/hub.sh ;;
          *"hub.sh --check"*) echo "Founderizer step 1 of 13: base packages" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*) echo "Founderizer: this hub belongs to the Mac at 100.64.0.5 already, so no code was made and nothing changed." ;;
          *"tail -n 40"*) echo "READY" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let claimed = Claimed(), hub = HubAsked(.refuses, .serves)
        let installer = MachineInstaller(plan: hubPlan(), authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { code, url in claimed.set(code: code, url: url) },
                                         readHub: { hub.read($0) })
        let checklist = try await installer.run { _ in }
        #expect(checklist.checks.count == 3 && claimed.code == nil && hub.asked.count == 2)
    }

    /// **A refusal with no word of the installer stops nothing**: on a new server another program can answer on that
    /// port. The wait goes on as before, and the code that then shows is sent. A refusal after a read with no answer
    /// counts from one again.
    @Test func aRefusalWithNoWordOfTheInstallerLeavesTheWaitAsItWas() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"git clone"*|*"rev-parse"*) echo 4f1c0ab; echo /root/fleet-kit/hub.sh ;;
          *"hub.sh --check"*) echo "Founderizer step 1 of 13: base packages" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*)
            reads=$(cat "$dir/reads" 2>/dev/null || echo 0); reads=$((reads + 1)); printf '%s' "$reads" > "$dir/reads"
            if [ "$reads" -gt 4 ]; then
              echo 'Founderizer: FLEET_CLAIM=7KMQ-2PRJ-4TVW sh -c "$(curl -fsS http://100.64.0.9:8765/claim)"'
            else
              echo "Founderizer step 8 of 13: the owner claim"
            fi ;;
          *"tail -n 40"*) echo "READY" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let claimed = Claimed(), hub = HubAsked(.refuses, .refuses, .refuses, .refuses)
        let installer = MachineInstaller(plan: hubPlan(), authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { code, url in claimed.set(code: code, url: url) },
                                         readHub: { hub.read($0) })
        _ = try await installer.run { _ in }
        #expect(claimed.code == "7KMQ2PRJ4TVW" && hub.asked.count == 4)

        // With the installer's word: refused, no answer, refused is no two refusals in a row, so nothing stops, and
        // the wait ends on what the log then shows.
        let again = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"git clone"*|*"rev-parse"*) echo 4f1c0ab; echo /root/fleet-kit/hub.sh ;;
          *"hub.sh --check"*) echo "Founderizer step 1 of 13: base packages" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*)
            reads=$(cat "$dir/reads" 2>/dev/null || echo 0); reads=$((reads + 1)); printf '%s' "$reads" > "$dir/reads"
            if [ "$reads" -gt 3 ]; then
              echo 'Founderizer: FLEET_CLAIM=7KMQ-2PRJ-4TVW sh -c "$(curl -fsS http://100.64.0.9:8765/claim)"'
            else
              echo "Founderizer: this hub belongs to the Mac at 100.64.0.5 already, so no code was made and nothing changed."
            fi ;;
          *"tail -n 40"*) echo "READY" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let broken = HubAsked(.refuses, .silent, .refuses), sent = Claimed()
        let waits = MachineInstaller(plan: hubPlan(), authKey: "tskey-auth-secret-00", ssh: again.path,
                                     claim: { code, url in sent.set(code: code, url: url) },
                                     readHub: { broken.read($0) })
        _ = try await waits.run { _ in }
        #expect(sent.code == "7KMQ2PRJ4TVW" && broken.asked.count == 3)
    }

    /// The installer's own stop comes before any read of the hub: its line is the reason, and nothing is asked.
    @Test func aStopOfTheInstallerComesBeforeAnyReadOfTheHub() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"rev-parse"*) echo 4f1c0ab ;;
          *"hub.sh --check"*) echo "Founderizer step 1 of 13" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*) echo "Founderizer install stopped: the owner claim did not finish: the line above says why." ;;
        esac
        """)
        let hub = HubAsked(.serves)
        let installer = MachineInstaller(plan: hubPlan(), authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { _, _ in }, readHub: { hub.read($0) })
        await #expect(throws: InstallError.step("Wait for the link code", "Founderizer install stopped: the owner claim did not finish: the line above says why.")) {
            try await installer.run { _ in }
        }
        #expect(hub.asked.isEmpty)
    }

    /// **A first install is as before**: while nothing says that the hub is this Mac's (no answer, or the claim's own
    /// listener), the wait goes on, and the code that then shows is sent.
    @Test func aFirstInstallStillWaitsForItsCodeAndSendsIt() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"git clone"*|*"rev-parse"*) echo 4f1c0ab; echo /root/fleet-kit/hub.sh ;;
          *"hub.sh --check"*) echo "Founderizer step 1 of 13: base packages" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*)
            reads=$(cat "$dir/reads" 2>/dev/null || echo 0); reads=$((reads + 1)); printf '%s' "$reads" > "$dir/reads"
            if [ "$reads" -gt 2 ]; then
              echo 'Founderizer: FLEET_CLAIM=7KMQ-2PRJ-4TVW sh -c "$(curl -fsS http://100.64.0.9:8765/claim)"'
            else
              echo "Founderizer step 8 of 13: the owner claim"
            fi ;;
          *"tail -n 40"*) echo "READY" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let claimed = Claimed(), hub = HubAsked(.silent)
        let installer = MachineInstaller(plan: hubPlan(), authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { code, url in claimed.set(code: code, url: url) },
                                         readHub: { hub.read($0) })
        let seen = Progressed()
        _ = try await installer.run { seen.add($0) }
        #expect(claimed.code == "7KMQ2PRJ4TVW")
        #expect(claimed.url?.absoluteString == "http://100.64.0.9:8765/claim")
        // The hub was asked at each read that had no code, and never after the code showed.
        #expect(hub.asked.count == 2)
        #expect(seen.all.filter { $0.state == .done }.map(\.step)
                == ["read", "network", "code", "plan", "start", "wait_claim", "claim", "wait_ready", "verify"])
        #expect(seen.all.first { $0.step == "claim" && $0.state == .done }?.lines == ["This Mac claimed the hub at 100.64.0.9."])
    }

    /// A hub that says nothing either way leaves the wait its whole time, and the stop of before.
    @Test func aWaitWithNoCodeAndNoAnswerEndsAsBefore() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"rev-parse"*) echo 4f1c0ab ;;
          *"hub.sh --check"*) echo "Founderizer step 1 of 13" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*) echo "Founderizer step 8 of 13: the owner claim" ;;
        esac
        """)
        let hub = HubAsked(.silent)
        let installer = MachineInstaller(plan: hubPlan(waitsWithin: 0.3), authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { _, _ in }, readHub: { hub.read($0) })
        await #expect(throws: InstallError.timedOut("Wait for the link code")) { try await installer.run { _ in } }
        // At least the first look asks the hub; how many looks fit in the time is no rule of the wait.
        #expect(hub.asked.count >= 1)
    }

    /// Before the server has an address on the private network, no hub is asked: the app reads a hub only there.
    @Test func noHubIsAskedAtAnAddressOffThePrivateNetwork() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          *"tail -n 60"*) echo "Founderizer step 8 of 13: the owner claim" ;;
        esac
        """)
        let hub = HubAsked(.serves)
        let wait = InstallStep(id: "wait_claim", title: "Wait for the link code", says: "",
                               action: .waitForClaim("tail -n 60 /root/fleet-install.log", every: 0.05, within: 0.3))
        let plan = InstallPlan(job: .hub, target: InstallTarget(host: "198.51.100.7"), steps: [wait], redactions: [])
        let installer = MachineInstaller(plan: plan, authKey: "", ssh: standIn.path, claim: { _, _ in },
                                         readHub: { hub.read($0) })
        await #expect(throws: InstallError.timedOut("Wait for the link code")) { try await installer.run { _ in } }
        #expect(hub.asked.isEmpty)
    }

    /// **The read of the hub itself**: a hub that serves its state to this Mac is this Mac's; a 403 is a hub of another
    /// owner; the claim's own listener (404), a body that is no state, and no listener at all say nothing.
    @Test func theReadOfTheHubTellsThreeAnswersApart() async throws {
        func read(_ status: String, _ body: String) async throws -> MachineInstaller.HubRead {
            let server = try OneAnswer(status: status) { _ in body }
            return await MachineInstaller.readHub(at: URL(string: "http://127.0.0.1:\(server.port)")!)
        }
        let state = """
        {"schema_version": 1, "db": "db", "time": 1000.0, "tasks": [], "notes": [], "needs": [], "permissions": [],
         "agents": [{"name": "juno", "role": "manager", "runtime": "claude", "can": []}], "messages": [], "reports": []}
        """
        #expect(try await read("200 OK", state) == .serves)
        #expect(try await read("403 Forbidden", #"{"error": "owner only"}"#) == .refuses)
        #expect(try await read("404 Not Found", "Founderizer: this is the hub installer, and it serves only the claim.\n") == .silent)
        #expect(try await read("503 Service Unavailable", "Founderizer: the hub is away for an owner claim.\n") == .silent)
        #expect(try await read("200 OK", "{}") == .silent)
        // A port on which nothing listens: the listener of a server that just closed.
        let gone = try OneAnswer(status: "200 OK") { _ in state }
        _ = await MachineInstaller.readHub(at: URL(string: "http://127.0.0.1:\(gone.port)")!)
        #expect(await MachineInstaller.readHub(at: URL(string: "http://127.0.0.1:\(gone.port)")!) == .silent)
    }

    // ---- the last step of an install, when no checks come

    /// A server that joins, already on the private network, whose checks answer as `verify` says.
    private func joining(verify: String) throws -> StandInSSH {
        try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *fleet-machine-name=*) echo "fleet-machine-name=worker-9"; echo "fleet-on-network"; echo "100.90.1.2" ;;
          *FLEET_JOIN*) echo "Fleet: this machine is the server worker-9" ;;
          *verify*)
            asked=$(cat "$dir/asked" 2>/dev/null || echo 0); asked=$((asked + 1)); printf '%s' "$asked" > "$dir/asked"
            \(verify)
          ;;
        esac
        """)
    }

    private func joinPlan() -> InstallPlan {
        InstallPlan.join(target: InstallTarget(host: "198.51.100.7", user: "root", identityFile: "/Users/me/.ssh/id_ed25519"),
                         line: Self.hubLine, code: "7KMQ2PRJ4TVW", authKey: nil)
    }

    private func asked(_ standIn: StandInSSH) -> Int {
        Int((try? String(contentsOf: standIn.folder.appendingPathComponent("asked"), encoding: .utf8)) ?? "") ?? 0
    }

    /// **A connection that never began is tried again** at the last step of an install: `ssh` did not reach the
    /// server, so the checks did not start, and the install ends well when they then come.
    @Test func theChecksOfAnInstallAreAskedAgainWhenSSHItselfFailed() async throws {
        let standIn = try joining(verify: """
            if [ "$asked" -lt 3 ]; then
              echo "ssh: connect to host 100.90.1.2 port 22: Connection refused" >&2; exit 255
            fi
            cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        """)
        #expect(joinPlan().installs && InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"),
                                                       source: InstallPlan.defaultSource, authKey: nil).installs)
        let checklist = try await MachineInstaller(plan: joinPlan(), authKey: "", ssh: standIn.path, verifyPause: 0.05)
            .run { _ in }
        #expect(checklist.checks.count == 3)
        #expect(asked(standIn) == 3)
    }

    /// When `ssh` never reaches the server at that step, the install stops with `ssh`'s own line, as each other step
    /// does: the page says that this Mac could not reach the server, and the kept record has that kind, in place of
    /// "The server did not answer its checks", which said nothing of why.
    @Test func anInstallWhoseLastStepNeverReachesTheServerSaysSo() async throws {
        let standIn = try joining(verify: """
            echo "ssh: connect to host 100.90.1.2 port 22: Connection refused" >&2; exit 255
        """)
        let installer = MachineInstaller(plan: joinPlan(), authKey: "", ssh: standIn.path, verifyPause: 0.05)
        let stop = InstallError.step("Check the server", "ssh: connect to host 100.90.1.2 port 22: Connection refused")
        await #expect(throws: stop) { try await installer.run { _ in } }
        #expect(asked(standIn) == MachineInstaller.verifyTries)
        #expect(stop.plain(host: "100.90.1.2", place: nil)
            == ServerCheck.unreached("100.90.1.2", said: "ssh: connect to host 100.90.1.2 port 22: connection refused"))
        #expect(InstallRecord.Stop.of(stop) == .serverUnreached)
        #expect(InstallRecord.words(of: stop, host: "100.90.1.2") == stop.plain(host: "100.90.1.2"))
    }

    /// **Only a connection that never began is tried again.** A key that the server did not take, a connection that
    /// broke after it began, and a step that this Mac ended after its whole time (ssh then says that a signal ended
    /// it) stop the install at the first try, each with `ssh`'s own line: the checks may still run on the server.
    @Test func onlyAConnectionThatNeverBeganIsTriedAgain() async throws {
        let ends = ["root@100.90.1.2: Permission denied (publickey).",
                    "Connection to 100.90.1.2 closed by remote host.",
                    "client_loop: send disconnect: Broken pipe",
                    "Killed by signal 15."]
        for line in ends {
            let standIn = try joining(verify: "echo '\(line)' >&2; exit 255")
            let installer = MachineInstaller(plan: joinPlan(), authKey: "", ssh: standIn.path, verifyPause: 0.05)
            await #expect(throws: InstallError.step("Check the server", line)) { try await installer.run { _ in } }
            #expect(asked(standIn) == 1, "\(line)")
        }
        // ssh that ended with nothing printed says nothing of a connection (one that fails prints why): it is asked
        // one time, and the stop is "no checks", as before.
        let silent = try joining(verify: "exit 255")
        let installer = MachineInstaller(plan: joinPlan(), authKey: "", ssh: silent.path, verifyPause: 0.05)
        await #expect(throws: InstallError.noChecklist) { try await installer.run { _ in } }
        #expect(asked(silent) == 1)
        // The page's words and the record's kind for the three kinds of end.
        #expect(InstallRecord.Stop.of(InstallError.step("Check the server", ends[0])) == .loginRefused)
        #expect(InstallRecord.Stop.of(InstallError.step("Check the server", ends[1])) == .stepFailed)
        #expect(InstallError.step("Check the server", ends[1]).plain(host: "100.90.1.2", place: nil)
            == "It stopped at “Check the server”.")
    }

    /// **A server that answers with its own error and no checks says so** (in an install): the stop names the step and
    /// keeps the program's last line behind it, as each other step does, so that the cause can be read; the record's
    /// kind is a failed step. It is asked one time, whatever the program's status. No output at all, and a list of
    /// checks that this app cannot read, stay "the server did not answer its checks".
    @Test func aServerThatAnswersWithItsOwnErrorSaysSo() async throws {
        for status in [0, 1, 127] {
            // The lines of a Python error show source text, which has brackets of its own.
            let standIn = try joining(verify: "echo 'Traceback (most recent call last):'; echo '    names = (conf.get(\"agents\") or [])[0]'; echo \"KeyError: 'machine'\"; exit \(status)")
            let installer = MachineInstaller(plan: joinPlan(), authKey: "", ssh: standIn.path, verifyPause: 0.05)
            let stop = InstallError.step("Check the server", "KeyError: 'machine'")
            await #expect(throws: stop) { try await installer.run { _ in } }
            #expect(asked(standIn) == 1, "status \(status)")
            #expect(stop.plain(host: "100.90.1.2", place: nil) == "It stopped at “Check the server”.")
            #expect(InstallRecord.Stop.of(stop) == .stepFailed)
        }
        // Nothing printed, and a list that is outside the shape that the app reads: no checks, as before.
        let lists = ["exit 1",
                     #"echo '[{"check": "Not An Id", "state": "ok", "says": "x", "fix": null}]'; exit 0"#,
                     #"echo 'a warning first'; echo '[{"check": "disk", "state": "odd", "says": "x", "fix": null}]'; exit 1"#]
        for verify in lists {
            let standIn = try joining(verify: verify)
            let installer = MachineInstaller(plan: joinPlan(), authKey: "", ssh: standIn.path, verifyPause: 0.05)
            await #expect(throws: InstallError.noChecklist) { try await installer.run { _ in } }
            #expect(asked(standIn) == 1, "\(verify)")
        }
        #expect(VerifyChecklist.holdsList("[]") && VerifyChecklist.holdsList(" [ ]\n")
                && VerifyChecklist.holdsList("x [ {\"check\": \"disk\"} ] y"))
        #expect(!VerifyChecklist.holdsList("") && !VerifyChecklist.holdsList("no list [here") && !VerifyChecklist.holdsList("] [")
                && !VerifyChecklist.holdsList("an index [3] of text") && !VerifyChecklist.holdsList("x = (a or [])[0]")
                && !VerifyChecklist.holdsList("x [ {\"a\": 1} ] y") && !VerifyChecklist.holdsList("\"check\" with no list"))
        // Checks that came are the answer, also with ssh's own status after them.
        let late = try joining(verify: """
            cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
            exit 255
        """)
        let checklist = try await MachineInstaller(plan: joinPlan(), authKey: "", ssh: late.path, verifyPause: 0.05).run { _ in }
        #expect(checklist.checks.count == 3 && asked(late) == 1)
    }

    /// A hub's own install has the same last step: a connection that never began is tried again there too.
    @Test func aHubsInstallAsksForItsChecksAgainToo() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *"git clone"*|*"rev-parse"*) echo 4f1c0ab; echo /root/fleet-kit/hub.sh ;;
          *"hub.sh --check"*) echo "Founderizer step 1 of 13: base packages" ;;
          *"tailscale ip -4"*) echo 100.64.0.9 ;;
          *setsid*) exit 0 ;;
          *"tail -n 60"*) echo 'Founderizer: FLEET_CLAIM=7KMQ-2PRJ-4TVW sh -c "$(curl -fsS http://100.64.0.9:8765/claim)"' ;;
          *"tail -n 40"*) echo "READY" ;;
          *verify*)
            asked=$(cat "$dir/asked" 2>/dev/null || echo 0); asked=$((asked + 1)); printf '%s' "$asked" > "$dir/asked"
            if [ "$asked" -lt 2 ]; then
              echo "ssh: connect to host 100.64.0.9 port 22: Connection refused" >&2; exit 255
            fi
            cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
          ;;
        esac
        """)
        #expect(hubPlan().installs)
        let installer = MachineInstaller(plan: hubPlan(), authKey: "tskey-auth-secret-00", ssh: standIn.path,
                                         claim: { _, _ in }, readHub: { _ in .silent }, verifyPause: 0.05)
        let checklist = try await installer.run { _ in }
        #expect(checklist.checks.count == 3 && asked(standIn) == 2)
    }

    /// The check of a machine's own page is no install: it asks one time and says what it said before.
    @Test func theCheckOfAMachinesOwnPageAsksOneTime() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          *verify*)
            asked=$(cat "$dir/asked" 2>/dev/null || echo 0); asked=$((asked + 1)); printf '%s' "$asked" > "$dir/asked"
            echo "ssh: connect to host 100.90.1.2 port 22: Connection refused" >&2; exit 255 ;;
        esac
        """)
        let plan = InstallPlan.check(target: InstallTarget(host: "100.90.1.2"), machine: .linuxWorker)
        #expect(!plan.installs)
        let installer = MachineInstaller(plan: plan, authKey: "", ssh: standIn.path, verifyPause: 0.05)
        await #expect(throws: InstallError.noChecklist) { try await installer.run { _ in } }
        #expect(asked(standIn) == 1)
    }

    /// **The manager's name goes to the installer** (`hub.sh --manager-name`), in its plan and in its run, and only a
    /// name by the installer's own rule: the run's line stands in single quotes on the server, and the hub lets nobody
    /// rename the manager, so no other words may reach it. With no name the two lines are the lines of before.
    @Test func theInstallerGetsTheManagersName() throws {
        func lines(_ name: String?) throws -> (plan: String, start: String) {
            let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource,
                                       authKey: nil, managerName: name)
            guard case .run(let check) = try #require(plan.steps.first { $0.id == "plan" }).action,
                  case .detach(let start) = try #require(plan.steps.first { $0.id == "start" }).action
            else { throw InstallError.step("plan", "the hub's plan has no plan step or no start step") }
            return (check, start)
        }
        let plain = try lines(nil), named = try lines("juno")
        #expect(named.plan.hasSuffix("/hub.sh --check --manager-name juno"))
        #expect(named.start.contains("/hub.sh --manager-name juno < /dev/null > "))
        #expect(plain.plan.hasSuffix("/hub.sh --check"))
        #expect(!plain.start.contains("--manager-name"))
        #expect(named.plan.replacingOccurrences(of: " --manager-name juno", with: "") == plain.plan)
        #expect(named.start.replacingOccurrences(of: " --manager-name juno", with: "") == plain.start)
        // A typed name is given in the installer's form by the page (`ManagerName.agentName`): no other value goes in.
        for bad in ["Juno", " juno", "vault", "hub", "a", "juno'; reboot; '", "ana maría", String(repeating: "a", count: 27), ""] {
            let other = try lines(bad)
            #expect(other.plan == plain.plan && other.start == plain.start, "\(bad)")
        }
        // The other steps of the install are the same with a name.
        let withName = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource,
                                       authKey: nil, managerName: "juno")
        let without = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource, authKey: nil)
        #expect(withName.steps.map(\.id) == without.steps.map(\.id))
    }

    /// **One server for all**: the installer gets the word `FLEET_HUB_SERVER=shared` in place of
    /// `FLEET_MANAGER_SERVER=later`, in its plan and in its run, because it refuses the two together. Each other step of
    /// the install is the same, and the name goes with either word.
    @Test func theInstallerGetsTheWordForOneServer() throws {
        func lines(oneServer: Bool, name: String? = nil) throws -> (plan: String, start: String) {
            let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource,
                                       authKey: nil, managerName: name, oneServer: oneServer)
            guard case .run(let check) = try #require(plan.steps.first { $0.id == "plan" }).action,
                  case .detach(let start) = try #require(plan.steps.first { $0.id == "start" }).action
            else { throw InstallError.step("plan", "the hub's plan has no plan step or no start step") }
            return (check, start)
        }
        let two = try lines(oneServer: false), one = try lines(oneServer: true), named = try lines(oneServer: true, name: "juno")
        #expect(one.plan.hasPrefix("FLEET_HUB_SERVER=shared FLEET_VERIFY=caller sh ") && one.plan.hasSuffix("/hub.sh --check"))
        #expect(one.start.contains("sh -c 'FLEET_HUB_SERVER=shared FLEET_VERIFY=caller sh "))
        #expect(two.plan.hasPrefix("FLEET_MANAGER_SERVER=later FLEET_VERIFY=caller sh "))
        for line in [one.plan, one.start, named.plan, named.start] { #expect(!line.contains("FLEET_MANAGER_SERVER")) }
        for line in [two.plan, two.start] { #expect(!line.contains("FLEET_HUB_SERVER")) }
        #expect(one.plan.replacingOccurrences(of: "FLEET_HUB_SERVER=shared", with: "FLEET_MANAGER_SERVER=later") == two.plan)
        #expect(one.start.replacingOccurrences(of: "FLEET_HUB_SERVER=shared", with: "FLEET_MANAGER_SERVER=later") == two.start)
        #expect(named.plan.hasSuffix("/hub.sh --check --manager-name juno"))
        #expect(named.start.contains("/hub.sh --manager-name juno < /dev/null > "))
        let a = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource, authKey: nil)
        let b = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource, authKey: nil,
                                oneServer: true)
        #expect(a.steps.map(\.id) == b.steps.map(\.id))
    }

    /// **The manager's AI program goes to the installer with one server** (`hub.sh --runtime`, the first run's page of
    /// the manager's AI provider): the installer puts the manager on the hub's own server with it, in the plan and in the
    /// run, after the name. With the other steps the manager gets its program with its own server, as `install_hub` of
    /// the owner's own agent has it, so the line is the line of before; and only the two programs that `hub.sh` takes
    /// go into a line, which stands in single quotes on the server.
    @Test func theInstallerGetsTheManagersProgramWithOneServer() throws {
        func lines(_ runtime: String?, oneServer: Bool = true, name: String? = "juno") throws -> (plan: String, start: String) {
            let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource,
                                       authKey: nil, managerName: name, oneServer: oneServer,
                                       shape: oneServer ? .one : .two, runtime: runtime)
            guard case .run(let check) = try #require(plan.steps.first { $0.id == "plan" }).action,
                  case .detach(let start) = try #require(plan.steps.first { $0.id == "start" }).action
            else { throw InstallError.step("plan", "the hub's plan has no plan step or no start step") }
            return (check, start)
        }
        let before = try lines(nil)
        for program in ["codex", "claude"] {
            let one = try lines(program)
            #expect(one.plan.hasSuffix("/hub.sh --check --manager-name juno --runtime \(program)"))
            #expect(one.start.contains("/hub.sh --manager-name juno --runtime \(program) < /dev/null > "))
            #expect(one.plan.replacingOccurrences(of: " --runtime \(program)", with: "") == before.plan)
            #expect(one.start.replacingOccurrences(of: " --runtime \(program)", with: "") == before.start)
            #expect(try lines(program, name: nil).plan.hasSuffix("/hub.sh --check --runtime \(program)"))
            // Two servers, or one for each agent: no program in the line.
            let two = try lines(program, oneServer: false), twoBefore = try lines(nil, oneServer: false)
            #expect(two == twoBefore)
            #expect(!two.plan.contains("--runtime") && !two.start.contains("--runtime"))
        }
        for bad in ["Codex", "grok", "", " codex", "codex'; reboot; '"] {
            #expect(try lines(bad) == before, "\(bad)")
        }
    }

    /// **The hub keeps the slider's step from its first install on**: "2 servers" and "1 per agent" go into the plan
    /// and into the run as `FLEET_SHAPE_STEP`, before the word of the layout. "1 server" has no such word, because the
    /// word for one server writes the step and the installer refuses it with another step; and an install whose owner
    /// did not come through the slider has the line of before.
    @Test func theInstallerGetsTheStepOfTheSlider() throws {
        func lines(_ shape: ServersStep?, oneServer: Bool = false, name: String? = nil) throws -> (plan: String, start: String) {
            let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource,
                                       authKey: nil, managerName: name, oneServer: oneServer, shape: shape)
            guard case .run(let check) = try #require(plan.steps.first { $0.id == "plan" }).action,
                  case .detach(let start) = try #require(plan.steps.first { $0.id == "start" }).action
            else { throw InstallError.step("plan", "the hub's plan has no plan step or no start step") }
            return (check, start)
        }
        let before = try lines(nil)
        for step in [ServersStep.two, .each] {
            let word = "FLEET_SHAPE_STEP=\(step.rawValue) "
            let kept = try lines(step)
            #expect(kept.plan == word + before.plan)
            #expect(kept.plan.hasPrefix("\(word)FLEET_MANAGER_SERVER=later FLEET_VERIFY=caller sh "))
            #expect(kept.start.contains("sh -c '\(word)FLEET_MANAGER_SERVER=later FLEET_VERIFY=caller sh "))
            #expect(kept.start.replacingOccurrences(of: word, with: "") == before.start)
            #expect(try lines(step, name: "juno").plan.hasSuffix("/hub.sh --check --manager-name juno"))
            // "1 server" was the choice: its own word alone, whatever step comes with it.
            let one = try lines(step, oneServer: true)
            #expect(!one.plan.contains("FLEET_SHAPE_STEP") && !one.start.contains("FLEET_SHAPE_STEP"))
        }
        let one = try lines(.one, oneServer: true)
        #expect(one.plan.hasPrefix("FLEET_HUB_SERVER=shared FLEET_VERIFY=caller sh "))
        #expect(!one.plan.contains("FLEET_SHAPE_STEP") && !one.start.contains("FLEET_SHAPE_STEP"))
        // The step "one" without the word for one server is no line that the installer takes: it gets no step.
        #expect(try lines(.one).plan == before.plan)
        #expect(try lines(.one).start == before.start)
    }

    @Test func aHubWithNoKeyMustAlreadyBeOnTheNetworkOrTheKeyIsAsked() async throws {
        let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: "https://founderizer.com/fleet.git",
                                   authKey: nil)
        let network = try #require(plan.steps.first { $0.id == "network" })
        guard case .run(let program) = network.action else { Issue.record("no network step to run"); return }
        #expect(program.hasPrefix("tailscale status >/dev/null 2>&1 && tailscale ip -4"))
        #expect(InstallPlan.needsNetworkKey(program), "a machine that is not on the network asks for the key")
        #expect(plan.steps.map(\.id).firstIndex(of: "network") == 1)
    }

    // ---- the link code, which comes off a machine's own screen

    @Test func aLinkCodeIsForgivenItsSpacesAndItsCase() {
        #expect(ClaimCode.read("7kmq-2prj-4tvw") == "7KMQ2PRJ4TVW")
        #expect(ClaimCode.read(" 7KMQ 2PRJ 4TVW ") == "7KMQ2PRJ4TVW")
        #expect(ClaimCode.grouped("7KMQ2PRJ4TVW") == "7KMQ-2PRJ-4TVW")
        #expect(ClaimCode.read("7KMQ-2PRJ") == nil)
        #expect(ClaimCode.read("7KMQ-2PRJ-4TVW-9999") == nil)
        // I, O, 0 and 1 are not in the alphabet, so they are not read as characters of a code.
        #expect(ClaimCode.read("IOIO-2PRJ-4TVW") == nil)
    }

    @Test func aMachineCannotPointThisMacAtAnAddressOfItsOwn() {
        let good = "FLEET_CLAIM=7KMQ-2PRJ-4TVW sh -c \"$(curl -fsS http://100.64.0.9:8765/claim)\""
        #expect(ClaimCode.found(in: good)?.claim.absoluteString == "http://100.64.0.9:8765/claim")
        for elsewhere in ["FLEET_CLAIM=7KMQ-2PRJ-4TVW sh -c \"$(curl -fsS http://203.0.113.9:8765/claim)\"",
                          "FLEET_CLAIM=7KMQ-2PRJ-4TVW sh -c \"$(curl -fsS http://10.0.0.1:8765/claim)\"",
                          "FLEET_CLAIM=7KMQ-2PRJ-4TVW sh -c \"$(curl -fsS https://founderizer.com/claim)\"",
                          "FLEET_CLAIM=SHORT sh -c \"$(curl -fsS http://100.64.0.9:8765/claim)\""] {
            #expect(ClaimCode.found(in: elsewhere) == nil, "\(elsewhere) was claimed")
        }
    }

    /// The first run matches this refusal by its words and shows them (review A4): it is never "The hub did not take
    /// the claim.", because nothing was sent.
    @Test func theClaimGoesOnlyToTheFleetsOwnNetwork() async throws {
        for elsewhere in ["https://founderizer.com/claim", "http://203.0.113.9:8765/claim",
                          "http://100.64.0.9:8765/state"] {
            await #expect(throws: InstallError.step("Claim the hub", MachineInstaller.notOnYourNetwork)) {
                try await MachineInstaller.sendClaim(code: "7KMQ2PRJ4TVW", to: URL(string: elsewhere)!)
            }
        }
    }

    // ---- the plan itself

    @Test func aUserThatBecomesRootCarriesEveryCommandThroughSudo() {
        let plan = InstallPlan.join(target: InstallTarget(host: "h", user: "deploy", becomeRoot: true),
                                    line: "line", code: "CODE12345678", authKey: "key-0000")
        let arguments = plan.arguments(for: "tailscale ip -4")
        #expect(arguments.last == "sudo -n -i -- /bin/sh -c 'tailscale ip -4'")
        #expect(InstallPlan.join(target: InstallTarget(host: "h"), line: "line", code: "CODE12345678",
                                 authKey: "key-0000").arguments(for: "tailscale ip -4").last == "tailscale ip -4")
    }

    @Test func verifyRunsAsTheUserWhoseServicesItReads() {
        let plan = InstallPlan.join(target: InstallTarget(host: "h"), line: "line", code: "CODE12345678",
                                    authKey: "key-0000")
        let program = plan.steps.last.map { step -> String in
            if case .verify(let command) = step.action { return command }
            return ""
        }
        #expect(program?.contains("runuser -u fleet") == true)
        #expect(program?.contains("fleet-server && python3 fleet.py verify --json") == true)
    }

    /// A hub is checked in the folder that its own service runs in, whatever `hub.sh` named it, and in the checkout of
    /// a hub made before the name `founderizer` when its service names none. The program runs here in `sh`, with a stand-in
    /// `systemctl` and a `fleet.py` that says where it ran.
    @Test func theHubIsCheckedInTheFolderThatItsOwnServiceRuns() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hub-verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let bin = folder.appendingPathComponent("bin"), kit = folder.appendingPathComponent("kit named by the hub")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: kit, withIntermediateDirectories: true)
        try "import os, sys\nprint(os.getcwd(), sys.argv[1:])\n".write(to: kit.appendingPathComponent("fleet.py"),
                                                                     atomically: true, encoding: .utf8)
        func run(_ named: String) throws -> (Int32, String) {
            let systemctl = bin.appendingPathComponent("systemctl")
            try "#!/bin/sh\n[ \"$*\" = '--user show -p WorkingDirectory --value fleet-hub' ] && printf '%s\\n' '\(named)'\n"
                .write(to: systemctl, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: systemctl.path)
            let child = Process(), out = Pipe()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", InstallPlan.verifyProgram(.hub)]
            child.environment = ["PATH": bin.path + ":/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"]
            child.standardOutput = out; child.standardError = out
            try child.run(); child.waitUntilExit()
            return (child.terminationStatus, String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        let (status, said) = try run(kit.path)
        #expect(status == 0, "\(said)")
        #expect(said.contains("kit named by the hub ['verify', '--json']"))
        let (before, saidBefore) = try run("")        // a hub whose service names no folder: the checkout of before
        #expect(before != 0)
        #expect(saidBefore.contains("/home/fleet/fleet-pilot"))
        #expect(!InstallPlan.verifyCommand(.hub).contains("founderizer"))
        #expect(InstallPlan.verifyCommand(.hub).contains("runuser -u fleet"))
    }

    @Test func whatTheOwnerGivesIsCheckedBeforeAnythingIsReached() {
        #expect(InstallTarget(host: "198.51.100.7").isValid)
        #expect(InstallTarget(host: "box.example.com", user: "deploy", port: 2222).isValid)
        #expect(InstallTarget(host: "").problem != nil)
        #expect(InstallTarget(host: "198.51.100.7; rm -rf /").problem != nil)
        #expect(InstallTarget(host: "h", user: "Root").problem != nil)
        #expect(InstallTarget(host: "h", port: 0).problem != nil)
        #expect(InstallTarget(host: "h", identityFile: "id_ed25519").problem != nil)
        #expect(InstallTarget(host: "h", identityFile: "/Users/me/.ssh/id_ed25519").isValid)
    }

    // MARK: the private network, by a link that the owner approves

    private static let tags = "tag:claude-code-dev,tag:terminal-relay-worker"
    private static let hubLine = "command -v tailscale >/dev/null || for try in 1 2 3; do "
        + "DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=1200 -q install </dev/null >/dev/null 2>&1; "
        + "curl -fsSL https://tailscale.com/install.sh | sh && command -v tailscale >/dev/null && break; "
        + "sleep 20; done; "
        + "tailscale status >/dev/null 2>&1 || tailscale up --advertise-tags=\(tags) --accept-dns=false; "
        + "curl -fsS http://100.64.0.1:8765/join | FLEET_JOIN=7KMQ2PRJ4TVW sh"

    /// The owner, 31 October 2026, after three servers stopped here: the install shows the link and goes on by itself.
    @Test func aServerOffTheNetworkShowsTheLinkAndGoesOnOnceHeApprovesIt() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *fleet-machine-name=*)
            reads=$(cat "$dir/reads" 2>/dev/null || echo 0); reads=$((reads + 1)); printf '%s' "$reads" > "$dir/reads"
            echo "fleet-machine-name=worker-9"
            if [ "$reads" -lt 2 ]; then
              echo "To authenticate, visit:"; echo; printf '\\thttps://login.tailscale.com/a/5e519a012741\\n'
            else
              echo "fleet-on-network"; echo "100.90.1.2"
            fi ;;
          *setsid*) ;;
          *FLEET_JOIN*) echo "Fleet: this machine is the server worker-9" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
          ;;
        esac
        """)
        let target = InstallTarget(host: "198.51.100.7", user: "root", identityFile: "/Users/me/.ssh/id_ed25519")
        let plan = InstallPlan.join(target: target, line: Self.hubLine, code: "7KMQ2PRJ4TVW", authKey: nil)
        let seen = Progressed()
        _ = try await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { seen.add($0) }

        let start = try #require(standIn.programs.first { $0.contains("setsid") })
        #expect(start.contains("tailscale up --advertise-tags=\(Self.tags) --accept-dns=false --timeout=15m"))
        let waiting = try #require(seen.all.first { $0.step == "network" && !$0.lines.isEmpty && $0.state == .running })
        let link = try #require(NetworkSignIn.found(in: waiting.lines))
        #expect(link.url.absoluteString == "https://login.tailscale.com/a/5e519a012741")
        #expect(link.server == "worker-9")
        #expect(seen.all.contains { $0.step == "network" && $0.state == .done })
        #expect(seen.all.contains { $0.step == "join" && $0.state == .done })
    }

    @Test func aMachineOnTheNetworkAlreadySeesNoLink() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *fleet-machine-name=*) echo "fleet-machine-name=worker-9"; echo "fleet-on-network"; echo "100.90.1.2" ;;
          *FLEET_JOIN*) echo "Fleet: this machine is the server worker-9" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
          ;;
        esac
        """)
        let target = InstallTarget(host: "198.51.100.7", user: "root", identityFile: "/Users/me/.ssh/id_ed25519")
        let plan = InstallPlan.join(target: target, line: Self.hubLine, code: "7KMQ2PRJ4TVW", authKey: nil)
        let seen = Progressed()
        _ = try await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { seen.add($0) }
        #expect(seen.all.allSatisfy { NetworkSignIn.found(in: $0.lines) == nil })
    }

    @Test func aSignInThatEndsSaysWhyInItsOwnWay() {
        // Tailscale refused the tags: the one question of the private network, with the credential.
        let refused = NetworkSignIn.read(["fleet-machine-name=box", "backend error: requested tags [tag:x] are invalid "
                                          + "or not permitted", "fleet-sign-in-ended 1"])
        #expect(refused == .ended(says: NetworkSignIn.notOnNetwork))
        #expect(InstallPlan.needsNetworkKey(NetworkSignIn.notOnNetwork))
        // Nobody approved it: a new link, by Try again, and no credential.
        let late = NetworkSignIn.read(["timeout waiting for Tailscale service to enter a Running state", "fleet-sign-in-ended 1"])
        #expect(late == .ended(says: NetworkSignIn.notApproved))
        #expect(InstallPlan.needsNetworkKey(NetworkSignIn.notApproved) == false)
        #expect(InstallError.step("The private network", NetworkSignIn.notApproved).plain(host: "h") == NetworkSignIn.notApproved)
        // Tailscale refused its flags, in a line that repeats `--timeout=15m0s`: neither late, nor a credential's matter.
        let flags = NetworkSignIn.read(["Error: changing settings via 'tailscale up' requires mentioning all",
                                        "tailscale up --accept-dns=false --hostname=box --timeout=15m0s", "fleet-sign-in-ended 1"])
        #expect(flags == .ended(says: NetworkSignIn.notStarted))
        #expect(NetworkSignIn.read(["sh: tailscale: not found", "fleet-sign-in-ended 127"]) == .ended(says: NetworkSignIn.notStarted))
        #expect(NetworkSignIn.read(["Operation not permitted", "fleet-sign-in-ended 1"]) == .ended(says: NetworkSignIn.notStarted))
        #expect(InstallPlan.needsNetworkKey(NetworkSignIn.notStarted) == false)
        #expect(InstallError.step("The private network", NetworkSignIn.notStarted).plain(host: "h") == NetworkSignIn.notStarted)
        // Approved, a moment before Tailscale says that it runs: the next read has it.
        #expect(NetworkSignIn.read(["fleet-sign-in-ended 0"]) == .waiting(nil))
    }

    /// The step's own shell text, run by a real `sh`: a stand-in `ssh` would prove nothing of it. A stand-in `tailscale`
    /// answers as the machine's would, and `setsid`, which a Mac has not, only runs what it is given.
    private final class Machine {
        let folder: URL
        var log: String { folder.appendingPathComponent("up.log").path }

        init(up: String, status: String) throws {
            folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fleet-signin-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write("tailscale", """
            #!/bin/sh
            case "$1" in
              status) \(status) ;;
              ip) echo 100.90.1.2 ;;
              up) printf '%s\\n' "$*" > "\(folder.path)/up-args"; \(up) ;;
            esac
            """)
            try write("setsid", "#!/bin/sh\nexec \"$@\"\n")
        }

        private func write(_ name: String, _ text: String) throws {
            let path = folder.appendingPathComponent(name)
            try text.write(to: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        /// The program as the plan wrote it, with this machine's log in place of the real one.
        func run(_ program: String) throws -> (status: Int32, lines: [String]) {
            let shell = Process(), out = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", program.replacingOccurrences(of: NetworkSignIn.log, with: log)]
            shell.environment = ["PATH": folder.path + ":/usr/bin:/bin"]
            shell.standardOutput = out; shell.standardError = out; shell.standardInput = FileHandle.nullDevice
            try shell.run()
            shell.waitUntilExit()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return (shell.terminationStatus, text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        }

        /// Reads until the background sign-in has written `mark`: the start does not wait for it.
        func read(_ program: String, until mark: String) async throws -> [String] {
            for _ in 0..<100 {
                let lines = try run(program).lines
                if lines.contains(where: { $0.contains(mark) }) { return lines }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            return try run(program).lines
        }
    }

    private func signInText(tags: [String] = []) throws -> (start: String, check: String) {
        guard case .signIn(let start, let check, _, _) = NetworkSignIn.action(install: "", tags: tags) else {
            throw InstallError.noChecklist
        }
        return (start, check)
    }

    @Test func theSignInStartsInTheBackgroundAndItsLinkReachesTheLog() async throws {
        // Tailscale prints the link on standard error, and then waits.
        let machine = try Machine(up: "printf '\\thttps://login.tailscale.com/a/5e519a012741\\n' >&2; sleep 30", status: "exit 1")
        try "stale https://login.tailscale.com/a/000000000000\nfleet-sign-in-ended 1\n".write(toFile: machine.log, atomically: true, encoding: .utf8)
        let text = try signInText(tags: ["tag:a"])
        let started = Date()
        #expect(try machine.run(text.start).status == 0)
        #expect(Date().timeIntervalSince(started) < 5)      // it does not wait for the approval
        let lines = try await machine.read(text.check, until: "5e519a012741")
        #expect(NetworkSignIn.found(in: lines)?.url.absoluteString == "https://login.tailscale.com/a/5e519a012741")
        #expect(NetworkSignIn.read(lines) != .ended(says: NetworkSignIn.notStarted))      // not the old log's end
        let mode = try FileManager.default.attributesOfItem(atPath: machine.log)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)                    // the link is his to open, and the server may have other users
        let args = try String(contentsOfFile: machine.folder.appendingPathComponent("up-args").path, encoding: .utf8)
        #expect(args.contains("--advertise-tags=tag:a --accept-dns=false --timeout=15m"))
    }

    @Test func aSignInThatFailsLeavesItsStatusInTheLog() async throws {
        let machine = try Machine(up: "echo 'requested tags [tag:a] are invalid or not permitted' >&2; exit 3", status: "exit 1")
        let text = try signInText(tags: ["tag:a"])
        _ = try machine.run(text.start)
        let lines = try await machine.read(text.check, until: "fleet-sign-in-ended")
        #expect(lines.contains("fleet-sign-in-ended 3"))
        #expect(NetworkSignIn.read(lines) == .ended(says: NetworkSignIn.notOnNetwork))
    }

    @Test func aMachineOnTheNetworkStartsNoSignIn() throws {
        let machine = try Machine(up: "touch up-ran", status: "exit 0")
        try "fleet-sign-in-ended 1\n".write(toFile: machine.log, atomically: true, encoding: .utf8)
        let text = try signInText()
        #expect(try machine.run(text.start).status == 0)
        #expect(FileManager.default.fileExists(atPath: machine.folder.appendingPathComponent("up-args").path) == false)
        #expect(FileManager.default.fileExists(atPath: machine.log) == false)      // an earlier try's end is not this one's
    }

    @Test func onlyARunningTailscaleIsOnTheNetwork() throws {
        let text = try signInText()
        let starting = try Machine(up: ":", status: "echo '{ \"BackendState\": \"Starting\" }'; exit 0")
        let read = try starting.run(text.check)
        #expect(read.status == 0)            // a read that found nothing is no failed read
        #expect(NetworkSignIn.read(read.lines) == .waiting(nil))
        let running = try Machine(up: ":", status: "echo '{ \"BackendState\": \"Running\" }'; exit 0")
        try "the sign-in's words\n".write(toFile: running.log, atomically: true, encoding: .utf8)
        #expect(NetworkSignIn.read(try running.run(text.check).lines) == .on)
        #expect(FileManager.default.fileExists(atPath: running.log) == false)
    }

    /// One read that does not reach the machine is not the end of the wait: he may be approving the link just then.
    @Test func aReadThatFailsDoesNotEndTheWait() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.ubuntu)
          *fleet-machine-name=*)
            reads=$(cat "$dir/reads" 2>/dev/null || echo 0); reads=$((reads + 1)); printf '%s' "$reads" > "$dir/reads"
            if [ "$reads" -lt 2 ]; then echo "ssh: connect to host 198.51.100.7 port 22: Connection refused"; exit 255; fi
            echo "fleet-machine-name=worker-9"; echo "fleet-on-network" ;;
          *FLEET_JOIN*) echo "Fleet: this machine is the server worker-9" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
          ;;
        esac
        """)
        let target = InstallTarget(host: "198.51.100.7", user: "root", identityFile: "/Users/me/.ssh/id_ed25519")
        let plan = InstallPlan.join(target: target, line: Self.hubLine, code: "7KMQ2PRJ4TVW", authKey: nil)
        _ = try await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { _ in }
    }

    /// **A wait that cannot reach the server says so at its third read in a row, and goes on** (F4 of 22 November 2026,
    /// piece 5; the owner's "Yes, as drawn" to the picture P4): until then the page showed no sign until a limit of 30
    /// minutes ended the wait. Two reads that fail say nothing; the third reports the step as `unreachable` with the
    /// installer's step that it said last and no line of the server; the next read that reaches it reports the step
    /// without it; and the wait ends at the installer's mark as before.
    @Test func aWaitThatCannotReachTheServerSaysSoAtTheThirdReadAndGoesOn() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          *"tail -n 40"*)
            reads=$(cat "$dir/reads" 2>/dev/null || echo 0); reads=$((reads + 1)); printf '%s' "$reads" > "$dir/reads"
            case "$reads" in
              1|5) echo "Founderizer step 16: security updates" ;;
              8) echo "READY" ;;
              *) echo "ssh: connect to host 198.51.100.7 port 22: Operation timed out"; exit 255 ;;
            esac ;;
        esac
        """)
        let wait = InstallStep(id: "wait_ready", title: "Finish the install", says: "",
                               action: .waitFor("tail -n 40 /root/fleet-install.log", mark: "READY", every: 0.01, within: 30))
        let plan = InstallPlan(job: .hub, target: InstallTarget(host: "198.51.100.7"), steps: [wait], redactions: [])
        let seen = Progressed()
        _ = try? await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { seen.add($0) }
        let heading = ["Founderizer step 16: security updates"]
        let reports = seen.all.filter { $0.state == .running && !$0.lines.isEmpty }
        // Reads 2 to 4 fail: the third says so. Read 5 reaches the server. Reads 6 and 7 fail: two say nothing.
        #expect(reports.map(\.unreachable) == [false, true, false], "\(reports.map(\.lines))")
        #expect(reports.allSatisfy { $0.lines == heading })
        #expect(seen.all.last?.state == .done && seen.all.last?.step == "wait_ready")
    }

    /// `git` on the server refused its own key: status 128, and not the owner's SSH key.
    @Test func aRefusalThatIsNotSshsOwnIsNotHisKey() async throws {
        let standIn = try StandInSSH("""
        echo "git@github.com: Permission denied (publickey)."
        echo "Founderizer install stopped: the code could not be fetched."
        exit 128
        """)
        let plan = InstallPlan.join(target: InstallTarget(host: "203.0.113.9"), line: Self.hubLine, code: "7KMQ2PRJ4TVW",
                                    authKey: nil)
        await #expect {
            _ = try await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { _ in }
        } throws: { error in
            (error as? InstallError)?.plain(host: "203.0.113.9") == "The code could not be fetched."
        }
    }

    /// A link that nobody approved, one that never came and a machine that stopped answering each end the wait in
    /// their own words at its deadline.
    @Test func theWaitEndsAtItsDeadline() async throws {
        func says(_ answer: String) async throws -> String? {
            let standIn = try StandInSSH("case \"$program\" in *fleet-machine-name*) \(answer) ;; esac")
            let step = InstallStep(id: "network", title: "The private network", says: "",
                                   action: .signIn(start: ":", check: "fleet-machine-name", every: 0.01, within: 0.2))
            let plan = InstallPlan(job: .join, target: InstallTarget(host: "203.0.113.9"), steps: [step], redactions: [])
            do {
                _ = try await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { _ in }
                return nil
            } catch { return (error as? InstallError)?.plain(host: "203.0.113.9") }
        }
        #expect(try await says(#"echo "fleet-machine-name=box"; echo "https://login.tailscale.com/a/5e519a012741""#)
                == NetworkSignIn.notApproved)
        #expect(try await says(#"echo "fleet-machine-name=box""#) == NetworkSignIn.notStarted)
        // Tailscale gave up with no link: nobody had one to approve.
        #expect(try await says(#"echo "timeout waiting for Tailscale service to enter a Running state"; echo "fleet-sign-in-ended 1""#)
                == NetworkSignIn.notStarted)
        let lost = try await says(#"echo "ssh: connect to host 203.0.113.9 port 22: Connection refused"; exit 255"#)
        #expect(lost?.contains("took too long") == true)
    }

    @Test func theNewestLinkIsTheOne() {
        let link = NetworkSignIn.found(in: ["https://login.tailscale.com/a/000000000000", "https://login.tailscale.com/a/111111111111"])
        #expect(link?.url.absoluteString == "https://login.tailscale.com/a/111111111111")
    }

    /// The link comes from a machine, and the screen opens it where he is an admin of his tailnet.
    @Test func onlyTailscalesOwnSignInPageIsALink() {
        for line in ["https://evil.example/a/5e519a012741", "https://login.tailscale.com.evil.example/a/5e519a012741",
                     "http://login.tailscale.com/a/5e519a012741", "https://login.tailscale.com/a/5e519a012741?next=x",
                     "https://login.tailscale.com/admin/users", "see https://login.tailscale.com/a/5e519a012741",
                     "x://a/https://login.tailscale.com/a/5e519a012741"] {
            #expect(NetworkSignIn.found(in: [line]) == nil, "\(line)")
        }
        let link = NetworkSignIn.found(in: ["fleet-machine-name=Not A Name", "https://login.tailscale.com/a/1ca8dadd014fac"])
        #expect(link?.server == nil)
    }

    /// The tags stand inside single quotes on the server, so only what is a tag goes.
    @Test func theTagsAreTheHubsAndNothingElse() {
        #expect(NetworkSignIn.tags(inLine: Self.hubLine) == ["tag:claude-code-dev", "tag:terminal-relay-worker"])
        #expect(NetworkSignIn.tags(inLine: "curl http://h/join | FLEET_JOIN=x sh").isEmpty)
        #expect(NetworkSignIn.tags(inLine: "tailscale up --advertise-tags=tag:a,$(reboot) --accept-dns=false").isEmpty)
    }

    /// With many keys in the agent the server hangs up, and the line that says why is not the last one.
    @Test func aKeyTheServerRefusedIsSaidEvenWhenSshGoesOnPrinting() async throws {
        let standIn = try StandInSSH("""
        echo "Received disconnect from 203.0.113.9 port 22:2: Too many authentication failures"
        echo "Disconnected from 203.0.113.9 port 22"
        exit 255
        """)
        let plan = InstallPlan.join(target: InstallTarget(host: "203.0.113.9"), line: Self.hubLine, code: "7KMQ2PRJ4TVW",
                                    authKey: nil)
        await #expect {
            _ = try await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { _ in }
        } throws: { error in
            (error as? InstallError)?.plain(host: "203.0.113.9")
                == "203.0.113.9 did not take your SSH key. Choose its key."
        }
    }

    // MARK: the check of the server, as the first step of both installs

    @Test func bothInstallsBeginWithTheCheckOfTheServer() {
        let target = InstallTarget(host: "198.51.100.7")
        for plan in [InstallPlan.hub(target: target, source: InstallPlan.defaultSource, authKey: nil),
                     InstallPlan.join(target: target, line: Self.hubLine, code: "7KMQ2PRJ4TVW", authKey: nil)] {
            let first = plan.steps.first
            #expect(first?.id == "read")
            #expect(first?.title == ServerCheck.title)
            #expect(first?.action == .check(every: ServerCheck.waitEvery, within: ServerCheck.waitWithin))
        }
        #expect(InstallPlan.hub(target: target, source: InstallPlan.defaultSource, authKey: nil).steps.map(\.id)
                == ["read", "network", "code", "plan", "start", "wait_claim", "claim", "wait_ready", "verify"])
        #expect(InstallPlan.join(target: target, line: Self.hubLine, code: "7KMQ2PRJ4TVW", authKey: nil).steps.map(\.id)
                == ["read", "network", "join", "verify"])
    }

    /// The check runs as the user this Mac logs in as, with `sudo -n` only inside it, and its script never stands in an
    /// argument: the server's login shell would parse it.
    @Test func theCheckRunsAsTheLoginUserWithItsScriptOnStandardInput() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          \(Self.checked(["user=deploy", "uid=1000", "sudo=nopasswd"]))
          *tailscale*) echo "100.90.1.2" ;;
          *FLEET_JOIN*) echo "Fleet: this machine is the server writer-box" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let target = InstallTarget(host: "198.51.100.7", user: "deploy", becomeRoot: true)
        let plan = InstallPlan.join(target: target, line: "curl -fsS http://100.64.0.1:8765/join | FLEET_JOIN=CODE sh",
                                    code: "CODE12345678", authKey: "tskey-auth-kNMMmP9-secret")
        let seen = Progressed()
        _ = try await MachineInstaller(plan: plan, authKey: "tskey-auth-kNMMmP9-secret", ssh: standIn.path).run { seen.add($0) }
        #expect(standIn.programs.first == "/bin/sh -s")
        #expect(standIn.programs.dropFirst().allSatisfy { $0.hasPrefix("sudo -n -i -- /bin/sh -c ") })
        let script = try String(contentsOf: standIn.folder.appendingPathComponent("stdin-1"), encoding: .utf8)
        #expect(script == ServerCheck.script)
        // The check's own answer is the step's line: the server in a few words, and what changes.
        let read = try #require(seen.all.last { $0.step == "read" && $0.state == .done })
        #expect(read.lines == ["Ubuntu 24.04 · 4 GB · x86", "SSH moves to Tailscale. Port 443 stays open."])
    }

    /// A server still busy with its first start is read again until it is not, with its reason as the step's line.
    @Test func aServerBusyWithItsFirstStartIsWaitedFor() async throws {
        let standIn = try StandInSSH("""
        case "$program" in
          *"/bin/sh -s"*)
            reads=$(cat "$dir/reads" 2>/dev/null || echo 0); reads=$((reads + 1)); printf '%s' "$reads" > "$dir/reads"
            if [ "$reads" -lt 3 ]; then state=running; else state=done; fi
            printf '%s\\n' \(Self.ready.filter { !$0.hasPrefix("cloud_init") }.map { "'\($0)'" }.joined(separator: " ")) \
              "cloud_init=$state" ;;
          *verify*) cat <<'ANSWER'
        \(Self.checklist)
        ANSWER
        ;;
        esac
        """)
        let plan = InstallPlan(job: .join, target: InstallTarget(host: "198.51.100.7"), steps: [
            InstallStep(id: "read", title: ServerCheck.title, says: "", action: .check(every: 0.01, within: 30)),
            InstallStep(id: "verify", title: "Check the server", says: "", action: .verify("verify")),
        ], redactions: [])
        let seen = Progressed()
        _ = try await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { seen.add($0) }
        #expect(standIn.programs.filter { $0 == "/bin/sh -s" }.count == 3)
        #expect(seen.all.contains { $0.step == "read" && $0.state == .running
                    && $0.lines == ["The server is still setting itself up after its first start."] })
        #expect(seen.all.contains { $0.step == "read" && $0.state == .done })
    }

    @Test func aBusyServerThatNeverEndsItsFirstStartTimesOut() async throws {
        let standIn = try StandInSSH("case \"$program\" in \(Self.checked(["dpkg_lock=yes"])) esac")
        let plan = InstallPlan(job: .join, target: InstallTarget(host: "198.51.100.7"), steps: [
            InstallStep(id: "read", title: ServerCheck.title, says: "", action: .check(every: 0.01, within: 0.1)),
        ], redactions: [])
        await #expect(throws: InstallError.timedOut(ServerCheck.title)) {
            _ = try await MachineInstaller(plan: plan, authKey: "", ssh: standIn.path).run { _ in }
        }
    }

    /// A server that cannot take the install stops at the check, in the check's own line, before anything changes.
    @Test func aStopOfTheCheckStopsTheInstallBeforeAnythingChanges() async throws {
        let standIn = try StandInSSH("case \"$program\" in \(Self.checked(["memory_mb=460"])) esac")
        let says = "This server has 460 MB of memory, and a server for agents needs about 2 GB. Choose a plan with more memory."
        await #expect(throws: InstallError.checkStopped(says)) { try await join(standIn) }
        #expect(standIn.programs == ["/bin/sh -s"])
        #expect(InstallError.checkStopped(says).plain(host: "198.51.100.7") == says)
        // The hub's own VPS needs about 2 GB, which a plan sold as 2 GB reports as some 1,900 MB.
        let hub = try StandInSSH("case \"$program\" in \(Self.checked(["memory_mb=1910"])) *) exit 1 ;; esac")
        let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource,
                                   authKey: "tskey-auth-secret-00")
        await #expect(throws: InstallError.self) {
            _ = try await MachineInstaller(plan: plan, authKey: "tskey-auth-secret-00", ssh: hub.path) { _, _ in }.run { _ in }
        }
        #expect(hub.programs.count == 2, "the hub's check let 1910 MB through, and the next step ran")
    }

    // MARK: a sudo that asks for a password

    private static let sudoServer = """
    case "$program" in
      \(checked(["user=deploy", "uid=1000", "sudo=password"]))
      *tailscale*) cat "$dir/stdin-$n"; echo; echo "100.90.1.2" ;;
      *FLEET_JOIN*) echo "Fleet: this machine is the server writer-box" ;;
      *verify*) cat <<'ANSWER'
    \(checklist)
    ANSWER
    ;;
    esac
    """

    private func sudoJoin(_ standIn: StandInSSH, password: PasswordOnce.Password?) async throws -> [InstallProgress] {
        let target = InstallTarget(host: "198.51.100.7", user: "deploy", becomeRoot: true)
        let plan = InstallPlan.join(target: target, line: "curl -fsS http://100.64.0.1:8765/join | FLEET_JOIN=CODE sh",
                                    code: "CODE12345678", authKey: "tskey-auth-kNMMmP9-secret")
        let seen = Progressed()
        _ = try await MachineInstaller(plan: plan, authKey: "tskey-auth-kNMMmP9-secret", ssh: standIn.path,
                                       sudoPassword: password).run { seen.add($0) }
        return seen.all
    }

    /// **The password, once**, for a `sudo` that asks for it: each root step gets it on the first line of its standard
    /// input for `sudo -S`, and nowhere else. The check itself never sees it, no kept line holds it, and the install
    /// clears it when it ends.
    @Test func aSudoThatAsksForAPasswordIsFedItFromMemory() async throws {
        let secret = "correct horse battery"
        let standIn = try StandInSSH(Self.sudoServer)
        let password = PasswordOnce.Password(secret)
        let progress = try await sudoJoin(standIn, password: password)
        #expect(standIn.programs.first == "/bin/sh -s")
        for program in standIn.programs.dropFirst() {
            #expect(program.hasPrefix("sudo -S -k -p '' -i -- /bin/sh -c "), "\(program)")
        }
        let check = try String(contentsOf: standIn.folder.appendingPathComponent("stdin-1"), encoding: .utf8)
        #expect(check == ServerCheck.script)
        for n in 2...4 {
            let input = try String(contentsOf: standIn.folder.appendingPathComponent("stdin-\(n)"), encoding: .utf8)
            #expect(input.hasPrefix(secret + "\n"), "step \(n) did not carry the password first")
        }
        // The auth key comes after the password, on the same input.
        let network = try String(contentsOf: standIn.folder.appendingPathComponent("stdin-2"), encoding: .utf8)
        #expect(network == secret + "\ntskey-auth-kNMMmP9-secret")
        #expect(standIn.arguments.contains(secret) == false)
        // The stand-in printed what it was given: no kept line holds the password.
        for step in progress { #expect(step.lines.allSatisfy { !$0.contains(secret) }) }
        #expect(progress.contains { $0.step == "network" && $0.lines.contains { $0.contains("(not shown)") } })
        #expect(password.isEmpty, "the install kept the password after it ended")
    }

    @Test func withoutThePasswordASudoThatAsksForOneStopsAtTheCheck() async throws {
        let standIn = try StandInSSH(Self.sudoServer)
        await #expect(throws: InstallError.needsPassword(.sudo)) { _ = try await sudoJoin(standIn, password: nil) }
        #expect(standIn.programs == ["/bin/sh -s"])
        // A password that an earlier install cleared is no password.
        let cleared = PasswordOnce.Password("correct horse battery")
        cleared.clear()
        let again = try StandInSSH(Self.sudoServer)
        await #expect(throws: InstallError.needsPassword(.sudo)) { _ = try await sudoJoin(again, password: cleared) }
    }

    /// A `sudo` that asks nothing is never handed the password, which it would pass on to the program.
    @Test func aSudoThatAsksNothingIsNeverHandedThePassword() async throws {
        let standIn = try StandInSSH(Self.sudoServer.replacingOccurrences(of: "sudo=password", with: "sudo=nopasswd"))
        let password = PasswordOnce.Password("correct horse battery")
        _ = try await sudoJoin(standIn, password: password)
        #expect(standIn.programs.dropFirst().allSatisfy { $0.hasPrefix("sudo -n -i -- /bin/sh -c ") })
        #expect(standIn.inputs.contains("correct horse battery") == false)
        #expect(password.isEmpty)
    }

    @Test func aSudoWithAPasswordReadsItFromStandardInputAndNoArgument() {
        let plan = InstallPlan.join(target: InstallTarget(host: "h", user: "deploy", becomeRoot: true), line: "line",
                                    code: "CODE12345678", authKey: nil)
        #expect(plan.arguments(for: "tailscale ip -4", runs: .rootWithPassword).last
                == "sudo -S -k -p '' -i -- /bin/sh -c 'tailscale ip -4'")
        #expect(plan.arguments(for: "/bin/sh -s", runs: .login).last == "/bin/sh -s")
        // Root needs no sudo at all.
        let root = InstallPlan.join(target: InstallTarget(host: "h"), line: "line", code: "CODE12345678", authKey: nil)
        #expect(root.arguments(for: "tailscale ip -4", runs: .rootWithPassword).last == "tailscale ip -4")
    }

    /// A bare server may have no curl, which Tailscale's installer comes over: the install brings it first. Its
    /// `apt-get update` is tried again after 15 seconds when the first updates of the server hold the lock of the
    /// package lists. A try of the installer counts only when `tailscale` is there after it: a curl that gives no
    /// script leaves `sh` with 0, and that try is made again, three times at most.
    @Test func theTailscaleInstallBringsCurlToAServerWithout() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fleet-curl-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Tailscale's installer as curl gives it: it puts `tailscale` where `command -v` looks in the case with curl.
        let installer = "echo tailscale-installed; ln -sf /usr/bin/true \(folder.path)/with/tailscale"
        // apt-get says what it got. Its first `update` finds the lock of the package lists held, as apt says it.
        let lists = "case \" $* \" in *\" update \"*) test -e \(folder.path)/listed || { : > \(folder.path)/listed; "
            + "echo 'E: Could not get lock /var/lib/apt/lists/lock.' >&2; exit 100; } ;; esac"
        for (name, text) in [("apt-get", "echo \"apt-get $*\" >> \"\(folder.path)/ran\"\n\(lists)"),
                             ("curl", "echo '\(installer)'"), ("sleep", "echo \"$1\" >> \"\(folder.path)/slept\"")] {
            let path = folder.appendingPathComponent(name).path
            try "#!/bin/sh\n\(text)\n".write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        func install(curl: Bool) throws -> (out: String, ran: String, slept: String) {
            for file in ["ran", "slept", "listed"] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
            }
            let shell = Process(), out = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/dash")
            shell.arguments = ["-c", InstallPlan.tailscaleInstall]
            // `command -v` looks only here: no tailscale, and curl when the case has it.
            let bin = folder.appendingPathComponent(curl ? "with" : "without")
            try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            for name in ["apt-get", "sleep"] + (curl ? ["curl"] : []) {
                try? FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent(name).path,
                                                            withDestinationPath: folder.appendingPathComponent(name).path)
            }
            shell.environment = ["PATH": bin.path + ":/bin"]
            shell.standardOutput = out; shell.standardError = out
            try shell.run(); shell.waitUntilExit()
            let read = { (name: String) in
                (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
            }
            return (String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), read("ran"),
                    read("slept"))
        }
        let without = try install(curl: false)
        #expect(without.ran.contains("install curl ca-certificates"), "\(without)")
        // Its first `update` found the lock of the lists held, so it was tried again after 15 seconds.
        #expect(without.ran.split(separator: "\n").filter { $0.hasSuffix(" -q update") }.count == 2, "\(without)")
        // The stand-in apt-get brings no curl, so no try got a script: each one waited for the lock, three in all.
        #expect(without.ran.split(separator: "\n").filter { $0.hasSuffix(" -q install") }.count == 3, "\(without)")
        #expect(without.slept == "15\n20\n20\n20\n", "\(without)")
        let with = try install(curl: true)
        #expect(!with.ran.contains("install curl"), "apt-get installed curl on a server that has it")
        // Tailscale's installer runs apt-get with no wait of its own: the lock is waited for first.
        #expect(with.ran == "apt-get -o DPkg::Lock::Timeout=\(InstallPlan.aptLockWait) -q install\n", "\(with)")
        #expect(with.out.contains("tailscale-installed") && with.slept.isEmpty, "\(with)")
    }

    /// **The keyed network step's `tailscale up` has `--reset`, and waits 300 seconds at most**
    /// (`InstallPlan.keyedNetwork`). This app's own sign-in runs `tailscale up` with the tags of the hub's join line
    /// and no key (`NetworkSignIn`). When the tailnet refuses those tags, or nobody approves the link, the owner gives
    /// the key, and this step runs on the same machine. Tailscale kept the settings of the sign-in, and it refuses a
    /// `tailscale up` that does not name each of them again, unless it has `--reset`: until 11 November 2026 the key
    /// never brought such a machine up. With no `--timeout`, `tailscale up` waits for ever on a tailnet that approves
    /// each new machine by hand, until the step's own time ends, and the key file stays. Such a machine has its
    /// address already, but nothing reaches it there until an admin approves it: the step gives no address then, and
    /// ends with Tailscale's words. The step's own shell text runs under dash, with the stand-in `tailscale` of
    /// `NetworkPromptRootTests`.
    @Test func theKeyedNetworkStepBringsUpAMachineThatTheSignInLeftAndWaitsFiveMinutesAtMost() throws {
        guard case .sendAuthKey(let step) = InstallPlan.keyedNetwork,
              case .signIn(let start, _, _, _) = NetworkSignIn.action(install: "", tags: ["tag:founderizer"]) else {
            Issue.record("the keyed network step sends no key, or the sign-in is no sign-in")
            return
        }
        let up = try #require(start.range(of: "tailscale up [^;']*", options: .regularExpression))
        let signIn = start[up].split(separator: " ").dropFirst(2).map(String.init)
        for approval in [false, true] {
            let folder = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("fleet-keyed-" + UUID().uuidString)
            let bin = folder.appendingPathComponent("bin"), state = folder.appendingPathComponent("state")
            for part in [bin, state] {
                try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
            }
            defer { try? FileManager.default.removeItem(at: folder) }
            let tailscale = bin.appendingPathComponent("tailscale")
            try NetworkPromptRootTests.StandInServer.tailscale.write(to: tailscale, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tailscale.path)
            let kept = try NetworkPromptRootTests.StandInServer.earlierUp(signIn, tailscale: tailscale, state: state)
            #expect(kept.contains("--advertise-tags=tag:founderizer"), "the sign-in kept \(kept)")
            if approval { try Data("yes\n".utf8).write(to: state.appendingPathComponent("approval")) }
            let keyFile = folder.appendingPathComponent("fleet-authkey"), input = folder.appendingPathComponent("input")
            try "tskey-auth-k0000-secret\n".write(to: input, atomically: true, encoding: .utf8)
            let shell = Process(), out = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/dash")
            shell.arguments = ["-c", step.replacingOccurrences(of: InstallPlan.authKeyFile, with: keyFile.path)]
            shell.environment = ["PATH": bin.path + ":/bin", "STATE": state.path]
            shell.standardInput = try FileHandle(forReadingFrom: input)
            shell.standardOutput = out; shell.standardError = out
            try shell.run(); shell.waitUntilExit()
            let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let read = { (name: String) in
                (try? String(contentsOf: state.appendingPathComponent(name), encoding: .utf8)) ?? ""
            }
            let who = approval ? "on a tailnet that approves each machine by hand" : "after the sign-in"
            #expect(read("key") == "tskey-auth-k0000-secret\n", "\(who): Tailscale got no key: \(said)")
            #expect(!FileManager.default.fileExists(atPath: keyFile.path), "\(who): the key file stayed")
            #expect(read("up-waits") == "300s\n", "\(who): tailscale up waited \(read("up-waits")), not 300s at most")
            if approval {
                let last = said.split(separator: "\n").last.map(String.init) ?? ""
                #expect(shell.terminationStatus != 0
                        && last.hasPrefix("timeout waiting for Tailscale service to enter a Running state")
                        && !said.contains("waits here for ever") && !said.contains("100.64.2.1"), "\(who): \(said)")
            } else {
                #expect(shell.terminationStatus == 0 && said.hasSuffix("100.64.2.1\n"), "\(who): \(said)")
            }
        }
    }

    /// **A hub with no key takes the address of its machine only while Tailscale runs there** (`InstallPlan.onNetwork`).
    /// A machine that waits for an admin's approval (NeedsMachineAuth) has its address already: `tailscale ip -4` prints
    /// it. Only `tailscale status` says that Tailscale does not run. Until 11 November 2026 the step took that address,
    /// and the install went on to it. Nothing answered there, so the owner got an SSH time-out. Now the step ends with
    /// Tailscale's own line for such a machine, and the app does not ask for a key: the machine waits for the approval.
    /// A machine with no sign-in, with a stopped Tailscale or with no Tailscale still gets the question for the key.
    /// The step's shell text runs under this Mac's `/bin/sh` and under dash, with the stand-in `tailscale` of
    /// `NetworkPromptRootTests`. `RootThroughSudoTests` proves that the same text reaches `/bin/sh` unchanged through
    /// `sudo`.
    @Test func aHubWithNoKeyTakesTheAddressOnlyWhileTailscaleRuns() throws {
        let plan = InstallPlan.hub(target: InstallTarget(host: "198.51.100.7"), source: InstallPlan.defaultSource,
                                   authKey: nil)
        let network = try #require(plan.steps.first { $0.id == "network" })
        guard case .run(let program) = network.action else {
            Issue.record("the network step of a hub with no key runs no program")
            return
        }
        // Each machine: whether it has Tailscale, and the state that the stand-in keeps for it (none: no sign-in).
        let machines: [(who: String, tailscale: Bool, backend: String?)] = [
            ("a machine where Tailscale runs", true, "Running"),
            ("a machine that waits for an admin's approval", true, "NeedsMachineAuth"),
            ("a machine with no sign-in", true, nil),
            ("a machine where Tailscale is stopped", true, "Stopped"),
            ("a machine with no Tailscale", false, nil)]
        for sh in NetworkPromptRootTests.shells {
            for machine in machines {
                let folder = URL(fileURLWithPath: NSTemporaryDirectory())
                    .appendingPathComponent("fleet-on-network-" + UUID().uuidString)
                let bin = folder.appendingPathComponent("bin"), state = folder.appendingPathComponent("state")
                for part in [bin, state] {
                    try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
                }
                defer { try? FileManager.default.removeItem(at: folder) }
                if machine.tailscale {
                    let tailscale = bin.appendingPathComponent("tailscale")
                    try NetworkPromptRootTests.StandInServer.tailscale.write(to: tailscale, atomically: true,
                                                                             encoding: .utf8)
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tailscale.path)
                }
                if let backend = machine.backend {
                    try "\(backend)\n".write(to: state.appendingPathComponent("backend"), atomically: true,
                                             encoding: .utf8)
                }
                let shell = Process(), out = Pipe()
                shell.executableURL = URL(fileURLWithPath: sh)
                shell.arguments = ["-c", program]
                shell.environment = ["PATH": bin.path + ":/usr/bin:/bin", "STATE": state.path]
                shell.standardInput = FileHandle.nullDevice
                shell.standardOutput = out; shell.standardError = out
                try shell.run(); shell.waitUntilExit()
                let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                let last = said.split(separator: "\n").last.map(String.init) ?? ""
                // The stop as the app reads it: the runner keeps the step's last line (`MachineInstaller`), and the
                // screen asks for the key when `needsNetworkKey` finds it in the whole stop (`MachineInstallModel`).
                let stop = InstallError.step(network.title, last)
                let asksForKey = InstallPlan.needsNetworkKey(stop.errorDescription ?? "")
                let who = "\(machine.who), under \(sh)"
                switch machine.backend {
                case "Running":
                    #expect(shell.terminationStatus == 0 && said == "100.64.2.1\n", "\(who): \(said)")
                    #expect(InstallPlan.privateAddress(in: [last]) == "100.64.2.1", "\(who): \(said)")
                case "NeedsMachineAuth":
                    #expect(shell.terminationStatus != 0 && !said.contains("100.64.2.1"), "\(who): \(said)")
                    #expect(last == "Machine is not yet approved by tailnet admin." && !asksForKey, "\(who): \(said)")
                    #expect(stop.plain(host: "198.51.100.7") == "It stopped at “\(network.title)”.", "\(who)")
                default:
                    #expect(shell.terminationStatus != 0 && last == NetworkSignIn.notOnNetwork && asksForKey,
                            "\(who): \(said)")
                }
            }
        }
    }

    /// **The code step's git comes only after an update that worked, and `apt-get update` gets up to 10 tries, 15
    /// seconds apart** (`InstallPlan.gitInstall`, INSTALL-PROMPT.md A3's first line). `update` tries the lock of the
    /// package lists once, and the first updates of a new server hold it while they read the lists.
    @Test func theGitInstallGivesAptGetUpdateTenTries() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("fleet-git-" + UUID().uuidString)
        let bin = folder.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // apt-get says what it got. Its `update` finds the lock of the lists held while `stops` has tries left.
        let apt = "echo \"apt-get $*\" >> \(folder.path)/ran\ncase \" $* \" in *\" update \"*)\n"
            + "  n=$(cat \(folder.path)/stops)\n"
            + "  if [ \"$n\" -gt 0 ]; then echo \"$((n - 1))\" > \(folder.path)/stops\n"
            + "    echo 'E: Could not get lock /var/lib/apt/lists/lock.' >&2; exit 100; fi ;;\nesac"
        for (name, text) in [("apt-get", apt), ("sleep", "echo \"$1\" >> \(folder.path)/slept")] {
            let path = bin.appendingPathComponent(name).path
            try "#!/bin/sh\n\(text)\n".write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        for (stops, installs) in [(1, true), (9, true), (10, false)] {
            for file in ["ran", "slept"] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
            }
            try "\(stops)\n".write(to: folder.appendingPathComponent("stops"), atomically: true, encoding: .utf8)
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/dash")
            shell.arguments = ["-c", InstallPlan.gitInstall]
            shell.environment = ["PATH": bin.path + ":/bin"]     // no git here
            shell.standardOutput = FileHandle.nullDevice; shell.standardError = FileHandle.nullDevice
            try shell.run(); shell.waitUntilExit()
            let read = { (name: String) in
                (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
            }
            let ran = read("ran").split(separator: "\n")
            #expect(ran.filter { $0.hasSuffix(" -q update") }.count == min(stops + 1, 10), "\(stops): \(ran)")
            #expect(ran.contains { $0.hasSuffix(" install git") } == installs, "\(stops): \(ran)")
            #expect(read("slept") == String(repeating: "15\n", count: min(stops, 9)), "\(stops): \(read("slept"))")
            #expect(shell.terminationStatus == (installs ? 0 : 100), "\(stops): \(shell.terminationStatus)")
        }
    }

    @Test func aKeyIsLookedForInThePersonsOwnSshFolder() {
        #expect(InstallTarget.keyFolder.path == NSHomeDirectory() + "/.ssh")
    }

    /// **A stop in a few plain words** (fix round 3, item 51): `ssh`'s and the machine's own last line are not his.
    @Test func aStopIsSaidInAFewPlainWords() {
        let host = "203.0.113.9"
        #expect(InstallError.step("Read the server", "ssh: connect to host 203.0.113.9 port 22: Connection refused")
                    .plain(host: host) == "203.0.113.9 refused SSH on port 22. Check that SSH runs on that port and lets this Mac in.")
        #expect(InstallError.step("Read the server", "ssh: Could not resolve hostname box: nodename nor servname provided")
                    .plain(host: "box") == "This Mac could not find box. Check its address.")
        #expect(InstallError.step("Read the server", "The server answered 255.").plain(host: host)
                    == "This Mac could not reach 203.0.113.9 over SSH.")
        #expect(InstallError.step("Read the server", "root@203.0.113.9: Permission denied (publickey).").plain(host: host)
                    == "203.0.113.9 did not take your SSH key. Choose its key.")
        #expect(InstallError.step("Read the server", "Received disconnect from 203.0.113.9 port 22:2: Too many "
                                  + "authentication failures").plain(host: host)
                    == "203.0.113.9 did not take your SSH key. Choose its key.")
        // The installer's own reason, and this app's own line, are his words already.
        #expect(InstallError.step("Finish the install", "Founderizer install stopped: the disk is full.").plain(host: host)
                    == "The disk is full.")
        for systems in [InstallPlan.joinSystems, InstallPlan.hubSystems] {
            #expect(InstallError.step("Read the server", systems).plain(host: host) == systems)
        }
        // A package mirror that timed out on the server is not this Mac failing to reach it: where it stopped.
        #expect(InstallError.step("Install the hub", "E: Failed to fetch http://deb.example/x  Connection timed out")
                    .plain(host: host) == "It stopped at “Install the hub”.")
        #expect(InstallError.notRoot("deploy").plain(host: host) == InstallError.notRoot("deploy").errorDescription)
    }
}
