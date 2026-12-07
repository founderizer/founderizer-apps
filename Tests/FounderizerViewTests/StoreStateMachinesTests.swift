import Foundation
import FleetCore
import Testing
@testable import Founderizer

/// **The store's explicit states keep what the window and the owner depend on** (`LaunchPhase`, `WelcomeGate`,
/// `PageCause`, `ChatCover`, `StagedPhase`, `BlockFlight`, `nextChange(of:)`, the steps of a read's answer and failure).
/// Each test names the bug that it catches. No test reaches past loopback: the stores read `127.0.0.1:9`, where nothing
/// listens. Example names only.
@Suite(.serialized, .timeLimit(.minutes(10))) struct StoreStateMachinesTests {
    /// A reading of `database` with the manager, whose chat has the reply `report`.
    @MainActor private static func reading(database: String, report: Int) throws -> HubState {
        let now = Date().timeIntervalSince1970
        return try HubState.decode(JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": database, "time": Int(now),
            "agents": [["name": "manager", "role": "manager", "runtime": "claude", "can": [String](), "placed": true]],
            "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
            "reports": [["agent": "manager", "id": report, "about": "", "created": now - 60, "text": "Done."]],
            "ui_features": ["attachments"]] as [String: Any]))
    }

    /// **Start again forgets every note of an agent's first setup on that hub, and only on it** (`forgetPlacing`). The
    /// bug: the provider chosen before it stayed in memory and on disk, so the next setup of the same hub address and
    /// generation skipped the provider's page; the manager's name and the rename note came back too. **And every form
    /// of the window that would act on the next fleet closes** (`closeWorkOfAnotherFleet`): a Delete… of an agent or an
    /// Add secret with a pasted key stood over the next fleet, where the same name is another agent.
    @Test func startAgainForgetsTheSetupNotesAndTheFormsOfThatFleet() async throws {
        struct Seen: Sendable {
            let keptOther: Bool
            let droppedMemory: Bool
            let droppedDisk: Bool
            let droppedNotes: Bool
            let droppedRename: Bool
            let droppedForms: Bool
            let droppedNeeds: Bool
        }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []))
            let address = store.hub.absoluteString, other = "http://other.example:8765|db|nova"
            store.noteProvider("claude", for: "nova")
            store.noteJoined("box-1", for: "nova")
            store.noteMadeServer(.init(name: "box-1", address: "100.64.0.9"), for: "nova")
            store.noteAdding("nova")
            store.noteFirstSetup(of: "manager")
            store.noteManagerNamed(true)
            store.noteRename(of: "manager")
            store.addedAgent = "nova"
            store.providerFor[other] = "codex"
            store.secretForm = SecretPreset(key: "example-key")
            store.deleting = AgentDeleteRequest(agent: "nova")
            store.knowledgeRead = "Guide"; store.addDeviceAsked = true; store.clarifying = (7, "Monday"); store.selectedNeed = 7

            store.forgetFleet(store.hub, hubServerDeleted: false)

            let bar = address + "|"
            return Seen(
                keptOther: store.providerFor[other] == "codex",
                droppedMemory: !store.providerFor.keys.contains { $0.hasPrefix(bar) },
                droppedDisk: !(AppDefaults.store.dictionary(forKey: "providersChosenFor") ?? [:]).keys.contains { $0.hasPrefix(bar) },
                droppedNotes: ![store.joinedFor.keys.map { $0 }, store.madeFor.keys.map { $0 }, Array(store.adding),
                                Array(store.unplaced), Array(store.namedManagers)].joined().contains { $0.hasPrefix(bar) },
                droppedRename: store.renamedManager == nil && store.addedAgent == nil,
                droppedForms: store.secretForm == nil && store.deleting == nil && store.knowledgeRead == nil && !store.addDeviceAsked,
                droppedNeeds: store.clarifying == nil && store.selectedNeed == nil)
        }
        #expect(seen.keptOther && seen.droppedMemory)
        #expect(seen.droppedDisk)
        #expect(seen.droppedNotes)
        #expect(seen.droppedRename)
        #expect(seen.droppedForms)
        #expect(seen.droppedNeeds)
    }

    /// **The old-reading notice that stood when reads began to fail stays, by the store's own state** (`readFailed`).
    /// The bug: a view's `.onAppear` wrote the latch, so with no window open, or with a page that drew no notices, the
    /// notice went at the first failed read and nothing said the reading was old. A read that fails while the reading is
    /// current says nothing of an old reading, and an answer ends both.
    @Test func theOldReadingNoticeStaysThroughFailedReadsByTheStoresOwnLatch() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> (before: Bool, afterFail: Bool, afterAnswer: Bool, freshFail: Bool) in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []))
            store.readHeld = true                       // the launch's first read has taken its patience
            let before = store.staleNoticeShows
            store.readFailed(URLError(.timedOut), at: store.hub)
            let afterFail = store.readsFail && store.connectionError == nil && store.staleNoticeShows
            store.readAnswered(at: Date(), uptime: ProcessInfo.processInfo.systemUptime, instant: .now, began: .now)
            let afterAnswer = !store.staleNoticeStood && !store.readsFail && !store.staleNoticeShows
            store.readFailed(URLError(.timedOut), at: store.hub)
            let freshFail = !store.staleNoticeStood && !store.staleNoticeShows
            return (before, afterFail, afterAnswer, freshFail)
        }
        #expect(seen.before)
        #expect(seen.afterFail)
        #expect(seen.afterAnswer)
        #expect(seen.freshFail)
    }

    /// **A write goes only within twelve seconds of the hub's answer, on the clock that counts sleep and never goes
    /// back** (`answeredAt`). The bug: the wall clock decided, so a clock set back let a control write on an old reading,
    /// and one set forward greyed every control on a reading that had just answered.
    @Test func writesFollowTheAnswersOwnClockAndNotTheWallClock() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> (oldBlocked: Bool, freshAllowed: Bool) in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []))
            let uptime = ProcessInfo.processInfo.systemUptime
            store.readAnswered(at: Date(), uptime: uptime, instant: .now - .seconds(13), began: .now - .seconds(13))
            let oldBlocked = !store.answersWrites && !store.writesNow
            store.readAnswered(at: Date().addingTimeInterval(-60), uptime: uptime, instant: .now, began: .now)
            let freshAllowed = store.answersWrites && store.writesNow
            return (oldBlocked, freshAllowed)
        }
        #expect(seen.oldBlocked)
        #expect(seen.freshAllowed)
    }

    /// **A writer that waits wakes at the change that it waits for, and at its cancel** (`nextChange(of:)`). The bug it
    /// catches: a wait that misses its change, so a press waits for ever where it looked again every 300 ms before.
    @Test func aWriterThatWaitsWakesAtItsChangeAndAtItsCancel() async throws {
        @MainActor final class Results { var blocked: Bool?; var cancelled: Bool? }
        let (seen, _) = try await ViewHost.onMainLoop { () -> (cannotWrite: Bool, waitedBeforeFailure: Bool, blocked: Bool?, waitedBeforeCancel: Bool, cancelled: Bool?) in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []))
            let cannotWrite = !store.canWrite           // no answer of the hub in this launch
            let results = Results()
            let blocked = Task { @MainActor in results.blocked = await store.writable() }
            defer { blocked.cancel() }
            ViewHost.turn(0.05)
            let waitedBeforeFailure = results.blocked == nil
            store.storageFailed("Sending is blocked.", cause: nil)
            _ = ViewHost.turn(5) { results.blocked != nil }
            store.storageError = nil
            let cancelled = Task { @MainActor in results.cancelled = await store.writable() }
            defer { cancelled.cancel() }
            ViewHost.turn(0.05)
            let waitedBeforeCancel = results.cancelled == nil
            cancelled.cancel()
            _ = ViewHost.turn(5) { results.cancelled != nil }
            return (cannotWrite, waitedBeforeFailure, results.blocked, waitedBeforeCancel, results.cancelled)
        }
        #expect(seen.cannotWrite)
        #expect(seen.waitedBeforeFailure && seen.blocked == false)
        #expect(seen.waitedBeforeCancel && seen.cancelled == false)
    }

    /// **Every card that covers the chat holds its replies unread until it closes** (`chatCover`). The bug: only the
    /// take-over card and the task's card did, so a reply that came under Delete…'s confirmation, a secret's card or Add
    /// secret was marked read though he never saw it.
    @Test func aReplyUnderACoveringCardStaysNewUntilTheCardCloses() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> (before: Bool, covered: Bool, after: Bool) in
            let database = "covers-\(UUID().uuidString)"
            let store = ViewHost.store(try Self.reading(database: database, report: 7))
            store.destination = .agent("manager")
            store.markRepliesSeen()
            let before = !store.hasNewReply(from: "manager")
            store.deleting = AgentDeleteRequest(agent: "manager")
            store.state = try Self.reading(database: database, report: 9)
            store.markRepliesSeen()
            let covered = store.hasNewReply(from: "manager")
            store.deleting = nil
            let after = !store.hasNewReply(from: "manager")
            return (before, covered, after)
        }
        #expect(seen.before)
        #expect(seen.covered)
        #expect(seen.after)
    }

    /// **A step of the history is no page he opened, and its cause ends with it** (`go(to:as:)`). The bugs: a flag left
    /// set made every later page a step (no Back, the card never closed), or a step went on the Back list.
    @Test func aStepIsNoPageHeOpenedAndItsCauseEndsWithIt() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> (steppedClean: Bool, nextRecorded: Bool, launched: Bool) in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []))
            store.destination = .needs
            store.destination = .agents
            let back = store.history.back
            store.go(to: .activity, as: .stepped)
            let steppedClean = store.history.back == back && store.pageCause == .opened
            store.destination = .needs
            let nextRecorded = store.history.back.count == back.count + 1
            // the launch and the welcome page only move forward
            store.firstReadHasEnded(); store.launchQuietPassed()
            let launched = store.launched && store.firstReadEnded
            return (steppedClean, nextRecorded, launched)
        }
        #expect(seen.steppedClean)
        #expect(seen.nextRecorded)
        #expect(seen.launched)
    }

    /// **A read of blocks that was ended or overtaken clears no handle of a later read** (`BlockFlight`). The bug: the
    /// late end of a cancelled read let a second read of the same blocks start beside the one that ran.
    @MainActor @Test func aReadOfBlocksThatWasOvertakenClearsNoLaterRead() {
        var flight = BlockFlight()
        flight.begin { _ in Task {} }
        let first = flight.number
        flight.cancel()
        flight.begin { _ in Task {} }
        flight.ended(first)
        #expect(flight.running)
        flight.ended(flight.number)
        #expect(!flight.running)
    }

    /// **The marks of the readings read before their pages are of the hub generation read now** (`firstPrefetch`). The
    /// bug: they grew with every connect and generation, and a hub that the store came back to was never read before its
    /// pages again.
    @Test func thePrefetchMarksAreOfTheGenerationReadNow() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> (nonEmpty: Bool, allCurrent: Bool) in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []))
            store.readAnswered(at: Date(), uptime: ProcessInfo.processInfo.systemUptime, instant: .now, began: .now)
            store.prefetch(fleet: [], agent: [])
            let next = try ViewHost.reading(needs: [], features: [])
            store.state = next
            store.prefetch(fleet: [], agent: [])
            let context = store.hub.absoluteString + "\n" + next.db
            let marks = store.readings.prefetchMarks
            return (!marks.isEmpty, marks.allSatisfy { $0 == context || $0.hasPrefix(context + "\n") })
        }
        #expect(seen.nonEmpty)
        #expect(seen.allCurrent)
    }

    /// **Only a loading line drawn while this read was on its way counts** (`LoadingLine.own`): a second line on the
    /// same page that took the slot after 1.5 s still stands its half second, while another page's line drawn after this
    /// read ended holds no reading back.
    @Test func anotherPagesLoadingLineHoldsNoReadingBack() async throws {
        @MainActor final class Done { var elapsed: Duration? }
        let (seen, _) = try await ViewHost.onMainLoop { () -> (secondLineCounts: Bool, laterLineIgnored: Bool, settledFast: Bool) in
            let saved = LoadingLine.shown
            defer { LoadingLine.restoreShown(saved) }
            LoadingLine.restoreShown([])
            let start = ContinuousClock.now - .milliseconds(1700)
            let ended = ContinuousClock.now
            let secondLine = start + .milliseconds(1550)     // second line on the same page, past 1.5 s
            let otherPage = ended + .milliseconds(150)       // line drawn on another page after this read ended
            LoadingLine.drew(at: secondLine)
            LoadingLine.drew(at: otherPage)
            let own = LoadingLine.own(after: start, through: ended)
            let secondLineCounts = LoadingLine.lastShown(in: own) == secondLine
            let laterLineIgnored = !own.contains(otherPage)
            // settle with only a line after ended: returns without waiting for that other page's half second. The line
            // stands 5 s after `ended`, so it stays after the end that `settle` reads from its own clock, also on a busy
            // Mac; the time counts from the task's start, not from the main loop's wait for it.
            LoadingLine.restoreShown([ended + .seconds(5)])
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []))
            let done = Done()
            let task = Task { @MainActor in
                let began = ContinuousClock.now
                await store.settle(since: start)
                done.elapsed = ContinuousClock.now - began
            }
            defer { task.cancel() }
            _ = ViewHost.turn(5) { done.elapsed != nil }
            let settledFast = done.elapsed.map { $0 < .milliseconds(400) } ?? false
            return (secondLineCounts, laterLineIgnored, settledFast)
        }
        #expect(seen.secondLineCounts)
        #expect(seen.laterLineIgnored)
        #expect(seen.settledFast)
    }

    /// **A skill whose gift the hub refused keeps its chip's words past its upload's hour** (`StagedPhase.refused`). The
    /// bug: the send's check took it as an expired file and sent it up again, which took the hub's words away from its
    /// chip and let the same skill go once more.
    @Test func aRefusedSkillKeepsItsWordsPastItsUploadsHour() async throws {
        @MainActor final class Out { var done = false; var freshNil = false; var refused = false }
        let (seen, _) = try await ViewHost.onMainLoop { () -> (done: Bool, freshNil: Bool, refused: Bool) in
            let state = try ViewHost.reading(needs: [], features: ["attachments"])
            let store = ViewHost.store(state)
            let composer = FleetStore.stageKey(agent: "manager"), words = "This skill holds a link."
            store.staged[composer] = [StagedFile(requestID: UUID(), name: "skill.zip", mime: "application/zip", size: 10,
                                                 attachmentID: 5, failure: words,
                                                 hubCreated: state.time - FleetStore.uploadStaysFor - 60,
                                                 fleet: store.filesFleet)]
            let out = Out()
            let task = Task { @MainActor in
                out.freshNil = await store.freshFiles(for: composer) == nil
                if let file = store.stagedFiles(for: composer).first {
                    out.refused = store.phase(of: file) == .refused(5, words)
                }
                out.done = true
            }
            defer { task.cancel() }
            _ = ViewHost.turn(5) { out.done }
            return (out.done, out.freshNil, out.refused)
        }
        #expect(seen.done && seen.freshNil && seen.refused)
    }

    /// **The keys lead the menu's highlight until the pointer moves** (`FleetMenuModel.Lead`). The bug: a row that moved
    /// under a pointer that did not took the highlight back from an arrow key.
    @MainActor @Test func theKeysLeadTheMenusHighlightUntilThePointerMoves() {
        let model = FleetMenuModel(items: ["Alpha", "Beta", "Gamma"].map { FleetMenuItem(title: $0) }, filters: false,
                                   highlighted: nil, maxHeight: 400)
        for row in 0..<3 { model.framed(row, CGRect(x: 0, y: CGFloat(row) * 34, width: 200, height: 32)) }
        model.point(CGPoint(x: 10, y: 40))
        #expect(model.highlighted == 1)
        model.step(1)
        model.framed(1, CGRect(x: 0, y: 34, width: 200, height: 32))
        #expect(model.highlighted == 2 && model.lead == .keys)
        model.point(CGPoint(x: 10, y: 5))
        #expect(model.highlighted == 0)
    }

    /// **An agent on a key or model server shows its detail page only when the hub reports no owner chat**
    /// (`FleetStore.chatShowsDetail`). The bug: hiding chat for every `modelProvider` hid Grok's live owner chat on
    /// Linux with Landlock (`direct_chat == true`), while blindly removing the check would expose an empty chat for
    /// Gemini/OpenCode (`direct_chat == false`) or older hubs (`direct_chat == nil`).
    @Test func chatShowsDetailFollowsHubDirectChatForModelProviders() async throws {
        struct Seen: Sendable {
            let grokReady: Bool
            let grokNoLandlock: Bool
            let geminiNoChat: Bool
            let olderHubNoField: Bool
            let grokInSetup: Bool
            let claudePlan: Bool
        }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let now = Int(Date().timeIntervalSince1970)
            let data = try JSONSerialization.data(withJSONObject: [
                "schema_version": 1, "db": "db", "time": now,
                "ui_features": ["servers", "machine_signin", "agent_setup", "machines", "direct_chat"],
                "agents": [
                    ["name": "manager", "role": "manager", "runtime": "claude", "can": ["shell"], "active": true, "placed": true],
                    ["name": "grok_live", "role": "worker", "runtime": "grok", "can": ["shell"], "active": true, "placed": true,
                     "direct_chat": true, "model_account": ["kind": "key", "provider": "xai", "label": "Grok", "address": NSNull()]],
                    ["name": "grok_nolock", "role": "worker", "runtime": "grok", "can": ["shell"], "active": true, "placed": true,
                     "direct_chat": false, "model_account": ["kind": "key", "provider": "xai", "label": "Grok", "address": NSNull()]],
                    ["name": "gemini_off", "role": "worker", "runtime": "opencode", "can": ["shell"], "active": true, "placed": true,
                     "direct_chat": false, "model_account": ["kind": "key", "provider": "google", "label": "Gemini", "address": NSNull()]],
                    ["name": "legacy_key", "role": "worker", "runtime": "opencode", "can": ["shell"], "active": true, "placed": true,
                     "model_account": ["kind": "key", "provider": "google", "label": "Gemini", "address": NSNull()]],
                    ["name": "grok_setup", "role": "worker", "runtime": "grok", "can": ["shell"], "active": false, "placed": true,
                     "direct_chat": false, "model_account": ["kind": "key", "provider": "xai", "label": "Grok", "address": NSNull()]],
                ],
                "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [], "reports": []
            ] as [String: Any])
            let store = ViewHost.store(try HubState.decode(data))
            return Seen(
                grokReady: store.chatShowsDetail("grok_live"),
                grokNoLandlock: store.chatShowsDetail("grok_nolock"),
                geminiNoChat: store.chatShowsDetail("gemini_off"),
                olderHubNoField: store.chatShowsDetail("legacy_key"),
                grokInSetup: store.chatShowsDetail("grok_setup"),
                claudePlan: store.chatShowsDetail("manager")
            )
        }
        #expect(!seen.grokReady)
        #expect(seen.grokNoLandlock)
        #expect(seen.geminiNoChat)
        #expect(seen.olderHubNoField)
        #expect(!seen.grokInSetup)
        #expect(!seen.claudePlan)
    }
}
