import Foundation

/// **The kernel rule of the hub's ports, kept by this Mac by itself** (the Door area, 28 November 2026). The rule
/// (fleet-pilot `ports.py`, VAULT.md limit 29) lets only root and the hub's own user answer on the hub's port and on
/// 9418, and only the gate's user on 127.0.0.1:8767, so that an agent's user on the hub's machine cannot take the
/// hub's port while fleet-hub restarts and answer as the hub. A hub installed before the rule (23 November 2026) never
/// got it, a release runs no code as root, and a flush by hand takes it away. So this Mac makes a root run on the hub's
/// own machine, over the owner's own SSH connection, from root's own clone at the hub's signed release, as the TCP
/// step does (`HubTCP`): `hubsetup.py ports --keep`, which reads the rule, installs it only where it does not hold, and
/// reads it again. Unlike the TCP step, the run is kept as done for one release of the hub only: each release that the
/// hub takes gets one more run, which costs the reading alone where the rule holds. Nothing of it is on a page.
public enum HubPorts {
    /// What the run prints when root's clone, at the hub's release, has no `ports --keep` step that it can call.
    public static let noStep = "founderizer-hub-ports-no-step"
    /// What the run prints when root's clone's `hubsetup.py` gives not even its own help.
    public static let noHelp = "Founderizer: the hubsetup.py of the root clone did not run at this release"

    /// **The run, as root on the hub's machine.** First the bridge across the key change of 4 November 2026 and
    /// `kit-clone`, as in the central vault's install (`CentralVaultRemote.install`): when one of them fails, the run
    /// stops there. A release whose `hubsetup.py ports` has no `--keep` gets no step: the run reads the step's own help
    /// first, and calls nothing when the word is not in it. Then the program's own help, which every release has
    /// (also one from before `ports`, 23 November 2026), tells a release with no step from a program that does not run
    /// at all (a crash, a fault of the disk): that is a failed run, with `noHelp` as its line. Else it calls
    /// `hubsetup.py ports --keep`, a fixed command
    /// that takes each value from the hub's machine itself (the hub's port from its own team.json). What the run prints
    /// decides its outcome (`outcome`).
    ///
    /// The text has no "$". A user who is not root runs it through `sudo -n -i`, and `sudo -i` puts a backslash before
    /// each character except letters, digits, "_", "-" and "$" (sudo's manual), so root's login shell would expand a
    /// "$" before `/bin/sh` reads the text.
    public static func program(in kit: String = CentralVaultRemote.rootKit) -> String {
        // -u: the step's lines leave Python in the order that it prints them (hubsetup.py's own `say` flushes each
        // line already; a print with no flush, as in a test's stand-in, did not). Its readings go to stdout and its
        // stop to stderr, and SSH carries the two on channels of their own, so `outcome` takes the stop wherever
        // it lands.
        let step = "python3 -u \(kit)/hubsetup.py"
        return CentralVaultRemote.bridge(in: kit) + "; \(step) kit-clone || exit 1; "
            + "\(step) ports --help 2>/dev/null | grep -q -e --keep || "
            + "{ \(step) --help >/dev/null 2>&1 || { echo \(noHelp); exit 1; }; echo \(noStep); exit 0; }; "
            + "\(step) ports --keep"
    }

    /// The start of the step's last line when the rule holds, after a reading that holds or after an install and a
    /// reading again (fleet-pilot `hubsetup.py`, `PORTS_KEPT`).
    static let held = "Founderizer: the hub's ports answer only as their own users"

    /// What one run came to.
    public enum Outcome: Equatable, Sendable {
        /// The rule holds on that hub, as its second reading says.
        case done
        /// The hub's release has no `ports --keep` step yet. A later release has it, so the release is kept as done: it
        /// gets one run, not one for each try.
        case noStep
        /// The run stopped, with the step's own last stop line as the reason, or else the last line that it printed.
        case failed(String)
    }

    /// The outcome in what the run printed. The marker, as the run's last line, says that the release has no step. Else
    /// the run is done only when the step's own last line says that the rule holds: the step prints that line last,
    /// after each line of its readings (which start with "Founderizer:   "), and a line of `kit-clone` is never a done
    /// step. Any other run failed: the step's own stop says why (its last line that starts with `stop`, which the
    /// step prints on stderr, so a line of stdout can still come after it), or else the run's last line.
    public static func outcome(_ output: String) -> Outcome {
        let lines = output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.last == noStep { return .noStep }
        if let said = lines.last(where: { $0.hasPrefix("Founderizer: ") }), said.hasPrefix(held),
           lines.last == said, !lines.contains(where: { $0.hasPrefix(stop) }) {
            return .done
        }
        let why = lines.last(where: { $0.hasPrefix(stop) }) ?? lines.last
        return .failed(why.map { String($0.prefix(300)) } ?? "The run printed no line.")
    }

    /// The start of each stop of `hubsetup.py` (its `main`, and `kit-clone`'s).
    static let stop = "Founderizer install stopped: "

    // MARK: once for each release of each hub

    /// The tries for the hub's release now, and the release they are for: they start again when the hub runs another
    /// release, which gets its own run. A release that is not known keeps them, so a reading that is missing for a
    /// moment starts nothing again (as `HubTCP.tries`).
    public static func tries(_ tries: VaultTries?, for release: String?, after earlier: String?)
        -> (tries: VaultTries?, release: String?) {
        HubTCP.tries(tries, for: release, after: earlier)
    }

    /// **One round's part of the step**: the run when it is due (`isDue`), and what came of it (`keep`). `run` makes
    /// the run on the hub's machine with the program that it gets, and gives back what the run printed, or throws when
    /// it could not make the run; a throw is one more try, as each outcome that is not done. Gives back the tries after
    /// the round. A try counts from the end of its run, as the vault's own tries do.
    public static func round(_ reading: VaultReading?, hub: URL, release: String?, tries: VaultTries?,
                             now: @Sendable () -> Double = { Date().timeIntervalSince1970 },
                             in defaults: UserDefaults = AppDefaults.store,
                             run: @Sendable (String) async throws -> String) async -> VaultTries? {
        guard let reading, let release,
              isDue(hub: hub, fleet: reading.fleetID, db: reading.db, release: release, tries: tries, now: now(),
                    in: defaults),
              let fleet = reading.fleetID else { return tries }
        let came: Outcome
        do {
            came = outcome(try await run(program()))
        } catch {
            came = .failed(String(((error as? LocalizedError)?.errorDescription ?? String(describing: error)).prefix(300)))
        }
        return keep(came, hub: hub, fleet: fleet, db: reading.db, release: release, after: tries, at: now(), in: defaults)
    }

    /// The releases of each hub where this Mac finished the step, by the hub's address, its fleet, its generation and
    /// the release, with the time: in this Mac's defaults, because it is no secret.
    static let doneKey = "hubPortsDone"

    /// This Mac finished the step on this hub of this fleet, in this generation of the hub, at this release.
    public static func isDone(hub: URL, fleet: String, db: String, release: String,
                              in defaults: UserDefaults = AppDefaults.store) -> Bool {
        (defaults.dictionary(forKey: doneKey) as? [String: Double])?[name(hub, fleet, db, release)] != nil
    }

    /// **Whether this Mac makes the run now**: the hub's reading names its fleet and its release, this Mac has not
    /// finished the step there at this release, and the wait after the last try is over (`VaultTries`). A release
    /// that is not known gets no run: each run is kept for one release, and a later reading names it.
    public static func isDue(hub: URL, fleet: String?, db: String, release: String?, tries: VaultTries?, now: Double,
                             in defaults: UserDefaults = AppDefaults.store) -> Bool {
        guard let fleet, CentralVault.isFleet(fleet), !db.isEmpty, let release, !release.isEmpty else { return false }
        return !isDone(hub: hub, fleet: fleet, db: db, release: release, in: defaults) && (tries?.isDue(at: now) ?? true)
    }

    /// What one run leaves: a done step, and a release with no step, are kept for the hub at that release (root's clone
    /// is at that release after `kit-clone`, so a second run there finds no step either); every other outcome is one
    /// more try. The record keeps the newest releases only, so it does not grow with each release.
    public static func keep(_ outcome: Outcome, hub: URL, fleet: String, db: String, release: String,
                            after tries: VaultTries?, at now: Double,
                            in defaults: UserDefaults = AppDefaults.store) -> VaultTries? {
        switch outcome {
        case .done, .noStep:
            var all = defaults.dictionary(forKey: doneKey) as? [String: Double] ?? [:]
            all[name(hub, fleet, db, release)] = now
            if all.count > keptMost {
                for old in all.sorted(by: { $0.value < $1.value }).prefix(all.count - keptMost) { all[old.key] = nil }
            }
            defaults.set(all, forKey: doneKey)
            return nil
        case .failed(let said): return VaultTries.failed(after: tries, at: now, reason: said)
        }
    }

    /// The most records of done runs that this Mac keeps.
    static let keptMost = 64

    private static func name(_ hub: URL, _ fleet: String, _ db: String, _ release: String) -> String {
        "\(hub.absoluteString)|\(fleet)|\(db)|\(release)"
    }
}
