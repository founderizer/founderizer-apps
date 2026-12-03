import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// A hand step's command that this Mac runs for him (owner feature need_run).
extension FleetStore {
    // MARK: Run on the command of a hand step (owner feature need_run, API 1.197)

    /// **Where this Mac runs the command of `need` at a press of Run, or nil: its card shows no Run.** A hub that names
    /// `need_run`, an item whose command passes this Mac's own checks (`NeedRun.command`), and a place that this Mac
    /// reaches: itself, or a Mac of the fleet by the machines' readings (`NeedRun.place`).
    func runPlace(_ need: OwnerNeed) -> NeedRun.Place? {
        guard state?.ui_features?.contains(NeedRun.feature) == true, NeedRun.command(of: need) != nil else { return nil }
        return NeedRun.place(of: need, machines: runMachines)
    }

    /// Reads the machines for the cards whose command runs on a Mac of the fleet: at most once in 30 seconds while
    /// such a card shows, and at once (`now`) at a press, so that a press takes the address of now.
    func readRunMachines(now: Bool = false) async {
        guard let state else { return }
        let clock = ContinuousClock()
        if !now, let read = runMachinesRead, clock.now - read < .seconds(30) { return }
        runMachinesRead = clock.now
        let hub = hub, database = state.db
        guard let list = try? await client.machines(hub: hub, database: database),
              (try? list.validate(database: database)) != nil, self.hub == hub, self.state?.db == database else { return }
        runMachines = list.machines
    }

    /// **His press of Run on the command of `need`**: this Mac runs it where the item says, and its exit status and the
    /// end of its output go as his answer, through the outbox as every answer goes (the hook). A run that did not
    /// reach its Mac sends nothing, and the card says so under the command. Stop ends the run and sends nothing. Each
    /// press has its own id: after every wait the press goes on only while the state is still its own.
    func run(_ need: OwnerNeed) async {
        guard answersWrites, state?.ui_features?.contains(NeedRun.feature) == true,
              let command = NeedRun.command(of: need), needRuns[need.id]?.busy != true,
              !outboxQueue.hasPendingAnswer(for: need.id)
        else { return }
        let press = UUID()
        needRuns[need.id] = .running(press)
        watchRunsAtQuit()
        if need.run_on != NeedRun.ownMac { await readRunMachines(now: true) }
        guard needRuns[need.id] == .running(press) else { return }      // Stop came while the machines were read
        guard let place = NeedRun.place(of: need, machines: runMachines) else {
            needRuns[need.id] = .notReached("")
            return
        }
        let job = NeedRunJob(command: command, place: place)
        runJobs[need.id] = job
        let outcome = await job.run()
        if runJobs[need.id] === job { runJobs[need.id] = nil }
        guard needRuns[need.id] == .running(press) else { return }
        switch outcome {
        case .stopped:
            needRuns[need.id] = nil
        case .notReached(let said):
            needRuns[need.id] = .notReached(said)
        case .ran(let status, let output):
            // The command ran: its answer waits for the outbox as a pressed option waits, with no Stop.
            needRuns[need.id] = .sending
            await answer(need, ran: NeedRunResult(status: status, output: output))
            if needRuns[need.id] == .sending { needRuns[need.id] = nil }
        }
    }

    /// His press of Stop on a run of `need`: the job ends, and its outcome clears the state. Before the job started
    /// (the machines are read), the press ends there.
    func stopRun(_ need: OwnerNeed) {
        guard case .running? = needRuns[need.id] else { return }
        if let job = runJobs[need.id] { job.stop() } else { needRuns[need.id] = nil }
    }

    /// A quit of the app stops the runs on this Mac, as a closed Terminal window ends its commands.
    func watchRunsAtQuit() {
        guard runQuitWatch == nil else { return }
        runQuitWatch = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.runJobs.values.forEach { $0.stop() } }
        }
    }
}
