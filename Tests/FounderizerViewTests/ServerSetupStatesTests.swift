import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **The states of adding, installing and looking after a server, each as one value** (`AddServerFlow`,
/// `InstallPhase`, `MachineOps`, `ServerSetupSession.Phase`, `ReadFailures`, `ServerPageState`): each test names the bug
/// of the mix of flags that came before, which its transition makes impossible. No network, no SSH, no helper.
@MainActor struct ServerSetupStatesTests {
    /// **A Mac's stop runs again by itself only while that Mac is still read** (`MachineInstallModel.linkMac`): after
    /// Back, or after the watch ended, a late state of that Mac turned a stop that the owner had left back into a
    /// running link. A new start leaves no wait for the network of the stop before it.
    @Test func aStopThatIsNoLongerReadNeverRunsAgainByItself() {
        let stop = InstallStopped(failure: "x", stop: .cannotStart, needsNetworkKey: true, watched: true)
        var phase = InstallPhase.stopped(stop)
        phase.cancel()
        #expect(phase.whyStopped?.failure == "x" && phase.whyStopped?.watched == false)      // Back keeps the stop's line
        let afterBack = phase.resume()
        #expect(!afterBack && !phase.runs)
        var watched = InstallPhase.stopped(stop)
        watched.unwatch()
        let afterWatch = watched.resume()
        #expect(!afterWatch)
        var read = InstallPhase.stopped(stop)
        let resumed = read.resume()
        #expect(resumed && read.runs && read.whyStopped == nil)
        read.stop(stop)
        read.begin()
        #expect(read.runs && read.whyStopped?.needsNetworkKey != true)
        // An end needs a run: a stop does not read as an install that ended.
        var stopped = InstallPhase.stopped(stop)
        stopped.end()
        #expect(stopped.whyStopped != nil)
    }

    /// **A restart that failed keeps its row** (`MachineChecksModel.restart`): `restartedAt` was set after every
    /// restart, so a reading from before a restart that never happened hid the restart that the server still waits
    /// for. A press while a step runs starts nothing, and a line of an earlier run, or one that comes after a later
    /// line, says nothing.
    @Test func onlyAStepThatWentThroughSetsItsTimeAndLinesKeepTheirOrder() throws {
        var ops = MachineOps()
        let first = ops.begin(.restarting(says: "Restarting web-box…"))
        let failed = try #require(first)
        let look = ops.begin(.checking), update = ops.begin(.updating(agent: "atlas", says: ""))
        #expect(look == nil && update == nil)
        ops.end(run: failed, ok: false, at: 100)
        #expect(ops.current == .idle && ops.restartedAt == nil)
        let second = ops.begin(.restarting(says: "Restarting web-box…"))
        let run = try #require(second)
        ops.step("Waiting for web-box", run: run, order: 2)
        ops.step("Restarting web-box", run: run, order: 1)          // came late
        ops.step("Checking a lost run", run: failed, order: 3)      // the run before
        #expect(ops.current == .restarting(says: "Waiting for web-box"))
        ops.end(run: run, ok: true, at: 200)
        ops.end(run: run, ok: true, at: 300)                        // a second end of the same run
        #expect(ops.current == .idle && ops.restartedAt == 200 && ops.updatedAt == nil)
    }

    /// **A run that ended while an answer waited stays ended** (`ServerSetupSession.answer`): the session only takes a
    /// run up again from the helper's own word, never by itself.
    @Test func anAnswerAfterTheRunEndedDoesNotStartItAgain() {
        var phase = ServerSetupSession.Phase.answering
        #expect(phase.runs && phase.waits)
        phase.helper(running: false)
        phase.answerEnded()
        #expect(phase == .idle && !phase.runs && !phase.waits)
        var idle = ServerSetupSession.Phase.idle
        idle.helper(running: true)
        #expect(idle == .idle)
    }

    /// **Back from the install goes where the install began, and a line that its page left is read no more**
    /// (`AddServerFlow`): Back went to the machine's page from an install that began on the first page, and a join line
    /// stayed behind its page, which kept the page's reads at every 3 seconds.
    @Test func backFromTheInstallGoesWhereItBeganAndTakesTheLineAway() throws {
        var flow = AddServerFlow()
        flow.go(.install)
        #expect(flow.previous(mac: false, asksAI: false) == .ways)
        flow.go(.ways)
        flow.go(.machine)
        let line = try JSONDecoder().decode(JoinCode.self, from: Data(#"""
            {"ok":true,"request_id":"r1","name":"","kind":"linux","expires_at":1,"code":"c","line":"curl …","replayed":false}
            """#.utf8))
        flow.show(line)
        flow.copied = true
        #expect(flow.page == .install && flow.line != nil && flow.watching?.request_id == "r1"
                && flow.previous(mac: false, asksAI: false) == .machine)
        flow.go(flow.previous(mac: false, asksAI: false))
        #expect(flow.page == .machine && flow.line == nil && flow.watching?.request_id == "r1" && !flow.copied)
    }

    /// **A page made again during the install that Add agent's New server started still goes on to Add agent**
    /// (`AddServerEngine.fromAddAgent`): it was read from the page history alone, which moves while an install runs.
    @Test func theInstallForTheNewAgentSaysThatAddAgentOpenedTheWizard() {
        #expect(AddServerEngine.fromAddAgent(placing: false, cameFromAddAgent: false, installFor: "nova", newAgent: "nova"))
        #expect(!AddServerEngine.fromAddAgent(placing: false, cameFromAddAgent: false, installFor: "atlas", newAgent: "nova"))
        #expect(!AddServerEngine.fromAddAgent(placing: false, cameFromAddAgent: false, installFor: nil, newAgent: nil))
        #expect(!AddServerEngine.fromAddAgent(placing: true, cameFromAddAgent: true, installFor: "nova", newAgent: "nova"))
    }

    /// **One break of the hub says nothing, and a remove's stop stays on its own server's page** (`ReadFailures`,
    /// `ServerPageState`): the first failure's time stays while reads go on failing, and the stop, the Try again's
    /// refusal and the reads of one server stood on the page of the next one that the same view showed.
    @Test func readsKeepTheirFirstFailureAndAServersStateStaysWithIt() {
        var reads = ReadFailures()
        let first = ContinuousClock.now
        reads.fail(reason: nil, at: first)
        reads.fail(reason: "The hub refused.", at: first.advanced(by: .seconds(30)))
        #expect(reads.failedSince == first && reads.reason == "The hub refused.")
        reads.answered()
        #expect(!reads.failed && reads.failedSince == nil && reads.reason == nil)

        var page = ServerPageState()
        let shown = page.show("hub|web-box")
        let scope = page.scope
        page.removal = .removing
        page.again = .refused("No.")
        page.reads.fail(reason: nil)
        let again = page.show("hub|web-box")
        #expect(shown && !again && page.removal.busy)
        let next = page.show("hub|db-box")
        #expect(next)
        page.set(.stopped("The hub has not answered. Try again."), of: scope)      // the remove of web-box ends late
        #expect(page.removal == .idle && page.again == .idle && !page.reads.failed)
    }
}
