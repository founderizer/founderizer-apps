import CoreText
import CryptoKit
import FleetCore
import Foundation
import Network
import Observation
import SwiftUI
import Synchronization
import Testing
import UIKit
import UserNotifications
@testable import FleetMobile

/// The sample fleet (`SampleFleet.swift`): what a phone with no hub can look at, read through the phone's own client
/// as a hub's answers, with every write refused in the hub's words and nothing of it kept.
@Suite("The sample fleet", .serialized, .sharedPhoneState)
struct SampleFleetTests {
    private let client = MobileClient(answering: SampleHub.host, with: SampleHub.self)
    private let began = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("reads as a hub answers it, every time in the day before it began and in its order")
    func reads() async throws {
        SampleHub.begin(at: began)
        let read = try #require(try await client.snapshot(at: SampleHub.address, key: nil, database: nil, etag: nil))
        let fleet = read.snapshot
        #expect(fleet.db == SampleHub.database)
        #expect(fleet.time == began.timeIntervalSince1970)
        #expect(fleet.agents.map(\.title) == ["Fleet Manager", "Customer Support", "Developer", "DevOps", "Marketing"])
        #expect(fleet.needs.count == 2)
        #expect(fleet.tasks.count == 3 && fleet.recent.count == 3)
        let times = fleet.agents.compactMap { $0.last?.ts } + fleet.needs.map(\.raised)
            + (fleet.tasks + fleet.recent).map(\.created)
        #expect(times.count == 13)
        #expect(times.allSatisfy { $0 <= fleet.time && $0 > fleet.time - 86_400 })
        // A task is asked, then started, then busy or delivered, and none of it after the sample began.
        for task in fleet.tasks {
            let started = try #require(task.started), active = try #require(task.last_activity)
            #expect(task.created <= started && started <= active && active <= fleet.time, "\(task.title)")
        }
        for task in fleet.recent {
            let started = try #require(task.started), delivered = try #require(task.delivered)
            #expect(task.created <= started && started <= delivered && delivered <= fleet.time, "\(task.title)")
        }
        // What would call the network from a sample is not in its features.
        let features = Set(fleet.ui_features ?? [])
        #expect(features.isDisjoint(with: ["push", "sealed_push", "live_changes", "recovery_copy"]))
        #expect(features.isSuperset(of: ["mobile", "direct_chat"]))
        // An unchanged sample answers 304, as an unchanged fleet does.
        #expect(try await client.snapshot(at: SampleHub.address, key: nil, database: fleet.db, etag: read.etag) == nil)
    }

    @Test("has every chat and every task, and nothing after their cursors")
    func pages() async throws {
        SampleHub.begin(at: began)
        let fleet = try #require(try await client.snapshot(at: SampleHub.address, key: nil, database: nil, etag: nil))
            .snapshot
        for agent in fleet.agents {
            let page = try await client.chat(at: SampleHub.address, key: nil, database: fleet.db, agent: agent.name,
                                             since: nil)
            #expect(!page.items.isEmpty, "\(agent.name)")
            #expect(page.cursor == page.items.last?.ts)
            let after = try await client.chat(at: SampleHub.address, key: nil, database: fleet.db, agent: agent.name,
                                              since: page.cursor)
            #expect(after.items.isEmpty && after.cursor == page.cursor)
        }
        for head in fleet.tasks + fleet.recent {
            let page = try await client.task(at: SampleHub.address, key: nil, database: fleet.db, id: head.id, since: 0)
            #expect(page.task.title == head.title)
            let after = try await client.task(at: SampleHub.address, key: nil, database: fleet.db, id: head.id,
                                              since: page.cursor)
            #expect(after.notes.isEmpty && after.cursor == page.cursor)
        }
    }

    @Test("refuses every write in the hub's words")
    func refuses() throws {
        var post = URLRequest(url: SampleHub.address.appendingPathComponent("ui/messages"))
        post.httpMethod = "POST"
        let answer = SampleHub.answer(post)
        #expect(answer.status == 409)
        let response = try #require(HTTPURLResponse(url: post.url!, statusCode: answer.status, httpVersion: nil,
                                                    headerFields: nil))
        do {
            _ = try MobileClient.check(response, data: answer.body)
            Issue.record("a write in the sample was taken")
        } catch let error as MobileError {
            #expect(error.notSentWords == "Not sent: This is a sample.")
            #expect(error.isDefinitive)
        }
        // A route that the sample does not have is not found, as on a hub.
        #expect(SampleHub.answer(URLRequest(url: SampleHub.address.appendingPathComponent("ui/owner/devices"))).status
            == 404)
    }

    /// A phone with no hub reads nothing and says nothing about a hub, and **a typed code goes nowhere** (F7, piece A4):
    /// it went to the built-in address, which names no hub, and after the request's 10 seconds the phone said "Your hub
    /// did not answer. Check that its server is on." about a server that was on. The stand-in of the phone's network
    /// counts each request that would leave it.
    @MainActor @Test("a phone with no hub reads nothing, sends no code, and says nothing about a hub")
    func noHub() async throws {
        try await Self.withoutHub {
            NoHubNetwork.requests.withLock { $0 = 0 }
            let store = MobileStore(client: MobileClient(answering: NoHubNetwork.host, with: NoHubNetwork.self))
            #expect(store.hasNoHub && store.addressText.isEmpty)
            await store.refresh()
            #expect(store.lastRead == nil && store.readError == nil)
            #expect(store.unavailableWords == nil && !store.readsTheHub)
            #expect(store.keyWords == nil && !store.keyIsHeldBack)
            // A whole code, as the field sends it: the phone says where its fleet comes from.
            #expect(await store.enroll(code: "ABCD-2345")
                    == "This phone has no fleet yet. Point its camera at the picture on your Mac.")
            #expect(NoHubNetwork.requests.withLock { $0 } == 0)
        }
    }

    /// **A join that gets no answer says to check Tailscale on this phone** (F7, piece A5): the hub answers only on the
    /// owner's private network, and a phone with Tailscale off said "Check that its server is on." about a server that
    /// was on. A read of the phone's own addresses did not see Tailscale off on the owner's iPhone (his check of 23
    /// November 2026), so every join that gets no answer says the one line. The stand-in of the phone's network
    /// answers nothing, as a hub behind a tunnel that is off.
    @MainActor @Test("a join that gets no answer says to check that Tailscale is on on this phone, in each language")
    func joinWithNoAnswer() async throws {
        try await Self.withoutHub {
            SilentHubNetwork.paths.withLock { $0 = [] }
            UserDefaults.standard.set("http://\(SilentHubNetwork.host):8765", forKey: "hubAddress")
            let store = MobileStore(client: MobileClient(answering: SilentHubNetwork.host, with: SilentHubNetwork.self))
            #expect(!store.hasNoHub)
            #expect(await store.enroll(code: "ABCD-2345", read: false)
                    == "Your hub did not answer. Check that Tailscale is on on this phone.")
            // The code went to the hub, and nothing answered it: not a guard of the phone's that kept it back.
            #expect(SilentHubNetwork.paths.withLock { $0 } == ["/ui/owner/enroll"])
            let spanish = try PhoneSpanish.run { MobileError.enrollWords(.noAnswer) }
            #expect(spanish == "Tu hub no ha respondido. Comprueba que Tailscale esté activado en este teléfono.")
        }
    }

    /// Also: **an answer's draft that looks like a key, which is in memory only, comes back at the sample's end**, as a
    /// chat's does (`FleetSource.BeforeSample`); and **a chat left open under another tab is not on screen** (#193): its
    /// replies were marked seen and it read every 10 seconds while he looked at Needs you.
    @MainActor @Test("opens, refuses a message and a file, and leaves nothing of itself behind")
    func store() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            try #require(store.pending == nil, "the simulator holds a request of its own")
            let key = "Use this one: " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)
            store.setAnswerDraft(key, for: 3)
            defer { store.setAnswerDraft("", for: 3) }
            let before = Self.keptState()
            store.startSample()
            store.chatRoute = [.chat("wren")]
            await store.refresh()
            #expect(store.sample && store.hub == SampleHub.address && !store.hasNoHub)
            #expect(store.agents.count == 5 && store.unavailableWords == nil && !store.keyIsHeldBack)
            #expect(store.hasRead(chat: "wren"))
            store.tab = .needs
            #expect(store.openChat == nil && store.openTask == nil && store.readSeconds == MobileStore.restingSeconds,
                    "a chat under another tab counts as on screen")
            store.tab = .chats
            #expect(store.openChat == "wren")
            store.setDraft("Ship it on Monday.", for: "theo")
            store.setAnswerDraft("Refund it", for: 1)
            store.setDraft("Offer the customer a voucher instead.", for: "wren")
            await store.send(to: "wren")
            // The request is marked as refused, and its line is made from the refusal's fields when it is read.
            #expect(store.pending?.refusal != nil && store.pending?.notSentLine == "Not sent: This is a sample.")
            // It was kept as the hub's refusal: its status and its words, the sample's own, and no code.
            #expect(store.pending?.hubRefusal == HubRefusal(status: 409, hubWords: SampleHub.refusal))
            let composer = MobileStore.stageKey(agent: "wren")
            await store.stage(Data("x".utf8), name: "note.txt", mime: "text/plain", for: composer)
            #expect(store.fileError == "Not sent: This is a sample.")
            #expect(store.stagedFiles(for: composer).isEmpty)
            // Nothing of it was written to this phone: drafts, answers, seen marks, files, readings, chats.
            #expect(Self.keptState() == before)
            store.leaveSample()
            #expect(!store.sample && store.hasNoHub && store.pending == nil && store.snapshot == nil)
            #expect(store.draft(for: "theo").isEmpty && store.answerDraft(for: 1).isEmpty)
            #expect(store.answerDraft(for: 3) == key, "the sample's end lost an answer's draft that looks like a key")
            #expect(try Outbox(file: Self.support.appendingPathComponent("pending.json")).load() == nil)
            #expect(Self.keptState() == before)
        }
    }

    @MainActor @Test("a start after a launch that ended inside the sample finds nothing of it")
    func endedInside() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            try #require(store.pending == nil, "the simulator holds a request of its own")
            store.startSample()
            await store.refresh()
            store.setDraft("Offer the customer a voucher instead.", for: "wren")
            await store.send(to: "wren")
            // The request is marked as refused, and its line is made from the refusal's fields when it is read.
            #expect(store.pending?.refusal != nil && store.pending?.notSentLine == "Not sent: This is a sample.")
            // No Leave: the app ends inside the sample, and starts again.
            let next = MobileStore()
            #expect(next.pending == nil && !next.sample && next.hasNoHub)
            #expect(try Outbox(file: Self.support.appendingPathComponent("pending.json")).load() == nil)
        }
    }

    @MainActor @Test("a hub of his own ends the sample, and the sample's address is no hub")
    func connect() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            store.startSample()
            store.addressText = "http://sample.founderizer.invalid"
            await store.connect()
            #expect(store.sample && store.addressError != nil)
            store.addressText = "http://127.0.0.1:9"
            await store.connect()
            #expect(!store.sample && store.hub == URL(string: "http://127.0.0.1:9/"))
        }
    }

    /// **A read that changes nothing changes nothing that a page follows, and the reading turns old by itself, once**
    /// (`MobileStore.freshness`, `ageClock`, `readTimeMoves`; slice 5). The bugs that this stops: each read's end set an
    /// observed clock, so every page that asks whether it is current, or how old a line is, drew again at each read of an
    /// unchanged fleet (every 10 to 30 seconds, and at each frame of the hub's changes); or, with no read coming, the
    /// reading never turns old, so a page shows it as current and a write goes.
    @MainActor @Test("a read that changes nothing changes nothing that a page follows, and the reading turns old by itself",
                     .timeLimit(.minutes(1)))
    func aQuietReadDrawsNothingAgain() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let store = MobileStore()
                #expect(store.freshness == .never && !store.answersWrites)
                store.startSample()
                await store.refresh()
                #expect(store.freshness == .recent && store.answersWrites)
                let drawn = Flag()
                withObservationTracking {
                    _ = store.answersWrites; _ = store.hubNow; _ = store.hubNowOfTheDay
                    _ = store.freshness; _ = store.ageClock; _ = store.ageDay
                    _ = store.readError; _ = store.readWasRefused; _ = store.authProblem; _ = store.firstReadWaits
                } onChange: { drawn.set() }
                await store.refresh()                   // the sample answers 304: the fleet did not change
                await store.refresh()
                #expect(!drawn.value, "a read that changed nothing changed what a page follows")
                #expect(store.freshness == .recent && store.answersWrites)
                // No read comes: the reading turns old by itself when its age passes the slowest cadence and the timeout.
                store.lastRead = Date().addingTimeInterval(0.2 - MobileStore.freshFor)
                #expect(store.freshness == .recent)
                try await Self.until { store.freshness == .old }
                #expect(store.freshness == .old && !store.answersWrites && !store.isFresh)
                // A read that works makes it current again, and a change of hub forgets it.
                await store.refresh()
                #expect(store.freshness == .recent && store.answersWrites)
                store.leaveSample()
                #expect(store.freshness == .never && !store.answersWrites)
            }
        }
    }

    /// **A kept file is written off the main actor at most once in its wait, with its newest content only, and a file
    /// that the store removed never comes back** (`KeptWrites`; slice 5). The bugs that this stops: a write that waits
    /// is lost at the app's leave (`flush`); a content that a newer one replaced is still made and written; a write goes
    /// before its wait; or a write that waited brings back a file that the store removed with its generation.
    @Test("a kept file is written at most once in its wait, with its newest content, and a removed file stays gone")
    func keptWritesWaitGatherAndRemove() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kept-writes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("kept").appendingPathComponent("chats.json")
        let writes = KeptWrites(), made = Made()
        func content(_ words: String) -> KeptWrites.Content {
            { made.names.withLock { $0.append(words) }; return Data(words.utf8) }
        }
        func onDisk() -> String? { (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } }
        // A quiet file is written at once, its folder too.
        writes.keep(file, every: 60, content("one"))
        writes.flush()
        #expect(onDisk() == "one")
        // Within its wait the next contents gather: none is written before it, and only the newest is made.
        writes.keep(file, every: 60, content("two"))
        writes.keep(file, every: 60, content("three"))
        #expect(onDisk() == "one", "a write went before its wait")
        writes.flush()
        #expect(onDisk() == "three")
        #expect(made.names.withLock { $0 } == ["one", "three"], "a content that a newer one replaced was made")
        // A removed file stays gone: the write that waited goes neither at the flush nor at its time.
        writes.keep(file, every: 60, content("four"))
        writes.remove(file)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        writes.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path), "a write that waited brought back a removed file")
        // A content given after the removal is new, and is written.
        writes.keep(file, every: 60, content("five"))
        writes.flush()
        #expect(onDisk() == "five")
        // A wait of none writes before the call returns; each write is atomic and has complete protection.
        writes.keep(file, every: 0, content("six"))
        #expect(onDisk() == "six")
        #expect(KeptWrites.options == [.atomic, .completeFileProtection])
    }

    /// **The store's kept fleet and chats go through those writes**: read back in their form of before, written at the
    /// app's leave, and gone for good with their generation (`keepSnapshot`, `keepChats`, `flushKept`, `forgetGeneration`;
    /// slice 5). The bugs that this stops: a reading or a chat that waits for its write is lost at the leave, or the
    /// chats of a generation that the phone forgot, or its last reading, come back from a write that waited.
    @MainActor @Test("the kept fleet and chats are written at the leave in their own form, and nothing of a forgotten generation comes back")
    func keptFilesWaitAndForget() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let store = MobileStore()
                store.keptWait = 60
                store.keptDatabase = "gen-kept"
                let done = try JSONDecoder().decode(MobileChatItem.self,
                                                    from: Data(#"{"kind": "report", "ts": 10, "id": 5, "text": "Done."}"#.utf8))
                let next = try JSONDecoder().decode(MobileChatItem.self,
                                                    from: Data(#"{"kind": "report", "ts": 20, "id": 6, "text": "Next."}"#.utf8))
                func reading(_ token: String) -> Data {
                    Data((#"{"schema_version": 1, "db": "gen-kept", "time": 1800000000, "agents": [], "needs": [], "#
                          + #""tasks": [], "recent": [], "holds": [], "outcomes": [], "token": "\#(token)"}"#).utf8)
                }
                @MainActor func keptChats() -> [String]? {
                    MobileStore.keptChats(store.chatsFile, hub: store.hub)?.chats["nova"]?.map(\.id)
                }
                @MainActor func keptTag() -> String? { MobileStore.keptSnapshot(store.snapshotFile, hub: store.hub)?.etag }
                store.chatItems = ["nova": [done]]
                store.keepChats()
                store.keepSnapshot(reading("a"), etag: "tag-a")
                store.flushKept()
                #expect(keptChats() == [done.id] && keptTag() == "tag-a")
                // Within the wait a change waits for its write, and the leave writes it.
                store.chatItems = ["nova": [done, next]]
                store.keepChats()
                store.keepSnapshot(reading("b"), etag: "tag-b")
                #expect(keptChats() == [done.id] && keptTag() == "tag-a", "a write went before its wait")
                store.flushKept()
                #expect(keptChats() == [done.id, next.id] && keptTag() == "tag-b")
                // A forgotten generation: its chats leave the disk, and neither they nor its newest reading come back.
                store.chatItems = ["nova": [next]]
                store.keepChats()
                store.keepSnapshot(reading("c"), etag: "tag-c")
                store.forgetGeneration()
                #expect(!FileManager.default.fileExists(atPath: store.chatsFile.path))
                store.flushKept()
                #expect(!FileManager.default.fileExists(atPath: store.chatsFile.path),
                        "the chats of a forgotten generation came back")
                #expect(keptTag() == "tag-b", "the reading of a forgotten generation was written after it")
            }
        }
    }

    /// **The Mac's code link joins with no line about the phone's key** (`MobileStore.openLink`). A recording on an
    /// iPhone 18 Pro (11 November 2026) showed "The hub wants this phone's key and the phone sent none" over Chats for
    /// the quarter second of the enrolment: the phone read the hub with no key before it had one.
    ///
    /// **A phone with no hub joins also when it holds a key that an earlier install left** (F7, piece A1): iOS keeps a
    /// keychain item when the app is deleted, and after a reinstall each link said "This code is for another hub", so
    /// the phone could join no fleet. The old key goes before the join and never reaches the hub: the enrolment carries
    /// no key, and the read after it carries the new one. **A phone with only the sample fleet open is in no fleet
    /// either** (the A1 validator's finding 1): a new owner looks at the sample first, then points the camera at the
    /// Mac, so the same link joins it the same way.
    @MainActor @Test("the Mac's code link joins a phone with no hub or with only the sample open, also one with a key of an earlier install, and no line about its key shows at any moment",
                     .timeLimit(.minutes(1)), arguments: [false, true])
    func linkJoins(sampleOpen: Bool) async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = LinkHub()
                defer { hub.stop() }
                let address = try await hub.start()
                // A key of the check's own: the key of an enrolled phone is never touched. It holds the key that an
                // earlier install left.
                let holder = DeviceKey(account: "device-key-link-check")
                try holder.remove()
                defer { try? holder.remove() }
                try holder.save("a-key-that-an-earlier-install-left")
                let store = Self.store(holder, named: "device-key-link-check")
                defer { try? store.deviceKey.remove() }
                if sampleOpen { store.startSample() }
                #expect((sampleOpen ? store.sample : store.hasNoHub) && store.keyState == .locked)
                store.chatRoute = [.settings, .enroll]
                let link = try #require(URL(string: "fleet://enroll?hub=\(address)&code=ABCD-2345"))
                let join = Task { await store.openLink(link) }
                // The enrolment is on its way, and the hub holds its answer: the phone is at the hub and says nothing
                // about its key. A phone that did not follow the link has its code for Add this phone, and sent nothing.
                try await Self.until { hub.log.contains { $0.hasPrefix("POST /ui/owner/enroll") } || store.linkedCode != nil }
                #expect(store.linkedCode == nil, "the phone did not follow the link: \(store.linkedCode?.problem ?? "")")
                #expect(store.hub.absoluteString == address + "/" && !store.hasNoHub && !store.sample)
                #expect(store.unavailableWords == nil && store.authProblem == nil && store.readError == nil)
                hub.answerEnrolment()
                await join.value
                // No read went before the key, so the hub had no read to refuse; the enrolment carried no key, and the
                // read after it the new one.
                #expect(hub.log == ["POST /ui/owner/enroll", "GET /ui/mobile with the key"])
                #expect(store.keyState == .ready && store.lastRead != nil && store.snapshot?.db == "gen-link")
                #expect(try store.deviceKey.pressKey() == LinkHub.key)
                #expect(store.unavailableWords == nil && store.authProblem == nil && store.readError == nil)
                #expect(store.tab == .chats && store.chatRoute.isEmpty)
            }
        }
    }

    /// **A phone with a hub keeps it, and its key, when a link names another hub** (`MobileStore.openLink`): a phone
    /// that dropped its key for every link would leave its fleet for any picture, and its key would go with it. Nothing
    /// goes to either hub, and Add this phone shows the link's code with the reason.
    @MainActor @Test("a link to another hub moves no phone that has a hub and a key, and sends nothing",
                     .timeLimit(.minutes(1)))
    func aLinkToAnotherHubMovesNoPhone() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let own = LinkHub(), other = LinkHub()
                defer { own.stop(); other.stop() }
                let ownAddress = try await own.start(), otherAddress = try await other.start()
                // Both answer an enrolment at once, so a phone that went to one would not wait for the check.
                own.answerEnrolment()
                other.answerEnrolment()
                let holder = DeviceKey(account: "device-key-link-check")
                try holder.remove()
                defer { try? holder.remove() }
                try holder.save("the-key-of-this-phones-own-hub")
                UserDefaults.standard.set(ownAddress, forKey: "hubAddress")
                let store = Self.store(holder, named: "device-key-link-check")
                defer { try? store.deviceKey.remove() }
                #expect(store.hub.absoluteString == ownAddress + "/" && store.keyState == .locked)
                await store.openLink(try #require(URL(string: "fleet://enroll?hub=\(otherAddress)&code=ABCD-2345")))
                #expect(other.log.isEmpty && own.log.isEmpty)
                #expect(store.hub.absoluteString == ownAddress + "/" && store.keyState == .locked)
                #expect(try store.deviceKey.pressKey() == "the-key-of-this-phones-own-hub")
                let linked = try #require(store.takeLinkedCode())
                #expect(linked.code == "ABCD-2345" && linked.otherHub)
                #expect(linked.problem == "This code is for another hub. Forget this phone's key in Settings first.")
                #expect(store.tab == .chats && store.chatRoute == [.settings, .enroll])
            }
        }
    }

    /// **Each code that a link brings reaches Add this phone, also while the page is open** (bug 39e-1): the page took a
    /// link's code only when it appeared, so a second picture that failed while it was open left the first one's code
    /// and words in the field, and the second one's waited unread. The route stays the same then, so the code's own
    /// number is what tells the page, also for a second scan of the same picture.
    @MainActor @Test("each code that a link brings tells Add this phone, also a second one of the same picture while the page is open")
    func eachLinkedCodeTellsThePage() throws {
        let name = "device-key-linked-code-check"
        let store = Self.store(DeviceKey(account: name), named: name)
        @MainActor func tells(_ show: () -> Void) -> Bool {
            let told = Flag()
            withObservationTracking { _ = store.linkedCodeID } onChange: { told.set() }
            show()
            return told.value
        }
        let first = tells { store.showEnrollment("ABCD-2345", problem: MobileError.codeDidNotWork) }
        #expect(first && store.takeLinkedCode()?.code == "ABCD-2345")
        let route = store.chatRoute
        let second = tells { store.showEnrollment("ABCD-2345", problem: MobileError.codeDidNotWork) }
        #expect(second && store.chatRoute == route)
        let again = try #require(store.takeLinkedCode())
        #expect(again.code == "ABCD-2345" && again.problem == MobileError.codeDidNotWork)
    }

    /// **Two code links at once: only the end of the newest one reads and opens a page** (bug 39e-2): a second scan
    /// while the first one's enrolment waited joins too, and the end of the first one let reads go while the second
    /// still joined, read the hub with no key, and put its refused code on Add this phone over the second one, which
    /// then joined.
    @MainActor @Test("two code links at once: the first one's end reads nothing and opens no page while the second joins, and the second one's end does both",
                     .timeLimit(.minutes(1)))
    func twoLinksAtOnce() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = CodeHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let name = "device-key-two-links-check"
                func clear() {
                    try? DeviceKey(account: name).remove()
                    if let hubURL = try? MobileClient.address(address) {
                        try? DeviceKey(account: name).forHub(hubURL).remove()
                    }
                    try? DeviceSigningKey(account: name + "-signing").remove()
                    try? DeviceRecoveryKey(account: name + "-recovery").remove()
                    RecoveryCodeCopy(account: name + "-copy").remove()
                }
                clear()
                defer { clear() }
                let store = Self.store(DeviceKey(account: name), named: name)
                store.tab = .needs
                let firstLink = try #require(URL(string: "fleet://enroll?hub=\(address)&code=ABCD-2345"))
                let secondLink = try #require(URL(string: "fleet://enroll?hub=\(address)&code=EFGH-6789"))
                let first = Task { await store.openLink(firstLink) }
                try await Self.until { hub.waiting == 1 }
                let second = Task { await store.openLink(secondLink) }
                // The second waits on the phone, behind the first one's enrolment.
                for _ in 0..<10 { await Task.yield() }
                #expect(hub.waiting == 1 && store.joining)
                hub.decide("ABCD2345", takes: false)
                await first.value
                // The first code was refused while the second joins: no read, and the pages stay where they were.
                #expect(store.joining && store.linkedCode == nil)
                #expect(store.tab == .needs && store.chatRoute.isEmpty)
                #expect(!hub.log.contains { $0.hasPrefix("GET /ui/mobile") })
                try await Self.until { hub.waiting == 1 }
                hub.decide("EFGH6789", takes: true)
                await second.value
                #expect(!store.joining && store.linkedCode == nil && store.keyState == .ready)
                #expect(store.tab == .chats && store.chatRoute.isEmpty)
                #expect(hub.log == ["POST /ui/owner/enroll ABCD2345", "POST /ui/owner/enroll EFGH6789",
                                    "GET /ui/mobile with the key of EFGH6789"])
            }
        }
    }

    /// **A code that the hub refuses leaves this phone's keys as they were** (the read of F9 piece 3, finding 2): the
    /// enrolment of the Mac's picture made the new signing key and recovery key in the phone's own items, and removed its
    /// recovery copy, before the hub answered. Any link with a wrong code then took away the key that signs a yes to a
    /// door call and the copy that the hub's record still named. A code that the hub takes moves the new keys in.
    @MainActor @Test("a refused code leaves the signing key, the recovery key and the recovery copy as they were, and a taken one replaces them",
                     .timeLimit(.minutes(1)))
    func aRefusedCodeKeepsThePhonesKeys() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = LinkHub()
                defer { hub.stop() }
                let address = try await hub.start()
                hub.answerEnrolment()
                hub.refuseCodes(true)
                // Items of the check's own: the keys of an enrolled phone are never touched.
                let key = DeviceKey(account: "device-key-keys-check")
                let signing = DeviceSigningKey(account: "signing-key-keys-check")
                let recovery = DeviceRecoveryKey(account: "recovery-key-keys-check")
                let copy = RecoveryCodeCopy(account: "recovery-code-keys-check")
                func clear() {
                    try? key.remove()
                    try? signing.remove()
                    try? recovery.remove()
                    copy.remove()
                }
                clear()
                defer { clear() }
                let oldSigning = try signing.make(), oldRecovery = try recovery.make()
                try copy.keep(Data("the copy of an earlier enrolment".utf8))
                UserDefaults.standard.set(address, forKey: "hubAddress")
                let store = MobileStore(deviceKey: key, signingKey: signing, recoveryKey: recovery, recoveryCopy: copy)
                let bind = DeviceBinding.newBind()
                // A wrong code, as any link can bring: the hub refuses it, and nothing of the phone's changed.
                #expect(await store.enroll(code: "ABCD-2345", bind: bind, read: false) == MobileError.codeDidNotWork)
                #expect(hub.enrolment?["signing_key"] != nil)
                #expect(try Self.signs(signing, as: oldSigning))
                #expect(Self.opens(recovery, sealedTo: oldRecovery))
                #expect(copy.held)
                // The right code: the hub takes it, and the keys that went with it are the phone's now.
                hub.refuseCodes(false)
                #expect(await store.enroll(code: "ABCD-2345", bind: bind, read: false) == nil)
                let sent = try #require(hub.enrolment)
                #expect(sent["signing_key"] != oldSigning && sent["recovery_key"] != oldRecovery)
                #expect(try Self.signs(signing, as: sent["signing_key"]))
                #expect(Self.opens(recovery, sealedTo: sent["recovery_key"]))
                #expect(!copy.held)
            }
        }
    }

    /// **Two enrolments at once: the second waits for the first, and the phone keeps the keys of the one that the hub
    /// took** (the validator's finding 1 of the enroll key fix, and the second reader's round 4, items 6 and 7, and
    /// round 5, N1): each scan of the Mac's picture starts an enrolment, and a person whose first scan waits scans
    /// again. Side by side, the first one's end removed the second one's new keys, or the first one's yes moved in the
    /// second one's, and the phone held a key that the hub did not take; a second one refused after a taken one said
    /// "This code did not work" on a phone that had just joined, also when the phone could not keep the first one's
    /// keys, whose words were then lost. Here the first is refused, and the second goes and is taken; or the first is
    /// taken, and the second does not go and says what the first said: joined, or the keys that could not be kept.
    @MainActor @Test("two enrolments at once: one goes at a time, and the phone keeps the keys and the key of the one that the hub took",
                     .timeLimit(.minutes(1)), arguments: ["the first refused", "the first taken", "the first taken and not kept"])
    func twoEnrolmentsAtOnce(outcome: String) async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = CodeHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let key = DeviceKey(account: "device-key-two-check")
                let signing = DeviceSigningKey(account: "signing-key-two-check")
                let recovery = DeviceRecoveryKey(account: "recovery-key-two-check")
                let copy = RecoveryCodeCopy(account: "recovery-code-two-check")
                func clear() {
                    try? key.remove()
                    try? signing.remove()
                    try? recovery.remove()
                    copy.remove()
                }
                clear()
                defer { clear() }
                let oldSigning = try signing.make(), oldRecovery = try recovery.make()
                try copy.keep(Data("the copy of an earlier enrolment".utf8))
                UserDefaults.standard.set(address, forKey: "hubAddress")
                let store = MobileStore(deviceKey: key, signingKey: signing, recoveryKey: recovery, recoveryCopy: copy)
                defer { try? store.deviceKey.remove() }
                let bind = DeviceBinding.newBind()
                let notKept = "This phone could not keep its key. Make a new code."
                // The same code twice when the first is taken (a second scan of one picture), and two codes else.
                let secondCode = outcome == "the first refused" ? "EFGH-6789" : "ABCD-2345"
                let first = Task { await store.enroll(code: "ABCD-2345", bind: bind, read: false) }
                try await Self.until { hub.waiting == 1 }
                let ended = Flag()
                let second = Task {
                    defer { ended.set() }
                    return await store.enroll(code: secondCode, bind: bind, read: false)
                }
                // The second waits on the phone, not at the hub: only the first waits there.
                for _ in 0..<10 { await Task.yield() }
                #expect(hub.waiting == 1)
                switch outcome {
                case "the first refused":
                    hub.decide("ABCD2345", takes: false)
                    #expect(await first.value == MobileError.codeDidNotWork)
                    try await Self.until { hub.waiting == 1 }
                    hub.decide("EFGH6789", takes: true)
                    #expect(await second.value == nil)
                default:
                    let kept = outcome == "the first taken"
                    hub.decide("ABCD2345", takes: true,
                               key: kept ? CodeHub.key(for: "ABCD2345") : String(repeating: "k", count: 600))
                    #expect(await first.value == (kept ? nil : notKept))
                    // The second ends with what the first said, and nothing of it reaches the hub.
                    try await Self.until { ended.value || hub.waiting > 0 }
                    #expect(hub.waiting == 0, "the second enrolment went after a taken one")
                    hub.decide("ABCD2345", takes: false)
                    #expect(await second.value == (kept ? nil : notKept))
                    #expect(kept || store.enrollDetail != nil)
                }
                if outcome == "the first taken and not kept" {
                    #expect(try Self.signs(signing, as: oldSigning) && Self.opens(recovery, sealedTo: oldRecovery))
                    #expect(copy.held && !store.deviceKey.has)
                } else {
                    let taken = outcome == "the first taken" ? "ABCD2345" : "EFGH6789"
                    let sent = try #require(hub.enrolment(taken))
                    #expect(sent["signing_key"] != oldSigning)
                    #expect(try Self.signs(signing, as: sent["signing_key"]))
                    #expect(Self.opens(recovery, sealedTo: sent["recovery_key"]))
                    #expect(!copy.held)
                    #expect(try store.deviceKey.pressKey() == CodeHub.key(for: taken) && store.keyState == .ready)
                }
            }
        }
    }

    /// **A taken code whose keys cannot move in says so, and the phone keeps all that it had** (the validator's finding
    /// 2 of the enroll key fix, Hub core's read of it, its round 2 and the second reader's round 4, item 4): a key that
    /// could not move in went with no word, and the phone signed its yes to a door call with a key that the hub no
    /// longer named; a key that moved in could stand beside one that did not; a key whose copy for a press failed
    /// stayed, also when its removal failed after it had taken the key (round 5, N2); the undo of a failed move wrote
    /// again the items that the move had not touched; and it deleted the new key of an item whose old key could not be
    /// read, which it must leave (round 7). Here the keychain
    /// refuses one write after its delete, as a keychain that fails does: the signing key's (and it would refuse the
    /// recovery key's next write too, which the move never makes), the recovery key's after the signing key moved in,
    /// or the copy for a press of the hub's key, and then the removal of that copy; or the hub gives a key that the
    /// phone cannot keep, also after an old recovery key that could not be read. What stays, each
    /// time: the phone's signing key, its recovery key and its recovery copy, as they were, and no key that the hub
    /// takes: the phone's earlier key, or none where the save had taken it away before it failed.
    @MainActor @Test("a taken code whose keys cannot move in says so, and the phone keeps its keys and its copy as they were, and no key that the hub takes",
                     .timeLimit(.minutes(1)),
                     arguments: ["the signing key", "the recovery key", "the hub's key", "the copy for a press",
                                 "the copy for a press and its removal",
                                 "the hub's key, after an old recovery key that cannot be read"])
    func aMoveInThatFailsSaysSo(failing: String) async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = CodeHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let key = DeviceKey(account: "device-key-move-check")
                let signing = DeviceSigningKey(account: "signing-key-move-check")
                let recovery = DeviceRecoveryKey(account: "recovery-key-move-check")
                let copy = RecoveryCodeCopy(account: "recovery-code-move-check")
                func clear() {
                    try? key.remove()
                    try? signing.remove()
                    try? recovery.remove()
                    copy.remove()
                }
                clear()
                defer { clear() }
                try key.save("the key of an earlier enrolment")
                let oldSigning = try signing.make(), oldRecovery = try recovery.make()
                try copy.keep(Data("the copy of an earlier enrolment".utf8))
                UserDefaults.standard.set(address, forKey: "hubAddress")
                // The same items, as a keychain that refuses one write gives them to the store.
                func fault(_ item: String...) -> KeyFault? { item.contains(failing) ? KeyFault(adds: 1) : nil }
                let store = MobileStore(
                    deviceKey: DeviceKey(account: "device-key-move-check").failing(
                        failing == "the copy for a press and its removal" ? KeyFault(adds: 1, pressDeletesAfterAdd: 1)
                            : fault("the copy for a press")),
                    signingKey: DeviceSigningKey(account: "signing-key-move-check").failing(fault("the signing key")),
                    recoveryKey: DeviceRecoveryKey(account: "recovery-key-move-check")
                        .failing(failing.hasSuffix("cannot be read") ? KeyFault(reads: 1)
                                    : fault("the recovery key", "the signing key")),
                    recoveryCopy: copy)
                defer { try? DeviceKey(account: "device-key-move-check", hub: store.hub).remove() }
                let join = Task { await store.enroll(code: "ABCD-2345", bind: DeviceBinding.newBind(), read: false) }
                try await Self.until { hub.waiting == 1 }
                hub.decide("ABCD2345", takes: true,
                           key: failing.hasPrefix("the hub's key") ? String(repeating: "k", count: 600)
                                : CodeHub.key(for: "ABCD2345"))
                #expect(await join.value == "This phone could not keep its key. Make a new code.")
                #expect(store.enrollDetail != nil)
                #expect(hub.enrolment("ABCD2345")?["signing_key"] != nil && hub.enrolment("ABCD2345")?["recovery_key"] != nil)
                #expect(try Self.signs(signing, as: oldSigning))
                if failing.hasSuffix("cannot be read") {
                    // The old recovery key could not be read, so it has no undo: the new one stays, and is not deleted.
                    #expect(Self.opens(recovery, sealedTo: hub.enrolment("ABCD2345")?["recovery_key"]))
                } else {
                    #expect(Self.opens(recovery, sealedTo: oldRecovery))
                }
                #expect(copy.held)
                if failing.hasPrefix("the copy for a press") {
                    // The save took the earlier key away before it wrote the hub's, and the hub's went again.
                    #expect(!store.deviceKey.has && store.keyState != .ready)
                } else {
                    #expect(try store.deviceKey.pressKey() == "the key of an earlier enrolment" && store.keyState == .locked)
                }
            }
        }
    }

    /// **After a taken code the phone keeps what the hub keeps** (the second reader's round 4, items 1 and 2): the hub
    /// drops the signing key and the recovery key of an enrolment that carries none, and the record of each recovery
    /// copy, but the phone kept its old ones, so its yes to a door call was signed with a key that the hub refused, and
    /// it held a copy that the hub's record no longer named. Here a link whose recovery key could not be made, a typed
    /// code, which carries no key at all, and a link on a phone whose old recovery key cannot be read (round 6: that
    /// read stopped every enrolment).
    @MainActor @Test("after a taken code the phone keeps no signing key, recovery key or copy that the hub does not keep",
                     .timeLimit(.minutes(1)),
                     arguments: ["a link whose recovery key was not made", "a typed code",
                                 "a link on a phone whose old recovery key cannot be read"])
    func aTakenCodeLeavesWhatTheHubKeeps(enrolment: String) async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = CodeHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let key = DeviceKey(account: "device-key-kept-check")
                let signing = DeviceSigningKey(account: "signing-key-kept-check")
                let recovery = DeviceRecoveryKey(account: "recovery-key-kept-check")
                let copy = RecoveryCodeCopy(account: "recovery-code-kept-check")
                func clear() {
                    try? key.remove()
                    try? signing.remove()
                    try? recovery.remove()
                    copy.remove()
                }
                clear()
                defer { clear() }
                let oldSigning = try signing.make()
                _ = try recovery.make()
                try copy.keep(Data("the copy of an earlier enrolment".utf8))
                UserDefaults.standard.set(address, forKey: "hubAddress")
                let link = enrolment != "a typed code", unreadable = enrolment.hasSuffix("cannot be read")
                let store = MobileStore(
                    deviceKey: key, signingKey: signing,
                    recoveryKey: DeviceRecoveryKey(account: "recovery-key-kept-check")
                        .failing(unreadable ? KeyFault(reads: 1) : link ? KeyFault(refusesNew: true) : nil),
                    recoveryCopy: copy)
                defer { try? store.deviceKey.remove() }
                let join = Task { await store.enroll(code: "ABCD-2345", bind: link ? DeviceBinding.newBind() : nil, read: false) }
                try await Self.until { hub.waiting == 1 }
                hub.decide("ABCD2345", takes: true)
                #expect(await join.value == nil)
                let sent = try #require(hub.enrolment("ABCD2345"))
                #expect((sent["recovery_key"] != nil) == unreadable && (sent["signing_key"] != nil) == link)
                if link {
                    #expect(try Self.signs(signing, as: sent["signing_key"]) && sent["signing_key"] != oldSigning)
                } else {
                    #expect(try signing.sign("a statement") == nil)
                }
                if unreadable {
                    #expect(Self.opens(recovery, sealedTo: sent["recovery_key"]))
                } else {
                    #expect(!recovery.exists)
                }
                #expect(!copy.held)
                #expect(try store.deviceKey.pressKey() == CodeHub.key(for: "ABCD2345") && store.keyState == .ready)
            }
        }
    }

    /// **A late answer of Face ID does not take the place of the key that an enrolment kept meanwhile** (the second
    /// reader's round 4, item 3, and round 5, N3): a phone in a fleet comes to the front, and its read of the old key
    /// waits for Face ID; the Mac's picture enrols it, and the hub takes the code; the app may leave the front, which
    /// takes the key out of memory; then Face ID passes. The late read set the old key back and wrote it into the copy
    /// for a press, so the phone read the hub with a key that the hub no longer takes.
    ///
    /// After a code whose keys the phone could not keep (round 6), the late read's key goes on: the hub refuses it and
    /// says to add the phone again with a new code, which is the real step; "This phone's key is locked" was not. Its
    /// save deleted the key and then failed, and the read's key is not written as the copy for a press (round 7): a
    /// copy of a key that the hub refuses was all that the keychain then held.
    @MainActor @Test("a late answer of Face ID leaves the key that an enrolment kept meanwhile", .timeLimit(.minutes(1)),
                     arguments: ["kept", "kept, and the app left the front", "not kept"])
    func aLateFaceIDAnswerKeepsTheNewKey(enrolment: String) async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = CodeHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let presence = PresenceStandIn()
                let key = DeviceKey(account: "device-key-late-check")
                try? key.remove()
                defer { try? key.remove() }
                try key.save("the key of an earlier enrolment")
                UserDefaults.standard.set(address, forKey: "hubAddress")
                let kept = enrolment != "not kept"
                let store = Self.store(DeviceKey(account: "device-key-late-check").answering(presence)
                                           .failing(kept ? nil : KeyFault(adds: 1)),
                                       named: "device-key-late-check")
                defer { try? DeviceKey(account: "device-key-late-check", hub: store.hub).remove() }
                #expect(store.keyState == .locked)
                let unlocking = Task { await store.unlock() }
                try await Self.until { presence.asked }
                let join = Task { await store.enroll(code: "ABCD-2345", read: false) }
                try await Self.until { hub.waiting == 1 }
                hub.decide("ABCD2345", takes: true)
                #expect(await join.value == (kept ? nil : "This phone could not keep its key. Make a new code."))
                if enrolment == "kept, and the app left the front" { store.lockKey() }
                // Face ID passes now, with the key that it read before the enrolment.
                presence.answer("the key of an earlier enrolment")
                await unlocking.value
                #expect(try store.deviceKey.pressKey() == (kept ? CodeHub.key(for: "ABCD2345") : nil))
                #expect(store.deviceKey.has == kept)
                switch enrolment {
                case "kept":
                    #expect(store.keyState == .ready)
                    await store.refresh()
                    #expect(hub.log.last == "GET /ui/mobile with the key of ABCD2345")
                case "not kept":
                    #expect(store.keyState == .ready)
                    await store.refresh()
                    #expect(hub.log.last == "GET /ui/mobile with another key" && store.authProblem == "device_key_mismatch")
                default:
                    #expect(store.keyState == .locked)
                }
            }
        }
    }

    /// **A key whose copy for a press failed and that cannot be taken away stays, and so do the keys that go with it**
    /// (`DeviceKey.KeyStays`; the second reader's round 4, item 5, which had no test): the enrolment undid the signing
    /// key and the recovery key while the hub's key stayed, so the next return linked the phone with its old signing
    /// key. Here the copy for a press is refused twice, and then the removal of the key: the phone is joined, with the
    /// keys that it sent, and **the copy for a press is owed and written after it** (`pressCopyOwed`,
    /// `writeOwedPressCopy`, #181): a press on a notification found no copy until the next return to the app.
    @MainActor @Test("a key that cannot be taken away after its copy for a press failed stays, and so do the keys that went with it",
                     .timeLimit(.minutes(1)))
    func aKeyThatStaysKeepsItsKeys() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = CodeHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let key = DeviceKey(account: "device-key-stays-check")
                let signing = DeviceSigningKey(account: "signing-key-stays-check")
                let recovery = DeviceRecoveryKey(account: "recovery-key-stays-check")
                let copy = RecoveryCodeCopy(account: "recovery-code-stays-check")
                func clear() {
                    try? key.remove()
                    try? signing.remove()
                    try? recovery.remove()
                    copy.remove()
                }
                clear()
                defer { clear() }
                _ = try signing.make()
                _ = try recovery.make()
                try copy.keep(Data("the copy of an earlier enrolment".utf8))
                UserDefaults.standard.set(address, forKey: "hubAddress")
                let store = MobileStore(deviceKey: key.failing(KeyFault(adds: 2, removalsAfterAdd: 1)),
                                        signingKey: signing, recoveryKey: recovery, recoveryCopy: copy)
                defer { try? DeviceKey(account: "device-key-stays-check", hub: store.hub).remove() }
                let join = Task { await store.enroll(code: "ABCD-2345", bind: DeviceBinding.newBind(), read: false) }
                try await Self.until { hub.waiting == 1 }
                hub.decide("ABCD2345", takes: true)
                #expect(await join.value == nil)
                let sent = try #require(hub.enrolment("ABCD2345"))
                #expect(try Self.signs(signing, as: sent["signing_key"]))
                #expect(Self.opens(recovery, sealedTo: sent["recovery_key"]))
                let pressCopy = try store.deviceKey.pressKey()
                #expect(!copy.held && store.deviceKey.has && pressCopy == nil && store.keyState == .ready)
                #expect(store.pressCopyOwed, "a key with no copy for a press owes none")
                store.writeOwedPressCopy()
                #expect(try store.deviceKey.pressKey() != nil && !store.pressCopyOwed,
                        "the owed copy for a press was not written with the key in hand")
            }
        }
    }

    /// **An enrolment keeps to the hub of its call** (the validator's round 4 of the enroll key fix): one that waited
    /// read the phone's hub at its turn, so after a move to another hub its code went there; and an answer that came
    /// after the move would have moved its keys in under the other hub. Here the phone moves while the hub answers, or
    /// while a second enrolment waits behind the first: nothing moves in, and the waiting code goes to no hub.
    @MainActor @Test("an enrolment keeps to the hub of its call: a move to another hub meanwhile sends no code there and keeps no key",
                     .timeLimit(.minutes(1)), arguments: [false, true])
    func anEnrolmentKeepsToItsHub(secondWaits: Bool) async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = CodeHub(), other = CodeHub()
                defer {
                    hub.stop()
                    other.stop()
                }
                let address = try await hub.start(), otherAddress = try await other.start()
                let key = DeviceKey(account: "device-key-move-hub-check")
                let signing = DeviceSigningKey(account: "signing-key-move-hub-check")
                let recovery = DeviceRecoveryKey(account: "recovery-key-move-hub-check")
                let copy = RecoveryCodeCopy(account: "recovery-code-move-hub-check")
                func clear() {
                    try? key.remove()
                    try? signing.remove()
                    try? recovery.remove()
                    copy.remove()
                }
                clear()
                defer { clear() }
                let oldSigning = try signing.make()
                try copy.keep(Data("the copy of an earlier enrolment".utf8))
                UserDefaults.standard.set(address, forKey: "hubAddress")
                let store = MobileStore(deviceKey: key, signingKey: signing, recoveryKey: recovery, recoveryCopy: copy)
                defer {
                    if let firstURL = try? MobileClient.address(address) { try? key.forHub(firstURL).remove() }
                    if let otherURL = try? MobileClient.address(otherAddress) { try? key.forHub(otherURL).remove() }
                }
                let bind = DeviceBinding.newBind()
                let first = Task { await store.enroll(code: "ABCD-2345", bind: bind, read: false) }
                try await Self.until { hub.waiting == 1 }
                let second = secondWaits ? Task { await store.enroll(code: "EFGH-6789", bind: bind, read: false) } : nil
                for _ in 0..<10 { await Task.yield() }
                // The phone moves to another hub, and only then does the first hub answer.
                store.addressText = otherAddress
                await store.connect()
                #expect(store.hub.absoluteString == otherAddress + "/")
                hub.decide("ABCD2345", takes: !secondWaits)
                if let second {
                    #expect(await first.value == MobileError.codeDidNotWork)
                    #expect(await second.value == "The hub did not take the code.")
                } else {
                    #expect(await first.value == "This phone could not keep its key. Make a new code.")
                }
                #expect(hub.enrolment("EFGH6789") == nil && other.enrolment("EFGH6789") == nil)
                let signsAsBefore = try Self.signs(signing, as: oldSigning)
                let firstURL = try MobileClient.address(address)
                #expect(signsAsBefore && !recovery.exists && copy.held && !store.deviceKey.has && !key.forHub(firstURL).has)
            }
        }
    }

    /// **Forget the key takes the phone's key and its signing key, and keeps its recovery key and copy** (the second
    /// reader's rounds 5 and 6): the copy is the phone's only copy of the vault's recovery code, which the hub's record
    /// still names. Taken away by a press that asks nothing, or by A1's drop before a link that then failed, it was
    /// lost; the next code that the hub takes replaces or removes it.
    @MainActor @Test("Forget the key takes the key and the signing key, and keeps the recovery key and the recovery copy")
    func forgetTheKeyKeepsTheRecoveryCopy() throws {
        let key = DeviceKey(account: "device-key-forget-check")
        let signing = DeviceSigningKey(account: "signing-key-forget-check")
        let recovery = DeviceRecoveryKey(account: "recovery-key-forget-check")
        let copy = RecoveryCodeCopy(account: "recovery-code-forget-check")
        defer {
            try? key.remove()
            try? signing.remove()
            try? recovery.remove()
            copy.remove()
        }
        try key.save("the key of an earlier enrolment")
        _ = try signing.make()
        let oldRecovery = try recovery.make()
        try copy.keep(Data("the copy of an earlier enrolment".utf8))
        let store = MobileStore(deviceKey: key, signingKey: signing, recoveryKey: recovery, recoveryCopy: copy)
        #expect(store.forgetKey() == nil)
        let signed = try signing.sign("a statement")
        #expect(!key.has && signed == nil && store.keyState == .none)
        #expect(Self.opens(recovery, sealedTo: oldRecovery) && copy.held)
    }

    /// **A link that fails on a phone in no fleet keeps its recovery copy** (the second reader's round 6): A1 drops a
    /// kept key before the hub answers, and with it went the recovery key and the copy, so a reinstalled phone that
    /// scanned an expired picture, a wrong one or a stranger's had lost the vault's recovery code, while the hub's
    /// record still named it.
    @MainActor @Test("a link that fails on a phone in no fleet drops the kept key and keeps the recovery key and the copy",
                     .timeLimit(.minutes(1)))
    func aFailedLinkKeepsTheRecoveryCopy() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = LinkHub()
                defer { hub.stop() }
                let address = try await hub.start()
                hub.answerEnrolment()
                hub.refuseCodes(true)
                let name = "device-key-reinstall-check"
                let key = DeviceKey(account: name)
                let signing = DeviceSigningKey(account: name + "-signing")
                let recovery = DeviceRecoveryKey(account: name + "-recovery")
                let copy = RecoveryCodeCopy(account: name + "-copy")
                func clear() {
                    try? key.remove()
                    try? signing.remove()
                    try? recovery.remove()
                    copy.remove()
                }
                clear()
                defer { clear() }
                // What a reinstall finds: the keychain of the earlier install, and no hub.
                try key.save("a-key-that-an-earlier-install-left")
                _ = try signing.make()
                let oldRecovery = try recovery.make()
                try copy.keep(Data("the copy of an earlier enrolment".utf8))
                let store = Self.store(key, named: name)
                #expect(store.hasNoHub && store.keyState == .locked)
                let link = "fleet://enroll?hub=\(address)&code=ABCD-2345&bind=\(DeviceBinding.newBind())"
                await store.openLink(try #require(URL(string: link)))
                #expect(store.takeLinkedCode()?.problem == MobileError.codeDidNotWork)
                let signed = try signing.sign("a statement")
                #expect(!key.has && signed == nil)
                #expect(Self.opens(recovery, sealedTo: oldRecovery) && copy.held)
            }
        }
    }

    /// **A recovery copy whose word did not reach the hub is told again at the next launch** (bug 32): the phone kept
    /// the code before it told the hub, and a phone that kept one looked no more, so one lost answer left the sealed box
    /// on the hub for good, across every launch. A hub that holds no box any more hears nothing more.
    @MainActor @Test("a recovery copy that the hub did not hear of is told again at the next launch, and a hub with no box hears nothing more",
                     .timeLimit(.minutes(1)))
    func theRecoveryCopyIsToldAgain() async throws {
        let name = "device-key-recovery-told-check"
        try await Self.atDeviceHub(name) { hub, launch in
            let copy = RecoveryCodeCopy(account: name + "-copy")
            let recoveryKey = try DeviceRecoveryKey(account: name + "-recovery").make()
            hub.sealed = try RecoverySeal.seal(Data("ABCD-EFGH-JKLM-NPQR-STUV-WX".utf8), to: recoveryKey, device: "iphone")
            let held = "POST /ui/owner/devices/iphone/recovery/held"
            hub.refuse(held, with: [503])
            // A launch with this phone's key in hand, as after Face ID, and its first read.
            @MainActor func read() async -> MobileStore {
                let store = launch()
                store.key = DeviceHub.key
                store.keyState = .ready
                await store.refresh()
                return store
            }
            // The phone keeps the code, and its word meets a hub that is starting.
            let first = await read()
            #expect(copy.held && hub.sealed != nil && !first.recoveryTaken)
            #expect(hub.routes(endingWith: "/recovery/held") == [held])
            // The next launch opens the box that is still there and tells it again, and the hub deletes the box.
            let next = await read()
            #expect(hub.routes(endingWith: "/recovery/held") == [held, held])
            #expect(hub.sealed == nil && next.recoveryTaken && copy.held)
            // A launch after that looks once, finds no box, and tells nothing.
            let looks = hub.routes(endingWith: "/recovery").count
            let after = await read()
            #expect(after.recoveryTaken && hub.routes(endingWith: "/recovery/held") == [held, held])
            #expect(hub.routes(endingWith: "/recovery").count == looks + 1)
        }
    }

    /// **A phone that is added again gives the hub its push token again** (bug 33): the hub's new record of the phone
    /// holds no token and may name the phone anew, and the phone kept the name and the token of before, so it gave the
    /// token to a name that the hub refused, or gave none, and no ping came.
    @MainActor @Test("a phone that is added again gives its push token again, under the name that the hub gives it now",
                     .timeLimit(.minutes(1)), arguments: ["iphone", "iphone-2"])
    func aNewEnrolmentGivesThePushTokenAgain(before: String) async throws {
        try await Self.atDeviceHub("device-key-push-again-check") { hub, launch in
            let store = launch()
            hub.rename(before)
            #expect(await store.enroll(code: "ABCD-2345") == nil)
            #expect(hub.routes(endingWith: "/push") == ["POST /ui/owner/devices/\(before)/push"])
            hub.rename("iphone")
            #expect(await store.enroll(code: "EFGH-6789") == nil)
            #expect(hub.routes(endingWith: "/push")
                    == ["POST /ui/owner/devices/\(before)/push", "POST /ui/owner/devices/iphone/push"])
            #expect(store.device?.device == "iphone")
        }
    }

    /// **A hub that starts takes the push token at the next read** (bug 33): a 503 counted as the hub's no, so one
    /// answer of a hub that restarted stopped the token for the whole launch, and no ping came.
    @MainActor @Test("a hub that answers the push token with 503 gets it again at the next read, and then not again",
                     .timeLimit(.minutes(1)))
    func aStartingHubGetsThePushTokenLater() async throws {
        try await Self.atDeviceHub("device-key-push-busy-check") { hub, launch in
            let store = launch()
            let push = "POST /ui/owner/devices/iphone/push"
            hub.refuse(push, with: [503])
            #expect(await store.enroll(code: "ABCD-2345") == nil)
            #expect(hub.routes(endingWith: "/push") == [push])
            await store.refresh()
            #expect(hub.routes(endingWith: "/push") == [push, push])
            await store.refresh()
            #expect(hub.routes(endingWith: "/push") == [push, push])
        }
    }

    /// **A store whose key items are all the check's own** (`name`, and its own names for the signing key, the recovery
    /// key and the copy): an enrolment writes and removes each of them, and the keys of an enrolled phone are never
    /// touched.
    @MainActor static func store(_ holder: DeviceKey, named name: String) -> MobileStore {
        MobileStore(deviceKey: holder, signingKey: DeviceSigningKey(account: name + "-signing"),
                    recoveryKey: DeviceRecoveryKey(account: name + "-recovery"),
                    recoveryCopy: RecoveryCodeCopy(account: name + "-copy"))
    }

    /// The holder signs with the key whose public half (standard base64 of `04 || X || Y`) is `publicKey`.
    private static func signs(_ holder: DeviceSigningKey, as publicKey: String?) throws -> Bool {
        let statement = "a statement of the check"
        guard let publicKey, let point = Data(base64Encoded: publicKey), let signature = try holder.sign(statement),
              let der = Data(base64Encoded: signature) else { return false }
        return try P256.Signing.PublicKey(x963Representation: point)
            .isValidSignature(P256.Signing.ECDSASignature(derRepresentation: der), for: Data(statement.utf8))
    }

    /// The holder opens a box that is sealed to the key whose public half is `publicKey`, as the Mac seals the code.
    private static func opens(_ holder: DeviceRecoveryKey, sealedTo publicKey: String?) -> Bool {
        let code = Data("a recovery code".utf8)
        guard let publicKey, let box = try? RecoverySeal.seal(code, to: publicKey, device: "phone-check") else {
            return false
        }
        return (try? holder.open(box, device: "phone-check")) == code
    }

    /// Where the store keeps its files on this phone.
    private static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FleetMobile")

    /// **Every request that a check left in the Outbox leaves with it, from every lane** (R23): a cleanup that took only
    /// the first one (`store.pending`) left the others, and each later check's store found them (R23's ship run of
    /// round 8: one failed check failed 47 later ones at their first look).
    @MainActor private static func clearOutbox() {
        let outbox = Outbox(file: support.appendingPathComponent("pending.json"))
        try? outbox.clear(matching: Set(((try? outbox.loadAll()) ?? []).map(\.requestID)))
    }

    /// Everything that the store keeps between launches, apart from the outbox: a check compares it before and after.
    @MainActor private static func keptState() -> NSDictionary {
        var kept: [String: Any] = [:]
        for key in ["agentDrafts", "answerDrafts", "mobileRepliesSeen", "stagedFiles"] {
            kept[key] = UserDefaults.standard.object(forKey: key) ?? "none"
        }
        for name in ["snapshot.json", "chats.json"] {
            kept[name] = (try? Data(contentsOf: support.appendingPathComponent(name))) ?? "none"
        }
        return kept as NSDictionary
    }

    /// Runs `body` on a phone with no hub address saved, and puts back the one that the simulator had.
    @MainActor private static func withoutHub(_ body: () async throws -> Void) async throws {
        let saved = UserDefaults.standard.string(forKey: "hubAddress")
        let savedList = UserDefaults.standard.stringArray(forKey: MobileStore.savedHubsKey)
        let savedNames = UserDefaults.standard.dictionary(forKey: MobileStore.savedHubNamesKey)
        let legacyHub = UserDefaults.standard.string(forKey: MobileStore.legacyKeyHubKey)
        UserDefaults.standard.removeObject(forKey: "hubAddress")
        UserDefaults.standard.removeObject(forKey: MobileStore.savedHubsKey)
        UserDefaults.standard.removeObject(forKey: MobileStore.savedHubNamesKey)
        UserDefaults.standard.removeObject(forKey: MobileStore.legacyKeyHubKey)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: "hubAddress") }
            else { UserDefaults.standard.removeObject(forKey: "hubAddress") }
            if let savedList { UserDefaults.standard.set(savedList, forKey: MobileStore.savedHubsKey) }
            else { UserDefaults.standard.removeObject(forKey: MobileStore.savedHubsKey) }
            if let savedNames { UserDefaults.standard.set(savedNames, forKey: MobileStore.savedHubNamesKey) }
            else { UserDefaults.standard.removeObject(forKey: MobileStore.savedHubNamesKey) }
            if let legacyHub { UserDefaults.standard.set(legacyHub, forKey: MobileStore.legacyKeyHubKey) }
            else { UserDefaults.standard.removeObject(forKey: MobileStore.legacyKeyHubKey) }
        }
        try await body()
    }

    /// Runs `body` and puts back what a read of a hub writes to this phone: the fleet and the chats that it keeps, the
    /// replies that it saw, and the drafts, the staged files and the generations that a read records for them (a read
    /// of another generation empties them).
    @MainActor private static func keepingReadings(_ body: () async throws -> Void) async throws {
        let files = ["snapshot.json", "chats.json"].map { support.appendingPathComponent($0) }
        let kept = files.map { try? Data(contentsOf: $0) }
        let values = ["mobileRepliesSeen", "composersPlace", "answerDraftsPlace", "agentDrafts", "stagedFiles"]
            .map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer {
            for (file, data) in zip(files, kept) {
                if let data { try? data.write(to: file, options: .atomic) }
                else { try? FileManager.default.removeItem(at: file) }
            }
            for (name, value) in values {
                if let value { UserDefaults.standard.set(value, forKey: name) }
                else { UserDefaults.standard.removeObject(forKey: name) }
            }
        }
        try await body()
    }

    /// **A phone at a hub of its own routes** (`DeviceHub`), with the token that Apple gave it and with key items that
    /// are all the check's own (`name`): `body` gets the hub, and a new store at each call, as at each launch of the
    /// app. iOS's question about notifications counts as asked, so no check puts it on the screen.
    @MainActor private static func atDeviceHub(
        _ name: String, _ body: (DeviceHub, @MainActor () -> MobileStore) async throws -> Void) async throws {
        try await withoutHub {
            try await keepingReadings {
                let hub = DeviceHub()
                defer { hub.stop() }
                let address = try await hub.start()
                func clear() {
                    try? DeviceKey(account: name).remove()
                    if let hubURL = try? MobileClient.address(address) {
                        try? DeviceKey(account: name).forHub(hubURL).remove()
                    }
                    try? DeviceSigningKey(account: name + "-signing").remove()
                    try? DeviceRecoveryKey(account: name + "-recovery").remove()
                    RecoveryCodeCopy(account: name + "-copy").remove()
                }
                clear()
                defer { clear() }
                UserDefaults.standard.set(address, forKey: "hubAddress")
                try await body(hub) {
                    let store = Self.store(DeviceKey(account: name), named: name)
                    store.pushAsked = true
                    store.pushToken = DeviceHub.token
                    return store
                }
            }
        }
    }

    /// Waits until `done` holds: it looks again every 20 ms, and the event ends the wait, not a time. The bound, 20 s
    /// inside the test's own limit, only makes a regression fail at the expectation that follows, in place of a hang.
    @MainActor private static func until(_ done: () -> Bool) async throws {
        for _ in 0..<1_000 where !done() { try await Task.sleep(for: .milliseconds(20)) }
    }
}

/// **A hub on this Mac's loopback**, for a check of the phone's own client: it listens on the loopback alone, takes each
/// request once its head and its whole body are here, and answers it as its kind says (`answer`). Each answer closes its
/// connection, and the hub keeps the requests that its kind notes, in order.
private class LoopbackHub: @unchecked Sendable {
    /// Each request that the hub notes, as it comes.
    let requests: AsyncStream<String>
    private let arrived: AsyncStream<String>.Continuation
    private let queue: DispatchQueue
    let lock = NSLock()
    private var listener: NWListener?
    private var seen: [String] = []

    init(label: String) {
        queue = DispatchQueue(label: label)
        let made = AsyncStream.makeStream(of: String.self)
        requests = made.stream
        arrived = made.continuation
    }

    /// Every request so far, in order.
    var log: [String] { lock.withLock { seen } }

    /// Starts listening on the loopback alone, and gives the hub's address.
    func start() async throws -> String {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.take(connection) }
        listener.start(queue: queue)
        lock.withLock { self.listener = listener }
        var tries = 0
        while (listener.port?.rawValue ?? 0) == 0, tries < 150 {
            tries += 1
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let port = listener.port?.rawValue, port != 0 else { throw URLError(.cannotConnectToHost) }
        return "http://127.0.0.1:\(port)"
    }

    func stop() {
        let listener = lock.withLock { () -> NWListener? in
            defer { self.listener = nil }
            return self.listener
        }
        listener?.cancel()
        arrived.finish()
    }

    /// One whole request, which the hub's kind answers. A hub of no kind cuts it.
    func answer(_ request: Request, on connection: NWConnection) { connection.cancel() }

    private func take(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, bytes: Data())
    }

    private func read(_ connection: NWConnection, bytes: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] piece, _, done, error in
            guard let self, error == nil else { return connection.cancel() }
            let all = bytes + (piece ?? Data())
            if let request = Request(all) { return self.answer(request, on: connection) }
            if done || all.count > 1_000_000 { return connection.cancel() }
            self.read(connection, bytes: all)
        }
    }

    func note(_ request: String) {
        lock.withLock { seen.append(request) }
        arrived.yield(request)
    }

    func send(_ reply: Data, on connection: NWConnection) {
        connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
    }

    static func reply(_ status: Int, _ body: String) -> Data {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Refused")\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + bytes
    }

    /// One request, once its head and its whole body are here.
    struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        init?(_ bytes: Data) {
            guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let lines = String(decoding: bytes[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines.first?.split(separator: " ") ?? []
            guard first.count >= 2 else { return nil }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...]
                    .trimmingCharacters(in: .whitespaces)
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            guard bytes.count - end.upperBound >= length else { return nil }
            method = String(first[0])
            path = String(first[1].split(separator: "?").first ?? "")
            self.headers = headers
            body = Data(bytes[end.upperBound...].prefix(length))
        }
    }
}

/// **A hub that holds each enrolment until the check decides it** (two enrolments at once, a move-in that fails): it
/// keeps the fields of each by its code, and takes it with a key or refuses it as a wrong code, when the check says.
private final class CodeHub: LoopbackHub, @unchecked Sendable {
    /// The key that the hub gives for `code`: each code its own, so a check sees which enrolment the phone kept.
    static func key(for code: String) -> String { "a-key-for-" + code.lowercased() }
    private var held: [String: NWConnection] = [:]
    private var fields: [String: [String: String]] = [:]
    private var given: [String: String] = [:]

    init() { super.init(label: "founderizer.check.code-hub") }

    /// How many enrolments wait for the check.
    var waiting: Int { lock.withLock { held.count } }

    /// The fields of the enrolment of `code` (as the phone sends it: no dash), as the phone sent them.
    func enrolment(_ code: String) -> [String: String]? { lock.withLock { fields[code] } }

    /// The enrolment of `code` gets its answer: `key`, or the refusal of a wrong code.
    func decide(_ code: String, takes: Bool, key: String? = nil) {
        let key = key ?? Self.key(for: code)
        guard let connection = lock.withLock({ () -> NWConnection? in
            if takes { given[key] = code }
            return held.removeValue(forKey: code)
        }) else { return }
        send(takes ? Self.reply(200, #"{"device": "phone-check", "label": "iPhone", "key": "\#(key)"}"#)
                   : Self.reply(403, #"{"error": "that code is not valid", "code": "code_not_valid"}"#), on: connection)
    }

    override func stop() {
        let left = lock.withLock { () -> [NWConnection] in
            defer { held = [:] }
            return Array(held.values)
        }
        left.forEach { $0.cancel() }
        super.stop()
    }

    override func answer(_ request: Request, on connection: NWConnection) {
        let route = "\(request.method) \(request.path)"
        if route == "GET /ui/mobile" {
            let bearer = request.headers["authorization"].map { String($0.dropFirst("Bearer ".count)) }
            let code = lock.withLock { bearer.flatMap { given[$0] } }
            note(route + (code.map { " with the key of " + $0 } ?? (bearer == nil ? " with no key" : " with another key")))
            return send(code == nil ? Self.reply(403, #"{"error": "device key mismatch", "auth": "device_key_mismatch"}"#)
                                    : Self.reply(200, Self.fleet), on: connection)
        }
        guard route == "POST /ui/owner/enroll",
              let sent = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: String],
              let code = sent["code"] else {
            note(route)
            return send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
        lock.withLock {
            fields[code] = sent
            held[code] = connection
        }
        note(route + " " + code)
    }

    /// The hub's compact read of a fleet with nothing in it.
    private static let fleet = #"{"schema_version": 1, "db": "gen-code", "time": 1800000000, "ui_features": ["mobile"], "#
        + #""agents": [], "needs": [], "tasks": [], "recent": [], "holds": [], "outcomes": []}"#
}

/// A mark that a task sets when it ends, which a check reads from the main actor.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var value: Bool { lock.withLock { done } }
    func set() { lock.withLock { done = true } }
}

/// The contents that a check's kept writes made, in order (`keptWritesWaitGatherAndRemove`).
private final class Made: Sendable {
    let names = Mutex<[String]>([])
}

/// **The network of a phone with no hub, as a check sees it** (`SampleFleetTests.noHub`): each request to the built-in
/// address, which names no hub, is counted and answered as no network answers it, with no such host.
private final class NoHubNetwork: URLProtocol {
    static let host = URL(string: HubClient.defaultAddress)?.host ?? "fleet.invalid"
    static let requests = Mutex(0)

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.withLock { $0 += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
    }
    override func stopLoading() {}
}

/// **The network of a phone whose hub does not answer, as a check sees it** (`SampleFleetTests.joinWithNoAnswer`): each
/// request to the hub's address is kept by its path and runs out of time, as one does behind a tunnel that is off.
private final class SilentHubNetwork: URLProtocol {
    static let host = "100.84.1.2"
    static let paths = Mutex<[String]>([])

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.paths.withLock { $0.append(request.url?.path ?? "") }
        client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
    }
    override func stopLoading() {}
}

/// **A hub for the Mac's code link** (`MobileStore.openLink`): it refuses a read with no key in the hub's words for an
/// owner device, gives a key for the code, and answers a read that carries that key. It holds its answer to the
/// enrolment until the check has looked at the phone, and it keeps every request, in order, with the key that it
/// carried: its own, another one or none.
private final class LinkHub: LoopbackHub, @unchecked Sendable {
    static let key = "a-key-that-the-check-hub-gave"
    /// The enrolment's connection and its answer, until the check lets the answer go.
    private var held: (connection: NWConnection, reply: Data)?
    private var letGo = false
    /// The hub refuses each code, as it refuses a wrong one (`refuseCodes`).
    private var refuses = false
    private var enrolled: [String: String]?

    /// The fields of the last enrolment, as the phone sent them.
    var enrolment: [String: String]? { lock.withLock { enrolled } }

    func refuseCodes(_ value: Bool) { lock.withLock { refuses = value } }

    init() { super.init(label: "founderizer.check.link-hub") }

    override func stop() {
        let held = lock.withLock { () -> NWConnection? in
            defer { self.held = nil }
            return self.held?.connection
        }
        held?.cancel()
        super.stop()
    }

    /// The answer to the enrolment goes.
    func answerEnrolment() {
        let held = lock.withLock { () -> (connection: NWConnection, reply: Data)? in
            letGo = true
            defer { self.held = nil }
            return self.held
        }
        if let held { send(held.reply, on: held.connection) }
    }

    override func answer(_ request: Request, on connection: NWConnection) {
        let route = "\(request.method) \(request.path)"
        switch route {
        case "GET /ui/mobile":
            let bearer = request.headers["authorization"], keyed = bearer == "Bearer \(Self.key)"
            note(route + (keyed ? " with the key" : bearer == nil ? " with no key" : " with another key"))
            send(keyed ? Self.reply(200, Self.fleet)
                       : Self.reply(403, #"{"error": "device key required", "auth": "device_key_required"}"#),
                 on: connection)
        case "POST /ui/owner/enroll":
            // An enrolment carries no key: one that came with it would be a key of another hub.
            note(route + (request.headers["authorization"] == nil ? "" : " with a key"))
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: String]
            let refused = lock.withLock { () -> Bool in
                enrolled = fields
                return refuses
            }
            let reply = refused ? Self.reply(403, #"{"error": "that code is not valid", "code": "code_not_valid"}"#)
                : Self.reply(200, #"{"device": "phone-check", "label": "iPhone", "key": "\#(Self.key)"}"#)
            let now = lock.withLock { () -> Bool in
                if letGo { return true }
                held = (connection, reply)
                return false
            }
            if now { send(reply, on: connection) }
        default:
            note(route)
            send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
    }

    /// The hub's compact read of a fleet with nothing in it.
    private static let fleet = #"{"schema_version": 1, "db": "gen-link", "time": 1800000000, "ui_features": ["mobile"], "#
        + #""agents": [], "needs": [], "tasks": [], "recent": [], "holds": [], "outcomes": []}"#
}

/// **A hub of an enrolled phone's own routes** (owner features `push` and `recovery_copy`): it takes each code with a
/// key of its own and names the phone as `rename` said last, answers a read with each key that it gave, keeps the box
/// that the Mac sealed to the phone's recovery key until the phone says that it holds the code, and takes the push
/// token under the phone's own name. A route of another name is refused, as the hub refuses it, and `refuse` puts
/// refusals before the next answers of one route.
private final class DeviceHub: LoopbackHub, @unchecked Sendable {
    /// The key of a phone that enrolled before the check, and the token that Apple gave it.
    static let key = "a-key-that-the-device-hub-gave"
    static let token = String(repeating: "ab", count: 32)
    private var keys: Set<String> = [DeviceHub.key]
    private var name = "iphone"
    private var box: String?
    private var refusals: [String: [Int]] = [:]

    init() { super.init(label: "founderizer.check.device-hub") }

    /// The name that the hub gives the phone at its next enrolment.
    func rename(_ next: String) { lock.withLock { name = next } }

    /// The box that the Mac sealed to the phone, until the phone says that it holds the code.
    var sealed: String? {
        get { lock.withLock { box } }
        set { lock.withLock { box = newValue } }
    }

    /// The next answers to `route` are these refusals, one each, in order.
    func refuse(_ route: String, with statuses: [Int]) { lock.withLock { refusals[route, default: []] += statuses } }

    /// Each request so far whose route ends with `suffix`, in order.
    func routes(endingWith suffix: String) -> [String] { log.filter { $0.hasSuffix(suffix) } }

    override func answer(_ request: Request, on connection: NWConnection) {
        let route = "\(request.method) \(request.path)"
        note(route)
        let bearer = request.headers["authorization"].map { String($0.dropFirst("Bearer ".count)) }
        let (device, keyed, refusal) = lock.withLock { () -> (String, Bool, Int?) in
            let refusal = refusals[route]?.isEmpty == false ? refusals[route]?.removeFirst() : nil
            return (name, bearer.map { keys.contains($0) } ?? false, refusal)
        }
        if let refusal { return send(Self.reply(refusal, #"{"error": "the hub is starting"}"#), on: connection) }
        let own = "/ui/owner/devices/\(device)"
        switch route {
        case "POST /ui/owner/enroll":
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
            let given = "a-key-for-" + (fields?["code"] as? String ?? "").lowercased()
            lock.withLock { _ = keys.insert(given) }
            send(Self.reply(200, Self.json(["device": device, "label": "iPhone", "key": given])), on: connection)
        case _ where !keyed:
            send(Self.reply(403, #"{"error": "device key required", "auth": "device_key_required"}"#), on: connection)
        case "GET /ui/mobile":
            send(Self.reply(200, Self.fleet), on: connection)
        case "GET /ui/owner/devices":
            let this: [String: Any] = ["device": device, "label": "iPhone", "address": "127.0.0.1", "this_device": true]
            send(Self.reply(200, Self.json(["db": "gen-device", "devices": [this]])), on: connection)
        case "GET \(own)/recovery":
            send(Self.reply(200, Self.json(["device": device, "sealed": sealed.map { $0 as Any } ?? NSNull()])),
                 on: connection)
        case "POST \(own)/recovery/held":
            let had = lock.withLock { () -> Bool in
                defer { box = nil }
                return box != nil
            }
            send(had ? Self.reply(200, Self.json(["device": device, "held": true]))
                     : Self.reply(409, #"{"error": "the hub holds no sealed copy for this device"}"#), on: connection)
        case "POST \(own)/push":
            send(Self.reply(200, Self.json(["ok": true])), on: connection)
        case _ where route.contains("/ui/owner/devices/"):
            send(Self.reply(403, #"{"error": "a phone uses its own name, from its own address"}"#), on: connection)
        default:
            send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
    }

    private static func json(_ value: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: value)) ?? Data(), as: UTF8.self)
    }

    /// The hub's compact read of a fleet with nothing in it, which sends pings and keeps recovery copies.
    private static let fleet = #"{"schema_version": 1, "db": "gen-device", "time": 1800000000, "#
        + #""ui_features": ["mobile", "push", "recovery_copy"], "#
        + #""agents": [], "needs": [], "tasks": [], "recent": [], "holds": [], "outcomes": []}"#
}

/// **A hub with one card that takes his message under it** (Needs clarification on every card, owner feature
/// `need_clarify`): it answers a read with that card, and his message under it as `mode` says: with the hub's receipt of
/// the command, whose talk has the message; by a cut connection before it takes the message, as a hub that went away;
/// by a cut connection after it took the message, as an answer that was lost on its way back; or with the hub's
/// refusal. A repeat of a request that it took gets that request's first result, as the hub's own record answers it.
/// Its read has the messages that it took only while `readsTalk` is set: else they have not reached that read yet.
private final class TalkHub: LoopbackHub, @unchecked Sendable {
    enum Mode { case answers, cutsBefore, cutsAfter, refuses }
    private var answering = Mode.answers
    private var reading = false
    private var ids: [String] = []
    /// The messages that it took, by request, in order.
    private var taken: [(id: String, text: String)] = []

    init() { super.init(label: "founderizer.check.talk-hub") }

    var mode: Mode {
        get { lock.withLock { answering } }
        set { lock.withLock { answering = newValue } }
    }

    var readsTalk: Bool {
        get { lock.withLock { reading } }
        set { lock.withLock { reading = newValue } }
    }

    /// The request number of each message that came, a cut one too, in order.
    var messages: [String] { lock.withLock { ids } }

    override func answer(_ request: Request, on connection: NWConnection) {
        let route = "\(request.method) \(request.path)"
        note(route)
        switch route {
        case "GET /ui/mobile":
            send(Self.reply(200, fleet()), on: connection)
        case "POST /ui/needs/7/talk":
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            guard let id = fields["request_id"] as? String, let text = fields["text"] as? String else {
                return send(Self.reply(400, #"{"error": "request_id and text are required"}"#), on: connection)
            }
            let (mode, lines) = lock.withLock { () -> (Mode, [(id: String, text: String)]) in
                ids.append(id)
                let known = taken.contains { $0.id == id }
                if !known && (answering == .answers || answering == .cutsAfter) { taken.append((id, text)) }
                return (known ? .answers : answering, taken)
            }
            switch mode {
            case .cutsBefore, .cutsAfter:
                connection.cancel()
            case .refuses:
                send(Self.reply(409, #"{"error": "this request takes no message now"}"#), on: connection)
            case .answers:
                let talk = Self.talk(lines.prefix { $0.id != id } + lines.filter { $0.id == id })
                let receipt: [String: Any] = ["need": 7, "talk": talk, "ok": true, "request_id": id,
                                              "client": request.headers["x-fleet-client"] ?? "", "replayed": false]
                let body = (try? JSONSerialization.data(withJSONObject: receipt)).map { String(decoding: $0, as: UTF8.self) }
                send(Self.reply(200, body ?? "{}"), on: connection)
            }
        default:
            send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
    }

    /// The talk's lines of these messages, his, a minute apart.
    private static func talk(_ lines: [(id: String, text: String)]) -> [[String: Any]] {
        lines.enumerated().map { ["who": "owner", "text": $1.text, "ts": 1_800_000_060 + 60 * $0] }
    }

    /// The hub's compact read: one open card of the manager's, with three options, that takes his message under it.
    private func fleet() -> String {
        let talk = readsTalk ? lock.withLock { Self.talk(taken) } : []
        let card: [String: Any] = [
            "id": 7, "by": "manager", "title": "Refund an order from 45 days ago?",
            "why": "A customer asks for a refund 15 days after the 30-day window.", "todo": "", "raised": 1_799_999_000,
            "answer": NSNull(), "answered": NSNull(), "options": ["Refund it", "Offer a 20% voucher", "Say no, politely"],
            "clarify": true, "talk": talk,
        ]
        let fleet: [String: Any] = [
            "schema_version": 1, "db": "gen-talk", "time": 1_800_000_000,
            "ui_features": ["mobile", "need_options", "need_clarify"], "agents": [], "needs": [card], "tasks": [],
            "recent": [], "holds": [], "outcomes": [],
        ]
        return (try? JSONSerialization.data(withJSONObject: fleet)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

extension SampleFleetTests {
    /// **A refused answer holds no other answer** (the owner, 22 November 2026: "cards on the phone are left with
    /// Sending... and never complete"; `MobileStore.canWrite`, `clearRefused(in:)`), in the sample fleet, which refuses
    /// each write: his words on card 1 are refused, and a press on card 2 then goes to the hub at once and is refused
    /// too; **each refusal stands in its own card's lane** (R23, the readers' round 2), so card 2's press leaves card
    /// 1's refusal as it is; a new press on card 1 is a new answer, which takes the place of card 1's refusal and goes
    /// the same way. Nothing waits behind a refusal. The bugs that this stops: a press on any other card waited behind
    /// the refused request with no end, its card said "Sending…", and only a Discard in Settings moved it; and a write
    /// of one lane discarded the refusal of another, whose card then lost its line and its Discard. The bug of before,
    /// a press that waited and went by itself after his Discard, cannot come back: no press waits behind a refusal.
    @MainActor @Test("a refused answer holds no other answer, and leaves the Outbox at the next write",
                     .timeLimit(.minutes(1)))
    func aRefusedAnswerHoldsNoOtherAnswer() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            try #require(store.pending == nil, "the simulator holds a request of its own")
            store.startSample()
            defer { store.leaveSample() }
            await store.refresh()
            try #require(store.canWrite && Set(store.openNeeds.map(\.id)).isSuperset(of: [1, 2]))
            let outbox = Outbox(file: Self.support.appendingPathComponent("pending.json"))

            // his words on card 1 stand in its field at once, as if he had typed them, and the sample refuses them
            let words = "Offer a 20% voucher"
            store.press(needID: 1, words: words)
            #expect(store.answerDraft(for: 1) == words)
            try await Self.until { store.pending?.refusal != nil && !store.sending }
            let first = try #require(store.pending)
            try #require(first.needID == 1 && first.refusal != nil)

            // a press on card 2 goes at once, and the sample refuses it too: card 1's refusal stays in its own lane
            store.press(needID: 2, choice: 0)
            try await Self.until { store.pending(in: .need(2))?.refusal != nil && !store.sending }
            #expect(store.waitingPresses.isEmpty, "a press waits behind a refused answer")
            #expect(store.pending(in: .need(1))?.requestID == first.requestID, "card 2's press discarded card 1's refusal")
            #expect(try Set(outbox.loadAll().map(\.needID)) == [1, 2], "the Outbox does not hold each card's request")

            // a new press on card 1 is a new answer, with a number of its own, in the place of card 1's refusal
            store.press(needID: 1, words: words)
            try await Self.until {
                store.pending(in: .need(1))?.refusal != nil && store.pending(in: .need(1))?.requestID != first.requestID
                    && !store.sending
            }
            #expect(store.waitingPresses.isEmpty)
            let again = try #require(store.pending(in: .need(1))), second = try #require(store.pending(in: .need(2)))
            #expect(try Set(outbox.loadAll().map(\.requestID)) == [again.requestID, second.requestID])
        }
    }
}

extension SampleFleetTests {
    /// **His message under a card goes once, as the hub's command** (Needs clarification on every card, owner feature
    /// `need_clarify`): words that look like a key never reach the Outbox or the hub; a message whose send the hub cut
    /// waits unsent with its words, and a press on the card's options behind it is dropped, as behind the card's own
    /// answer; Try again sends the same request, whose receipt is a command's; the message stands in the card from that
    /// receipt; a message whose receipt was lost is confirmed by the next read that has it in the card's talk, and an
    /// older line of his with the same words sends nothing by itself; and the Discard of a refused message gives its
    /// words back to the card's field, never to the manager's chat. Read as an answer's receipt, which has an event and
    /// a time, every message that the hub took waited as "Not sent", and so did each Try again, with every later write
    /// of the phone behind it; a press behind the message waited with no end, and the card said "Sending…" in place of
    /// its "Not sent"; a lost receipt left his message in the talk and in the field at once, under "Not sent".
    @MainActor @Test("a message under a card goes once as the hub's command, and a press does not wait behind it",
                     .timeLimit(.minutes(1)))
    func aMessageUnderACardGoesOnceAsTheHubsCommand() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = TalkHub()
                defer { hub.stop() }
                let address = try await hub.start()
                // A key of the check's own, which holds none: the reads go with no key, and an enrolled phone's key is
                // never touched.
                let holder = DeviceKey(account: "device-key-talk-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = Self.store(holder, named: "device-key-talk-check")
                try #require(store.pending == nil, "the simulator holds a request of its own")
                // whatever this check leaves in the Outbox goes with it
                defer { Self.clearOutbox() }
                store.addressText = address
                await store.connect()
                let card = try #require(store.openNeeds.first)
                try #require(store.canWrite && card.id == 7 && card.clarifies(features: Array(store.features)))
                let chatDraft = store.draft(for: "manager")

                // a key in his words: nothing is saved, and nothing goes
                await store.talk(needID: 7, words: "Use this one: " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4))
                #expect(store.pending == nil && hub.messages.isEmpty)

                // a send that the hub cut: the message waits unsent with its words, no read looks for it in a chat,
                // and a press on the card is dropped
                let first = "Is it the same customer as last month?"
                store.setClarifyDraft(first, for: 7)
                hub.mode = .cutsBefore
                await store.talk(needID: 7, words: first)
                try #require(store.pending?.talkNeed == 7 && store.pending?.refusal == nil && hub.messages.count == 1)
                await store.refresh()
                #expect(store.waitsUnsent(for: 7) && store.clarifyKept(for: 7) == first && store.readError == nil)
                #expect(hub.log.allSatisfy { $0 == "GET /ui/mobile" || $0 == "POST /ui/needs/7/talk" })
                store.press(needID: 7, choice: 1)
                #expect(store.waitingPresses[7] == nil)

                // Try again: the same request, which the hub's receipt confirms, and the card shows it from that
                // receipt, before a read has it
                hub.mode = .answers
                await store.retry()
                #expect(store.pending == nil && store.sendError == nil)
                #expect(hub.messages.count == 2 && Set(hub.messages).count == 1)
                let talk = store.talk(of: try #require(store.openNeeds.first))
                #expect(talk.map(\.text) == [first] && talk.allSatisfy(\.fromOwner))
                #expect(store.clarifyDraft(for: 7).isEmpty && store.talkReceipts[7] == 1)

                // a receipt that was lost: the next read has the message in the card's talk, and that request goes
                // once more, which the hub's first result confirms
                hub.readsTalk = true
                hub.mode = .cutsAfter
                let second = "And the voucher, does it end this month?"
                await store.talk(needID: 7, words: second)
                // (it goes again in a task of the store's own, and that send ends with a read: until both ended, the
                // store takes no message, and on a slow Mac the next step's message was dropped)
                try await Self.until { store.pending == nil && !store.sending }
                #expect(store.pending == nil && store.talkReceipts[7] == 2)
                #expect(hub.messages.count == 4 && Set(hub.messages).count == 2)
                #expect(store.talk(of: try #require(store.openNeeds.first)).map(\.text) == [first, second])

                // the same words again, cut before the hub took them: his older line with those words is no sign that
                // the hub has them, so no read sends them by itself, and his Try again does
                try #require(store.canWrite)
                hub.mode = .cutsBefore
                await store.talk(needID: 7, words: second)
                // The send's own read has his line with those words. A read that sends them by itself does it in a
                // task of its own, which begins at the first wait of the store after it: the wait of one more read.
                // So, when that read ended and no send is on its way, each send of a read is at the hub.
                await store.refresh()
                try await Self.until { !store.sending }
                #expect(hub.messages.count == 5 && store.pending?.talkNeed == 7 && store.pending?.refusal == nil)
                hub.mode = .answers
                await store.retry()
                #expect(store.pending == nil && hub.messages.count == 6)

                // a refused message: its Discard gives its words back to the card's field, which a start of the app
                // emptied, and never to the manager's chat
                hub.mode = .refuses
                let third = "Can you ask them first?"
                await store.talk(needID: 7, words: third)
                try #require(store.pending?.refusal != nil)
                store.setClarifyDraft("", for: 7)
                store.discardRefused()
                #expect(store.pending == nil && store.clarifyDraft(for: 7) == third)
                #expect(store.draft(for: "manager") == chatDraft)
            }
        }
    }
}

/// **A hub with the manager's chat** (owner features `corrections` and `attachments`): it takes a message and a
/// correction with the hub's receipt, and a file with its number 61, and its chat's read has each message that it took,
/// with the client that sent it. While `holdsReceipts` is set it holds each receipt until `letGo`, and while
/// `holdsFiles` is set its answer to each file. It keeps the words of each message and correction that came, in
/// order. Its generation is `database`, which a check can change.
private final class ChatHub: LoopbackHub, @unchecked Sendable {
    private var taken: [(id: String, text: String, client: String, replaces: String?)] = []
    private var holding = false
    private var holdingFiles = false
    private var filesTaken = 0
    private var created = 1_800_000_200.0
    private var generation = "gen-chat"
    private var other: String?
    private var refusing = false
    private var held: [(connection: NWConnection, reply: Data)] = []

    init() { super.init(label: "founderizer.check.chat-hub") }

    /// The words of each message and correction that came, in order.
    var messages: [String] { lock.withLock { taken.map(\.text) } }
    var holdsReceipts: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }
    var holdsFiles: Bool {
        get { lock.withLock { holdingFiles } }
        set { lock.withLock { holdingFiles = newValue } }
    }
    /// The files that came up, whole.
    var uploads: Int { lock.withLock { filesTaken } }
    /// When its answer to a file says that it took the file, by the hub's clock (its read says 1_800_000_000).
    var filesCreated: Double {
        get { lock.withLock { created } }
        set { lock.withLock { created = newValue } }
    }
    var database: String {
        get { lock.withLock { generation } }
        set { lock.withLock { generation = newValue } }
    }
    /// Another agent that the hub serves, with direct chats, beside the manager (a check sets it): no chat route.
    var colleague: String? {
        get { lock.withLock { other } }
        set { lock.withLock { other = newValue } }
    }

    /// Each message and correction that comes is refused (409), as by a hub that takes none now.
    var refusesMessages: Bool {
        get { lock.withLock { refusing } }
        set { lock.withLock { refusing = newValue } }
    }

    /// A message of this client that came another way (a link from the Share sheet): the chat's next read holds it.
    func add(_ text: String, client: String) {
        lock.withLock { taken.append((UUID().uuidString.lowercased(), text, client, nil)) }
    }

    /// The requests that it holds end with no answer, as a link that drops does.
    func dropHeld() {
        let left = lock.withLock { () -> [NWConnection] in
            defer { held = [] }
            return held.map(\.connection)
        }
        for connection in left { connection.cancel() }
    }

    /// The receipts that it holds go.
    func letGo() {
        let going = lock.withLock { () -> [(connection: NWConnection, reply: Data)] in
            defer { held = [] }
            return held
        }
        for (connection, reply) in going { send(reply, on: connection) }
    }

    override func stop() {
        let left = lock.withLock { () -> [NWConnection] in
            defer { held = [] }
            return held.map(\.connection)
        }
        for connection in left { connection.cancel() }
        super.stop()
    }

    override func answer(_ request: Request, on connection: NWConnection) {
        note("\(request.method) \(request.path)")
        switch (request.method, request.path) {
        case ("GET", "/ui/mobile"):
            var fleet = Self.fleet.merging(["db": database]) { _, new in new }
            if let colleague {
                fleet["agents"] = (fleet["agents"] as? [[String: Any]] ?? []) + [["name": colleague, "role": "worker",
                                                                                 "runtime": "claude", "open_tasks": 0,
                                                                                 "usage": []]]
                fleet["ui_features"] = (fleet["ui_features"] as? [String] ?? []) + ["direct_chat"]
            }
            send(Self.reply(200, Self.text(fleet)), on: connection)
        case ("POST", "/ui/attachments"):
            let file: [String: Any] = ["id": 61, "name": request.headers["x-fleet-name"] ?? "file",
                                       "mime": request.headers["content-type"] ?? "", "size": request.body.count,
                                       "sha256": MessageAttachment.digest(request.body), "created": lock.withLock { created },
                                       "kept": NSNull()]
            let reply = Self.reply(200, Self.text(file))
            let now = lock.withLock { () -> Bool in
                filesTaken += 1
                guard holdingFiles else { return true }
                held.append((connection, reply))
                return false
            }
            if now { send(reply, on: connection) }
        case ("GET", "/ui/mobile/chat/manager"):
            let items = lock.withLock { taken }.enumerated().map { index, message -> [String: Any] in
                var item: [String: Any] = ["kind": "message", "ts": 1_800_000_100 + index, "id": message.id,
                                           "text": message.text, "client": message.client]
                if let replaces = message.replaces { item["replaces"] = replaces }
                return item
            }
            let page: [String: Any] = ["db": database, "agent": "manager", "items": items,
                                       "cursor": 1_800_000_100 + max(items.count - 1, 0)]
            send(Self.reply(200, Self.text(page)), on: connection)
        case ("POST", "/ui/messages"):
            if refusesMessages {
                send(Self.reply(409, #"{"error": "this chat takes no message now"}"#), on: connection)
                return
            }
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            let id = fields["request_id"] as? String ?? "", replaces = fields["replaces_request_id"] as? String
            let client = request.headers["x-fleet-client"] ?? ""
            var receipt: [String: Any] = ["ok": true, "request_id": id, "client": client, "event_id": 201,
                                          "created": 1_800_000_100, "replayed": false]
            if let replaces { receipt["replaces_request_id"] = replaces }
            // the files that the message carries, as the hub names them in its receipt (`SendReceipt.matches`)
            if let files = fields["attachments"] as? [Int] { receipt["attachments"] = files }
            let reply = Self.reply(200, Self.text(receipt))
            let now = lock.withLock { () -> Bool in
                taken.append((id, fields["text"] as? String ?? "", client, replaces))
                guard holding else { return true }
                held.append((connection, reply))
                return false
            }
            if now { send(reply, on: connection) }
        default:
            send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
    }

    /// The hub's compact read, with no generation: the manager alone, on a hub that takes corrections and files.
    private static var fleet: [String: Any] {
        ["schema_version": 1, "time": 1_800_000_000, "ui_features": ["mobile", "corrections", "attachments"],
         "agents": [["name": "manager", "role": "manager", "runtime": "claude", "open_tasks": 0, "usage": []]],
         "needs": [], "tasks": [], "recent": [], "holds": [], "outcomes": []]
    }

    private static func text(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

extension SampleFleetTests {
    /// **Words that look like a key wait for his choice in the chat's composer** (`KeyInText`; `MobileStore.send(to:keeping:)`
    /// and `sendCorrection(in:keeping:)`; the owner, 22 November 2026: "Keep it, as on the Mac"): a message and a
    /// correction that hold one save nothing and send nothing, their words stay in the box, and the send gives back the
    /// hold that the composer's line and its Keep it show. His Keep it sends exactly those words, once; an edit of the
    /// box asks again, and a correction has its own hold. The send decides it once, on the words that it would send:
    /// also while another write of the chat is on its way, where his Keep it saves those words in line behind that
    /// write (R23: a chat's second message waits behind its first), and they go after it, as the Mac's kept correction
    /// that waits goes with the words of his press (`CorrectionKeyHoldTests`). The bugs that this stops: a key typed or
    /// pasted into the chat goes to the agent in clear text; a Keep it sends words that he changed after it, or sends
    /// them twice, or before the write ahead of it; a hold that a later read of the box decides lets a key go after a
    /// write, or drops a good message.
    @MainActor @Test("a chat message and a correction that look like a key wait for Keep it, and a good message goes",
                     .timeLimit(.minutes(1)))
    func aKeyInTheChatWaitsForKeepIt() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let drafts = UserDefaults.standard.object(forKey: "agentDrafts")
                defer {
                    if let drafts { UserDefaults.standard.set(drafts, forKey: "agentDrafts") }
                    else { UserDefaults.standard.removeObject(forKey: "agentDrafts") }
                }
                let hub = ChatHub()
                defer { hub.stop() }
                let address = try await hub.start()
                // A key of the check's own, which holds none: an enrolled phone's key is never touched.
                let holder = DeviceKey(account: "device-key-chat-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = MobileStore(deviceKey: holder)
                try #require(store.pending == nil, "the simulator holds a request of its own")
                defer { Self.clearOutbox() }
                store.addressText = address
                await store.connect()
                // the chat is open, so each read reads it (a new hub closed every page)
                store.chatRoute = [.chat("manager")]
                try #require(store.canWrite && store.canChat(with: "manager"))
                let key = "Use this one: " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)
                typealias Hold = MobileStore.ChatKeyHold

                // a key in a message waits: nothing is saved or sent, and the words stay in the box
                store.setDraft(key, for: "manager")
                let held = try #require(await store.send(to: "manager"), "the composer shows no line about the key")
                #expect(held == Hold(agent: "manager", replaces: nil, words: key))
                #expect(store.pending == nil && hub.messages.isEmpty && store.draft(for: "manager") == key)
                // an edit of the box asks again: his Keep it of the old words sends nothing, and the new words wait
                let edited = key + " for the shop"
                store.setDraft(edited, for: "manager")
                let heldAgain = try #require(await store.send(to: "manager", keeping: held))
                #expect(heldAgain.words == edited && store.pending == nil && hub.messages.isEmpty)
                // Keep it: exactly the kept words go, once
                #expect(await store.send(to: "manager", keeping: heldAgain) == nil)
                #expect(hub.messages == [edited] && store.pending == nil && store.draft(for: "manager").isEmpty)
                #expect(await store.send(to: "manager", keeping: heldAgain) == nil)
                #expect(hub.messages == [edited])

                // a good message goes
                let first = "Ship the newsletter on Monday."
                store.setDraft(first, for: "manager")
                #expect(await store.send(to: "manager") == nil)
                #expect(hub.messages == [edited, first] && store.pending == nil && store.draft(for: "manager").isEmpty)

                // a key in its correction waits, and the correction stays open with its words; the Keep it of a
                // message with the same words sends nothing there, and its own Keep it sends it
                await store.refresh()
                let sent = try #require(store.correctable(in: "manager"))
                store.beginCorrection(sent, in: "manager")
                store.correctionText = key
                let correction = try #require(await store.sendCorrection(in: "manager"), "the composer shows no line about the key")
                #expect(correction == Hold(agent: "manager", replaces: sent.key, words: key))
                #expect(store.pending == nil && hub.messages == [edited, first])
                #expect(await store.sendCorrection(in: "manager", keeping: held) == correction)
                #expect(store.pending == nil && hub.messages == [edited, first] && store.correctionText == key)
                #expect(await store.sendCorrection(in: "manager", keeping: correction) == nil)
                #expect(hub.messages == [edited, first, key] && store.correcting == nil)
                // a good correction goes
                await store.refresh()
                let last = try #require(store.correctable(in: "manager"))
                store.beginCorrection(last, in: "manager")
                let corrected = "Ship the newsletter on Tuesday."
                store.correctionText = corrected
                #expect(await store.sendCorrection(in: "manager") == nil)
                #expect(hub.messages == [edited, first, key, corrected] && store.correcting == nil)

                // a key while another write of this chat is on its way: held at the press, with nothing saved; his
                // Keep it saves those words at once, in line behind that write (R23), and they go after it, once, also
                // when he types other words meanwhile. (The Keep it runs in a task of its own: its send waits for the
                // write ahead of it, whose receipt the hub holds until `letGo`.)
                hub.holdsReceipts = true
                let second = "Then tell the customer."
                store.setDraft(second, for: "manager")
                let going = Task { await store.send(to: "manager") }
                try await Self.until { hub.messages.count == 5 }
                try #require(store.isSending(in: .chat("manager")) && store.draft(for: "manager").isEmpty)
                store.setDraft(key, for: "manager")
                let waiting = try #require(await store.send(to: "manager"), "the composer shows no line about the key")
                #expect(waiting == Hold(agent: "manager", replaces: nil, words: key))
                #expect(store.outboxRequests.map(\.text) == [second] && store.draft(for: "manager") == key,
                        "a Send of a key saved it")
                let keeping = Task { await store.send(to: "manager", keeping: waiting) }
                try await Self.until { store.outboxRequests.count == 2 }
                #expect(store.outboxRequests.map(\.text) == [second, key] && store.draft(for: "manager").isEmpty)
                let third = "And send me the list."
                store.setDraft(third, for: "manager")
                try await Task.sleep(for: .milliseconds(300))
                #expect(hub.messages.count == 5, "the kept words went before the write ahead of them")
                hub.holdsReceipts = false
                hub.letGo()
                #expect(await going.value == nil)
                #expect(await keeping.value == nil)
                try await Self.until { store.pending == nil && !store.sending }
                try await Task.sleep(for: .milliseconds(500))
                #expect(hub.messages == [edited, first, key, corrected, second, key], "the kept words went \(hub.messages)")
                #expect(store.draft(for: "manager") == third, "his words of meanwhile left the box")
                // his good words after it go, and the Keep it of before sends nothing of them
                #expect(await store.send(to: "manager", keeping: waiting) == nil)
                #expect(hub.messages.count == 6 && store.draft(for: "manager") == third)
                #expect(await store.send(to: "manager") == nil)
                #expect(hub.messages == [edited, first, key, corrected, second, key, third] && store.pending == nil)
            }
        }
    }
}

extension SampleFleetTests {
    /// **The chat page shows the line about a key with Keep it only for the hold of its box** (`ChatPage.keyLine`, its
    /// `onChange` and its Keep it; a Fable reader's probe of 22 November 2026): no line before a Send; after a Send of
    /// words that look like a key, the line and Keep it, and nothing goes; an edit takes them away, and the same words
    /// again do not bring them back; two presses of Keep it in one turn send the words once; a correction's hold shows
    /// in the correction's box and never in the message's box; the end of an earlier send leaves the line of a later
    /// Send (`ChatPage.send(keeping:)`; R23: the chat takes a Send while its last message waits for its receipt), also
    /// when that send is a Keep it of the same words. The bugs that this stops: a Keep it with no hold, or of the other
    /// mode, a line that stays after an edit, and a line that the end of an earlier send takes away while the key stays
    /// in the box.
    @MainActor @Test("the chat page's line about a key has Keep it, which sends once, and an edit or the other mode takes it away",
                     .timeLimit(.minutes(1)))
    func theChatPagesKeepIt() async throws {
        try await Self.withoutHub { try await Self.keepingReadings { try await Self.keepingComposers {
            let hub = ChatHub()
            defer { hub.stop() }
            let address = try await hub.start()
            // A key of the check's own, which holds none: an enrolled phone's key is never touched.
            let holder = DeviceKey(account: "device-key-chat-page-check")
            try holder.remove()
            defer { try? holder.remove() }
            let store = MobileStore(deviceKey: holder)
            try #require(store.pending == nil, "the simulator holds a request of its own")
            defer { Self.clearOutbox() }
            store.addressText = address
            await store.connect()
            store.chatRoute = [.chat("manager")]
            try #require(store.canWrite && store.canChat(with: "manager"))
            let window = CardWindow(ChatPage(store: store, agent: "manager"))
            defer { window.close() }
            let key = "Use this one: " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)
            let line = "That looks like a key. Never send a key in a message."

            // no line before a Send; after it, the line and Keep it, and nothing goes
            store.setDraft(key, for: "manager")
            try await Task.sleep(for: .milliseconds(400))
            #expect(!window.parts.keys.contains("keep-key"), "a line about a key before any Send")
            #expect(window.press("send-goal"))
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.parts.keys.contains("keep-key") && window.labels.contains(line), "no line after the Send")
            #expect(hub.messages.isEmpty && store.pending == nil)
            // an edit takes the line away, and the same words again do not bring it back
            store.setDraft(key + " x", for: "manager")
            try await Task.sleep(for: .milliseconds(400))
            #expect(!window.parts.keys.contains("keep-key"), "the line stays after an edit")
            store.setDraft(key, for: "manager")
            try await Task.sleep(for: .milliseconds(400))
            #expect(!window.parts.keys.contains("keep-key") && !window.labels.contains(line), "the line is back with the same words")
            // Send again, then Keep it twice in one turn: the words go once
            #expect(window.press("send-goal"))
            try await Task.sleep(for: .milliseconds(500))
            try #require(window.parts.keys.contains("keep-key"))
            #expect(window.press("keep-key") && window.press("keep-key"))
            try await Self.until { !hub.messages.isEmpty && store.pending == nil && !store.sending }
            try await Task.sleep(for: .milliseconds(600))
            #expect(hub.messages == [key], "Keep it sent \(hub.messages.count) messages")
            #expect(store.draft(for: "manager").isEmpty && !window.parts.keys.contains("keep-key"))
            // a correction's hold shows in the correction's box, and not in the message's box after Cancel
            await store.refresh()
            store.beginCorrection(try #require(store.correctable(in: "manager")), in: "manager")
            try await Task.sleep(for: .milliseconds(300))
            store.correctionText = key + " again"
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("send-correction"))
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.parts.keys.contains("keep-key"), "no line for a correction")
            store.cancelCorrection()
            store.setDraft(key + " again", for: "manager")
            try await Task.sleep(for: .milliseconds(500))
            #expect(!window.parts.keys.contains("keep-key"), "a correction's hold shows in the message's box")
            #expect(hub.messages == [key])
            // the end of an earlier send leaves the line of a later Send (R23: the chat takes a Send while its last
            // message waits for its receipt): plain words go, and the hub holds their receipt; a key sent then has its
            // line, which stays when that receipt comes, and nothing more goes
            let plain = "Plain words first."
            hub.holdsReceipts = true
            store.setDraft(plain, for: "manager")
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("send-goal"))
            try await Self.until { hub.messages.count == 2 }
            store.setDraft(key, for: "manager")
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("send-goal"), "no Send while the chat's last message waits for its receipt")
            try await Task.sleep(for: .milliseconds(500))
            try #require(window.parts.keys.contains("keep-key"), "no line after the Send")
            hub.holdsReceipts = false
            hub.letGo()
            try await Self.until { store.pending == nil && !store.sending }
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.parts.keys.contains("keep-key"), "the end of the earlier send took the line about the key away")
            #expect(hub.messages == [key, plain] && store.draft(for: "manager") == key)
            // the same, when the earlier send is a Keep it of the same words: its end leaves the line of the later Send
            hub.holdsReceipts = true
            #expect(window.press("keep-key"))
            try await Self.until { hub.messages.count == 3 }
            store.setDraft(key, for: "manager")
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("send-goal"), "no Send while the Keep it waits for its receipt")
            try await Task.sleep(for: .milliseconds(500))
            try #require(window.parts.keys.contains("keep-key"), "no line after the Send")
            hub.holdsReceipts = false
            hub.letGo()
            try await Self.until { store.pending == nil && !store.sending }
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.parts.keys.contains("keep-key"), "the end of the Keep it took the line of the same key away")
            #expect(hub.messages == [key, plain, key] && store.draft(for: "manager") == key)
            store.setDraft("", for: "manager")
        } } }
    }
}

extension SampleFleetTests {
    /// **A task that the hub does not have is missing on its page, and the read of the fleet goes on**
    /// (`MobileStore.readTask`, `TaskRead.missing`, #199). The bug that this stops: the hub's 404 for the open task's
    /// page failed the whole read at each pass, so the line over every page said that the hub refused it, and nothing
    /// was read while that page was open. **A correction belongs to the chat that it was opened in**
    /// (`MobileStore.correction(in:)`, #188): the composer of another chat does not write it. **A newer message of this
    /// phone in the chat ends the correction and keeps the owner's changed words in the chat's draft**
    /// (`MobileStore.correctionMoved(in:)`).
    @MainActor @Test("a task that the hub does not have is missing on its page, and the fleet's read goes on",
                     .timeLimit(.minutes(1)))
    func aMissingTaskLeavesTheReadWhole() async throws {
        try await Self.withoutHub { try await Self.keepingReadings { try await Self.keepingComposers {
            let hub = ChatHub()
            defer { hub.stop() }
            hub.colleague = "vps"           // a chat that the hub serves, for the check of a correction's own chat
            let address = try await hub.start()
            let holder = DeviceKey(account: "device-key-missing-task-check")
            try holder.remove()
            defer { try? holder.remove() }
            let store = MobileStore(deviceKey: holder)
            try #require(store.pending == nil, "the simulator holds a request of its own")
            defer { Self.clearOutbox() }
            store.addressText = address
            await store.connect()
            try #require(store.canWrite && store.readError == nil)
            store.tab = .tasks
            store.taskRoute = [41]
            store.beginWait(task: 41)
            #expect(TaskPage.mode(hasPage: false, read: store.taskReads[41], readCanCome: store.readCanCome) == .reading)
            await store.refresh()
            #expect(hub.log.contains("GET /ui/mobile/task/41") && store.taskReads[41] == .missing)
            #expect(store.readError == nil && store.canWrite, "the hub's 404 for one task failed the read of the fleet")

            // his correction of a message of the manager's chat is no correction in another chat
            store.tab = .chats
            store.chatRoute = [.chat("manager")]
            store.setDraft("Is it live?", for: "manager")
            await store.send(to: "manager")
            try await Self.until { store.pending == nil && !store.sending }
            await store.refresh()
            let sent = try #require(store.correctable(in: "manager"), "the chat has no message of this phone")
            store.beginCorrection(sent, in: "manager")
            store.correctionText = "Is it live now?"
            #expect(store.correction(in: "manager")?.text == "Is it live now?" && store.correcting?.key == sent.key)
            // (the same message in a chat that the hub serves, where only the correction's own chat stops it: reader B
            // of T11, which checked a chat that the hub did not serve)
            try #require(store.canChat(with: "vps"), "the hub serves no second chat")
            store.chatItems["vps"] = store.items(for: "manager")
            #expect(store.correction(in: "vps") == nil, "another chat's composer writes this chat's correction")
            store.chatItems["vps"] = nil
            store.cancelCorrection()
            #expect(store.correction == nil && store.correctionText.isEmpty)

            // **A newer message of this phone in the chat ends the correction and keeps the owner's words** (reader B
            // of T11, MUST): one that waited on a slow link, or a link shared from the Share sheet. Bug: the
            // changed words went with no line. They go into the empty draft, or after the draft's own words.
            store.beginCorrection(sent, in: "manager")
            store.correctionText = "Is it live now?"
            store.setDraft("Second words", for: "manager")
            await store.send(to: "manager")
            try await Self.until { store.pending == nil && !store.sending }
            await store.refresh()
            let second = try #require(store.correctable(in: "manager"))
            try #require(second.key != sent.key, "the second message is not the one to correct")
            // (only a newer message of the correction's own chat ends it, and a chat with nothing to correct keeps it)
            store.chatItems["vps"] = store.items(for: "manager")
            store.correctionMoved(in: "vps")
            #expect(store.correction?.item.key == sent.key && store.draft(for: "vps").isEmpty,
                    "a newer message of another chat ended this chat's correction")
            store.chatItems["vps"] = nil
            let read = store.chatItems["manager"]
            store.chatItems["manager"] = []
            store.correctionMoved(in: "manager")
            #expect(store.correction?.item.key == sent.key, "a chat with nothing to correct ended the correction")
            store.chatItems["manager"] = read
            store.setDraft("", for: "manager")
            store.correctionMoved(in: "manager")
            #expect(store.correction == nil && store.draft(for: "manager") == "Is it live now?")
            store.beginCorrection(second, in: "manager")
            store.correctionText = "Second words, changed"
            store.setDraft("Third words", for: "manager")
            await store.send(to: "manager")
            try await Self.until { store.pending == nil && !store.sending }
            await store.refresh()
            store.setDraft("A draft of mine", for: "manager")
            store.correctionMoved(in: "manager")
            let both = "A draft of mine\n\nSecond words, changed"
            #expect(store.correction == nil && store.draft(for: "manager") == both)
            // (words that the owner did not change are the message itself: they end with the correction, no draft)
            let third = try #require(store.correctable(in: "manager"))
            store.beginCorrection(third, in: "manager")
            store.setDraft("Fourth words", for: "manager")
            await store.send(to: "manager")
            try await Self.until { store.pending == nil && !store.sending }
            await store.refresh()
            store.setDraft("", for: "manager")
            store.correctionMoved(in: "manager")
            #expect(store.correction == nil && store.draft(for: "manager").isEmpty, "unchanged words made a draft")
        } } }
    }

    /// **A correction that ends unsent keeps the owner's words** (readers of T11; `MobileStore.beginCorrection`,
    /// `giveBack`, `save`, the receipt in `finish`). The phone holds one correction, and each of these ends dropped the
    /// owner's words with no line: a Correct in another chat; a second Correct of the message that the owner corrects;
    /// the Discard of a refused correction after a newer message of this phone ended it, or after a Cancel and a new
    /// Correct, also of a bubble that shows the refused words in place (`edit_in_place`); a new message sent while
    /// that refusal waits, with no Discard; and the receipt of a correction, over words that the owner typed in its
    /// field while it went. And none goes twice: words that still wait in the Outbox, a refused correction that a new
    /// one replaces, and a refused correction's words that the owner sends again as a message make no draft.
    @MainActor @Test("a correction that ends unsent keeps the owner's words, in its field or the chat's draft",
                     .timeLimit(.minutes(2)))
    func aCorrectionThatEndsUnsentKeepsTheOwnersWords() async throws {
        try await Self.withoutHub { try await Self.keepingReadings { try await Self.keepingComposers {
            let hub = ChatHub()
            defer { hub.stop() }
            hub.colleague = "vps"           // a second chat that the hub serves
            let address = try await hub.start()
            let holder = DeviceKey(account: "device-key-correction-words-check")
            try holder.remove()
            defer { try? holder.remove() }
            let store = MobileStore(deviceKey: holder)
            try #require(store.pending == nil, "the simulator holds a request of its own")
            defer { Self.clearOutbox() }
            store.addressText = address
            await store.connect()
            try #require(store.canWrite && store.canChat(with: "vps"))
            /// A correction of the item with these words, which the hub refuses: it waits in the chat with its Discard.
            let refuse: @MainActor (String, MobileChatItem) async throws -> Void = { words, item in
                hub.refusesMessages = true
                defer { hub.refusesMessages = false }
                store.beginCorrection(item, in: "manager")
                store.correctionText = words
                await store.sendCorrection(in: "manager")
                try await Self.until { !store.sending }
                try #require(store.pending?.refusal != nil, "the hub took the correction")
            }
            /// A newer message of this phone, which came another way, and the chat's page that sees it.
            let newerMessage: @MainActor (String) async throws -> Void = { words in
                hub.add(words, client: store.installation)
                await store.refresh()
                store.correctionMoved(in: "manager")
                try #require(store.correction == nil, "the newer message did not end the correction")
            }

            store.tab = .chats
            store.chatRoute = [.chat("manager")]
            store.setDraft("Is it live?", for: "manager")
            await store.send(to: "manager")
            try await Self.until { store.pending == nil && !store.sending }
            await store.refresh()
            let sent = try #require(store.correctable(in: "manager"), "the chat has no message of this phone")

            // a Correct in another chat: the open correction's changed words go into its own chat's draft
            store.beginCorrection(sent, in: "manager")
            store.correctionText = "Is it live now?"
            store.chatItems["vps"] = store.items(for: "manager")      // the same message, in a chat that the hub serves
            store.beginCorrection(sent, in: "vps")
            #expect(store.correction?.agent == "vps" && store.draft(for: "manager") == "Is it live now?",
                    "a Correct in another chat dropped the changed words of the open correction")
            // a second Correct of the message that the owner corrects keeps its words, and makes no draft
            store.correctionText = "Words for vps"
            store.beginCorrection(sent, in: "vps")
            #expect(store.correction?.text == "Words for vps" && store.draft(for: "vps").isEmpty,
                    "a second Correct of the same message dropped or moved its words")
            store.cancelCorrection()
            store.chatItems["vps"] = nil
            store.setDraft("", for: "manager")

            // a refused correction (the hub refuses each message now): the Discard gives its words back to its empty
            // field
            try await refuse("Is it live at last?", sent)
            store.discardRefused()
            #expect(store.pending == nil && store.correctionText == "Is it live at last?",
                    "the Discard gave the refused words back to no field")
            store.cancelCorrection()

            // a refused correction, then Cancel and a new Correct: the Discard gives the refused words to the field,
            // which holds only the message's own words
            try await refuse("Is it live today?", sent)
            store.cancelCorrection()
            store.beginCorrection(sent, in: "manager")
            store.discardRefused()
            #expect(store.pending == nil && store.correctionText == "Is it live today?",
                    "the Discard after a Cancel and a new Correct gave the refused words back nowhere")
            store.cancelCorrection()

            // with `edit_in_place` the bubble shows the refused words in place while they wait, and a Correct there
            // starts from them: they are the owner's words. While the Outbox holds them, a Correct elsewhere makes no
            // second copy; after the Discard, it keeps them in the chat's draft.
            try await refuse("Is it live, really?", sent)
            store.cancelCorrection()
            let shown = try #require(MobileStore.edit(store.items(for: "manager"), message: sent.key,
                                                      to: "Is it live, really?").first { $0.key == sent.key })
            store.beginCorrection(shown, in: "manager")
            #expect(store.correctionText == "Is it live, really?", "the field did not start from the bubble's words")
            store.chatItems["vps"] = store.items(for: "manager")
            store.beginCorrection(sent, in: "vps")
            #expect(store.draft(for: "manager").isEmpty, "words that still wait in the Outbox went to the draft too")
            store.cancelCorrection()
            store.beginCorrection(shown, in: "manager")
            store.discardRefused()
            store.beginCorrection(sent, in: "vps")
            #expect(store.pending == nil && store.draft(for: "manager") == "Is it live, really?",
                    "the refused words of a bubble that showed them went as the message's own")
            store.cancelCorrection()
            store.chatItems["vps"] = nil
            store.setDraft("", for: "manager")

            // a refused correction, then a newer message of this phone (a link from the Share sheet) ends it: the
            // Discard gives its words to the chat's draft
            try await refuse("Is it live, then?", sent)
            try await newerMessage("A link from the Share sheet")
            store.discardRefused()
            #expect(store.pending == nil && store.draft(for: "manager") == "Is it live, then?",
                    "the Discard of a refused correction whose correction ended gave its words back nowhere")
            store.setDraft("", for: "manager")

            // the same, and the owner sends a new message with no Discard: the refused words stay in the draft
            try await refuse("A link, with my words", try #require(store.correctable(in: "manager")))
            try await newerMessage("Another link")
            store.setDraft("A new message", for: "manager")
            await store.send(to: "manager")
            try await Self.until { store.pending == nil && !store.sending }
            #expect(hub.messages.last == "A new message" && store.draft(for: "manager") == "A link, with my words",
                    "a new message sent over a refused correction dropped its words")
            store.setDraft("", for: "manager")
            // (the same words sent again as a message do not come back to the draft: they would go twice)
            await store.refresh()
            try await refuse("Same words", try #require(store.correctable(in: "manager")))
            try await newerMessage("A third link")
            store.setDraft("Same words", for: "manager")
            await store.send(to: "manager")
            try await Self.until { store.pending == nil && !store.sending }
            #expect(hub.messages.last == "Same words" && store.draft(for: "manager").isEmpty,
                    "the refused words that the owner sent as a message came back to the draft")

            // words that the owner types in the correction's field while it goes stay, in the chat's draft
            await store.refresh()
            store.beginCorrection(try #require(store.correctable(in: "manager")), in: "manager")
            store.correctionText = "A new message, corrected"
            hub.holdsReceipts = true
            let going = Task { await store.sendCorrection(in: "manager") }
            try await Self.until { hub.messages.last == "A new message, corrected" }
            store.correctionText = "And more words"
            hub.holdsReceipts = false
            hub.letGo()
            _ = await going.value
            try await Self.until { store.pending == nil && !store.sending }
            #expect(store.correction == nil && store.draft(for: "manager") == "And more words",
                    "the receipt of a correction dropped the words typed in its field while it went")
            store.setDraft("", for: "manager")

            // a new correction of the message over its refused one replaces it: the refused words make no draft
            await store.refresh()
            try await refuse("First try", try #require(store.correctable(in: "manager")))
            store.correctionText = "Second try"
            await store.sendCorrection(in: "manager")
            try await Self.until { store.pending == nil && !store.sending }
            #expect(hub.messages.last == "Second try" && store.draft(for: "manager").isEmpty,
                    "a refused correction that a new one replaced came back to the draft")
        } } }
    }

    /// **The bubble of a voice note in the sample fleet plays its sound** (`ChatPage.waitingBubble`, element 4 of the voice
    /// page): the sample refuses the message, so this bubble is the only one that it gets. The bug that this stops: after
    /// Send the sound is nowhere on the chat's page, so App Review cannot play what it recorded.
    @MainActor @Test("the refused voice note of the sample has its play line in its bubble, and a typed message has none",
                     .timeLimit(.minutes(1)))
    func aVoiceNotesBubbleInTheSample() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            try #require(store.pending == nil, "the simulator holds a request of its own")
            store.startSample()
            defer { store.leaveSample() }
            store.chatRoute = [.chat("wren")]
            await store.refresh()
            let window = CardWindow(ChatPage(store: store, agent: "wren"))
            defer { window.close() }
            let play = "Play the voice note"
            store.setDraft("Ship it on Monday.", for: "wren")
            await store.send(to: "wren")
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.labels.contains("Not sent: This is a sample.") && !window.labels.contains(play))
            store.setDraft("Ship it on Tuesday.", for: "wren")
            await store.stage(Data("the sound of a voice note".utf8), name: VoiceNote.name, mime: VoiceNote.mime,
                              for: MobileStore.stageKey(agent: "wren"))
            await store.send(to: "wren")
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.labels.contains(play), "the bubble has no play line")
            #expect(store.pending?.notSentLine == "Not sent: This is a sample.")
            // **The play line takes only what it needs** (`WordsOverSound`): the bubble of short words with their voice
            // note stands at the right, as wide as its words or its play line (its words about 100 points in from the
            // room's left edge, and 17 on the iPhone Duo, where the page has less room); a play line at the given width
            // filled every voice bubble's whole room, its words at that edge
            let words = try #require(window.labelled.first { $0.words == "Ship it on Tuesday." }, "no words drawn")
            #expect(words.frame.minX > 16 + ChatPage.bubbleRoom + 14 + 8,
                    "the voice bubble fills its room: \(words.frame)")
        }
    }

    /// **His message wraps in his bubble, and the chat stands within the screen** (`WordsOverSound`, the bubble's words
    /// and play line). The bug that this stops: his words with no voice note were measured on one line, as wide as
    /// they were long, so one message of his longer than a line made the whole chat wider than the phone, and its line
    /// over the page, its cards, the replies and the composer stood cut at both edges (the sample fleet's Fleet Manager
    /// chat, 1 December 2026, from the voice notes of 25 November).
    @MainActor @Test("a chat with a message of his longer than a line stands within the screen",
                     .timeLimit(.minutes(1)))
    func hisLongMessageStandsWithinTheScreen() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            store.startSample()
            defer { store.leaveSample() }
            store.chatRoute = [.chat("manager")]
            await store.refresh()
            let his = try #require(store.items(for: "manager").last { $0.kind == .message && !$0.text.isEmpty })
            // his words on one line are wider than his bubble's room in the window: the window less the column's
            // 16-point sides, the room at his bubble's left and the bubble's 14-point sides (`ChatPage.bubble`)
            let room = 402 - 32 - ChatPage.bubbleRoom - 28
            let line = (his.text as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .body)])
            try #require(line.width > room, "his message in the sample fits on one line: this check needs a longer one")
            let window = CardWindow(ChatPage(store: store, agent: "manager"))
            defer { window.close() }
            try await Self.until { window.labelled.contains { $0.words.contains(his.text) } }
            let shown = window.labelled
            // his words wrap in the room of his bubble: the narrowest element that holds them is his words' own
            let holding = shown.filter { $0.words.contains(his.text) }
            let words = try #require(holding.min { $0.frame.width < $1.frame.width }, "his message is not drawn")
            #expect(words.frame.width <= room + 0.5, "his words stand on one line: \(words.frame)")
            // and nothing of the chat stands past the screen's edges (the sample's chat has no code or table, whose
            // strip scrolls sideways)
            let width = window.window.bounds.width
            let past = shown.filter { $0.frame.minX < -0.5 || $0.frame.maxX > width + 0.5 }
            #expect(past.isEmpty, "past the screen's edges: \(past.map { "\($0.words) \($0.frame)" })")
        }
    }
}

extension SampleFleetTests {
    /// **A voice note's play line is never wider than the room that it is given** (`WordsOverSound`): where its own
    /// width is more, it takes the room, and its time stands smaller. The bug that this stops: a play line measured
    /// only at its own width, wider than a narrow bubble at a large text size, made the whole chat wider than the
    /// screen, as his words on one line did (1 December 2026).
    @MainActor @Test("a voice note's play line takes no more than its bubble's room", .timeLimit(.minutes(1)))
    func aPlayLineTakesNoMoreThanItsRoom() async throws {
        try await Self.withoutHub {
            let sound = MessageAttachment(id: 4, name: VoiceNote.name, mime: VoiceNote.mime, size: 4_000,
                                          sha256: String(repeating: "a", count: 64), created: 1_800_000_000)
            let bubble = UIHostingController(rootView: VoiceBubbleWords(text: "", sound: sound, store: MobileStore()))
            let any = CGFloat.greatestFiniteMagnitude
            let own = bubble.sizeThatFits(in: CGSize(width: any, height: any)).width
            let room = own - 8
            #expect(bubble.sizeThatFits(in: CGSize(width: room, height: any)).width <= room + 0.5)
        }
    }

    /// **A picture's tile is never wider than the room that it is given** (`ShrinkToRoom`): under his bubble's room on
    /// a 320-point screen (an iPhone mini with Display Zoom) it is as wide as that room, in its own shape. The bug that
    /// this stops: the tile's fixed 240 points made the whole chat wider than the screen there (the readers of 1
    /// December 2026).
    @MainActor @Test("a picture's tile is never wider than the room that it is given", .timeLimit(.minutes(1)))
    func aPictureTileFitsItsRoom() async throws {
        try await Self.withoutHub {
            let picture = MessageAttachment(id: 3, name: "photo.png", mime: "image/png", size: 4_000,
                                            sha256: String(repeating: "b", count: 64), created: 1_800_000_000)
            let gallery = UIHostingController(rootView: AttachmentGallery(store: MobileStore(), files: [picture]))
            let room = 320 - 32 - ChatPage.bubbleRoom
            let size = gallery.sizeThatFits(in: CGSize(width: room, height: .greatestFiniteMagnitude))
            #expect(size.width <= room + 0.5 && abs(size.height - room * 150 / 240) < 1, "the tile is \(size)")
        }
    }
}

extension SampleFleetTests {
    /// **The chats' drafts and the files that he picked belong to their generation** (`MobileStore.readSnapshot`,
    /// `composersPlace`, `forgetComposers`): at the first read of another generation they go, from memory, from the
    /// disk and with the files' bytes; a read of the same one keeps them, also at another form of the hub's address,
    /// and so does a first read with no record, as after an update from a build before it. The bugs that this stops:
    /// the files of an old item 7 stood in the new item 7's box and went with a Send, with the attachment numbers of the
    /// old generation; the same generation at another address (a new code link, the address typed another way) lost
    /// every draft and file (an Opus reader's probe of 22 November 2026).
    @MainActor @Test("a chat's draft and the files that he picked leave at a read of another generation, and stay at the same one",
                     .timeLimit(.minutes(1)))
    func composersLeaveWithTheirGeneration() async throws {
        try await Self.withoutHub { try await Self.keepingReadings { try await Self.keepingComposers {
                UserDefaults.standard.removeObject(forKey: "composersPlace")
                let hub = ChatHub()
                defer { hub.stop() }
                let address = try await hub.start()
                // A key of the check's own, which holds none: an enrolled phone's key is never touched.
                let holder = DeviceKey(account: "device-key-generation-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = MobileStore(deviceKey: holder)
                try #require(store.pending == nil, "the simulator holds a request of its own")
                store.addressText = address
                await store.connect()
                try #require(store.canWrite && store.snapshot?.db == "gen-chat")
                let chat = MobileStore.stageKey(agent: "manager"), card = MobileStore.stageKey(need: 7)
                defer { for composer in [chat, card] { for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) } } }
                let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
                    UIColor.systemTeal.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
                }
                store.setDraft("Ship it on Monday.", for: "manager")
                await store.stage(picture, name: "plan.png", mime: "image/png", for: chat)
                await store.stage(picture, name: "plan.png", mime: "image/png", for: card)
                try #require(store.readyFiles(for: chat) == [61] && store.readyFiles(for: card) == [61])
                let bytes = (store.stagedFiles(for: chat) + store.stagedFiles(for: card)).map {
                    Self.support.appendingPathComponent("staged").appendingPathComponent($0.requestID.uuidString.lowercased())
                }
                try #require(bytes.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

                // a first read with no record, as after an update from a build before it, keeps what was there before it
                UserDefaults.standard.removeObject(forKey: "composersPlace")
                let restarted = MobileStore(deviceKey: holder)
                await restarted.refresh()
                try #require(restarted.snapshot?.db == "gen-chat")
                #expect(restarted.draft(for: "manager") == "Ship it on Monday.", "a first read with no record took a draft")
                #expect(restarted.readyFiles(for: chat) == [61] && restarted.readyFiles(for: card) == [61],
                        "a first read with no record took the files")

                // a visit to the sample fleet and back keeps them, and a draft that looks like a key, in memory only
                let key = "Use this one: " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)
                store.setDraft(key, for: "wren")
                store.startSample()
                try await Self.until { store.sample && store.lastRead != nil }
                store.leaveSample()
                try await Self.until { !store.sample && store.lastRead != nil && store.snapshot?.db == "gen-chat" }
                try #require(!store.sample && store.snapshot?.db == "gen-chat")
                #expect(store.draft(for: "manager") == "Ship it on Monday.", "a visit to the sample took a draft")
                #expect(store.readyFiles(for: chat) == [61] && store.readyFiles(for: card) == [61]
                        && bytes.allSatisfy { FileManager.default.fileExists(atPath: $0.path) },
                        "a visit to the sample took the files")
                #expect(store.draft(for: "wren") == key, "a visit to the sample took a draft that looks like a key")

                // a read of the same generation keeps them
                await store.refresh()
                #expect(store.draft(for: "manager") == "Ship it on Monday.")
                #expect(store.readyFiles(for: chat) == [61] && store.readyFiles(for: card) == [61])
                // so does the same generation at another form of the hub's address
                try #require(address.contains("127.0.0.1"))
                store.addressText = address.replacingOccurrences(of: "127.0.0.1", with: "localhost")
                await store.connect()
                try #require(store.hub.host == "localhost" && store.snapshot?.db == "gen-chat")
                #expect(store.draft(for: "manager") == "Ship it on Monday.", "the same generation lost its draft")
                #expect(store.readyFiles(for: chat) == [61] && store.readyFiles(for: card) == [61],
                        "the same generation lost its files")

                // the first read of another generation: they go, from memory, from the disk and with their bytes
                hub.database = "gen-new"
                await store.refresh()
                try #require(store.snapshot?.db == "gen-new")
                #expect(store.draft(for: "manager").isEmpty, "a chat's draft of the old generation stays")
                #expect(store.stagedFiles(for: chat).isEmpty && store.stagedFiles(for: card).isEmpty,
                        "a file of the old generation stays in its box")
                #expect(!bytes.contains { FileManager.default.fileExists(atPath: $0.path) })
                let next = MobileStore(deviceKey: holder)
                #expect(next.draft(for: "manager").isEmpty && next.stagedFiles(for: chat).isEmpty
                        && next.stagedFiles(for: card).isEmpty)
                // what he writes in the new generation stays at its next read
                store.setDraft("Then tell the customer.", for: "manager")
                await store.refresh()
                #expect(store.draft(for: "manager") == "Then tell the customer.")
        } } }
    }

    /// **A read of another generation stops an upload of the old one** (`MobileStore.forgetComposers`; the readers of
    /// 26 November 2026). The bug that this stops: the old upload went on for minutes, and its number named a file of
    /// a hub that this phone no longer reads.
    @MainActor @Test("a read of another generation stops an upload of the old one", .timeLimit(.minutes(1)))
    func aNewGenerationStopsAnOldUpload() async throws {
        try await Self.withoutHub { try await Self.keepingReadings { try await Self.keepingComposers {
                UserDefaults.standard.removeObject(forKey: "composersPlace")
                let hub = ChatHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let holder = DeviceKey(account: "device-key-generation-upload-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = MobileStore(deviceKey: holder)
                try #require(store.pending == nil, "the simulator holds a request of its own")
                store.addressText = address
                await store.connect()
                try #require(store.canWrite && store.snapshot?.db == "gen-chat")
                let chat = MobileStore.stageKey(agent: "manager")
                defer { for file in store.stagedFiles(for: chat) { store.removeStaged(file, for: chat) } }
                let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
                    UIColor.systemYellow.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
                }
                hub.holdsFiles = true
                let staging = Task { await store.stage(picture, name: "old.png", mime: "image/png", for: chat) }
                try await Self.until { hub.uploads == 1 }
                hub.database = "gen-new"
                await store.refresh()
                try #require(store.snapshot?.db == "gen-new")
                for _ in 0..<150 where !store.uploading.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                #expect(store.uploading.isEmpty, "the upload of the old generation went on")
                #expect(store.stagedFiles(for: chat).isEmpty && store.fileError == nil)
                hub.letGo()
                await staging.value
        } } }
    }

    /// **A new generation while a file goes up again before a send sends nothing** (`MobileStore.freshFiles`; the
    /// readers of 26 November 2026). The bug that this stops: the words of the old generation went into the new one
    /// with no file, to the agent of the same name there.
    @MainActor @Test("a new generation while a file goes up again before a send sends nothing", .timeLimit(.minutes(1)))
    func aNewGenerationDuringAReuploadSendsNothing() async throws {
        try await Self.withoutHub { try await Self.keepingReadings { try await Self.keepingComposers {
                UserDefaults.standard.removeObject(forKey: "composersPlace")
                let hub = ChatHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let holder = DeviceKey(account: "device-key-generation-send-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = MobileStore(deviceKey: holder)
                try #require(store.pending == nil, "the simulator holds a request of its own")
                store.addressText = address
                await store.connect()
                try #require(store.canWrite && store.snapshot?.db == "gen-chat")
                let chat = MobileStore.stageKey(agent: "manager")
                defer { for file in store.stagedFiles(for: chat) { store.removeStaged(file, for: chat) } }
                hub.filesCreated = 1_800_000_000 - 3 * 3600     // three hours before the hub's read
                await store.stage(Data("A plan of the check.\n".utf8), name: "plan.txt", mime: "text/plain", for: chat)
                try #require(store.readyFiles(for: chat) == [61])
                store.setDraft("Ship it on Monday.", for: "manager")
                hub.holdsFiles = true
                let sending = Task { await store.send(to: "manager") }
                try await Self.until { hub.uploads == 2 }
                hub.database = "gen-new"
                await store.refresh()
                try #require(store.snapshot?.db == "gen-new")
                hub.letGo()
                await sending.value
                #expect(hub.messages.isEmpty, "the old generation's words went into the new one")
        } } }
    }

    /// **A move to another hub stops an upload to the hub of before** (`MobileStore.use`, as the Mac's `connect`; the
    /// readers of 26 November 2026). The bug that this stops: the upload went on for minutes to a hub that the phone
    /// no longer reads.
    @MainActor @Test("a move to another hub stops an upload to the hub of before", .timeLimit(.minutes(1)))
    func aMoveToAnotherHubStopsAnUpload() async throws {
        try await Self.withoutHub { try await Self.keepingReadings { try await Self.keepingComposers {
                UserDefaults.standard.removeObject(forKey: "composersPlace")
                let first = ChatHub(), second = ChatHub()
                defer { first.stop(); second.stop() }
                let address = try await first.start()
                let other = try await second.start()
                let holder = DeviceKey(account: "device-key-hub-move-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = MobileStore(deviceKey: holder)
                try #require(store.pending == nil, "the simulator holds a request of its own")
                store.addressText = address
                await store.connect()
                try #require(store.canWrite)
                let chat = MobileStore.stageKey(agent: "manager")
                defer { for file in store.stagedFiles(for: chat) { store.removeStaged(file, for: chat) } }
                first.holdsFiles = true
                let staging = Task {
                    await store.stage(Data("A note for the first hub.\n".utf8), name: "note.txt", mime: "text/plain",
                                      for: chat)
                }
                try await Self.until { first.uploads == 1 }
                store.addressText = other
                await store.connect()
                for _ in 0..<150 where !store.uploading.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                #expect(store.uploading.isEmpty, "the upload to the hub of before went on")
                #expect(second.uploads == 0, "a file of the hub of before went up to the new one")
                first.letGo()
                await staging.value
        } } }
    }

    /// Runs `body` and puts back the chats' drafts, the staged files and their generation's record, as this phone had
    /// them.
    @MainActor private static func keepingComposers(_ body: () async throws -> Void) async throws {
        let kept = ["agentDrafts", "stagedFiles", "composersPlace"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer {
            for (name, value) in kept {
                if let value { UserDefaults.standard.set(value, forKey: name) }
                else { UserDefaults.standard.removeObject(forKey: name) }
            }
        }
        try await body()
    }
}

/// How often a share sheet closed itself (`ShareModel`'s `finish`).
@MainActor private final class SheetCloses { var count = 0 }

extension SampleFleetTests {
    /// **Shared words that look like a key wait for his choice in the share sheet** (`ShareModel.send(to:keeping:)`,
    /// `edited`; the owner, 22 November 2026: "Keep it, as on the Mac"), as in the app's chat: nothing is sent and the
    /// sheet stays; a Keep it of words that he changed since sends nothing and asks again; his Keep it sends exactly
    /// those words, once, and the sheet closes; plain words go at once. The bug that this stops: a key in a text that he
    /// shared from any app went to the agent's chat in clear text.
    @MainActor @Test("the share sheet holds shared words that look like a key for Keep it, and plain words go at once",
                     .timeLimit(.minutes(1)))
    func theShareSheetHoldsAKey() async throws {
        let hub = ChatHub()
        defer { hub.stop() }
        let address = try await hub.start()
        // A key of the check's own, which holds none, and a roster of the check's own: the phone's are never touched.
        let holder = DeviceKey(account: "device-key-share-check")
        try holder.remove()
        defer { try? holder.remove() }
        let roster = SharedRoster(hub: try MobileClient.address(address), installation: "founderizer-ios/1/share-check",
                                  snapshot: nil, features: [])
        let closes = SheetCloses()
        let sheet = ShareModel(roster: roster, deviceKey: holder, finish: { closes.count += 1 }, cancel: {})
        await sheet.take([])
        let key = "Use this one: " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)

        // shared words with a key wait: nothing goes, the sheet stays, and the words stay in the field
        sheet.text = key + "\n"
        await sheet.send(to: "manager")
        let held = try #require(sheet.keyHold, "the sheet shows no line about the key")
        #expect(held == ShareModel.KeyHold(agent: "manager", words: key + "\n"))
        #expect(hub.messages.isEmpty && closes.count == 0 && sheet.text == key + "\n")
        // an edit of the field ends the line, and a Keep it of the old words sends nothing: the new words wait
        sheet.text = key + "\nfor the shop"
        sheet.edited(sheet.text)
        #expect(sheet.keyHold == nil)
        await sheet.send(to: "manager", keeping: held)
        let again = try #require(sheet.keyHold, "the sheet shows no line about the key")
        #expect(again.words == key + "\nfor the shop" && hub.messages.isEmpty && closes.count == 0)
        // Keep it: exactly those words go, once, and the sheet closes
        await sheet.send(to: "manager", keeping: again)
        #expect(hub.messages == [key + "\nfor the shop"] && closes.count == 1 && sheet.keyHold == nil)
        await sheet.send(to: "manager", keeping: again)
        #expect(hub.messages.count == 1 && closes.count == 1, "a Keep it sent its words twice")

        // plain words go at once, from a new sheet
        let plain = ShareModel(roster: roster, deviceKey: holder, finish: { closes.count += 1 }, cancel: {})
        await plain.take([])
        plain.text = "https://example.com/post\nRead this one.\n"
        await plain.send(to: "manager")
        #expect(plain.keyHold == nil && closes.count == 2)
        #expect(hub.messages == [key + "\nfor the shop", "https://example.com/post\nRead this one."])
    }

    /// A share sheet of the check on `address`, with a key holder of its own that holds none, and the counts of its
    /// two ends: the hub's answer (`finish`) and his Close (`cancel`).
    @MainActor private static func shareSheet(_ address: String, holder: DeviceKey) throws
        -> (sheet: ShareModel, finishes: SheetCloses, leaves: SheetCloses) {
        let roster = SharedRoster(hub: try MobileClient.address(address), installation: "founderizer-ios/1/share-check",
                                  snapshot: nil, features: [])
        let finishes = SheetCloses(), leaves = SheetCloses()
        let sheet = ShareModel(roster: roster, deviceKey: holder, finish: { finishes.count += 1 },
                               cancel: { leaves.count += 1 })
        return (sheet, finishes, leaves)
    }

    /// **Close stops the share sheet's files at once, and nothing more goes** (`ShareModel.cancel`; the readers of 26
    /// November 2026). The bug that this stops: Close and Cancel stood disabled while a message went, and a file of it
    /// has minutes on a slow link (`MessageAttachment.fileWhole`), so he could not leave the sheet. While it sends, the
    /// sheet holds time to send (`SendTime`), so iOS does not stop it as soon as he leaves it.
    @MainActor @Test("Close stops the share sheet's files at once, and nothing more goes", .timeLimit(.minutes(1)))
    func closeStopsTheShareSheetsFiles() async throws {
        let hub = ChatHub()
        defer { hub.stop() }
        let address = try await hub.start()
        let holder = DeviceKey(account: "device-key-share-close-check")
        try holder.remove()
        defer { try? holder.remove() }
        let (sheet, finishes, leaves) = try Self.shareSheet(address, holder: holder)
        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID().uuidString).pdf")
        try Data("%PDF-1.4 a plan of the check".utf8).write(to: pdf)
        defer { try? FileManager.default.removeItem(at: pdf) }
        let item = NSExtensionItem()
        item.attachments = [try #require(NSItemProvider(contentsOf: pdf))]
        await sheet.take([item])
        try #require(sheet.files.count == 1, "the sheet took no file")
        sheet.text = "Read this plan.\n"
        hub.holdsFiles = true
        let going = Task { await sheet.send(to: "manager") }
        try await Self.until { hub.uploads == 1 && sheet.holdsSendTime }
        #expect(sheet.sending && sheet.holdsSendTime, "the sheet holds no time to send")
        sheet.cancel()
        #expect(leaves.count == 1, "Close did not close the sheet while its file went up")
        for _ in 0..<150 where sheet.sending { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!sheet.sending, "the send went on after Close")
        try await Self.until { !sheet.holdsSendTime }
        #expect(!sheet.holdsSendTime, "the sheet kept its time to send after the send ended")
        hub.letGo()
        await going.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(hub.messages.isEmpty && finishes.count == 0, "a message went after Close")
    }

    /// **Close while the message itself goes waits for the hub's answer, and the sheet ends with it** (the readers of
    /// 26 November 2026). The bug that this stops: a stop of the message's own request said nothing while the hub
    /// could have the message already, so he shared it again and the agent got two.
    @MainActor @Test("Close while the message goes waits for the hub's answer, and the sheet ends with it",
                     .timeLimit(.minutes(1)))
    func closeWaitsForTheMessagesAnswer() async throws {
        let hub = ChatHub()
        defer { hub.stop() }
        let address = try await hub.start()
        let holder = DeviceKey(account: "device-key-share-close-check")
        try holder.remove()
        defer { try? holder.remove() }
        let (sheet, finishes, leaves) = try Self.shareSheet(address, holder: holder)
        await sheet.take([])
        sheet.text = "Read this one.\n"
        hub.holdsReceipts = true
        let going = Task { await sheet.send(to: "manager") }
        try await Self.until { hub.messages.count == 1 }
        sheet.cancel()
        #expect(leaves.count == 0 && sheet.sending, "Close stopped the message on its way, which the hub may have")
        hub.letGo()
        await going.value
        #expect(finishes.count == 1 && leaves.count == 0, "the sheet did not end with the hub's answer")
        #expect(hub.messages == ["Read this one."])
    }

    /// **Close while the message goes, and no confirmation: the sheet stays with its line, and his next Close ends it**
    /// (`ShareModel.cancel`; the readers of 26 November 2026). The bug that this stops: the sheet closed with no word
    /// when the message's answer did not come, so he shared it again and the agent got two.
    @MainActor @Test("Close while the message goes and no confirmation keeps the sheet with its line",
                     .timeLimit(.minutes(1)))
    func closeWithNoConfirmationKeepsTheSheet() async throws {
        let hub = ChatHub()
        defer { hub.stop() }
        let address = try await hub.start()
        let holder = DeviceKey(account: "device-key-share-close-check")
        try holder.remove()
        defer { try? holder.remove() }
        let (sheet, finishes, leaves) = try Self.shareSheet(address, holder: holder)
        await sheet.take([])
        sheet.text = "Read this one.\n"
        hub.holdsReceipts = true
        let going = Task { await sheet.send(to: "manager") }
        try await Self.until { hub.messages.count == 1 }
        sheet.cancel()
        hub.dropHeld()
        await going.value
        #expect(leaves.count == 0 && finishes.count == 0, "the sheet closed with no word of its message")
        #expect(sheet.note?.words == "Your hub did not confirm it. Sending it again does not send it twice.")
        sheet.cancel()
        #expect(leaves.count == 1, "his next Close did not end the sheet")
    }

    /// **The sheet's request ends once** (`ShareModel.end`): a Close after the hub's answer ends nothing more. The bug
    /// that this stops: a sheet that iOS completed was also cancelled, or the other way round.
    @MainActor @Test("a Close after the hub's answer ends the share sheet's request no second time", .timeLimit(.minutes(1)))
    func aCloseAfterTheAnswerEndsNothing() async throws {
        let hub = ChatHub()
        defer { hub.stop() }
        let address = try await hub.start()
        let holder = DeviceKey(account: "device-key-share-close-check")
        try holder.remove()
        defer { try? holder.remove() }
        let (sheet, finishes, leaves) = try Self.shareSheet(address, holder: holder)
        await sheet.take([])
        sheet.text = "Read this one.\n"
        await sheet.send(to: "manager")
        try #require(finishes.count == 1, "the hub did not confirm the message")
        sheet.cancel()
        #expect(leaves.count == 0 && finishes.count == 1, "a Close after the hub's answer ended the request again")
    }

    /// A file of the check for the share sheet: a PDF that `take` reads as a shared file. The caller removes `url`.
    @MainActor private static func sharedPDF() throws -> (item: NSExtensionItem, url: URL) {
        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID().uuidString).pdf")
        try Data("%PDF-1.4 a plan of the check".utf8).write(to: pdf)
        let item = NSExtensionItem()
        item.attachments = [try #require(NSItemProvider(contentsOf: pdf))]
        return (item, pdf)
    }

    /// **The share sheet's Close is on, and a swipe closes the sheet, while its files go up; the sheet holds a swipe
    /// only while its message itself goes** (`ShareCloseButton`, `ShareViewController`; the readers of 26 November
    /// 2026). The bugs that this stops: Close disabled and the sheet held (`isModalInPresentation`) while a file went,
    /// which is minutes on a slow link; and a swipe while the message went, which took the sheet away with no line when
    /// the hub did not confirm. The check draws the button alone, as the agents' page holds it in its bar.
    @MainActor @Test("the share sheet holds a swipe only while its message goes, and its Close is on while files go",
                     .timeLimit(.minutes(1)))
    func theShareSheetHoldsASwipeOnlyWhileItsMessageGoes() async throws {
        let hub = ChatHub()
        defer { hub.stop() }
        let address = try await hub.start()
        let holder = DeviceKey(account: "device-key-share-close-check")
        try holder.remove()
        defer { try? holder.remove() }
        let (sheet, finishes, _) = try Self.shareSheet(address, holder: holder)
        let controller = ShareViewController(model: sheet)
        controller.loadViewIfNeeded()
        let window = CardWindow(ShareCloseButton(model: sheet))
        defer { window.close() }
        let (item, pdf) = try Self.sharedPDF()
        defer { try? FileManager.default.removeItem(at: pdf) }
        await sheet.take([item])
        sheet.text = "Read this plan.\n"
        hub.holdsFiles = true
        hub.holdsReceipts = true
        let going = Task { await sheet.send(to: "manager") }
        try await Self.until { hub.uploads == 1 }
        try await Self.until { window.parts["share-close"] != nil }
        let close = try #require(window.parts["share-close"], "the sheet shows no Close")
        #expect(sheet.sending)
        #expect(!close.accessibilityTraits.contains(.notEnabled), "Close is off while a file goes up")
        #expect(!controller.isModalInPresentation, "a swipe cannot close the sheet while a file goes up")
        hub.letGo()
        try await Self.until { hub.messages.count == 1 && controller.isModalInPresentation }
        #expect(controller.isModalInPresentation, "a swipe can close the sheet while its message goes")
        hub.letGo()
        await going.value
        try await Self.until { !controller.isModalInPresentation }
        #expect(finishes.count == 1 && !controller.isModalInPresentation, "the sheet still holds after the hub's answer")
    }

    /// **A swipe while a file goes up stops the send, and nothing more goes** (`ShareViewController`'s
    /// `presentationControllerDidDismiss`; the readers of 26 November 2026). The bug that this stops: the sheet went
    /// away and its send went on, so a message went that he had closed.
    @MainActor @Test("a swipe while a file goes up stops the share sheet's send", .timeLimit(.minutes(1)))
    func aSwipeWhileAFileGoesUpStopsTheSend() async throws {
        let hub = ChatHub()
        defer { hub.stop() }
        let address = try await hub.start()
        let holder = DeviceKey(account: "device-key-share-swipe-check")
        try holder.remove()
        defer { try? holder.remove() }
        let (sheet, finishes, leaves) = try Self.shareSheet(address, holder: holder)
        let controller = ShareViewController(model: sheet)
        controller.loadViewIfNeeded()
        let (item, pdf) = try Self.sharedPDF()
        defer { try? FileManager.default.removeItem(at: pdf) }
        await sheet.take([item])
        sheet.text = "Read this plan.\n"
        hub.holdsFiles = true
        let going = Task { await sheet.send(to: "manager") }
        try await Self.until { hub.uploads == 1 }
        controller.presentationControllerDidDismiss(UIPresentationController(presentedViewController: controller,
                                                                             presenting: nil))
        #expect(leaves.count == 1, "the swipe did not end the sheet")
        for _ in 0..<150 where sheet.sending { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!sheet.sending, "the send went on after the swipe")
        hub.letGo()
        await going.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(hub.messages.isEmpty && finishes.count == 0, "a message went after the swipe")
    }

    /// **The line about too many shared files is a state of its own, which goes when he takes a file out, and his Close
    /// ends the sheet once** (`ShareModel.TakeNote`, `Ending`, #189). The bug that this stops: the line went by its
    /// English words ("A message carries"), so a change of those words, or another language, left it for good.
    @MainActor @Test("the share sheet's line about too many files goes when he takes one out", .timeLimit(.minutes(1)))
    func theShareSheetsLineAboutTooManyFilesGoes() async throws {
        let (sheet, _, leaves) = try Self.shareSheet("http://127.0.0.1:1", holder: DeviceKey(account: "device-key-share-files-check"))
        var shared: [NSExtensionItem] = [], places: [URL] = []
        defer { for place in places { try? FileManager.default.removeItem(at: place) } }
        for _ in 0...MessageAttachment.perMessage {
            let (item, url) = try Self.sharedPDF()
            shared.append(item)
            places.append(url)
        }
        await sheet.take(shared)
        #expect(sheet.files.count == MessageAttachment.perMessage && sheet.intake == .taken(.tooMany))
        #expect(sheet.note?.words == ShareModel.TakeNote.tooMany.words)
        sheet.remove(try #require(sheet.files.first))
        #expect(sheet.intake == .taken(nil) && sheet.note == nil, "the line stayed after he took a file out")
        let copies = sheet.files.map(\.place)
        sheet.cancel()
        sheet.cancel()
        #expect(leaves.count == 1 && sheet.ending == .closed && !sheet.canSend)
        #expect(copies.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }, "a shared file's copy stayed")
    }
}

/// **A hub with three requests of pictures, and one with none** (owner feature `need_pictures`, owner API 1.285): request
/// 7 has three options and a picture for each, request 8 three options and two pictures, request 9 three options that
/// combine (`multi`) and a picture for each, and request 10 three options that combine and no picture. It gives each
/// picture's bytes and takes an answer to each request with the hub's receipt, and it keeps the body of each answer
/// and the number of each picture that was read, in order. While `holdsPictures` is set,
/// it holds the bytes of each picture, and while `holdsAnswers` is set its receipt of each answer, until `release`.
/// While `failsReads` is set it fails each read of the fleet with 502, as a proxy whose hub went away.
private final class PictureHub: LoopbackHub, @unchecked Sendable {
    /// Three small pictures, one colour each, drawn here: no photo, logo or name.
    static let pictures: [Data] = [UIColor.brown, UIColor.orange, UIColor.systemTeal].map { colour in
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            colour.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }
    static let ids = [71, 72, 73]
    private var bodies: [(path: String, body: [String: Any])] = []
    private var pictureReads: [Int] = []
    private var picturesHeld = false
    private var answersHeld = false
    private var readsFail = false
    private var held: [(connection: NWConnection, reply: Data)] = []

    init() { super.init(label: "founderizer.check.picture-hub") }

    /// The answers that came, by route, in order.
    var answers: [(path: String, body: [String: Any])] { lock.withLock { bodies } }
    /// The number of each picture that the phone read, in the order that the reads came.
    var reads: [Int] { lock.withLock { pictureReads } }
    var holdsPictures: Bool {
        get { lock.withLock { picturesHeld } }
        set { lock.withLock { picturesHeld = newValue } }
    }
    var holdsAnswers: Bool {
        get { lock.withLock { answersHeld } }
        set { lock.withLock { answersHeld = newValue } }
    }
    var failsReads: Bool {
        get { lock.withLock { readsFail } }
        set { lock.withLock { readsFail = newValue } }
    }

    /// The bytes and receipts that it holds go, and it holds nothing more.
    func release() {
        let going = lock.withLock { () -> [(connection: NWConnection, reply: Data)] in
            picturesHeld = false
            answersHeld = false
            defer { held = [] }
            return held
        }
        for (connection, reply) in going { send(reply, on: connection) }
    }

    override func answer(_ request: Request, on connection: NWConnection) {
        note("\(request.method) \(request.path)")
        switch (request.method, request.path) {
        case ("GET", "/ui/mobile"):
            if failsReads { return send(Self.reply(502, #"{"error": "bad gateway"}"#), on: connection) }
            send(Self.reply(200, Self.fleet), on: connection)
        case ("GET", let path) where path.hasPrefix("/ui/attachments/"):
            guard let id = Int(path.dropFirst("/ui/attachments/".count)), let index = Self.ids.firstIndex(of: id) else {
                return send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
            }
            let bytes = Self.pictures[index]
            let head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(bytes.count)\r\n"
                + "Connection: close\r\n\r\n"
            let holds = lock.withLock { pictureReads.append(id); return picturesHeld }
            reply(Data(head.utf8) + bytes, on: connection, holds: holds)
        case ("POST", "/ui/needs/7"), ("POST", "/ui/needs/8"), ("POST", "/ui/needs/9"), ("POST", "/ui/needs/10"):
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            let holds = lock.withLock { bodies.append((request.path, fields)); return answersHeld }
            let receipt: [String: Any] = ["ok": true, "request_id": fields["request_id"] as? String ?? "",
                                          "client": request.headers["x-fleet-client"] ?? "", "event_id": 101,
                                          "created": 1_800_000_100, "replayed": false]
            let body = (try? JSONSerialization.data(withJSONObject: receipt)).map { String(decoding: $0, as: UTF8.self) }
            reply(Self.reply(200, body ?? "{}"), on: connection, holds: holds)
        default:
            send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
    }

    /// The reply goes now, or waits for `release`.
    private func reply(_ data: Data, on connection: NWConnection, holds: Bool) {
        let now = lock.withLock { () -> Bool in
            // (a release between the hold's read and this line lets it go now)
            guard holds, picturesHeld || answersHeld else { return true }
            held.append((connection, data))
            return false
        }
        if now { send(data, on: connection) }
    }

    /// One picture as the hub gives it with an item.
    private static func picture(_ index: Int) -> [String: Any] {
        ["id": ids[index], "name": "ad-\(index + 1).png", "mime": "image/png", "size": pictures[index].count,
         "sha256": MessageAttachment.digest(pictures[index]), "created": 1_799_999_000, "kept": NSNull()]
    }

    /// The hub's compact read: requests 7, 8, 9 and 10, all of the manager's.
    private static let fleet: String = {
        let options = ["Dark, the bottle", "Orange, big words", "Blue, the morning"]
        func card(_ id: Int, pictures: [[String: Any]], multi: Bool = false) -> [String: Any] {
            ["id": id, "by": "manager", "title": "Pick the ad for the launch", "why": "Three versions of the launch ad.",
             "todo": "", "raised": 1_799_999_000 + id, "answer": NSNull(), "answered": NSNull(), "options": options,
             "pictures": pictures, "multi": multi]
        }
        let fleet: [String: Any] = [
            "schema_version": 1, "db": "gen-pictures", "time": 1_800_000_000,
            "ui_features": ["mobile", "need_options", "need_pictures"], "agents": [],
            "needs": [card(7, pictures: (0..<3).map(picture)), card(8, pictures: (0..<2).map(picture)),
                      card(9, pictures: (0..<3).map(picture), multi: true), card(10, pictures: [], multi: true)],
            "tasks": [], "recent": [], "holds": [], "outcomes": [],
        ]
        return (try? JSONSerialization.data(withJSONObject: fleet)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }()
}

/// **A request's card of the app in a window of the check**, with each of its parts as VoiceOver finds it: the check
/// presses a part as VoiceOver does (`accessibilityActivate`), which runs that part's own action, and reads which parts
/// the card has by their identifiers, and their state by their traits. Each test closes its window (`close`).
@MainActor private final class CardWindow {
    let window: UIWindow

    /// **SwiftUI gives its views' parts to an accessibility client only while accessibility is on**: in a test process
    /// nothing turns it on, and the card had no part at all. The system's own switches for an automation client turn it
    /// on (as KIF does) while a window of a check stands, and `close` turns them off again: a test host that ended
    /// before its exit left them on in the simulator.
    private static func accessibility(_ on: Bool) {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        guard let library = dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW)
                ?? dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW) else { return }
        for name in ["_AXSSetAutomationEnabled", "_AXSApplicationAccessibilitySetEnabled"] {
            if let set = dlsym(library, name) { unsafeBitCast(set, to: (@convention(c) (Int32) -> Void).self)(on ? 1 : 0) }
        }
    }

    init(_ card: some View) {
        Self.accessibility(true)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 1600)
        window.rootViewController = UIHostingController(rootView: card)
        window.isHidden = false
        window.layoutIfNeeded()
    }

    /// Every element under the window that names an identifier, by it.
    var parts: [String: NSObject] {
        var found: [String: NSObject] = [:]
        for next in elements {
            // (SwiftUI's parts answer the identifier's message, and are no UIAccessibilityIdentification)
            let selector = NSSelectorFromString("accessibilityIdentifier")
            let named = next.responds(to: selector) ? next.perform(selector)?.takeUnretainedValue() as? String : nil
            if let id = named, !id.isEmpty { found[id] = next }
        }
        return found
    }

    /// The actions "Copy …" of each element under the window that has one, in each element's order: VoiceOver's copy
    /// of a request's values (`CardValueWords`).
    var copies: [[UIAccessibilityCustomAction]] {
        elements.compactMap { element in
            let copies = (element.accessibilityCustomActions ?? []).filter { $0.name.hasPrefix("Copy ") }
            return copies.isEmpty ? nil : copies
        }
    }

    /// Every element under the window, the window first.
    private var elements: [NSObject] {
        var found: [NSObject] = []
        var waiting: [NSObject] = [window]
        var seen = Set<ObjectIdentifier>()
        while let next = waiting.popLast() {
            guard seen.insert(ObjectIdentifier(next)).inserted else { continue }
            found.append(next)
            if let view = next as? UIView { waiting += view.subviews }
            if let children = next.accessibilityElements as? [NSObject] {
                waiting += children
            } else {
                let count = next.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    waiting += (0..<count).compactMap { next.accessibilityElement(at: $0) as? NSObject }
                }
            }
        }
        return found
    }

    /// The words of every element under the window that has some, as VoiceOver reads them.
    var labels: [String] { elements.compactMap { $0.accessibilityLabel }.filter { !$0.isEmpty } }

    /// Every element under the window that has words, with where it stands, as VoiceOver finds it.
    var labelled: [(words: String, frame: CGRect)] {
        elements.compactMap { element in
            guard let words = element.accessibilityLabel, !words.isEmpty else { return nil }
            return (words, element.accessibilityFrame)
        }
    }

    /// Where the part with this identifier stands, as VoiceOver finds it.
    func frame(of id: String) -> CGRect? { parts[id]?.accessibilityFrame }

    /// Presses the part with this identifier, as VoiceOver does: true when it took the press.
    func press(_ id: String) -> Bool { parts[id]?.accessibilityActivate() == true }

    /// The names of VoiceOver's actions of the part with this identifier, in their order.
    func actions(of id: String) -> [String] { (parts[id]?.accessibilityCustomActions ?? []).map(\.name) }

    /// Runs the action of this name of the part with this identifier, as VoiceOver does: true when it took it.
    func perform(_ name: String, of id: String) -> Bool {
        guard let action = parts[id]?.accessibilityCustomActions?.first(where: { $0.name == name }) else { return false }
        return Self.perform(action)
    }

    /// Runs an action of an element as VoiceOver does: true when it took it.
    static func perform(_ action: UIAccessibilityCustomAction) -> Bool {
        if let handler = action.actionHandler { return handler(action) }
        guard let target = action.target as? NSObject else { return false }
        _ = target.perform(action.selector, with: action)
        return true
    }

    /// The part with this identifier has this trait now (a tick `.selected`, a Send that takes no press `.notEnabled`).
    func has(_ id: String, _ trait: UIAccessibilityTraits) -> Bool { parts[id]?.accessibilityTraits.contains(trait) == true }

    /// The picture that a press opened stands at full screen over the card.
    var opened: Bool { window.rootViewController?.presentedViewController != nil }

    func close() {
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        Self.accessibility(false)
    }

    /// **A picture of the card as it draws now, for a person's look**, as a PNG file in the folder that
    /// `FOUNDERIZER_PICTURES` names (`TEST_RUNNER_FOUNDERIZER_PICTURES` for `xcodebuild test`), and nothing when a run
    /// names none: the card's own height in the middle of the window, where it stands.
    func picture(as name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["FOUNDERIZER_PICTURES"] else { return }
        let bounds = window.bounds
        let fits = window.rootViewController?.view.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
        let high = min(bounds.height, (fits ?? bounds.height) + 32)
        let png = UIGraphicsImageRenderer(bounds: CGRect(x: 0, y: (bounds.height - high) / 2, width: bounds.width, height: high))
            .pngData { _ in window.drawHierarchy(in: bounds, afterScreenUpdates: true) }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }
}

extension SampleFleetTests {
    /// Runs `body` with a store that read the picture hub, and leaves nothing of it: no key, no reading, no request.
    @MainActor private static func withPictureHub(_ body: (MobileStore, PictureHub) async throws -> Void) async throws {
        try await withoutHub {
            try await keepingReadings {
                let hub = PictureHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let holder = DeviceKey(account: "device-key-picture-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = Self.store(holder, named: "device-key-picture-check")
                try #require(store.pending == nil, "the simulator holds a request of its own")
                defer {
                    Self.clearOutbox()
                    let opened = FileManager.default.temporaryDirectory.appendingPathComponent("attachments")
                    for (id, number) in zip(PictureHub.ids, 1...) {
                        try? FileManager.default.removeItem(at: opened.appendingPathComponent("\(id)-ad-\(number).png"))
                    }
                }
                store.addressText = address
                await store.connect()
                try #require(store.canWrite && store.openNeeds.map(\.id).sorted() == [7, 8, 9, 10])
                // A press that still waits goes to this hub before the check cleans up: one that went after it stayed
                // in the simulator's Outbox, and each later check of a store found a request there. A press's own task
                // starts on the next turn of the main actor, so the check gives it that turn before it looks.
                var failure: Error?
                do { try await body(store, hub) } catch { failure = error }
                hub.release()
                try? await Task.sleep(for: .milliseconds(300))
                for _ in 0..<60 where !store.waitingPresses.isEmpty || store.sending {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if let failure { throw failure }
            }
        }
    }

    /// **A request whose pictures are not one for each option draws the card of before** (owner feature `need_pictures`):
    /// no picture can be known to stand over its own option, so none stands, and the options are the rows of before. A
    /// hub that does not name the feature gets the card of before too. The bug that this stops: two pictures over the
    /// first two of three options, and he picks an ad by the picture of another.
    @MainActor @Test("a request with three options and two pictures draws the card of before", .timeLimit(.minutes(1)))
    func picturesThatAreNotOneForEachOptionDrawNone() async throws {
        try await Self.withPictureHub { store, _ in
            let three = try #require(store.openNeeds.first { $0.id == 7 })
            let two = try #require(store.openNeeds.first { $0.id == 8 })
            #expect(NeedPictures.drawn(three, features: store.features)?.map(\.id) == PictureHub.ids)
            #expect(NeedPictures.drawn(two, features: store.features) == nil)
            #expect(NeedPictures.drawn(three, features: store.features.subtracting(["need_pictures"])) == nil)

            let window = CardWindow(NeedCard(store: store, need: two, header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            let parts = Set(window.parts.keys)
            #expect(Set(parts.filter { $0.hasPrefix("need-option-8-") })
                    == ["need-option-8-0", "need-option-8-1", "need-option-8-2"])
            #expect(!parts.contains { $0.hasPrefix("need-picture-") })
        }
    }

    /// **A press of the picture opens it at full screen and answers nothing; a press of its words is the answer**
    /// (owner feature `need_pictures`): the words send `choice` with their option's index, as a press of an option does.
    /// A press while the picture's own read runs opens it when its bytes come. The bugs that this stops: a look at a
    /// picture answers the request, with an ad that he did not mean to pick; a press while the card reads the picture
    /// opens nothing.
    @MainActor @Test("a press of the picture answers nothing, and a press of its words sends that option",
                     .timeLimit(.minutes(1)))
    func aPictureOpensAndItsWordsAnswer() async throws {
        try await Self.withPictureHub { store, hub in
            let need = try #require(store.openNeeds.first { $0.id == 7 })
            hub.holdsPictures = true
            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Self.until { hub.reads == [71] }
            try #require(hub.reads == [71], "the card did not read its first picture")
            #expect(Set(window.parts.keys.filter { $0.hasPrefix("need-picture-7-") })
                    == ["need-picture-7-0", "need-picture-7-1", "need-picture-7-2"])

            // the first picture, while the card reads it: it opens when its bytes come, and no answer goes or waits
            #expect(window.press("need-picture-7-0"))
            try await Task.sleep(for: .milliseconds(300))
            #expect(!window.opened)
            hub.release()
            try await Self.until { window.opened }
            #expect(window.opened, "the picture did not open")
            try await Task.sleep(for: .milliseconds(500))
            #expect(hub.answers.isEmpty && store.pending == nil && store.waitingPresses.isEmpty)
            window.window.rootViewController?.dismiss(animated: false)

            // the second option's words: the answer with that option's index, and nothing else
            #expect(window.press("need-option-7-1"))
            try await Self.until { !hub.answers.isEmpty }
            let answer = try #require(hub.answers.first)
            #expect(hub.answers.count == 1 && answer.path == "/ui/needs/7")
            #expect(answer.body["choice"] as? Int == 1 && answer.body["answer"] == nil && answer.body["choices"] == nil)
        }
    }

    /// **The ticked options go as one answer, each once, in their order, and nothing changes them while the Send waits**
    /// (owner feature `need_pictures`, a request whose options combine): while the hub answers no read, his Send waits
    /// for it, after its wait with Undo (`MobileStore.hold`); the card stands folded with his answer meanwhile, so no tick
    /// and no Send takes a press until it went, and the hub gets `choices` and no words. The bug that this stops: he
    /// changes the ticks while the Send waits, the card shows the new ones, and the old ones go. **Another card's answer
    /// on its way holds none of it** (R23: each card has a lane of its own): once the hub answers again it goes, while
    /// the hub still holds the receipt of card 7's answer. The bug that this stops: one card's answer that waits for its
    /// receipt held every other card under "Sending…". **The same on a card with no pictures** (card 10, `NeedOptions`;
    /// found with the owner's point of 22 November 2026 on the phone's cards): its rows have the ticks and Send. The bug
    /// that this stops: the card asks for several answers, and the phone sends the first option that he presses.
    @MainActor @Test("ticked options go as one answer, and nothing changes them while the Send waits",
                     .timeLimit(.minutes(1)), arguments: [9, 10])
    func tickedOptionsGoAsOneAnswer(card: Int) async throws {
        try await Self.withPictureHub { store, hub in
            let need = try #require(store.openNeeds.first { $0.id == card })
            store.answerWait = .milliseconds(100)
            // another card's answer on its way, whose receipt the hub holds; then the hub answers no read
            hub.holdsAnswers = true
            store.press(needID: 7, choice: 0)
            try await Self.until { hub.answers.count == 1 }
            try #require(hub.answers.first?.path == "/ui/needs/7" && store.isSending(in: .need(7)))
            hub.failsReads = true
            await store.refresh()
            try #require(store.readError != nil && !store.canWrite(in: .need(card)), "the failed read lets a write go")

            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("need-tick-\(card)-2") && window.press("need-tick-\(card)-0"))
            try await Task.sleep(for: .milliseconds(200))
            #expect(window.press("need-send-ticked-\(card)"))
            try await Task.sleep(for: .milliseconds(400))
            try #require(store.waitingPresses[card] == .ticked([0, 2]), "the Send did not wait for the hub")

            // while it waits: the card stands folded with his two options, and no tick or Send is there to press; Undo
            // stays, because nothing of it left the phone (F10, A5)
            let parts = Set(window.parts.keys)
            #expect(!parts.contains { $0.hasPrefix("need-tick-\(card)-") })
            #expect(!parts.contains("need-send-ticked-\(card)"))
            #expect(parts.contains("need-undo-\(card)"), "the Send that waits for the hub has no Undo")

            // the hub answers again: the Send goes, with the indexes of the ticked options, while card 7's answer still
            // waits for its receipt
            hub.failsReads = false
            await store.refresh()
            try await Self.until { hub.answers.count == 2 }
            #expect(store.isSending(in: .need(7)), "the Send waited for the receipt of another card's answer")
            let answer = try #require(hub.answers.last)
            #expect(answer.path == "/ui/needs/\(card)")
            #expect(answer.body["choices"] as? [Int] == [0, 2])
            #expect(answer.body["answer"] == nil && answer.body["choice"] == nil)
            hub.release()
            try await Self.until { store.pending == nil && !store.sending }
            #expect(hub.answers.count == 2)
        }
    }

    /// **A card reads its pictures one after another, in the order of its options** (owner feature `need_pictures`):
    /// each read has the client's limit for a file. The bug that this stops: six large pictures read at once on a slow
    /// link, each ends "Not loaded", and he has no picture to choose by.
    @MainActor @Test("a card reads its pictures one after another, in the order of its options", .timeLimit(.minutes(1)))
    func aCardReadsItsPicturesInTurn() async throws {
        try await Self.withPictureHub { store, hub in
            let need = try #require(store.openNeeds.first { $0.id == 7 })
            hub.holdsPictures = true
            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Self.until { !hub.reads.isEmpty }
            try await Task.sleep(for: .milliseconds(500))
            #expect(hub.reads == [71], "the card read more than one picture at a time")
            hub.release()
            try await Self.until { hub.reads.count == 3 }
            #expect(hub.reads == PictureHub.ids)
        }
    }
}

extension SampleFleetTests {
    /// **Each value that the agent put in inline code on a request's card has VoiceOver's "Copy <value>", which copies
    /// the value exactly; the door's script, his own answer and a chat's message have none** (`NeedPlainWords`,
    /// `CardValueWords`; the owner's "Yes, as drawn" of 21 November 2026 to a chip with a copy icon on each value). The
    /// action is the chip's own copy, as VoiceOver gives it. The bugs that this stops: a chip in the script that the
    /// phone signs, which shows its words as the agent's values; a chip on his own words; a chip in every message of a
    /// chat; and a copy with a character added or cut. **A key card says the Mac once**: its line with the key, and
    /// not the hub's own sentence in its `todo` under "What it wants", which the Mac's card leaves out too (the owner,
    /// 20 November 2026: "I need more brevity and clarity"). The bug that this stops: a kind of request whose `todo` is
    /// a sentence of the hub's, which the card says a second time.
    @MainActor @Test("a card's values copy exactly, only the agent's words have one, and a key card says the Mac once",
                     .timeLimit(.minutes(1)))
    func aCardsValuesCopyExactly() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            func need(_ fields: [String: Any]) throws -> OwnerNeed {
                try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(withJSONObject: fields))
            }
            let script = "echo `hostname`\nsystemctl reload nginx\n"
            let call = DoorCall.hash(target: "web-1", action: DoorCall.run, arguments: [], content: Data(script.utf8))
            let door = try need([
                "id": 7, "by": "manager", "title": DoorCall.title(host: "web-1"), "raised": 20, "todo": "",
                "why": "The certificate of `web-1` ends on Friday.", "options": DoorCall.answers(host: "web-1"),
                "door_call": call, "door_fleet": "fleet-1", "door_host": "web-1", "door_script": script,
                "details": DoorCall.details(script: script),
            ])
            let words = try need(["id": 8, "by": "manager", "title": "Paste the key", "raised": 21,
                                  "why": "The shop's mail key ends today.",
                                  "todo": "Paste `ABCD-1234-EFGH` into the box and tap `Save key`."])
            let answered = try need(["id": 9, "by": "manager", "title": "Which server?", "raised": 22, "todo": "",
                                     "why": "Pick the server for `the-shop`.", "options": ["Yes", "No"],
                                     "answer": "Use `staging-2` instead.", "answered": 30])
            try #require(NeedScript.text(door) != nil && NeedOptions.asksInWords(words) && !answered.isOpen)

            /// The names of the copies in a window of `view`, by element, after a press of `opening` when it is set.
            @MainActor func copies(_ view: some View, opening: String? = nil) async throws -> [[String]] {
                let window = CardWindow(view)
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(300))
                if let opening {
                    #expect(window.press(opening))
                    try await Task.sleep(for: .milliseconds(300))
                }
                return window.copies.map { $0.map { $0.name } }
            }
            #expect(try await copies(NeedCard(store: store, need: door, header: false), opening: "need-details-7")
                    == [["Copy web-1"]])
            #expect(try await copies(NeedCard(store: store, need: answered, header: true), opening: "need-folded-9")
                    == [["Copy the-shop"]])
            #expect(try await copies(ReplyText(text: "Run `fleet doctor` first.")).isEmpty)

            // a key request, whose todo is the hub's own sentence about the Mac's form (SECRET_TODO in hub.py)
            let key = try need([
                "id": 10, "by": "manager", "kind": "secret", "raised": 23,
                "title": "Enter the API key SHOP_MAIL_KEY for mail.example.com",
                "why": "The shop's mail key ends today, and the agent sends no mail without it.",
                "todo": "Open this request in Founderizer on your Mac and type it into its secure form: it goes "
                    + "straight into the vault, and no agent sees it. Never type the key or the password in a message.",
            ])
            let keyCard = CardWindow(NeedCard(store: store, need: key, header: true))
            try await Task.sleep(for: .milliseconds(300))
            try keyCard.picture(as: "key-card-iphone.png")
            let keyParts = Set(keyCard.parts.keys), keyWords = keyCard.labels
            keyCard.close()
            #expect(keyParts.contains("secret-need-10"), "the key card has no line with the key")
            try #require(keyWords.contains { $0.contains("the agent sends no mail without it") },
                         "the check read none of the card's words")
            #expect(!keyWords.contains { $0.contains("Open this request in Founderizer") },
                    "the key card says the hub's sentence under its own line about the Mac")

            // the two values of the task, behind Details, in their order; the first's copy puts its characters, and
            // only them, on the system's pasteboard
            let window = CardWindow(NeedCard(store: store, need: words, header: false))
            defer {
                window.close()
                UIPasteboard.general.items = []
            }
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("need-details-8"))
            try await Task.sleep(for: .milliseconds(300))
            let found = window.copies
            try #require(found.map { $0.map { $0.name } } == [["Copy ABCD-1234-EFGH", "Copy Save key"]])
            UIPasteboard.general.string = "nothing copied"
            #expect(CardWindow.perform(found[0][0]))
            try await Task.sleep(for: .milliseconds(100))
            #expect(UIPasteboard.general.string == "ABCD-1234-EFGH")
        }
    }

    /// **A wrapped answer keeps its room over and under its words, and the rows of one card are equal** (the owner, 22
    /// November 2026: "text wrapping of the options does not look good"; `NeedOptions.option`): labels of 20, 60 and
    /// 110 characters draw rows of one, two and three lines (four on the iPhone Duo, with less room), each 20 points
    /// or more higher than its words, and the row of the answer that the agent recommends is as high as the same words
    /// in a plain row. The bugs that this stops: a wrapped label that fills its row to the edges, as every row but the
    /// recommended one had it, and a row whose room goes with the next change of the badge.
    @MainActor @Test("a wrapped option keeps its room, and a recommended row is as high as a plain one",
                     .timeLimit(.minutes(1)))
    func aWrappedOptionKeepsItsRoom() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            try #require(store.pending == nil, "the simulator holds a request of its own")
            // the sample's hub names the answer that an agent recommends (owner feature need_recommended)
            store.startSample()
            defer { store.leaveSample() }
            await store.refresh()
            try #require(store.features.contains(NeedRecommended.feature))
            let labels = ["Refund all of it now", "Offer a voucher of 20% for the next order, and keep this one",
                          "Say no politely, and tell the customer that the window for a refund was 30 days, as the "
                            + "shop says in its terms"]
            try #require(labels.map(\.count) == [20, 60, 110])
            func need(recommended: String?) throws -> OwnerNeed {
                var fields: [String: Any] = ["id": 31, "by": "manager", "title": "Refund an order from 45 days ago?",
                                             "raised": 20, "todo": "", "options": labels,
                                             "why": "A customer asks for a refund 15 days after the 30-day window."]
                if let recommended { fields["recommended"] = recommended }
                return try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(withJSONObject: fields))
            }
            /// The height of the words alone, in the width that the row gives them: its own less 14 points at each side.
            func words(_ label: String, in row: CGRect) -> CGFloat {
                UIHostingController(rootView: Text(verbatim: label).font(.body))
                    .sizeThatFits(in: CGSize(width: row.width - 28, height: .greatestFiniteMagnitude)).height
            }

            // the card with no recommended answer, then with the agent's badge on the 20 characters, and on the 60
            var heights: [[CGFloat]] = []
            for recommended in [nil, labels[0], labels[1]] {
                let window = CardWindow(NeedCard(store: store, need: try need(recommended: recommended), header: true))
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(300))
                let rows = try labels.indices.map { try #require(window.frame(of: "need-option-31-\($0)")) }
                let line = words("A", in: rows[0])
                // (the longest takes four lines on the iPhone Duo, where the page has less room)
                let lines = labels.indices.map { Int((words(labels[$0], in: rows[$0]) / line).rounded()) }
                #expect(lines[0] == 1 && lines[1] == 2 && lines[2] >= 3,
                        "the labels do not take one, two and more lines: \(lines)")
                for (label, row) in zip(labels, rows) {
                    #expect(row.height >= 44, "\(label.count) characters: a row of \(row.height) points")
                    #expect(row.height - words(label, in: row) >= 20,
                            "\(label.count) characters: \(row.height - words(label, in: row)) points of room in the row")
                }
                heights.append(rows.map(\.height))
            }
            // A row with the badge stands under the room for the badge's upper half, which VoiceOver's frame of the
            // row takes in: the one-line row of 44 points with the badge, less the same row without it. The two-line
            // row with the badge, less that room, is as high as the same words without it.
            let room = heights[1][0] - heights[0][0]
            #expect(abs(heights[2][1] - room - heights[0][1]) < 0.5,
                    "with the badge: \(heights[2][1] - room) points; the same words with none: \(heights[0][1])")
        }
    }
}

extension SampleFleetTests {
    /// **His press waits 5 seconds with Undo, and then goes once** (the owner's "Yes, 5 seconds (Recommended)" of 21
    /// November 2026; `MobileStore.hold`): the card stands folded with his answer and Undo, nothing reaches the Outbox or
    /// the hub for the 5 seconds, then the answer goes as a press went before, once, and Undo after it does nothing. The
    /// bugs that this stops: an answer that goes before he could take it back, one that never goes, and an Undo after
    /// the send that takes back an answer that went. **Another card's answer on its way holds no press** (R23: each card
    /// has a lane of its own): behind card 7's answer, whose receipt the hub holds, card 8's press goes after its 5
    /// seconds at once. The bug that this stops: one card's answer that waits for its receipt held every other card.
    /// **A press that waits for the hub after its 5 seconds keeps Undo and has no check** (the owner, 22 November 2026:
    /// "cards on the phone are left with Sending... and never complete"; `NeedCard.going`), here while the hub answers
    /// no read, and its Undo opens the card, and nothing of it reaches the hub. The bug that this stops: the folded card
    /// of a press that waited (then behind another answer on its way) showed the check and no Undo, so it read "done"
    /// while nothing was saved or sent, and he could not take it back.
    @MainActor @Test("a press waits 5 seconds with Undo on its folded card, goes once, and keeps Undo while it waits",
                     .timeLimit(.minutes(1)))
    func aPressWaitsFiveSecondsThenGoesOnce() async throws {
        try await Self.withPictureHub { store, hub in
            let need = try #require(store.openNeeds.first { $0.id == 8 })
            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            let pressed = ContinuousClock.now
            #expect(window.press("need-option-8-1"))
            // folded, with Undo at the end of its line, and nothing saved or sent (the wait follows the card's
            // drawing, not a fixed time: a ship run under load draws it later)
            try await Self.until { window.parts.keys.contains("need-undo-8") }
            let parts = Set(window.parts.keys)
            #expect(parts.contains("need-undo-8") && !parts.contains("need-option-8-1"))
            #expect(store.pending == nil && hub.answers.isEmpty)
            try await Task.sleep(until: pressed + .milliseconds(4_700))
            #expect(store.pending == nil && hub.answers.isEmpty, "the answer went before its 5 seconds")
            try await Self.until { !hub.answers.isEmpty }
            #expect(ContinuousClock.now - pressed >= .seconds(5))
            let answer = try #require(hub.answers.first, "the answer never went")
            #expect(answer.path == "/ui/needs/8" && answer.body["choice"] as? Int == 1)
            // Undo after the send does nothing: no Undo stands, and nothing more goes
            try await Self.until { store.pending == nil && !store.sending }
            #expect(!window.parts.keys.contains("need-undo-8") && store.heldAnswer(to: 8) == nil)
            store.undo(needID: 8)
            try await Task.sleep(for: .milliseconds(600))
            #expect(hub.answers.count == 1)

            // behind another card's answer whose receipt the hub holds, his press on card 8 (open again: the hub's
            // reading still lists it) goes after its wait with Undo, at once
            try await Self.until { window.parts.keys.contains("need-option-8-2") }
            try #require(window.parts.keys.contains("need-option-8-2"), "card 8 did not open again")
            store.answerWait = .milliseconds(100)
            hub.holdsAnswers = true
            store.press(needID: 7, choice: 0)
            try await Self.until { hub.answers.count == 2 && store.isSending(in: .need(7)) }
            #expect(window.press("need-option-8-2"))
            try await Self.until { hub.answers.count == 3 }
            #expect(hub.answers.map(\.path) == ["/ui/needs/8", "/ui/needs/7", "/ui/needs/8"]
                        && store.isSending(in: .need(7)) && store.waitingPresses[8] == nil,
                    "card 8's press waited behind card 7's answer")
            hub.release()
            try await Self.until { store.pending == nil && !store.sending }

            // while the hub answers no read, his press on card 8 (open again) waits for the hub after its wait with
            // Undo: its folded line keeps Undo and has no check, and Undo opens the card, and nothing of it goes
            try await Self.until { window.parts.keys.contains("need-option-8-0") }
            try #require(window.parts.keys.contains("need-option-8-0"), "card 8 did not open again")
            hub.failsReads = true
            await store.refresh()
            try #require(store.readError != nil && !store.canWrite(in: .need(8)), "the failed read lets a write go")
            #expect(window.press("need-option-8-0"))
            try await Self.until { store.waitingPresses[8] != nil && window.parts.keys.contains("need-undo-8") }
            let waiting = try #require(NeedCard.going(need, store: store, given: store.givenAnswer(to: 8)))
            #expect(waiting.waits && !waiting.checks, "a press that waits for the hub shows the check")
            #expect(window.parts.keys.contains("need-undo-8"), "a press that waits for the hub has no Undo")
            #expect(window.press("need-undo-8"))
            try await Self.until { store.waitingPresses[8] == nil && window.parts.keys.contains("need-option-8-0") }
            #expect(store.waitingPresses[8] == nil && window.parts.keys.contains("need-option-8-0"),
                    "Undo did not open the card")
            hub.failsReads = false
            await store.refresh()
            try await Task.sleep(for: .milliseconds(600))
            #expect(store.readError == nil && store.pending == nil && !store.sending)
            #expect(hub.answers.map(\.path) == ["/ui/needs/8", "/ui/needs/7", "/ui/needs/8"], "the press that he took back went")
        }
    }

    /// **Every copy of a card ticks again the options of an answer that he took back** (`MobileStore.restoredTicks`,
    /// #183): the chat's copy and Needs you's. The bug that this stops: the first copy that came took them away, and a
    /// copy in a tab that he did not look at could take them from the one on his screen. His next answer ends them, and
    /// an Undo ends its answer's wait with it.
    @MainActor @Test("every copy of a card takes back the ticks of an answer that he took back, until his next answer",
                     .timeLimit(.minutes(1)))
    func everyCopyTakesBackTheTicks() async throws {
        try await Self.withPictureHub { store, hub in
            store.answerWait = .seconds(60)
            store.hold(needID: 9, choices: [2, 0])
            try #require(store.heldAnswer(to: 9)?.press == .ticked([0, 2]), "the ticked options did not wait")
            store.undo(needID: 9)
            store.tab = .chats
            #expect(store.restoredTicks(of: 9) == [0, 2], "the chat's copy did not take back the ticks")
            #expect(store.restoredTicks(of: 9).isEmpty, "a copy that came again on its tab ticked them again")
            store.tab = .needs
            #expect(store.restoredTicks(of: 9) == [0, 2], "one copy of the card took the ticks from the other")
            store.tab = .chats
            store.hold(needID: 9, choice: 1)
            #expect(store.restoredTicks(of: 9).isEmpty, "the ticks outlived his next answer")
            store.undo(needID: 9)
            #expect(store.answerStages.isEmpty && hub.answers.isEmpty)
        }
    }

    /// **A press whose files went up again never takes the place of a newer answer that waits with Undo**
    /// (`MobileStore.send(needID:_:)`; S1). The bug that this stops: the older press, which could not go after the
    /// wait for its files, waited for the hub in the place of his newer answer, and cancelled that answer's Undo.
    @MainActor @Test("an older press leaves a newer answer that waits with Undo in its place", .timeLimit(.minutes(1)))
    func anOlderPressLeavesANewerHeldAnswer() async throws {
        try await Self.withPictureHub { store, hub in
            store.answerWait = .seconds(60)
            hub.failsReads = true
            await store.refresh()
            try #require(store.readError != nil && !store.canWrite(in: .need(8)), "the failed read lets a write go")
            store.hold(needID: 8, choice: 1)
            try #require(store.heldAnswer(to: 8)?.press == .option(1), "the answer did not wait with Undo")
            await store.send(needID: 8, .words("Use the blue one", files: []))
            #expect(store.heldAnswer(to: 8)?.press == .option(1) && store.waitingPresses[8] == nil,
                    "the older press took the place of the newer answer")
            store.undo(needID: 8)
            store.wait(needID: 8, .option(1))
            try #require(store.waitingPresses[8] == .option(1), "the newer press did not wait for the hub")
            await store.send(needID: 8, .words("Use the blue one", files: []))
            #expect(store.waitingPresses[8] == .option(1), "the older press took the place of a newer waiting press")
            store.endAnswerStage(8)
            hub.failsReads = false
            #expect(store.answerStages.isEmpty && hub.answers.isEmpty)
        }
    }

    /// **A card opens again when his answer goes after several changes of it in one frame** (`NeedCard.followAnswer`):
    /// SwiftUI drops a call of one onChange that comes after others in one frame (its log: "action tried to update
    /// multiple times per frame"). The bug that this stops: the call of the change that took his answer away was
    /// dropped, and the card that the hub still lists as open stood folded, with the line of an answer that no longer
    /// waits and no options (the ship runs of 24 and 25 November 2026, where `aPressWaitsFiveSecondsThenGoesOnce` found
    /// "card 8 did not open again"). Here five other options take the place of his first one, one after the other, and
    /// then Undo, each followed by three yields of the main actor: with the old fold, the card stood folded in each of
    /// three runs on 26 November 2026; with a draw of the window after each change, or with no pause, it opened.
    @MainActor @Test("a card opens again when his answer goes after several changes of it in one frame",
                     .timeLimit(.minutes(1)))
    func aCardOpensAgainAfterChangesInOneFrame() async throws {
        try await Self.withPictureHub { store, hub in
            // no hold may go to the hub while the first fold draws, also on a slow run: the check below says none went
            store.answerWait = .seconds(60)
            let need = try #require(store.openNeeds.first { $0.id == 8 })
            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Self.until { window.parts.keys.contains("need-option-8-1") }
            store.hold(needID: 8, choice: 1)
            try await Self.until { window.parts.keys.contains("need-undo-8") }
            try #require(window.parts.keys.contains("need-undo-8"), "his press did not fold the card")
            for choice in [2, 0, 1, 2, 0] {
                store.hold(needID: 8, choice: choice)
                for _ in 0..<3 { await Task.yield() }
            }
            store.undo(needID: 8)
            for _ in 0..<3 { await Task.yield() }
            try await Self.until { window.parts.keys.contains("need-option-8-1") }
            #expect(window.parts.keys.contains("need-option-8-1") && !window.parts.keys.contains("need-undo-8"),
                    "the card stood folded after the changes of his answer in one frame")
            #expect(store.heldAnswer(to: 8) == nil && hub.answers.isEmpty)
        }
    }

    /// **The app's leave of the front sends every held answer at once, one after the other, and the end of their wait
    /// sends nothing more** (`MobileStore.setForeground`, `releaseHeldAnswers`): an app that ends in the background
    /// must not lose one. The bugs that this stops: an answer waits in memory and ends with the app; two answers that
    /// the leave lets go in one moment each see the store free, and the second ends with nothing sent and no sign (the
    /// review of 21 November 2026); the end of the wait sends one again.
    @MainActor @Test("the leave of the front sends each held answer at once, and each only once", .timeLimit(.minutes(1)))
    func theLeaveSendsAHeldAnswerOnce() async throws {
        try await Self.withPictureHub { store, hub in
            let pressed = ContinuousClock.now
            store.hold(needID: 8, choice: 2)
            store.hold(needID: 7, choice: 1)
            try #require(store.heldAnswer(to: 8) != nil && store.heldAnswer(to: 7) != nil && hub.answers.isEmpty)
            store.setForeground(false)
            try await Self.until { hub.answers.count == 2 }
            #expect(ContinuousClock.now - pressed < .seconds(3), "the leave did not send them at once")
            #expect(Set(hub.answers.map(\.path)) == ["/ui/needs/7", "/ui/needs/8"], "a held answer was lost")
            #expect(hub.answers.first { $0.path == "/ui/needs/8" }?.body["choice"] as? Int == 2)
            #expect(hub.answers.first { $0.path == "/ui/needs/7" }?.body["choice"] as? Int == 1)
            // past the end of their wait, and an Undo
            try await Task.sleep(until: pressed + .milliseconds(6_000))
            store.undo(needID: 8)
            try await Task.sleep(for: .milliseconds(300))
            #expect(hub.answers.count == 2, "an answer went twice")
            #expect(store.pending == nil && store.heldAnswer(to: 8) == nil && store.heldAnswer(to: 7) == nil)
        }
    }

    /// **Undo opens the card as it was, and nothing goes** (his "A click on Undo opens the card again as it was";
    /// `MobileStore.undo`): the options that he ticked are ticked again, his own words stay in his field, and the words
    /// that the agent's row put there give their place back to his. The bugs that this stops: an Undo that sends anyway,
    /// that leaves the card folded, that loses his ticks, or that leaves the agent's words in his field.
    @MainActor @Test("Undo opens the card as it was, with his ticks and his words, and nothing goes", .timeLimit(.minutes(1)))
    func undoOpensTheCardAsItWas() async throws {
        try await Self.withPictureHub { store, hub in
            store.answerWait = .seconds(2)
            defer {
                store.setAnswerDraft("", for: 7)
                store.setAnswerDraft("", for: 8)
            }
            let need = try #require(store.openNeeds.first { $0.id == 9 })
            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            let pressed = ContinuousClock.now
            #expect(window.press("need-tick-9-2") && window.press("need-tick-9-0"))
            try await Task.sleep(for: .milliseconds(200))
            #expect(window.press("need-send-ticked-9"))
            try await Task.sleep(for: .milliseconds(300))
            #expect(!window.parts.keys.contains("need-send-ticked-9"), "the card did not fold with his answer")
            #expect(window.press("need-undo-9"), "the folded card had no Undo")
            try await Task.sleep(for: .milliseconds(600))
            #expect(window.has("need-tick-9-0", .selected) && window.has("need-tick-9-2", .selected))
            #expect(!window.has("need-tick-9-1", .selected) && !window.parts.keys.contains("need-undo-9"))

            // his words with Send stay his; the agent's words give his own back
            store.setAnswerDraft("Use the blue one", for: 8)
            store.holdSend(needID: 8)
            try #require(store.heldAnswer(to: 8) != nil)
            store.undo(needID: 8)
            #expect(store.answerDraft(for: 8) == "Use the blue one")
            store.setAnswerDraft("My own words", for: 7)
            store.hold(needID: 7, words: "Orange, big words")
            #expect(store.answerDraft(for: 7) == "Orange, big words" && store.heldAnswer(to: 7) != nil)
            store.undo(needID: 7)
            #expect(store.answerDraft(for: 7) == "My own words")
            try await Task.sleep(until: pressed + .milliseconds(3_500))
            #expect(hub.answers.isEmpty && store.pending == nil, "an answer went after Undo")
        }
    }
}

/// **A hub with answered cards whose tasks stand as each of the marks** (owner features `need_marks` and
/// `task_controls`): card 21's task 41 works, card 22's task 42 works under his requested Pause, card 23 has no task,
/// card 24's task 44 holds his confirmed pause, and card 25's task 45 asks for his input. It takes a task's control with
/// the hub's receipt and holds that task from then on in its read, and it keeps each control's route and body, in order.
private final class MarkHub: LoopbackHub, @unchecked Sendable {
    /// How it takes a control: with its receipt, with the hub's refusal of a task that ended, by a cut connection
    /// before it takes it, as a hub that went away, or by a cut connection after it took it, as a receipt that was lost.
    /// A repeat of a control that it took gets its receipt, as the hub's record answers it.
    enum Mode { case answers, refuses, cuts, takesThenCuts }
    private var bodies: [(path: String, body: [String: Any])] = []
    private var paused: Set<Int> = []
    private var took: Set<String> = []
    private var taking = Mode.answers

    init() { super.init(label: "founderizer.check.mark-hub") }

    /// The controls that came, by route, in order, a refused and a cut one too.
    var controls: [(path: String, body: [String: Any])] { lock.withLock { bodies } }

    var mode: Mode {
        get { lock.withLock { taking } }
        set { lock.withLock { taking = newValue } }
    }

    override func answer(_ request: Request, on connection: NWConnection) {
        note("\(request.method) \(request.path)")
        switch (request.method, request.path) {
        case ("GET", "/ui/mobile"):
            send(Self.reply(200, fleet()), on: connection)
        case ("POST", let path) where path.hasPrefix("/ui/tasks/") && path.hasSuffix("/control"):
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            let task = Int(path.dropFirst("/ui/tasks/".count).dropLast("/control".count)) ?? 0
            let id = fields["request_id"] as? String ?? ""
            let mode = lock.withLock { () -> Mode in
                bodies.append((path, fields))
                if took.contains(id) { return .answers }
                if taking == .answers || taking == .takesThenCuts {
                    paused.insert(task)
                    took.insert(id)
                }
                return taking
            }
            if mode == .cuts || mode == .takesThenCuts { return connection.cancel() }
            if mode == .refuses {
                return send(Self.reply(409, #"{"error": "T-\#(task) is completed"}"#), on: connection)
            }
            let receipt: [String: Any] = [
                "ok": true, "request_id": fields["request_id"] as? String ?? "", "replayed": false, "changed": true,
                "client": request.headers["x-fleet-client"] ?? "",
                "hold": ["id": 90 + task, "task": task, "kind": "pause", "state": "requested", "attempt": 1],
            ]
            send(Self.reply(200, Self.text(receipt)), on: connection)
        default:
            send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
    }

    private static func text(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The hub's compact read: the five answered cards of the agent atlas and their tasks.
    private func fleet() -> String {
        let held = lock.withLock { paused }
        func head(_ id: Int, state: String = "working") -> [String: Any] {
            ["id": id, "title": "Write the launch page \(id)", "state": state, "owner": "atlas", "requester": "manager",
             "attempt": 1, "created": 1_799_990_000, "started": 1_799_990_100, "last_activity": 1_799_999_900,
             "works": true]
        }
        func card(_ id: Int, task: Int?) -> [String: Any] {
            var card: [String: Any] = [
                "id": id, "by": "atlas", "title": "Which page goes first?", "why": "Two pages are ready.", "todo": "",
                "raised": 1_799_990_000 + id, "answer": "The pricing page", "answered": 1_799_995_000,
                "options": ["The pricing page", "The blog"], "chosen": 0,
            ]
            if let task { card["task"] = task }
            return card
        }
        let holds: [[String: Any]] = [["id": 1, "task": 42, "kind": "pause", "state": "requested", "attempt": 1],
                                      ["id": 2, "task": 44, "kind": "pause", "state": "stopped", "attempt": 1]]
            + held.sorted().map { ["id": 90 + $0, "task": $0, "kind": "pause", "state": "requested", "attempt": 1] }
        return Self.text([
            "schema_version": 1, "db": "gen-marks", "time": 1_800_000_000,
            "ui_features": ["mobile", "need_options", "need_marks", "task_controls"],
            "agents": [["name": "atlas", "role": "worker", "runtime": "claude", "open_tasks": 4, "usage": []]],
            "needs": [], "answered_needs": [card(21, task: 41), card(22, task: 42), card(23, task: nil),
                                            card(24, task: 44), card(25, task: 45)],
            "tasks": [head(41), head(42), head(44), head(45, state: "input-required")], "recent": [],
            "holds": holds, "outcomes": [],
        ] as [String: Any])
    }
}

extension SampleFleetTests {
    /// Runs `body` with a store that read the mark hub, and leaves nothing of it: no key, no reading, no request.
    @MainActor private static func withMarkHub(_ body: (MobileStore, MarkHub) async throws -> Void) async throws {
        try await withoutHub {
            try await keepingReadings {
                let hub = MarkHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let holder = DeviceKey(account: "device-key-mark-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = Self.store(holder, named: "device-key-mark-check")
                try #require(store.pending == nil, "the simulator holds a request of its own")
                defer { Self.clearOutbox() }
                store.addressText = address
                await store.connect()
                try #require(store.canWrite && (store.snapshot?.answered_needs ?? []).count == 5)
                var failure: Error?
                do { try await body(store, hub) } catch { failure = error }
                for _ in 0..<60 where store.sending { try? await Task.sleep(for: .milliseconds(50)) }
                if let failure { throw failure }
            }
        }
    }

    /// **Pause stands at the end of an answered card's line only while its task works with nothing holding it, and its
    /// press sends the task's one Pause** (his "Both (Recommended)" of 21 November 2026; `MobileStore.pausable`,
    /// `pause(task:)`): the hub takes it from the phone's own key, and once the read has the hold, Pause goes. The bugs
    /// that this stops: a Pause on a task that his Pause or the hub holds already, or on a card with no task, and a Pause
    /// that goes twice or to another task.
    @MainActor @Test("Pause stands only while the card's task works, and sends one Pause of that task",
                     .timeLimit(.minutes(1)))
    func pauseStandsWhileTheTaskWorks() async throws {
        try await Self.withMarkHub { store, hub in
            let cards = Dictionary((store.snapshot?.answered_needs ?? []).map { ($0.id, $0) }) { first, _ in first }
            #expect([21, 22, 23, 24, 25].map { cards[$0].flatMap(store.pausable) } == [41, nil, nil, nil, nil])
            for id in [22, 23, 24, 25] {
                let window = CardWindow(NeedCard(store: store, need: try #require(cards[id])))
                try await Task.sleep(for: .milliseconds(200))
                #expect(!window.actions(of: "need-folded-\(id)").contains("Pause"), "card \(id) offers Pause")
                window.close()
            }

            let window = CardWindow(NeedCard(store: store, need: try #require(cards[21])))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.perform("Pause", of: "need-folded-21"), "the working task's card has no Pause")
            try await Self.until { !hub.controls.isEmpty && store.pending == nil && !store.sending }
            let control = try #require(hub.controls.first)
            #expect(control.path == "/ui/tasks/41/control" && control.body["action"] as? String == "pause")
            // the read after the receipt holds the task: Pause goes, and nothing more is sent
            try await Task.sleep(for: .milliseconds(300))
            #expect(!window.actions(of: "need-folded-21").contains("Pause") && store.pausable(cards[21]!) == nil)
            #expect(hub.controls.count == 1)
        }
    }

    /// **A Pause that does not go says so on its card, and holds nothing behind it with no sign** (two reviews of 21
    /// November 2026): the hub's refusal (a task that ended between two reads) ends it by itself, so the phone writes
    /// again, and its card says why, in the phone's words, until his Discard gives the card its Pause back; one that the
    /// hub did not take goes nowhere by itself, and its card says "Not sent" with Try again, which sends the same
    /// request; one whose receipt was lost, while the reading has its task's hold, goes again by itself once and is
    /// confirmed. The bugs that this stops: a refused Pause that waits for a Discard that only Settings offers, or that
    /// ends with no words; an unsent Pause that goes by itself a day later; a Pause that did not go behind a card that
    /// looks as if nothing happened; a Try again that sends a second Pause.
    @MainActor @Test("a Pause that does not go says so on its card, and only a lost receipt goes again by itself",
                     .timeLimit(.minutes(1)))
    func aPauseThatDoesNotGoSaysSo() async throws {
        try await Self.withMarkHub { store, hub in
            let cards = Dictionary((store.snapshot?.answered_needs ?? []).map { ($0.id, $0) }) { first, _ in first }
            let window = CardWindow(NeedCard(store: store, need: try #require(cards[21])))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))

            // refused: it leaves the Outbox by itself, its card says why with Discard, and Discard gives Pause back
            hub.mode = .refuses
            #expect(window.perform("Pause", of: "need-folded-21"))
            try await Self.until { !hub.controls.isEmpty && !store.sending }
            #expect(hub.controls.count == 1 && store.pending == nil && store.canWrite, "the refused Pause still waits")
            try await Task.sleep(for: .milliseconds(300))
            let refusal = window.parts["need-pause-words-21"]?.accessibilityLabel ?? ""
            #expect(refusal.contains("T-41 is completed"), "the refused Pause has no words on its card: \(refusal)")
            #expect(!window.actions(of: "need-folded-21").contains("Pause"))
            #expect(window.press("need-pause-discard-21"))
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.parts["need-pause-words-21"] == nil && window.actions(of: "need-folded-21").contains("Pause"))

            // not taken, and no hold in the reading: nothing goes by itself; its card says "Not sent" with Try again
            hub.mode = .cuts
            #expect(window.perform("Pause", of: "need-folded-21"))
            try await Self.until { hub.controls.count == 2 && !store.sending }
            await store.refresh()
            try await Task.sleep(for: .milliseconds(500))
            #expect(hub.controls.count == 2, "a Pause that the hub never took went again by itself")
            let waiting = try #require(store.pending, "the unsent Pause left the Outbox")
            #expect(window.parts["need-pause-words-21"]?.accessibilityLabel == "Not sent")
            #expect(!window.actions(of: "need-folded-21").contains("Pause"))
            hub.mode = .answers
            #expect(window.press("need-pause-retry-21"), "the unsent Pause's card has no Try again")
            try await Self.until { store.pending == nil && !store.sending }
            let sent = hub.controls.filter { $0.path == "/ui/tasks/41/control" }.compactMap { $0.body["request_id"] as? String }
            #expect(sent.count == 3 && sent.suffix(2).allSatisfy { $0 == waiting.requestID.uuidString.lowercased() },
                    "Try again sent a second Pause")

            // taken, and its receipt lost: the reading has the task's hold, so the same request goes again, once
            hub.mode = .takesThenCuts
            await store.pause(task: 45)
            try await Self.until { store.pending == nil && !store.sending }
            let replayed = hub.controls.filter { $0.path == "/ui/tasks/45/control" }.compactMap { $0.body["request_id"] as? String }
            #expect(replayed.count == 2 && Set(replayed).count == 1, "a lost receipt was not confirmed by its own request")
            #expect(store.pending == nil && store.canWrite)
        }
    }

    /// **A press of the mark opens the card's own task** (his "Yes, open task" and "Gray pause, as the row" of 21
    /// November 2026; `MobileStore.taskOpened`): the work mark, the orange mark and the gray mark of his pause, each its
    /// task's page, over the chat, and from Needs you in Tasks; the check opens nothing. The bugs that this stops: a press
    /// that opens another task (the card's own number, or another card's task), and a check that opens a task.
    @MainActor @Test("a press of the card's mark opens its own task, and the check opens none", .timeLimit(.minutes(1)))
    func theMarkOpensItsOwnTask() async throws {
        try await Self.withMarkHub { store, _ in
            let cards = Dictionary((store.snapshot?.answered_needs ?? []).map { ($0.id, $0) }) { first, _ in first }
            for (id, task) in [(21, 41), (24, 44), (25, 45), (22, nil), (23, nil)] as [(Int, Int?)] {
                store.chatRoute = [.chat("atlas")]
                let window = CardWindow(NeedCard(store: store, need: try #require(cards[id])))
                try await Task.sleep(for: .milliseconds(200))
                if let task {
                    #expect(window.perform("Open the task", of: "need-folded-\(id)"), "card \(id)'s mark opens nothing")
                    #expect(store.chatRoute == [.chat("atlas"), .task(task)], "card \(id) opened another task")
                } else {
                    #expect(!window.actions(of: "need-folded-\(id)").contains("Open the task"),
                            "card \(id)'s check opens a task")
                }
                window.close()
            }
            // on Needs you, in Tasks
            store.tab = .needs
            let window = CardWindow(NeedCard(store: store, need: try #require(cards[24]), header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(200))
            #expect(window.perform("Open the task", of: "need-folded-24"))
            #expect(store.tab == .tasks && store.taskRoute == [44])
        }
    }
}

/// **A hub that gives this phone a key for a code, and asks for it on each read and each answer** (owner devices,
/// MOBILE-APP.md 7): a request with no key gets the hub's refusal `device_key_required`, which is for good. Its read has
/// the open requests of the manager's that `cards` names (7, 8 and 9 unless a check names others), each with three
/// options. While `holdsAnswers` is set it holds the receipt of each answer until `letGo`, and while `holdsFiles` is
/// set its answer to each file. It keeps each answer's route and whether it came with the key, in order.
private final class KeyHub: LoopbackHub, @unchecked Sendable {
    static let key = "a-key-of-the-leave-check"
    private var bodies: [(path: String, keyed: Bool)] = []
    private var files: [Bool] = []
    private var holding = false
    private var holdingFiles = false
    private var held: [(connection: NWConnection, reply: Data)] = []
    private var created = 1_800_000_200.0
    private var tagging = false
    private var numbers: [String] = []
    private var cardIDs = [7, 8, 9]

    init() { super.init(label: "founderizer.check.key-hub") }

    /// The open requests of its read.
    var cards: [Int] {
        get { lock.withLock { cardIDs } }
        set { lock.withLock { cardIDs = newValue } }
    }

    /// While it is set, its read carries a tag, and a read that names that tag gets 304 with no body and no time: a
    /// quiet fleet, as the hub answers it.
    var tags: Bool {
        get { lock.withLock { tagging } }
        set { lock.withLock { tagging = newValue } }
    }
    /// The upload number of each file that came up (`X-Fleet-Request-Id`), in order.
    var uploadNumbers: [String] { lock.withLock { numbers } }

    /// When its answer to a file says that it took the file, by the hub's clock (its read says 1_800_000_000).
    var filesCreated: Double {
        get { lock.withLock { created } }
        set { lock.withLock { created = newValue } }
    }

    /// The answers that came, by route, in order, with whether each had the key.
    var answers: [(path: String, keyed: Bool)] { lock.withLock { bodies } }
    /// The files that came up, in order: whether each had the key.
    var uploads: [Bool] { lock.withLock { files } }
    /// The receipts that it holds now.
    var heldCount: Int { lock.withLock { held.count } }
    var holdsAnswers: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }
    var holdsFiles: Bool {
        get { lock.withLock { holdingFiles } }
        set { lock.withLock { holdingFiles = newValue } }
    }

    /// The oldest receipt that it holds goes; it holds the others.
    func letGoFirst() {
        let first = lock.withLock { held.isEmpty ? nil : held.removeFirst() }
        if let first { send(first.reply, on: first.connection) }
    }

    /// The receipts that it holds go; it holds the next ones while `holdsAnswers` is set.
    func letGo() {
        let going = lock.withLock { () -> [(connection: NWConnection, reply: Data)] in
            defer { held = [] }
            return held
        }
        for (connection, reply) in going { send(reply, on: connection) }
    }

    override func stop() {
        let left = lock.withLock { () -> [NWConnection] in
            defer { held = [] }
            return held.map(\.connection)
        }
        for connection in left { connection.cancel() }
        super.stop()
    }

    private static let refusal = #"{"error": "device key required", "auth": "device_key_required"}"#

    override func answer(_ request: Request, on connection: NWConnection) {
        let keyed = request.headers["authorization"] == "Bearer \(Self.key)"
        note("\(request.method) \(request.path)")
        switch (request.method, request.path) {
        case ("POST", "/ui/owner/enroll"):
            send(Self.reply(200, #"{"device": "phone-check", "label": "iPhone", "key": "\#(Self.key)"}"#), on: connection)
        case ("GET", "/ui/mobile"):
            guard keyed else { return send(Self.reply(403, Self.refusal), on: connection) }
            guard lock.withLock({ tagging }) else { return send(Self.reply(200, fleet()), on: connection) }
            let tag = "\"gen-key-1\"", bytes = Data(fleet().utf8)
            if request.headers["if-none-match"] == tag {
                send(Data("HTTP/1.1 304 Not Modified\r\nETag: \(tag)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                     on: connection)
            } else {
                send(Data(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nETag: \(tag)\r\n"
                           + "Content-Length: \(bytes.count)\r\nConnection: close\r\n\r\n").utf8) + bytes, on: connection)
            }
        case ("POST", "/ui/attachments"):
            lock.withLock {
                files.append(keyed)
                numbers.append(request.headers["x-fleet-request-id"] ?? "")
            }
            guard keyed else { return send(Self.reply(403, Self.refusal), on: connection) }
            let file: [String: Any] = ["id": 61, "name": request.headers["x-fleet-name"] ?? "file",
                                       "mime": request.headers["content-type"] ?? "", "size": request.body.count,
                                       "sha256": MessageAttachment.digest(request.body), "created": lock.withLock { created },
                                       "kept": NSNull()]
            let reply = Self.reply(200, (try? JSONSerialization.data(withJSONObject: file))
                .map { String(decoding: $0, as: UTF8.self) } ?? "{}")
            let now = lock.withLock { () -> Bool in
                guard holdingFiles else { return true }
                held.append((connection, reply))
                return false
            }
            if now { send(reply, on: connection) }
        case ("POST", let path) where path.hasPrefix("/ui/needs/"):
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            let holds = lock.withLock { () -> Bool in
                bodies.append((path, keyed))
                return holding
            }
            guard keyed else { return send(Self.reply(403, Self.refusal), on: connection) }
            let receipt: [String: Any] = ["ok": true, "request_id": fields["request_id"] as? String ?? "",
                                          "client": request.headers["x-fleet-client"] ?? "", "event_id": 101,
                                          "created": 1_800_000_100, "replayed": false]
            let reply = Self.reply(200, (try? JSONSerialization.data(withJSONObject: receipt))
                .map { String(decoding: $0, as: UTF8.self) } ?? "{}")
            let now = lock.withLock { () -> Bool in
                guard holds else { return true }
                held.append((connection, reply))
                return false
            }
            if now { send(reply, on: connection) }
        default:
            send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
    }

    /// The hub's compact read: the requests of the manager's that `cards` names.
    private func fleet() -> String {
        func card(_ id: Int) -> [String: Any] {
            ["id": id, "by": "manager", "title": "Which day goes the newsletter?", "why": "The draft is ready.", "todo": "",
             "raised": 1_799_999_000 + id, "answer": NSNull(), "answered": NSNull(),
             "options": ["Monday", "Tuesday", "Friday"]]
        }
        let read: [String: Any] = [
            "schema_version": 1, "db": "gen-key", "time": 1_800_000_000,
            "ui_features": ["mobile", "need_options", "attachments"],
            "agents": [], "needs": cards.map(card), "tasks": [], "recent": [], "holds": [], "outcomes": [],
        ]
        return (try? JSONSerialization.data(withJSONObject: read)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

extension SampleFleetTests {
    /// **Answers that wait as the app leaves the front go with this phone's key, the key goes once each of them started,
    /// and no answer ever goes without it** (`MobileStore.lockKeyAtTheLeave`, `canWrite`; the review of 21 November
    /// 2026). A request with no key is refused for good, and the phone then asks to be enrolled again. **Each card has
    /// a lane of its own** (R23): of five answers at the leave, four go at once, one in each slot, and the fifth is
    /// saved and waits in line for a slot, with the key kept for it until it goes (R23's first reader of round 6). The
    /// bugs that this stops: the key kept only for the answers that went first, so the one that waits in line stays
    /// unsent until the return, or goes later with no key; a press that waits and goes with no key once the key is
    /// locked; the key kept in memory until each send's receipt came.
    @MainActor @Test("answers that wait at the leave go with the key, which goes once they started, and none goes without it",
                     .timeLimit(.minutes(1)))
    func answersAtTheLeaveGoWithTheKey() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = KeyHub()
                hub.cards = [4, 5, 6, 7, 8, 9]
                defer { hub.stop() }
                let address = try await hub.start()
                // A key of the check's own: the key of an enrolled phone is never touched.
                let holder = DeviceKey(account: "device-key-leave-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = Self.store(holder, named: "device-key-leave-check")
                try #require(store.pending == nil, "the simulator holds a request of its own")
                defer { Self.clearOutbox() }
                await store.openLink(try #require(URL(string: "fleet://enroll?hub=\(address)&code=ABCD-2345")))
                try #require(store.keyState == .ready && store.canWrite)
                try #require(store.openNeeds.map(\.id) == [9, 8, 7, 6, 5, 4])

                // five answers wait at the leave, and the hub holds each receipt: four go, one in each slot, and the
                // fifth is saved and waits in line for a slot, with the key in hand for it (past the leave's look at
                // what waits, every 50 ms)
                hub.holdsAnswers = true
                for need in 5...9 { store.hold(needID: need, choice: 0) }
                store.setForeground(false)
                store.lockKeyAtTheLeave()
                try await Self.until { hub.answers.count == 4 && store.waitingPresses.isEmpty }
                try await Task.sleep(for: .milliseconds(300))
                let inLine = (5...9).filter { store.outboxQueue.waitsForSlot(.need($0)) }
                try #require(hub.answers.count == 4 && inLine.count == 1, "the fifth answer does not wait in line")
                #expect(store.keyState == .ready, "the key went before the answer that waits in line")
                // a receipt gives its slot to that answer, which goes with the key
                hub.letGoFirst()
                try await Self.until { hub.answers.count == 5 }
                #expect(hub.answers.last?.path == "/ui/needs/\(inLine[0])", "the answer in line did not go")
                // it started with the key: the key goes, while its receipt and three others are still on their way
                // (within a second: the client's own limit of 15 seconds would end those sends, and the key with them)
                for _ in 0..<50 where store.keyState != .locked { try await Task.sleep(for: .milliseconds(20)) }
                #expect(store.keyState == .locked && hub.heldCount == 4, "the key stayed until the sends ended")
                // iOS's time in the background lasts until those receipts have come, and ends with them
                #expect(store.holdsBackgroundTime, "the background time ended before the last answer's receipt")
                hub.holdsAnswers = false
                hub.letGo()
                try await Self.until { !store.sending && store.pending == nil }
                for _ in 0..<50 where store.holdsBackgroundTime { try await Task.sleep(for: .milliseconds(20)) }
                #expect(!store.holdsBackgroundTime, "the background time outlived the sends")

                // with the key locked, the page says so, though its reading is current: every write waits for the key
                #expect(store.keyWords != nil && store.unavailableWords == store.keyWords,
                        "a write waits for the key with no reason on the page")
                // an answer waits for it and nothing goes; with the key back (a new code here, Face ID in the app) it
                // goes
                store.hold(needID: 4, choice: 2)
                store.releaseHeld(4)
                try await Task.sleep(for: .milliseconds(800))
                #expect(hub.answers.count == 5 && store.waitingPresses[4] != nil, "an answer went with the key locked")
                #expect(await store.enroll(code: "ABCD-2345") == nil)
                try await Self.until { hub.answers.count == 6 && !store.sending }
                #expect(Set(hub.answers.prefix(5).map(\.path)) == Set((5...9).map { "/ui/needs/\($0)" }))
                #expect(hub.answers.last?.path == "/ui/needs/4")
                #expect(hub.answers.filter { !$0.keyed }.isEmpty, "an answer went without the key")
                #expect(!store.needsEnrollment)
            }
        }
    }

    /// Runs `body` with a store that this hub enrolled with a key of the check's own, and leaves nothing of it: no
    /// key, no reading, no request, no file.
    @MainActor private static func withKeyHub(_ body: (MobileStore, KeyHub) async throws -> Void) async throws {
        try await withoutHub {
            try await keepingReadings {
                let staged = UserDefaults.standard.object(forKey: "stagedFiles")
                defer {
                    if let staged { UserDefaults.standard.set(staged, forKey: "stagedFiles") }
                    else { UserDefaults.standard.removeObject(forKey: "stagedFiles") }
                }
                let hub = KeyHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let holder = DeviceKey(account: "device-key-keyhub-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = Self.store(holder, named: "device-key-keyhub-check")
                try #require(store.pending == nil, "the simulator holds a request of its own")
                defer { Self.clearOutbox() }
                await store.openLink(try #require(URL(string: "fleet://enroll?hub=\(address)&code=ABCD-2345")))
                try #require(store.keyState == .ready && store.canWrite && store.openNeeds.map(\.id) == [9, 8, 7])
                try await body(store, hub)
            }
        }
    }

    /// **Where iOS gives no time in the background, the first answer that waits goes into the Outbox and is not sent**
    /// (`MobileStore.keepFirstUnsent`; the review of 21 November 2026): an end of the app there does not lose it, and at
    /// the return his Try again sends it, with the key. The bugs that this stops: with no time to send, the first answer
    /// waits in memory only and goes with the app; it goes with no key.
    @MainActor @Test("with no background time the first held answer waits in the Outbox, unsent, for Try again",
                     .timeLimit(.minutes(1)))
    func noBackgroundTimeKeepsTheFirstAnswer() async throws {
        try await Self.withKeyHub { store, hub in
            store.backgroundTimeRefused = true
            store.hold(needID: 7, choice: 0)
            store.hold(needID: 8, choice: 1)
            store.setForeground(false)
            store.lockKeyAtTheLeave()
            try await Task.sleep(for: .milliseconds(500))
            let kept = try #require(store.pending, "the first answer is only in memory")
            #expect(kept.needID == 7 && kept.choice == 0 && kept.refusal == nil && !store.sending && hub.answers.isEmpty)
            #expect(store.keyState == .locked && store.waitingPresses[8] != nil)
            // a start of the app finds it
            #expect(MobileStore(deviceKey: DeviceKey(account: "device-key-keyhub-check")).pending?.requestID == kept.requestID)
            // the return, with the key: it says "Not sent", and his Try again sends it, then the one behind it goes
            #expect(await store.enroll(code: "ABCD-2345") == nil)
            #expect(store.waitsUnsent(for: 7) && store.canRetry)
            await store.retry()
            try await Self.until { hub.answers.count == 2 && !store.sending && store.pending == nil }
            #expect(Set(hub.answers.map(\.path)) == ["/ui/needs/7", "/ui/needs/8"])
            #expect(hub.answers.filter { !$0.keyed }.isEmpty, "an answer went without the key")
        }
    }

    /// **A file waits for this phone's key, and goes up with it** (`MobileStore.upload`; the review of 21 November
    /// 2026). The bug that this stops: a file that he picked, or sent again, goes up with no key, the hub refuses the
    /// phone for good, and its row says to add this phone again with a new code.
    @MainActor @Test("a file waits for this phone's key, and goes up with it", .timeLimit(.minutes(1)))
    func aFileWaitsForTheKey() async throws {
        try await Self.withKeyHub { store, hub in
            let composer = MobileStore.stageKey(need: 7)
            defer { for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) } }
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
            store.lockKey()
            let staging = Task { await store.stage(picture, name: "plan.png", mime: "image/png", for: composer) }
            try await Task.sleep(for: .milliseconds(800))
            #expect(hub.uploads.isEmpty && store.readyFiles(for: composer).isEmpty, "a file went up with the key locked")
            #expect(await store.enroll(code: "ABCD-2345") == nil)
            await staging.value
            #expect(hub.uploads == [true], "the file did not go up with the key")
            #expect(store.readyFiles(for: composer) == [61] && store.authProblem == nil)
        }
    }

    /// **The hub's refusal of this device says so over the page, from any route, also while the reading is current**
    /// (`MobileStore.unavailableWords`, `learnAuth`; #180). The bugs that this stops: an upload that the hub refused for
    /// the device set the reason while the read still answered, and the line said nothing, though every write failed
    /// the same way; a later failure that named no reason took the hub's reason away; a refusal of one route that stays
    /// on the Mac (`device_not_allowed`) put a line over every page that sent him to Settings, where nothing fixes it.
    @MainActor @Test("a refusal of this device from an upload shows over a current page, and a failure with no reason keeps it",
                     .timeLimit(.minutes(1)))
    func aDeviceRefusalShowsWhileCurrent() async throws {
        try await Self.withKeyHub { store, hub in
            let composer = MobileStore.stageKey(need: 7)
            defer { for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) } }
            try #require(store.isFresh && store.unavailableWords == nil)
            store.learnAuth(from: MobileError.refusal(HubRefusal(status: 403, hubWords: ""), auth: "device_not_allowed"))
            #expect(store.authProblem == nil, "a refusal of one route counts as a refusal of the device")
            // an upload with a key that the hub does not take: the hub refuses the device, by the upload's own route
            store.key = "a-key-that-the-hub-never-gave"
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
            await store.stage(picture, name: "plan.png", mime: "image/png", for: composer)
            try #require(hub.uploads == [false] && store.authProblem == "device_key_required")
            #expect(store.isFresh && store.unavailableWords == MobileError.authWords("device_key_required")
                        && store.outageNeedsSettings, "the hub's refusal of this device said nothing over a current page")
            store.learnAuth(from: MobileError.noAnswer)
            #expect(store.authProblem == "device_key_required", "a failure with no reason took the hub's reason away")
            // the next read that works, with the key that the hub gave, clears it
            store.key = KeyHub.key
            await store.refresh()
            #expect(store.authProblem == nil && store.unavailableWords == nil)
        }
    }

    /// **A fault of the Outbox that a read set stays until the next read that works, which reads the Outbox again**
    /// (`MobileStore.recoverStorage`; S3), **never while its file holds refused login text**. The bugs that this stops:
    /// a fault that blocked every write stayed until a start of the app; one that a read set was taken back by the end
    /// of that same read, before he saw it; a reload brought words that the hub refused back into memory.
    @MainActor @Test("a fault of the Outbox ends at the next read that works, not the read that set it, nor with refused text",
                     .timeLimit(.minutes(1)))
    func anOutboxFaultEndsAtTheNextRead() async throws {
        try await Self.withKeyHub { store, _ in
            let fault = "Cannot clear the confirmed request. Sending is blocked."
            store.storageError = fault
            store.recoverStorage(blockedBy: nil)
            #expect(store.storageError == fault, "a fault of this same read ended with it")
            await store.refresh()
            #expect(store.storageError == nil && store.canWrite, "the next read that works left sending blocked")
            store.storageKeepsRefusedText = true
            defer { store.storageKeepsRefusedText = false; store.storageError = nil }
            store.storageError = "Cannot remove the refused text from this phone. Sending is blocked."
            await store.refresh()
            #expect(store.storageError != nil, "the Outbox was read again while its file holds refused login text")
        }
    }


    /// **The X of a file that goes up takes it out at once, and its upload stops** (`MobileStore.removeStaged`; the
    /// readers of 26 November 2026). The bug that this stops: the X did nothing while the file went, which is minutes
    /// on a slow link now (`MessageAttachment.fileWhole`), and he could not take out a file that he picked by mistake.
    /// While it goes, the app holds iOS's time in the background, so a locked phone does not stop it within seconds.
    @MainActor @Test("the X of a file that goes up takes it out at once and stops its upload", .timeLimit(.minutes(1)))
    func theXStopsAnUpload() async throws {
        try await Self.withKeyHub { store, hub in
            let composer = MobileStore.stageKey(need: 7)
            defer { for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) } }
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
                UIColor.systemOrange.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
            hub.holdsFiles = true
            let staging = Task { await store.stage(picture, name: "wrong.png", mime: "image/png", for: composer) }
            try await Self.until { hub.uploads.count == 1 }
            let file = try #require(store.stagedFiles(for: composer).first, "the file is not in the composer")
            #expect(store.uploading == [file.requestID] && store.holdsFileTime, "the upload holds no background time")
            store.removeStaged(file, for: composer)
            #expect(store.stagedFiles(for: composer).isEmpty, "the X did nothing while the file went up")
            for _ in 0..<150 where !store.uploading.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            #expect(store.uploading.isEmpty && !store.holdsFileTime, "the upload went on after the X")
            hub.letGo()
            await staging.value
            #expect(store.stagedFiles(for: composer).isEmpty && store.fileError == nil)
        }
    }

    /// **A locked phone's file waits with no failure** (`MobileStore.upload`, `protectedData`; the readers of 26
    /// November 2026). The bug that this stops: the staged files have complete protection, so a locked phone read none,
    /// and each chip said "The bytes of this file are gone from the phone. Pick it again.", which was false.
    @MainActor @Test("a locked phone's file waits with no failure", .timeLimit(.minutes(1)))
    func aLockedPhonesFileWaitsWithNoFailure() async throws {
        try await Self.withKeyHub { store, hub in
            let composer = MobileStore.stageKey(need: 7)
            defer { for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) } }
            store.protectedData = { false }
            await store.stage(Data("A note of the check.\n".utf8), name: "note.txt", mime: "text/plain", for: composer)
            let file = try #require(store.stagedFiles(for: composer).first)
            #expect(file.failure == nil && !store.filesFailed(for: composer), "a locked phone marked its file as gone")
            #expect(hub.uploads.isEmpty && !file.isOnHub, "a file went up from a locked phone")
        }
    }

    /// **A file that waited for the unlock goes up then** (`MobileStore.resumeStaged` at
    /// `protectedDataDidBecomeAvailableNotification`). The bug that this stops: it waited for good.
    @MainActor @Test("a file that waited for the unlock goes up then", .timeLimit(.minutes(1)))
    func aFileThatWaitedForTheUnlockGoesThen() async throws {
        try await Self.withKeyHub { store, hub in
            let composer = MobileStore.stageKey(need: 8)
            defer { for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) } }
            store.protectedData = { false }
            await store.stage(Data("A note of the check.\n".utf8), name: "note.txt", mime: "text/plain", for: composer)
            store.protectedData = { true }
            NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
            try await Self.until { store.readyFiles(for: composer) == [61] }
            #expect(store.readyFiles(for: composer) == [61], "a file that waited for the unlock did not go up")
        }
    }

    /// **A file that went up long ago goes up again before his answer carries it, under a new upload number**
    /// (`MobileStore.freshFiles`, the Mac's own; the readers of 26 November 2026). The bugs that this stops: the hub
    /// lets a file that no message carries go an hour after its upload, and its number can then name another file, so
    /// a message carried one file twice and lost the other; and an upload under the number of before got the row of
    /// before back from the hub, which it swept at its hour all the same.
    @MainActor @Test("a file that went up long ago goes up again before his answer carries it, under a new number",
                     .timeLimit(.minutes(1)))
    func aFileThatWentUpLongAgoGoesUpAgainUnderANewNumber() async throws {
        try await Self.withKeyHub { store, hub in
            let composer = MobileStore.stageKey(need: 9)
            defer { for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) } }
            hub.filesCreated = 1_800_000_000 - 3 * 3600         // three hours before the hub's read
            await store.stage(Data("A plan of the check.\n".utf8), name: "plan.txt", mime: "text/plain", for: composer)
            try #require(store.readyFiles(for: composer) == [61] && hub.uploads.count == 1)
            hub.filesCreated = 1_800_000_000
            store.setAnswerDraft("Here is the plan.", for: 9)
            await store.send(needID: 9)
            #expect(hub.uploads.count == 2, "a file that went up long ago went with the answer as it was")
            #expect(Set(hub.uploadNumbers).count == 2, "the file went up again under the number of before")
            #expect(hub.answers.map(\.path) == ["/ui/needs/9"], "the answer did not go")
        }
    }

    /// **A quiet fleet's hub clock still moves for the files** (`MobileStore.hubNow`; the readers of 26 November
    /// 2026). The bug that this stops: an unchanged fleet answers 304, which brings no time, so the reading's time
    /// stayed hours old and a file that went up long ago never went up again.
    @MainActor @Test("on a quiet fleet a file that went up long ago goes up again", .timeLimit(.minutes(1)))
    func aFileThatWentUpLongAgoOnAQuietFleetGoesUpAgain() async throws {
        try await Self.withKeyHub { store, hub in
            let composer = MobileStore.stageKey(need: 8)
            defer { for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) } }
            hub.tags = true
            await store.refresh()                               // the read's tag, which the next reads name
            hub.filesCreated = 1_800_000_000 + 60               // a minute after the read's own time
            await store.stage(Data("A plan of the check.\n".utf8), name: "plan.txt", mime: "text/plain", for: composer)
            try #require(store.readyFiles(for: composer) == [61] && hub.uploads.count == 1)
            store.backdateReading(by: 3 * 3600)                 // three hours of 304, as the hub answers a quiet fleet
            await store.refresh()
            store.setAnswerDraft("Here is the plan.", for: 8)
            await store.send(needID: 8)
            #expect(hub.uploads.count == 2, "a file that went up three hours ago went as it was")
            #expect(hub.answers.map(\.path) == ["/ui/needs/8"], "the answer did not go")
        }
    }

    /// **Files that he picks at once all show at once, and go up one after the other** (`MobileStore.stage` with
    /// `sending: false`, then `sendStaged`; the readers of 26 November 2026). The bug that this stops: each pick waited
    /// for the upload before it, minutes on a slow link, so the second and the third photo showed late, and the app
    /// lost them when it stopped meanwhile.
    @MainActor @Test("files that he picks at once all show at once, and go up one after the other", .timeLimit(.minutes(1)))
    func pickedFilesShowAtOnceAndGoInTurn() async throws {
        try await Self.withKeyHub { store, hub in
            let composer = MobileStore.stageKey(need: 8)
            defer { for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) } }
            hub.holdsFiles = true
            let picking = Task {
                for colour in [UIColor.systemRed, .systemGreen, .systemBlue] {
                    let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
                        colour.setFill()
                        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
                    }
                    await store.stage(png, name: "photo.png", mime: "image/png", for: composer, sending: false)
                }
                await store.sendStaged(in: composer)
            }
            try await Self.until { hub.uploads.count == 1 }
            #expect(store.stagedFiles(for: composer).count == 3, "a picked file showed only after the one before it was up")
            for went in 1...3 {
                try await Self.until { hub.uploads.count == went && hub.heldCount == 1 }
                #expect(store.uploading.count == 1, "two files went up at once")
                hub.letGo()
            }
            await picking.value
            #expect(store.readyFiles(for: composer).count == 3 && hub.uploads.count == 3)
        }
    }

    /// **A file that the app left in the middle of its upload goes up at the next start** (`MobileStore.resumeStaged`;
    /// the readers of 26 November 2026). The bug that this stops: the start gave it back with no mark and no Try again,
    /// and it never went, while Send waited for it.
    @MainActor @Test("a file that the app left in the middle of its upload goes up at the next start",
                     .timeLimit(.minutes(1)))
    func aFileLeftByAStopGoesUpAtTheStart() async throws {
        try await Self.withKeyHub { store, hub in
            let composer = MobileStore.stageKey(need: 9)
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
                UIColor.systemPurple.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
            hub.holdsFiles = true
            let staging = Task { await store.stage(picture, name: "left.png", mime: "image/png", for: composer) }
            try await Self.until { hub.uploads.count == 1 }
            // the app stops here: its next start finds the file, which is not on the hub
            let again = Self.store(DeviceKey(account: "device-key-keyhub-check"), named: "device-key-keyhub-check")
            defer { for file in again.stagedFiles(for: composer) { again.removeStaged(file, for: composer) } }
            let left = try #require(again.stagedFiles(for: composer).first, "the start lost the file")
            #expect(!left.isOnHub && left.failure == nil)
            hub.holdsFiles = false
            #expect(await again.enroll(code: "ABCD-2345") == nil)
            try await Self.until { again.readyFiles(for: composer) == [61] }
            #expect(again.readyFiles(for: composer) == [61], "a file left by a stop did not go up at the start")
            hub.letGo()
            await staging.value
            for file in store.stagedFiles(for: composer) { store.removeStaged(file, for: composer) }
        }
    }
}

/// **A hub of two open requests with options, 7 and 8, both the manager's** (the answers of a phone that stayed at
/// "Sending…": the owner, 22 November 2026): it takes an answer with the hub's receipt, cuts the connection before it
/// takes it, as a hub that went away, or takes it and then cuts the connection, as an answer whose receipt was lost on
/// its way back. A repeat of a request that it took gets that request's first result, as the hub's own record answers
/// it. An item whose answer it took is answered in its read, and the answer is a message with the request's number in
/// the manager's chat, as the hub writes it; an item that another hand answered (`answerElsewhere`) has that hand's
/// message there. Or it refuses the answer for good. It takes his message under a card and a task's Pause with their
/// receipts, as commands. `database` names its generation, and it fails the next `failsReads` reads of the fleet with
/// 502, as a proxy whose hub went away: a cut connection would not do, because the system sends a read again by itself
/// when its connection closes before any answer, and that second read worked. It keeps the route of each answer that
/// came, a cut or refused one too, and the item of each answer that it took, in order, the route of each command, and
/// the words of each answer and message. Request 9 asks for a key: it takes his words about it (Needs clarification,
/// on its own route), which close it. With `recommendsWords`, request 8 has no options and the words that its agent
/// recommends (owner feature `need_recommended`). `cutsFirst`: it cuts the first send of each request before it takes
/// it, and takes that request when it comes again. While `holdsReceipts` is set it holds each receipt of an answer
/// until `letGo`. With `listsManager`, its read lists the manager, whose chat takes a message: it cuts each one before
/// it takes it, and keeps their count.
private final class AnswerHub: LoopbackHub, @unchecked Sendable {
    enum Mode { case takes, cutsBefore, cutsAfter, cutsFirst, refuses }
    private var answering = Mode.takes
    private var wordsOnEight = false
    private var managerListed = false
    private var messageCount = 0
    private var requestIDs: [String] = []
    private var holding = false
    private var held: [(connection: NWConnection, reply: Data)] = []
    private var generation = "gen-answers-1"
    private var routes: [String] = []
    private var took: [(item: Int, request: String)] = []
    private var elsewhere: [Int] = []
    private var readsToFail = 0
    private var commandRoutes: [String] = []
    private var sentWords: [String] = []
    private var badRows: Set<Int> = []
    private var otherChats: [String] = []
    private var heldChatNames: Set<String> = []
    private var chatsTaken = false
    private var chatLines: [String] = []
    private var chatItems: [String: [[String: Any]]] = [:]

    init() { super.init(label: "founderizer.check.answer-hub") }

    /// Agents of their own chats beside the manager (owner feature `direct_chat`), each with a chat that holds the
    /// messages that the hub took, a held one too.
    var chats: [String] {
        get { lock.withLock { otherChats } }
        set { lock.withLock { otherChats = newValue } }
    }
    /// Its messages get their receipt (else every message is cut), and those to these agents wait for `letGo`.
    var takesChats: Bool {
        get { lock.withLock { chatsTaken } }
        set { lock.withLock { chatsTaken = newValue } }
    }
    var heldChats: Set<String> {
        get { lock.withLock { heldChatNames } }
        set { lock.withLock { heldChatNames = newValue } }
    }
    /// Each message that came, as "<agent>: <words>", in the order the hub read it.
    var chatOrder: [String] { lock.withLock { chatLines } }

    var mode: Mode {
        get { lock.withLock { answering } }
        set { lock.withLock { answering = newValue } }
    }
    var database: String {
        get { lock.withLock { generation } }
        set { lock.withLock { generation = newValue } }
    }
    var failsReads: Int {
        get { lock.withLock { readsToFail } }
        set { lock.withLock { readsToFail = newValue } }
    }
    var recommendsWords: Bool {
        get { lock.withLock { wordsOnEight } }
        set { lock.withLock { wordsOnEight = newValue } }
    }
    var listsManager: Bool {
        get { lock.withLock { managerListed } }
        set { lock.withLock { managerListed = newValue } }
    }
    /// The chat messages that came, all cut.
    var messageTries: Int { lock.withLock { messageCount } }
    /// The route of each answer that came, a cut one too, in order.
    var tries: [String] { lock.withLock { routes } }
    /// The request number of each answer that came, a cut one too, in order.
    var tryIDs: [String] { lock.withLock { requestIDs } }
    var holdsReceipts: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }
    /// **The receipts that it holds are lost**: the hub took each of those writes, and cuts its connection before its
    /// answer; it holds no more.
    func cutHeld() {
        let cut = lock.withLock { () -> [NWConnection] in
            holding = false
            heldChatNames = []
            defer { held = [] }
            return held.map(\.connection)
        }
        for connection in cut { connection.cancel() }
    }
    var heldCount: Int { lock.withLock { held.count } }

    func releaseOneReceipt() {
        let next = lock.withLock { held.isEmpty ? nil : held.removeFirst() }
        if let next { send(next.reply, on: next.connection) }
    }

    /// The receipts that it holds go, and it holds no more.
    func letGo() {
        let going = lock.withLock { () -> [(connection: NWConnection, reply: Data)] in
            holding = false
            heldChatNames = []
            defer { held = [] }
            return held
        }
        for (connection, reply) in going { send(reply, on: connection) }
    }
    /// The item of each answer that it took, in order.
    var taken: [Int] { lock.withLock { took.map(\.item) } }
    /// The route of each message under a card and each Pause that it took, in order.
    var commands: [String] { lock.withLock { commandRoutes } }
    /// The words of each answer, message under a card and words about a key that came, in order.
    var words: [String] { lock.withLock { sentWords } }
    /// Another hand answers the item: the Mac, the owner tools, the manager.
    func answerElsewhere(_ item: Int) { lock.withLock { elsewhere.append(item) } }
    /// The items whose row the compact read sends with a field of a wrong type, in its open or its answered list: the
    /// phone's reading leaves them out (`SoftList`).
    var breaks: Set<Int> {
        get { lock.withLock { badRows } }
        set { lock.withLock { badRows = newValue } }
    }

    override func answer(_ request: Request, on connection: NWConnection) {
        let route = "\(request.method) \(request.path)"
        note(route)
        switch route {
        case "GET /ui/mobile":
            let fails = lock.withLock { () -> Bool in
                defer { readsToFail = max(0, readsToFail - 1) }
                return readsToFail > 0
            }
            if fails { return send(Self.reply(502, #"{"error": "bad gateway"}"#), on: connection) }
            send(Self.reply(200, fleet()), on: connection)
        case "GET /ui/mobile/chat/manager":
            send(Self.reply(200, chat()), on: connection)
        case "POST /ui/messages":
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            let to = fields["recipient"] as? String ?? "manager"
            let (holds, takes) = lock.withLock { () -> (Bool, Bool) in
                messageCount += 1
                chatLines.append("\(to): \(fields["text"] as? String ?? "")")
                return (holding || heldChatNames.contains(to), chatsTaken)
            }
            guard holds || takes else { return connection.cancel() }
            let id = fields["request_id"] as? String ?? ""
            lock.withLock {
                chatItems[to, default: []].append([
                    "kind": "message", "ts": 1_800_000_100 + messageCount, "id": id, "text": fields["text"] as? String ?? "",
                    "attachments": [Int](), "client": request.headers["x-fleet-client"] ?? ""])
            }
            var receipt: [String: Any] = ["ok": true, "request_id": id, "event_id": 501, "replayed": false,
                                          "client": request.headers["x-fleet-client"] ?? "", "created": 1_800_000_100]
            // (a message to an agent of its own chat names it, as the hub's receipt does)
            if let named = fields["recipient"] as? String { receipt["recipient"] = named }
            let reply = Self.reply(200, Self.json(receipt))
            let kept = lock.withLock { () -> Bool in
                guard holding || heldChatNames.contains(to) else { return false }
                held.append((connection, reply))
                return true
            }
            if !kept { send(reply, on: connection) }
        case "POST /ui/needs/7/talk", "POST /ui/needs/8/talk", "POST /ui/tasks/41/control":
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            lock.withLock {
                commandRoutes.append(request.path)
                if let text = fields["text"] as? String { sentWords.append(text) }
            }
            var receipt: [String: Any] = ["ok": true, "request_id": fields["request_id"] as? String ?? "",
                                          "client": request.headers["x-fleet-client"] ?? "", "replayed": false]
            if request.path.hasSuffix("/talk") {
                receipt["need"] = Int(request.path.split(separator: "/")[2]) ?? 0
                receipt["talk"] = [["who": "owner", "text": fields["text"] as? String ?? "", "ts": 1_800_000_060]]
            } else {
                receipt["changed"] = true
                receipt["hold"] = ["id": 91, "task": 41, "kind": "pause", "state": "requested", "attempt": 1]
            }
            let reply = Self.reply(200, Self.json(receipt))
            let kept = lock.withLock { () -> Bool in
                guard holding else { return false }
                held.append((connection, reply))
                return true
            }
            if !kept { send(reply, on: connection) }
        case "POST /ui/needs/7", "POST /ui/needs/8", "POST /ui/needs/9/secret":
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            let item = Int(request.path.split(separator: "/")[2]) ?? 0
            let id = fields["request_id"] as? String ?? ""
            let (takes, known, holds) = lock.withLock { () -> (Bool, Bool, Bool) in
                routes.append(request.path)
                let again = requestIDs.contains(id)
                requestIDs.append(id)
                if let words = fields["answer"] as? String ?? fields["clarify"] as? String { sentWords.append(words) }
                let known = took.contains { $0.request == id }
                let takes = answering == .takes || (answering == .cutsFirst && again)
                if !known && (takes || answering == .cutsAfter) { took.append((item, id)) }
                return (known || takes, known, holding)
            }
            if !known && mode == .refuses {
                return send(Self.reply(409, #"{"error": "this request takes no answer now"}"#), on: connection)
            }
            guard takes else { return connection.cancel() }
            let receipt: [String: Any] = ["ok": true, "request_id": id, "event_id": 100 + item, "replayed": known,
                                          "client": request.headers["x-fleet-client"] ?? "", "created": 1_800_000_100]
            let reply = Self.reply(200, Self.json(receipt))
            if holds {
                let kept = lock.withLock { () -> Bool in
                    // (a let go between the hold's read and this line lets it go now)
                    guard holding else { return false }
                    held.append((connection, reply))
                    return true
                }
                if kept { return }
            }
            send(reply, on: connection)
        default:
            // the chat of another agent of its own: the messages that the hub took
            if route.hasPrefix("GET /ui/mobile/chat/") {
                let agent = String(request.path.split(separator: "/").last ?? "")
                let (database, items) = lock.withLock { (generation, chatItems[agent] ?? []) }
                return send(Self.reply(200, Self.json(["db": database, "agent": agent, "items": items,
                                                       "cursor": 1_800_000_200] as [String: Any])), on: connection)
            }
            send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
    }

    static func json(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The manager's chat: the message of each answer, by its request's number, oldest first.
    private func chat() -> String {
        let (database, answers) = lock.withLock {
            (generation, took.map { ($0.item, $0.request) } + elsewhere.map { ($0, UUID().uuidString.lowercased()) })
        }
        let items: [[String: Any]] = answers.enumerated().map { index, answer in
            ["kind": "message", "ts": 1_800_000_100 + index, "id": answer.1, "text": "Answered", "attachments": [],
             "client": "founderizer-swift/0.1", "answer_to": answer.0]
        }
        return Self.json(["db": database, "agent": "manager", "items": items, "cursor": 1_800_000_200] as [String: Any])
    }

    /// The hub's compact read: the requests open in it, and answered the ones whose answer it took or another hand
    /// gave.
    private func fleet() -> String {
        let (database, answered, words, manager, bad, others) = lock.withLock {
            (generation, Set(took.map(\.item) + elsewhere), wordsOnEight, managerListed, badRows, otherChats)
        }
        func card(_ id: Int) -> [String: Any] {
            let options = id == 7 ? ["Refund it", "Offer a 20% voucher", "Say no, politely"]
                : words ? [] : ["Send it on Monday", "Show me the email first"]
            return ["id": id, "by": "manager", "raised": 1_799_999_000 + id, "todo": "", "options": options,
                    "recommended": id == 8 && words ? "Send it on Monday at 9:00" : NSNull(),
                    "title": id == 7 ? "Refund an order from 45 days ago?" : "Send the spring sale email on Monday?",
                    "why": id == 7 ? "A customer asks for a refund 15 days after the 30-day window."
                        : "The email is written and the list is ready.",
                    "answer": answered.contains(id) ? options.first ?? "Answered" : NSNull(), "clarify": true,
                    "answered": answered.contains(id) ? 1_800_000_100 : NSNull()]
        }
        // request 9 asks for a key, which only the Mac's secure form saves; his words about it close it
        func keyCard() -> [String: Any] {
            ["id": 9, "by": "manager", "kind": "secret", "raised": 1_799_999_009, "todo": "",
             "title": "Enter the API key SHOP_MAIL_KEY for mail.example.com", "why": "The shop's mail key ends today.",
             "answer": answered.contains(9) ? "Answered" : NSNull(),
             "answered": answered.contains(9) ? 1_800_000_100 : NSNull()]
        }
        func sent(_ row: [String: Any]) -> [String: Any] {
            guard let id = row["id"] as? Int, bad.contains(id) else { return row }
            var row = row
            row["raised"] = "soon"
            return row
        }
        let open = ([7, 8].filter { !answered.contains($0) }.map(card) + (answered.contains(9) ? [] : [keyCard()])).map(sent)
        return Self.json([
            "schema_version": 1, "db": database, "time": 1_800_000_000,
            "ui_features": ["mobile", "need_options", "need_clarify", "task_controls", "secret_clarify_phone"]
                + (words ? [NeedRecommended.feature] : []) + (others.isEmpty ? [] : ["direct_chat"]),
            "agents": (manager ? [["name": "manager", "role": "manager", "runtime": "claude", "open_tasks": 0,
                                   "usage": []] as [String: Any]] : [])
                + others.map { ["name": $0, "role": "worker", "runtime": "claude", "open_tasks": 0, "usage": []] as [String: Any] },
            "needs": open,
            "answered_needs": ([7, 8].filter(answered.contains).map(card) + (answered.contains(9) ? [keyCard()] : [])).map(sent),
            "tasks": [], "recent": [], "holds": [], "outcomes": [],
        ] as [String: Any])
    }
}

extension SampleFleetTests {
    /// The key comes back, as Face ID gives it (`MobileStore.unlock`).
    @MainActor private static func unlock(_ store: MobileStore, _ presence: PresenceStandIn) async throws {
        let unlocking = Task { await store.unlock() }
        try await until { presence.asked }
        presence.answer("the key of this check")
        await unlocking.value
    }

    /// Runs `body` with a store that read the answer hub, and leaves nothing of it: no key, no reading, no request.
    /// `presence`: the stand-in for Face ID that reads the check's key (`unlock`), for a check that locks the key.
    @MainActor private static func withAnswerHub(presence: PresenceStandIn? = nil,
                                                 _ body: (MobileStore, AnswerHub) async throws -> Void) async throws {
        // the generation of the drafts that the check's reads record goes with it: a later check's drafts stay
        let place = UserDefaults.standard.object(forKey: "answerDraftsPlace")
        defer {
            if let place { UserDefaults.standard.set(place, forKey: "answerDraftsPlace") }
            else { UserDefaults.standard.removeObject(forKey: "answerDraftsPlace") }
        }
        try await withoutHub {
            try await keepingReadings {
                let hub = AnswerHub()
                defer { hub.stop() }
                let address = try await hub.start()
                // A key of the check's own, which holds none: the reads go with no key, and an enrolled phone's key is
                // never touched.
                let holder = DeviceKey(account: "device-key-answer-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = MobileStore(deviceKey: presence.map(holder.answering) ?? holder)
                try #require(store.pending == nil, "the simulator holds a request of its own")
                // whatever this check leaves in the Outbox goes with it
                defer { Self.clearOutbox() }
                store.addressText = address
                await store.connect()
                try #require(store.canWrite && store.openNeeds.map(\.id).sorted() == [7, 8, 9])
                var failure: Error?
                do { try await body(store, hub) } catch { failure = error }
                // a press that still waits goes to this hub, or drops, before the check cleans up
                for _ in 0..<60 where !store.waitingPresses.isEmpty || store.sending {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if let failure { throw failure }
            }
        }
    }

    /// **A request of another generation leaves at the first read of the new one** (the owner, 22 November 2026:
    /// "cards on the phone are left with Sending... and never complete"; `MobileStore.readSnapshot`): an answer whose
    /// send the hub cut waits unsent in the Outbox; the hub's next read has a new generation; that read takes the
    /// request off the phone, nothing of it goes, and a press then goes. The bug that this stops: the request of the
    /// gone generation stayed for ever, also after a start of the app; it can never go (it goes only to its own),
    /// Settings offered no control for it, and every later answer of the phone waited behind it under "Sending…".
    /// **Also a message of the old generation that is on its way when the generation changes** (R23): it leaves with
    /// the same read, and its late receipt changes nothing of the new generation and sends nothing again.
    @MainActor @Test("a request of another generation leaves at the first read of the new one, and a press goes",
                     .timeLimit(.minutes(1)))
    func aRequestOfAnotherGenerationLeaves() async throws {
        // (the drafts that it writes go back with the check: `withAnswerHub` keeps them, `keepingReadings`)
        try await Self.withAnswerHub { store, hub in
            // (a send that got no answer goes again by itself, `MobileStore.resends`: here the first send is the last)
            store.resends = 0
            hub.mode = .cutsBefore
            store.press(needID: 7, choice: 0)
            try await Self.until { hub.tries.count == 1 && !store.sending }
            let cut = try #require(store.pending, "the cut answer is not in the Outbox")
            try #require(cut.needID == 7 && cut.refusal == nil &&
                         !store.canWrite(in: .need(7)) && store.canWrite(in: .need(8)))
            // a message of the old generation is on its way, in another lane: the hub holds its receipt
            hub.listsManager = true
            await store.refresh()
            try #require(store.canChat(with: "manager"), "the manager takes no message here")
            hub.holdsReceipts = true
            store.setDraft("Ship the newsletter on Monday.", for: "manager")
            Task { _ = await store.send(to: "manager") }
            try await Self.until { hub.messageTries == 1 && store.isSending(in: .chat("manager")) }

            // the hub's new generation: its first read takes both requests off the phone
            hub.mode = .takes
            hub.database = "gen-answers-2"
            await store.refresh()
            try #require(store.snapshot?.db == "gen-answers-2" && store.readError == nil)
            #expect(store.pending == nil, "a request of the old generation stays")
            #expect(try Outbox(file: Self.support.appendingPathComponent("pending.json")).load() == nil)
            // the message's receipt comes late: nothing of the new generation takes it, and nothing goes again
            hub.letGo()
            // (its send holds no lane any more, so `sending` says nothing of it: its answer comes within this time)
            try await Task.sleep(for: .milliseconds(500))
            try await Self.until { !store.sending }
            #expect(store.pending == nil && store.delivered == nil && hub.messageTries == 1,
                    "the late receipt of the old generation's message changed the new one")

            // and a press goes
            store.press(needID: 8, choice: 1)
            try await Self.until { !hub.taken.isEmpty && store.pending == nil && !store.sending }
            #expect(hub.taken == [8] && hub.tries == ["/ui/needs/7", "/ui/needs/8"])
        }
    }

    /// **A read finds an answer whose receipt was lost, and clears one that another hand overtook** (the owner, 22
    /// November 2026: "cards on the phone are left with Sending... and never complete"; `MobileStore.confirmAnswer`):
    /// the hub takes card 7's answer and cuts the connection; the next read no longer lists 7 as open and has the
    /// request's number in the manager's chat, so the request ends as its receipt would have ended it, sent once. The
    /// hub cuts card 8's answer before it takes it, and another hand answers card 8: the next read clears the request,
    /// and nothing of it goes again. **With the sends that go again by itself** (`MobileStore.resend`): the read at the
    /// end of card 7's send no longer lists 7 as open, so the answer does not go again before the next read confirms
    /// it. The bugs that this stops: an answer whose receipt was lost, or one that the Mac or a notification
    /// overtook, stayed in the Outbox, and every later answer waited behind it under "Sending…"; an answer whose item
    /// closed went again by itself. **With a reading that leaves out a row that does not decode** (`SoftList`): card 7's
    /// read leaves key card 9 out and still ends the request, because it shows 7 answered; card 8's first read after its
    /// cut leaves 8 itself out, shows it in neither list, and keeps the request. The bugs that this stops: such a reading
    /// cleared his answer to the item that it left out as one that another hand gave, and he lost it with no word; or it
    /// kept every answer, also one whose item it shows answered, and every later write waited behind the bad row.
    @MainActor @Test("a read finds an answer whose receipt was lost, and clears one that another hand overtook",
                     .timeLimit(.minutes(1)))
    func aReadFindsAnAnswerWhoseReceiptWasLost() async throws {
        try await Self.withAnswerHub { store, hub in
            hub.mode = .cutsAfter
            store.press(needID: 7, choice: 1)
            // (the read at the end of the send comes while it still holds `sending`: the next read is the one)
            try await Self.until { !hub.tries.isEmpty && !store.sending }
            try #require(store.pending?.needID == 7 && store.pending?.refusal == nil, "the cut answer is not kept")
            hub.breaks = [9]
            await store.refresh()
            try #require(store.snapshot?.leavesNeedsOut == true && store.readError == nil)
            #expect(store.pending == nil, "the answer whose receipt was lost stays in the Outbox")
            #expect(hub.tries == ["/ui/needs/7"] && hub.taken == [7])
            #expect(!store.openNeeds.contains { $0.id == 7 })
            hub.breaks = []

            // (the read at the end of card 8's send fails, so nothing goes again before another hand answers it)
            hub.mode = .cutsBefore
            hub.failsReads = 1
            store.press(needID: 8, choice: 0)
            try await Self.until { hub.tries.count == 2 && !store.sending }
            try #require(store.pending?.needID == 8 && store.pending?.refusal == nil, "the cut answer is not kept")
            // card 8's row does not decode: the reading shows 8 in neither list, and the request stays
            hub.breaks = [8]
            await store.refresh()
            try #require(store.snapshot?.leavesNeedsOut == true && store.readError == nil)
            #expect(store.pending?.needID == 8, "the answer of the item that the reading left out left the Outbox")
            hub.breaks = []
            hub.answerElsewhere(8)
            hub.mode = .takes
            await store.refresh()
            #expect(store.pending == nil, "the answer that another hand overtook stays in the Outbox")
            #expect(hub.tries == ["/ui/needs/7", "/ui/needs/8"] && hub.taken == [7])
        }
    }

    /// **The answer that the hub took stays taken until a read that worked** (the owner, 22 November 2026: "cards on
    /// the phone are left with Sending... and never complete"; `MobileStore.decideTaken`): the hub gives the receipt of
    /// card 7's answer and fails the read after it; the card keeps his answer meanwhile, and the next read that works,
    /// which has 7 answered, folds it away. The bug that this stops: the failed read decided, the card stood open again
    /// with no sign, and a second press met the hub's "already answered".
    @MainActor @Test("the answer that the hub took stays taken until a read that worked", .timeLimit(.minutes(1)))
    func aTakenAnswerStaysUntilAReadThatWorked() async throws {
        try await Self.withAnswerHub { store, hub in
            hub.failsReads = 1
            store.press(needID: 7, choice: 2)
            try await Self.until { hub.taken == [7] && store.pending == nil && !store.sending }
            try #require(hub.taken == [7] && store.readError != nil, "the read after the receipt did not fail")
            #expect(store.givenAnswer(to: 7) == .option(2), "the card stands open again after a read that failed")

            await store.refresh()
            #expect(store.readError == nil && !store.openNeeds.contains { $0.id == 7 })
            #expect(hub.tries == ["/ui/needs/7"])
        }
    }

    /// **A stopped answer and a chat that waits for its receipt hold no other lane, and a chat's second message waits
    /// behind its first** (R23's acceptance, through the phone's own sends: `OutboxScope`, `MobileStore.canWrite(in:)`,
    /// `drain`): the hub cuts card 8's answer and still lists 8 as open, and card 8 shows "Not sent" with Try again;
    /// Nova's message waits for its receipt, which the hub holds; meanwhile card 7's press and Atlas's message go and
    /// the hub takes them, and Nova's second message waits in her lane, unsent; at her first message's receipt the
    /// second goes, after it; Try again then sends card 8's request once. The bugs that this stops: one request that
    /// waits for its receipt held every other chat and card; a chat's later message overtook an earlier one; a stopped
    /// answer left its card with no Try again.
    @MainActor @Test("a stopped answer and a held chat hold no other lane, and a chat's second message waits behind its first",
                     .timeLimit(.minutes(1)))
    func aPressBehindAStoppedAnswerSaysSo() async throws {
        // (the drafts that it writes go back with the check: `withAnswerHub` keeps them, `keepingReadings`)
        try await Self.withAnswerHub { store, hub in
            store.answerWait = .milliseconds(100)
            // (a send that got no answer goes again by itself, `MobileStore.resends`: here the first send is the last)
            store.resends = 0
            hub.chats = ["nova", "atlas"]
            hub.takesChats = true
            await store.refresh()
            try #require(store.canChat(with: "nova") && store.canChat(with: "atlas"), "the chats take no message here")
            hub.mode = .cutsBefore
            store.press(needID: 8, choice: 0)
            try await Self.until { hub.tries.count == 1 && !store.sending }
            try #require(store.pending?.needID == 8 && store.pending?.refusal == nil && store.canRetry)

            let stoppedCard = try #require(store.openNeeds.first { $0.id == 8 })
            let eightWindow = CardWindow(NeedCard(store: store, need: stoppedCard, header: true))
            defer { eightWindow.close() }
            try await Task.sleep(for: .milliseconds(300))
            let eightWords = eightWindow.labels
            #expect(eightWords.contains { $0.contains("Not sent") } && eightWords.contains { $0.contains("Try again") },
                    "the stopped card does not show Not sent with Try again")

            // Nova's message waits for its receipt, and her second one waits behind it, unsent
            hub.mode = .takes
            hub.heldChats = ["nova"]
            store.setDraft("Check the deploy.", for: "nova")
            Task { _ = await store.send(to: "nova") }
            try await Self.until { hub.chatOrder == ["nova: Check the deploy."] && store.isSending(in: .chat("nova")) }
            store.setDraft("Then tag the release.", for: "nova")
            Task { _ = await store.send(to: "nova") }
            try await Self.until { store.outboxQueue.requests(in: .chat("nova")).count == 2 }

            // card 7's press and Atlas's message go meanwhile, and the hub takes them
            let need = try #require(store.openNeeds.first { $0.id == 7 })
            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            let pressed = window.press("need-option-7-1")
            #expect(pressed)
            store.setDraft("Run the benchmarks.", for: "atlas")
            let held = await store.send(to: "atlas")
            #expect(held == nil)
            try await Self.until { hub.taken == [7] && store.pending(in: .chat("atlas")) == nil }
            #expect(hub.chatOrder == ["nova: Check the deploy.", "atlas: Run the benchmarks."],
                    "Nova's second message went before her first one's receipt")
            #expect(store.outboxQueue.requests(in: .chat("nova")).map(\.text) == ["Check the deploy.", "Then tag the release."])
            #expect(store.pending(in: .need(8))?.needID == 8 && store.pending(in: .need(8))?.refusal == nil,
                    "card 8's stopped answer left the Outbox before Try again")

            // at Nova's first receipt her second message goes, after it
            hub.letGo()
            try await Self.until {
                store.outboxQueue.requests(in: .chat("nova")).isEmpty && !store.isSending(in: .chat("nova"))
            }
            #expect(hub.chatOrder == ["nova: Check the deploy.", "atlas: Run the benchmarks.", "nova: Then tag the release."])

            await store.retry()
            try await Self.until { hub.taken.count == 2 && store.pending == nil && !store.sending }
            #expect(hub.taken == [7, 8] && hub.tries == ["/ui/needs/8", "/ui/needs/7", "/ui/needs/8"])
        }
    }

    /// **A message whose receipt was lost, and that a read finds in its chat, lets the message behind it go** (R23, the
    /// readers' round 2): Nova's first message reaches the hub, which writes it to her chat and loses its receipt,
    /// while her second one waits behind it; the next read finds the first in Nova's chat and ends it, and the second
    /// goes by itself, after it, once. The bug that this stops: the read ended the first and left the second in the
    /// Outbox with no send and no Try again, and every later message to Nova waited behind it. **Also when the four
    /// other lanes have more and the key locks before a slot opens** (R23's readers of round 4): the claim of the slot
    /// took the second's place in line and its send stopped at the locked key, so after the unlock it waited for ever.
    @MainActor @Test("a message that a read confirms after its receipt was lost lets the next one go",
                     .timeLimit(.minutes(1)))
    func aMessageThatAReadConfirmsLetsTheNextOneGo() async throws {
        let presence = PresenceStandIn()
        try await Self.withAnswerHub(presence: presence) { store, hub in
            // (a send that got no answer goes again by itself, `MobileStore.resends`: here the first send is the last)
            store.resends = 0
            let otherChats = ["atlas", "orla", "sage", "remy"]
            hub.chats = ["nova"] + otherChats
            hub.takesChats = true
            await store.refresh()
            try #require(store.canChat(with: "nova"), "Nova's chat takes no message here")
            hub.heldChats = ["nova"]
            store.setDraft("Check the deploy.", for: "nova")
            Task { _ = await store.send(to: "nova") }
            try await Self.until { hub.chatOrder == ["nova: Check the deploy."] && store.isSending(in: .chat("nova")) }
            store.setDraft("Then tag the release.", for: "nova")
            Task { _ = await store.send(to: "nova") }
            try await Self.until { store.outboxQueue.requests(in: .chat("nova")).count == 2 }

            // the hub took the first one and its receipt is lost: the send stops there, and the second waits unsent
            try await Self.until { hub.heldCount == 1 }
            try #require(hub.heldCount == 1)
            hub.cutHeld()
            try await Self.until { !store.isSending(in: .chat("nova")) }
            #expect(hub.chatOrder == ["nova: Check the deploy."], "the second message went before the first one's receipt")
            #expect(store.outboxQueue.requests(in: .chat("nova")).map(\.text) == ["Check the deploy.", "Then tag the release."])

            hub.heldChats = Set(otherChats)
            defer { hub.letGo() }
            for agent in otherChats {
                store.setDraft("Hold this slot.", for: agent)
                Task { _ = await store.send(to: agent) }
            }
            try await Self.until { hub.heldCount == 4 }
            try #require(hub.heldCount == 4 && store.outboxQueue.sendingScopes.count == 4)
            for agent in otherChats {
                store.setDraft("More for \(agent).", for: agent)
                Task { _ = await store.send(to: agent) }
            }
            try await Self.until { otherChats.allSatisfy { store.outboxQueue.requests(in: .chat($0)).count == 2 } }
            store.setDraft("Check the deploy.", for: "nova")
            await store.refresh()
            try #require(store.outboxQueue.requests(in: .chat("nova")).map(\.text) == ["Then tag the release."])
            #expect(store.draft(for: "nova") == "Check the deploy.", "the read cleared a newly typed draft")

            // the key locks before a slot opens: the second keeps its place in line, and goes at the unlock
            try await Self.unlock(store, presence)
            store.lockKey()
            hub.releaseOneReceipt()
            try await Self.until { hub.heldCount == 3 && store.outboxQueue.sendingScopes.count == 3 }
            try await Task.sleep(for: .milliseconds(300))
            #expect(!hub.chatOrder.contains("nova: Then tag the release."), "the second went with the key locked")
            try await Self.unlock(store, presence)
            try await Self.until { store.pending(in: .chat("nova")) == nil }
            #expect(store.pending(in: .chat("nova")) == nil, "the second waited after the unlock")
            hub.letGo()
            try await Self.until { store.outboxQueue.isEmpty && !store.sending }
            #expect(store.outboxQueue.isEmpty && !store.sending)
            #expect(hub.chatOrder.filter { $0.hasPrefix("nova:") } == ["nova: Check the deploy.", "nova: Then tag the release."])
        }
    }

    /// **An answer on its way has the ring in the check's place, and no word; the hub's receipt puts the check there**
    /// (F10, B1: the owner's "Yes, as drawn" of 22 November 2026 to "a ring that turns, then the check, with no word";
    /// `NeedCard.going`, `SendingRing`): while the hub holds the receipt of card 7's answer and the other three concurrent
    /// scope slots, card 7's folded line has the ring, which VoiceOver reads as "Sending", and no Undo, and nothing under
    /// the card says "Sending…", past the second after which those words came. **A press on card 8 while every scope slot
    /// is taken is saved and waits in line for one** (R23's first reader of round 5): it has the ring and no Undo, as an
    /// answer on its way, and nothing of it reaches the hub before a slot opens. At the receipt the ring goes and the
    /// check stands.
    @MainActor @Test("an answer on its way has the ring and no word, and the check once the hub took it",
                     .timeLimit(.minutes(1)))
    func anAnswerOnItsWayHasTheRingThenTheCheck() async throws {
        try await Self.withAnswerHub { store, hub in
            let seven = try #require(store.openNeeds.first { $0.id == 7 })
            let eight = try #require(store.openNeeds.first { $0.id == 8 })
            let window = CardWindow(NeedCard(store: store, need: seven, header: true))
            defer { window.close() }
            let other = CardWindow(NeedCard(store: store, need: eight, header: true))
            defer { other.close() }
            try await Task.sleep(for: .milliseconds(300))
            store.answerWait = .milliseconds(100)
            // the manager's chat takes a message here, for the fourth lane (`AnswerHub.listsManager`)
            hub.listsManager = true
            await store.refresh()
            try #require(store.canChat(with: "manager"), "the manager takes no message here")
            hub.holdsReceipts = true
            #expect(window.press("need-option-7-0"))
            // Occupy the remaining 3 concurrent scope slots so card 8's answer waits in line for one.
            Task { _ = await store.clarify(needID: 9, words: "Which environment?") }
            Task { await store.pause(task: 41) }
            store.setDraft("Ping", for: "manager")
            Task { _ = await store.send(to: "manager") }
            try await Self.until { store.outboxQueue.sendingScopes.count == Outbox.maxConcurrentScopes }
            // all four reached the hub, which holds their receipts, before card 8's press
            try await Self.until {
                Set(hub.tries) == ["/ui/needs/7", "/ui/needs/9/secret"] && hub.commands == ["/ui/tasks/41/control"]
                    && hub.messageTries == 1
            }
            #expect(other.press("need-option-8-1"))
            try await Self.until { store.outboxQueue.waitsForSlot(.need(8)) }
            // past the second after which "Sending…" stood under the card
            try await Task.sleep(for: .milliseconds(1_300))
            #expect(window.parts["need-ring-7"]?.accessibilityLabel == "Sending", "an answer on its way has no ring")
            #expect(!window.parts.keys.contains("need-undo-7"), "an answer that left the phone has Undo")
            #expect(!window.labels.contains { $0.contains("Sending…") } && window.parts["waiting-answer"] == nil,
                    "words stand under the card of an answer on its way")
            #expect(NeedCard.going(seven, store: store, given: store.givenAnswer(to: 7))?.checks == false,
                    "the check stands before the hub took the answer")
            #expect(other.parts.keys.contains("need-ring-8") && !other.parts.keys.contains("need-undo-8"),
                    "an answer that waits in line for a slot has no ring, or Undo that cannot take it back")
            #expect(!hub.tries.contains("/ui/needs/8"), "card 8's answer went while every slot was taken")

            hub.letGo()
            try await Self.until { Set(hub.taken).isSuperset(of: [7, 8]) && store.pending == nil && !store.sending }
            try await Task.sleep(for: .milliseconds(300))
            #expect(!window.parts.keys.contains("need-ring-7"), "the ring stays once the hub took the answer")
            #expect(NeedCard.going(seven, store: store, given: store.givenAnswer(to: 7))?.checks == true,
                    "the answer that the hub took has no check")
        }
    }

    /// **An answer whose send got no answer goes again by itself, at most two more times, while the app stays in
    /// front** (F10, C1: the owner's "Yes" of 22 November 2026; `MobileStore.resend`): the hub cuts card 7's first send
    /// and fails the read after it; nothing goes until a read works, the card keeps its ring meanwhile and does not
    /// say "Not sent", and then the same request goes once more and the hub takes it. A hub that cuts every send of
    /// card 8 gets three, and then the card says "Not sent". After a leave of the front a read that works sends
    /// nothing by itself, and his Try again still sends the same request. **A chat message is no answer**: one that
    /// got no answer waits for his Try again (his yes was for an answer). The bugs that this stops: a cut send that
    /// waited for his Try again while he looked at the card; a send that goes again with no end, or a new number that
    /// the hub would count twice; one that goes again after the app left the front; a chat message sent again with
    /// no yes of his.
    @MainActor @Test("a send that got no answer goes again after a read that worked, at most twice, only in front",
                     .timeLimit(.minutes(1)))
    func aSendThatGotNoAnswerGoesAgainByItself() async throws {
        try await Self.withAnswerHub { store, hub in
            hub.mode = .cutsFirst
            hub.failsReads = 1
            store.press(needID: 7, choice: 0)
            try await Self.until { hub.tries.count == 1 && !store.sending }
            try await Task.sleep(for: .milliseconds(300))
            #expect(hub.tries.count == 1, "it went again after a read that failed")
            let seven = try #require(store.openNeeds.first { $0.id == 7 })
            #expect(NeedCard.going(seven, store: store, given: store.givenAnswer(to: 7))?.mark == .ring
                    && !store.waitsUnsent(for: 7), "the card says Not sent while its answer goes again")
            await store.refresh()
            try await Self.until { hub.taken == [7] && store.pending == nil && !store.sending }
            #expect(hub.tries == ["/ui/needs/7", "/ui/needs/7"] && Set(hub.tryIDs).count == 1)

            // at most two more times
            hub.mode = .cutsBefore
            store.press(needID: 8, choice: 1)
            try await Self.until { hub.tries.count == 5 && !store.sending }
            try await Task.sleep(for: .milliseconds(400))
            await store.refresh()
            try await Task.sleep(for: .milliseconds(400))
            #expect(hub.tries.count == 5, "card 8's answer went \(hub.tries.count - 2) times")
            #expect(Set(hub.tryIDs.suffix(3)).count == 1, "it went again with a new number")
            #expect(store.waitsUnsent(for: 8), "the card does not say Not sent after its third send")

            // his Try again is a send of his own; after a leave of the front nothing goes by itself
            hub.failsReads = 1
            await store.retry()
            #expect(hub.tries.count == 6 && !store.resendsLeft.isEmpty)
            store.setForeground(false)
            store.setForeground(true)
            #expect(store.resendsLeft.isEmpty && store.waitsUnsent(for: 8))
            await store.refresh()
            try await Task.sleep(for: .milliseconds(400))
            #expect(hub.tries.count == 6, "it went by itself after a leave of the front")
            hub.mode = .takes
            await store.retry()
            try await Self.until { store.pending == nil && !store.sending }
            #expect(hub.taken == [7, 8] && Set(hub.tryIDs.suffix(5)).count == 1)

            // a chat message that got no answer is not sent again by itself
            let drafts = UserDefaults.standard.object(forKey: "agentDrafts")
            defer {
                if let drafts { UserDefaults.standard.set(drafts, forKey: "agentDrafts") }
                else { UserDefaults.standard.removeObject(forKey: "agentDrafts") }
            }
            hub.listsManager = true
            await store.refresh()
            try #require(store.canWrite && store.canChat(with: "manager"), "the manager takes no message here")
            store.setDraft("Ship the newsletter on Monday.", for: "manager")
            #expect(await store.send(to: "manager") == nil)
            try await Self.until { hub.messageTries == 1 && !store.sending }
            await store.refresh()
            try await Task.sleep(for: .milliseconds(400))
            #expect(hub.messageTries == 1 && store.resendsLeft.isEmpty, "a chat message went again by itself")
            #expect(store.pending != nil && store.pending?.needID == nil && store.pending?.refusal == nil,
                    "the cut message left the Outbox")
        }
    }

    /// **A refused answer of a card that another hand answered leaves at the read that its send makes** (the owner,
    /// 22 November 2026: "cards on the phone are left with Sending... and never complete"; `MobileStore.readSnapshot`):
    /// the Mac answers card 7, the hub refuses the phone's answer to it, and the read at the end of that send no longer
    /// lists 7 as open, so the request leaves, and no "Refused" stays. The bug that this stops: that read came while
    /// the send still held `sending`, which a Discard waits for, and the later reads of an unchanged fleet answer 304,
    /// so the request stood in Settings as "Refused", with reads every 10 seconds, until the next write.
    @MainActor @Test("a refused answer of a card that another hand answered leaves at the read of its send",
                     .timeLimit(.minutes(1)))
    func aRefusedAnswerOfAClosedCardLeaves() async throws {
        try await Self.withAnswerHub { store, hub in
            hub.answerElsewhere(7)
            hub.mode = .refuses
            store.press(needID: 7, choice: 0)
            try await Self.until { hub.tries.count == 1 && !store.sending }
            try #require(hub.tries == ["/ui/needs/7"] && !store.openNeeds.contains { $0.id == 7 })
            #expect(store.pending == nil, "the refused answer of a card that closed stays")
            #expect(try Outbox(file: Self.support.appendingPathComponent("pending.json")).load() == nil)
        }
    }

    /// **A Pause and a message under a card go after a refused answer** (the owner, 22 November 2026: "cards on the
    /// phone are left with Sending... and never complete"; the doors `MobileStore.pause(task:)` and
    /// `talk(needID:words:)`): the hub refuses card 8's answer, and card 8 stays open; a task's Pause then goes, and so
    /// does his message under card 7 after a second refusal; **card 8's refusal stays in its own lane** (R23, the
    /// readers' round 2), with its line and its Discard, and a new press on card 8 takes its place. The bugs that this
    /// stops: a door that saves a request while a refused one is in the Outbox, which refuses a second request, so the
    /// phone says that sending is blocked and nothing goes; a door that waits behind the refusal; and a write of
    /// another lane that discards the refusal.
    @MainActor @Test("a Pause and a message under a card go after a refused answer", .timeLimit(.minutes(1)))
    func aPauseAndAMessageGoAfterARefusedAnswer() async throws {
        try await Self.withAnswerHub { store, hub in
            hub.mode = .refuses
            store.press(needID: 8, choice: 1)
            try await Self.until { hub.tries.count == 1 && !store.sending }
            try #require(store.pending?.needID == 8 && store.pending?.refusal != nil)
            try #require(store.openNeeds.contains { $0.id == 8 })

            let first = try #require(store.pending)
            await store.pause(task: 41)
            #expect(hub.commands == ["/ui/tasks/41/control"], "the Pause did not go after the refused answer")
            #expect(store.pending(in: .task(41)) == nil && store.storageError == nil)
            #expect(store.pending(in: .need(8))?.requestID == first.requestID, "the Pause discarded card 8's refusal")

            store.press(needID: 8, choice: 0)
            try await Self.until { hub.tries.count == 2 && !store.sending }
            let second = try #require(store.pending(in: .need(8)))
            try #require(second.refusal != nil && second.requestID != first.requestID)
            await store.talk(needID: 7, words: "Is it the same customer as last month?")
            #expect(hub.commands == ["/ui/tasks/41/control", "/ui/needs/7/talk"],
                    "the message under the card did not go after the refused answer")
            #expect(store.pending(in: .need(7)) == nil && store.storageError == nil)
            #expect(store.pending(in: .need(8))?.requestID == second.requestID, "the message discarded card 8's refusal")
        }
    }

    /// **Words that look like a key wait for his choice in the answer's box** (`NeedAnswerBox`, `MobileStore.holdSend`,
    /// `NeedKeyHold`; the owner, 22 November 2026: "Yes, the same in both", as the chat's Keep it): Send on an answer
    /// that holds a made-up key shows the line over the field, "That looks like a key. Never send a key in a message.",
    /// with Keep it, starts no wait with Undo, and the hub gets no request, also from the store's own Send; the words
    /// stay in the field. Any change of the words takes the line and Keep it away, also a change from outside the box,
    /// and the same words again show no line until a Send. A new generation empties the box, and the hold of the old
    /// one shows no line and its Keep it sends nothing. Keep it of other words sends nothing; Keep it sends those exact
    /// words, after their wait, once. A plain answer goes. The bugs that this stops: the box sent such words with no
    /// look, into the agent's conversation, where nothing masks a key before it is read; it then held back a normal
    /// link that looks like a key with no way past (a meeting link, a shared file's link); a Keep it that sent words
    /// that he no longer saw; and the old generation's words in the new item 7's box, which a plain Send sent there.
    @MainActor @Test("an answer that looks like a key waits for Keep it, which sends those exact words once",
                     .timeLimit(.minutes(1)))
    func anAnswerThatLooksLikeAKeyIsHeldBack() async throws {
        try await Self.withAnswerHub { store, hub in
            store.answerWait = .milliseconds(100)
            defer { store.setAnswerDraft("", for: 7); store.setAnswerDraft("", for: 8) }
            let need = try #require(store.openNeeds.first { $0.id == 7 })
            let window = CardWindow(NeedCard(store: store, need: need, header: false))
            defer { window.close() }
            // a made-up key, from two parts, so no file holds a key's whole shape
            let key = "Use this one: " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)
            store.setAnswerDraft(key, for: 7)
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("send-answer-7"))
            try await Task.sleep(for: .milliseconds(400))
            #expect(window.parts.keys.contains("answer-key-7"), "no line says that the words look like a key")
            #expect(window.parts.keys.contains("answer-keep-7"), "the line has no Keep it")
            #expect(store.heldAnswer(to: 7) == nil && store.waitingPresses.isEmpty && store.pending == nil)
            #expect(store.answerDraft(for: 7) == key)
            // the store's own Send holds them back too, and Keep it of other words sends nothing
            let hold = try #require(store.holdSend(needID: 7))
            #expect(hold.need == 7 && hold.box == .answer && hold.words == key && store.isCurrent(hold))
            let other = MobileStore.NeedKeyHold(hub: hold.hub, database: hold.database, need: 7, box: .answer,
                                                words: key + "!")
            #expect(store.holdSend(needID: 7, keeping: other) == hold)
            await store.send(needID: 7)
            try await Task.sleep(for: .milliseconds(400))
            #expect(store.heldAnswer(to: 7) == nil && store.pending == nil && hub.tries.isEmpty)

            // a change of the words, here a space at their end from outside the box, takes the line and Keep it away,
            // and the same words again show none until a Send
            store.setAnswerDraft(key + " ", for: 7)
            try await Task.sleep(for: .milliseconds(300))
            #expect(!window.parts.keys.contains("answer-key-7") && !window.parts.keys.contains("answer-keep-7"))
            store.setAnswerDraft(key, for: 7)
            try await Task.sleep(for: .milliseconds(300))
            #expect(!window.parts.keys.contains("answer-key-7"), "the line came back with no Send")

            // a hold of another generation: no line, and its Keep it sends nothing
            #expect(window.press("send-answer-7"))
            try await Task.sleep(for: .milliseconds(300))
            let before = try #require(store.holdSend(needID: 7))
            hub.database = "gen-answers-2"
            await store.refresh()
            try #require(store.snapshot?.db == "gen-answers-2")
            try await Task.sleep(for: .milliseconds(300))
            #expect(!store.isCurrent(before) && !window.parts.keys.contains("answer-keep-7"))
            // the old generation's words stand in no box of the new one: its item 7 is another item
            #expect(store.answerDraft(for: 7).isEmpty, "the old generation's words stand in the new item 7's box")
            store.setAnswerDraft(key, for: 7)
            #expect(store.holdSend(needID: 7, keeping: before) != nil)
            try await Task.sleep(for: .milliseconds(300))
            #expect(hub.tries.isEmpty && store.heldAnswer(to: 7) == nil, "the Keep it of another generation sent")

            // Send again, then Keep it: those exact words wait their wait with Undo, and go once
            #expect(window.press("send-answer-7"))
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("answer-keep-7"), "the line has no Keep it to press")
            try await Self.until { hub.taken == [7] && store.pending == nil && !store.sending }
            try await Task.sleep(for: .milliseconds(600))
            #expect(hub.tries == ["/ui/needs/7"] && hub.words == [key], "Keep it did not send those words once")

            // a plain answer goes
            store.setAnswerDraft("Send it, but on Tuesday", for: 8)
            #expect(store.holdSend(needID: 8) == nil)
            try await Self.until { hub.taken == [7, 8] && store.pending == nil && !store.sending }
            #expect(hub.words == [key, "Send it, but on Tuesday"])
        }
    }

    /// **An answer's draft keeps no words that look like a key on the phone's disk, and leaves when its request
    /// closes** (`MobileStore.setAnswerDraft`, `keepAnswerDrafts`, `readSnapshot`), as the words of Needs
    /// clarification, which stay in memory only: a key pasted into an answer by mistake stayed in the app's settings
    /// file, also after its request was answered elsewhere. Drafts that an earlier build kept leave the disk at the
    /// store's start, and stay in memory. A plain draft is kept until its request closes, and while the same fleet's
    /// generation answers at another address; a new generation takes it away.
    @MainActor @Test("an answer's draft keeps no key-like words on the disk, and leaves when its request closes",
                     .timeLimit(.minutes(1)))
    func anAnswersDraftKeepsNoKeyOnTheDisk() async throws {
        func onDisk() -> [String: String] {
            UserDefaults.standard.dictionary(forKey: "answerDrafts") as? [String: String] ?? [:]
        }
        let saved = (UserDefaults.standard.object(forKey: "answerDrafts"),
                     UserDefaults.standard.object(forKey: "answerDraftsPlace"))
        defer {
            if let drafts = saved.0 { UserDefaults.standard.set(drafts, forKey: "answerDrafts") }
            else { UserDefaults.standard.removeObject(forKey: "answerDrafts") }
            if let place = saved.1 { UserDefaults.standard.set(place, forKey: "answerDraftsPlace") }
            else { UserDefaults.standard.removeObject(forKey: "answerDraftsPlace") }
        }
        // drafts as an earlier build kept them, a key-like one among them, with no record of their hub
        let key = "Use this one: " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)
        UserDefaults.standard.set(["7": key, "8": "Send it on Tuesday"], forKey: "answerDrafts")
        UserDefaults.standard.removeObject(forKey: "answerDraftsPlace")
        try await Self.withAnswerHub { store, hub in
            defer { store.setAnswerDraft("", for: 7); store.setAnswerDraft("", for: 8) }
            #expect(onDisk()["7"] == nil, "the key-like words of an earlier build stay on the phone's disk")
            #expect(store.answerDraft(for: 7) == key && store.answerDraft(for: 8) == "Send it on Tuesday")
            #expect(onDisk()["8"] == "Send it on Tuesday")
            // a key-like draft written now stays in memory only
            store.setAnswerDraft(key + " now", for: 7)
            #expect(store.answerDraft(for: 7) == key + " now" && onDisk()["7"] == nil)
            // another hand answers request 8: the next read takes its draft away, from memory and from the disk
            hub.answerElsewhere(8)
            await store.refresh()
            try #require(!store.openNeeds.contains { $0.id == 8 })
            #expect(store.answerDraft(for: 8).isEmpty && onDisk()["8"] == nil, "the draft of a closed request stays")
            #expect(store.answerDraft(for: 7) == key + " now")

            // the same fleet at another address keeps its drafts; a new generation there takes them away
            store.setAnswerDraft("Refund it in full", for: 7)
            let moved = AnswerHub()
            defer { moved.stop() }
            store.addressText = try await moved.start()
            await store.connect()
            try #require(store.readError == nil && store.snapshot?.db == "gen-answers-1")
            #expect(store.answerDraft(for: 7) == "Refund it in full" && onDisk()["7"] == "Refund it in full",
                    "the same generation at another address lost its drafts")
            moved.database = "gen-answers-2"
            await store.refresh()
            try #require(store.snapshot?.db == "gen-answers-2")
            #expect(store.answerDraft(for: 7).isEmpty && onDisk()["7"] == nil, "a new generation kept the old drafts")
        }
    }

    /// **His message under a card that looks like a key waits for Keep it; his words about a key request never go**
    /// (the field of Needs clarification, `NeedClarify`; `MobileStore.talk(needID:words:keeping:)` and
    /// `clarify(needID:words:)`; the owner, 22 November 2026: "Yes, the same in both", and the area's call "as on the
    /// Mac" for a key request): on an ordinary card Send shows the line over the field with Keep it, and nothing is
    /// saved; any change of the words takes them away, a space at their end too, and the same words again show none
    /// until a Send; Keep it sends those exact words once, on the card's own route. On a key request (card 9) the line
    /// stands with no Keep it, and such words never go, as from the Mac's form; plain words go on its own route. The
    /// bugs that this stops: a key in his words that goes into the agent's conversation, a normal link that could never
    /// go, and a line that stayed after an edit of the spaces at its end.
    @MainActor @Test("his message under a card that looks like a key waits for Keep it, and never about a key request",
                     .timeLimit(.minutes(1)))
    func aMessageThatLooksLikeAKeyWaitsForKeepIt() async throws {
        try await Self.withAnswerHub { store, hub in
            defer { store.setClarifyDraft("", for: 7); store.setClarifyDraft("", for: 9) }
            let key = "Is this the one? " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)
            let need = try #require(store.openNeeds.first { $0.id == 7 })
            let window = CardWindow(NeedCard(store: store, need: need, header: false))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("clarify-link-7"))
            store.setClarifyDraft(key, for: 7)
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("send-clarify-7"))
            try await Task.sleep(for: .milliseconds(400))
            #expect(window.parts.keys.contains("clarify-key-7") && window.parts.keys.contains("clarify-keep-7"),
                    "no line with Keep it over the field")
            #expect(hub.commands.isEmpty && store.pending == nil)

            // a change of only a space at the words' end takes the line and Keep it away, and the same words again
            // show none until a Send
            store.setClarifyDraft(key + " ", for: 7)
            try await Task.sleep(for: .milliseconds(300))
            #expect(!window.parts.keys.contains("clarify-key-7") && !window.parts.keys.contains("clarify-keep-7"))
            store.setClarifyDraft(key, for: 7)
            try await Task.sleep(for: .milliseconds(300))
            #expect(!window.parts.keys.contains("clarify-key-7"), "the line came back with no Send")

            // Send again, then Keep it: those exact words go once, as his message under the card
            #expect(window.press("send-clarify-7"))
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("clarify-keep-7"), "the line has no Keep it to press")
            try await Self.until { !hub.commands.isEmpty && store.pending == nil && !store.sending }
            try await Task.sleep(for: .milliseconds(600))
            #expect(hub.commands == ["/ui/needs/7/talk"] && hub.words == [key], "Keep it did not send those words once")

            // a key request: the line with no Keep it, and such words never go
            let keyNeed = try #require(store.openNeeds.first { $0.id == 9 })
            let keyCard = CardWindow(NeedCard(store: store, need: keyNeed, header: false))
            defer { keyCard.close() }
            try await Task.sleep(for: .milliseconds(300))
            #expect(keyCard.press("clarify-link-9"))
            store.setClarifyDraft(key, for: 9)
            try await Task.sleep(for: .milliseconds(300))
            #expect(keyCard.press("send-clarify-9"))
            try await Task.sleep(for: .milliseconds(400))
            #expect(keyCard.parts.keys.contains("clarify-key-9"), "no line over the key request's field")
            #expect(!keyCard.parts.keys.contains("clarify-keep-9"), "a key request's field offers Keep it")
            #expect(await store.clarify(needID: 9, words: key) != nil)
            try await Task.sleep(for: .milliseconds(300))
            #expect(hub.tries.isEmpty && store.pending == nil, "words about a key request went")
            // plain words about it go, on its own route
            #expect(await store.clarify(needID: 9, words: "Which account is it for?") == nil)
            try await Self.until { hub.tries == ["/ui/needs/9/secret"] && store.pending == nil && !store.sending }
            #expect(hub.words == [key, "Which account is it for?"])
        }
    }
}

extension SampleFleetTests {
    /// A request's card of the manager's, from the hub's fields.
    private static func card(_ fields: [String: Any]) throws -> OwnerNeed {
        let base: [String: Any] = [
            "id": 41, "by": "manager", "title": "Add prepaid credits for the search agents' reads?", "raised": 20,
            "todo": "", "options": ["Yes, I'll add credits", "No, leave it out for now"],
        ]
        return try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(
            withJSONObject: base.merging(fields) { _, new in new }))
    }

    /// The height of `words` as a block of the subheadline type in `width`, at the text size `size`.
    @MainActor private static func height(_ words: String, font: Font = .subheadline, width: CGFloat,
                                          size: DynamicTypeSize = .large) -> CGFloat {
        UIHostingController(rootView: Text(verbatim: words).font(font).environment(\.dynamicTypeSize, size))
            .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    /// **A long reason stands in three lines with "…" on the card's front, and Details opens it whole** (`NeedReason`,
    /// `NeedDetailsLink`; the owner, 22 November 2026: "cards on the phone have TOO much information at once", and his
    /// "Yes, as drawn" to pictures 2 and 3 of F9): a reason of 240 characters shows three of its lines and the link
    /// Details, collapsed; a press opens it, and the reason stands whole; a second press folds it. A short reason with
    /// no task and no long part stands whole, with no link. The bugs that this stops: a reason that is cut and that
    /// nothing opens, so its end is lost on the phone; and a link that opens nothing.
    @MainActor @Test("a long reason is cut to three lines, and Details opens it whole", .timeLimit(.minutes(1)))
    func aLongReasonIsCutAndDetailsOpensIt() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            let why = "The search key works, but the provider answers \"credits depleted\", so the agents' checks of "
                + "mentions, buyer words and rivals read nothing at all. The checks read only new posts, "
                + "and none since. The agents wait for new credits before they read again, and the week's "
                + "report has no numbers until then."
            try #require(why.count > 250)
            let window = CardWindow(NeedCard(store: store, need: try Self.card(["why": why]), header: false))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(400))
            let rest = try #require(window.frame(of: "need-reason-41"), "the card shows no reason")
            let line = Self.height("A", width: rest.width), whole = Self.height(why, width: rest.width)
            try #require(whole > line * 4.5, "the reason fits four lines here: the check proves nothing")
            #expect(rest.height < line * 3.5, "the reason at rest is \(rest.height) points: not three lines")
            #expect(window.parts["need-details-41"]?.accessibilityValue == "Collapsed", "no Details link, collapsed")

            #expect(window.press("need-details-41"))
            try await Task.sleep(for: .milliseconds(500))
            let open = try #require(window.frame(of: "need-reason-41"))
            #expect(open.height >= whole - 1, "the open reason is \(open.height) points of \(whole)")
            #expect(window.parts["need-details-41"]?.accessibilityValue == "Expanded")
            #expect(window.press("need-details-41"))
            try await Task.sleep(for: .milliseconds(500))
            #expect((window.frame(of: "need-reason-41")?.height ?? 0) < line * 3.5, "a second press did not fold it")

            // a short reason with nothing behind it: whole, and no link
            let short = CardWindow(NeedCard(store: store, need: try Self.card(["id": 42, "why": "The key works."]),
                                            header: false))
            defer { short.close() }
            try await Task.sleep(for: .milliseconds(400))
            #expect(short.parts["need-reason-42"] != nil && short.parts["need-details-42"] == nil)
        }
    }

    /// **Details shows the task and the long part, and nothing of them stands on the front at rest** (the owner's "Yes,
    /// as drawn" to picture 3 of F9): the card at rest has the reason, the link, the options and Your answer, and no
    /// word of the task or the long part; a press of Details shows both under the link, and the options and the answer
    /// keep their place. A key request's card never shows the hub's own sentence there, only its steps. The bugs that
    /// this stops: the phone showed the long part nowhere and the task of a card with options nowhere, so a card whose
    /// steps exist could not be done from the phone; and the key card that said the Mac twice.
    @MainActor @Test("Details shows the task and the long part, and the front shows neither", .timeLimit(.minutes(1)))
    func detailsShowsTheTaskAndTheLongPart() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            let task = "Decide whether to add prepaid credits on the provider's billing page."
            let long = "Marketing's estimate, not yet measured: about 100 to 300 posts a day over its seven searches."
            let need = try Self.card(["why": "The search key works, but its credits are gone.", "todo": task,
                                      "details": long])
            let window = CardWindow(NeedCard(store: store, need: need, header: false))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(400))
            let atRest = window.labels
            #expect(!atRest.contains { $0.contains("billing page") || $0.contains("Marketing's estimate") },
                    "the task or the long part stands on the front at rest")
            #expect(window.parts.keys.contains("need-option-41-0") && window.parts.keys.contains("answer-41"))
            #expect(window.press("need-details-41"), "the card has no Details link")
            try await Task.sleep(for: .milliseconds(500))
            let open = window.labels
            #expect(open.contains { $0.contains("billing page") }, "Details does not show the task")
            #expect(open.contains { $0.contains("Marketing's estimate") }, "Details does not show the long part")
            #expect(window.parts.keys.contains("need-option-41-1") && window.parts.keys.contains("answer-41"))

            // a key request: its steps behind Details, and never the hub's own sentence
            let key = try Self.card(["id": 43, "kind": "secret", "options": [],
                                     "title": "Enter the API key SHOP_MAIL_KEY for mail.example.com",
                                     "why": "The shop's mail key ends today.",
                                     "todo": "Open this request in Founderizer on your Mac and type it into its form.",
                                     "details": "1. Open the mail service's key page.\n2. Make a key that sends mail."])
            let keyCard = CardWindow(NeedCard(store: store, need: key, header: false))
            defer { keyCard.close() }
            try await Task.sleep(for: .milliseconds(400))
            #expect(keyCard.press("need-details-43"), "the key card has no Details link")
            try await Task.sleep(for: .milliseconds(500))
            let keyWords = keyCard.labels
            #expect(keyWords.contains { $0.contains("Make a key that sends mail") }, "Details does not show the steps")
            #expect(!keyWords.contains { $0.contains("Open this request in Founderizer") })
        }
    }

    /// **Nothing of the card is cut at the largest text size** (picture 13 of F9: the answer's box read "Your ans…"):
    /// at the largest accessibility size, in the width of a card on Needs you of a phone 375 points wide (343), the
    /// box's empty field takes the room of its prompt whole, as much as the same words typed take, and each option's
    /// whole label stands in its row with room over and under it. The bug that this stops: the field's own prompt
    /// stands on one line and is cut where it does not fit.
    @MainActor @Test("nothing of the card is cut at the largest text size, the answer's prompt neither",
                     .timeLimit(.minutes(1)))
    func nothingOfTheCardIsCutAtTheLargestSize() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            defer { store.setAnswerDraft("", for: 41) }
            let need = try Self.card(["why": "The search key works, but its credits are gone."])
            /// Where the field and Send stand at the largest size, with these words in the box.
            @MainActor func box(_ words: String) async throws -> (field: CGRect, send: CGRect, rows: [CGRect]) {
                store.setAnswerDraft(words, for: 41)
                let window = CardWindow(NeedCard(store: store, need: need, header: false)
                    .environment(\.dynamicTypeSize, .accessibility5).frame(width: 343))
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(500))
                return (try #require(window.frame(of: "answer-41")), try #require(window.frame(of: "send-answer-41")),
                        try need.choices.indices.map { try #require(window.frame(of: "need-option-41-\($0)")) })
            }
            let typed = try await box("Your answer")
            let empty = try await box("")
            let line = Self.height("A", font: .body, width: typed.field.width, size: .accessibility5)
            try #require(typed.field.height > line * 1.5, "the words fit one line here: the check proves nothing")
            #expect(abs(empty.send.maxY - typed.send.maxY) < 1,
                    "the empty box is \(typed.send.maxY - empty.send.maxY) points lower than its prompt needs")
            for (label, row) in zip(need.choices, empty.rows) {
                let words = Self.height(label, font: .body, width: row.width - 28, size: .accessibility5)
                #expect(row.height - words >= 20, "\(label): a row of \(row.height) points for \(words) of words")
            }
        }
    }

    /// **A key's long name in a card's title breaks after an underscore, with no hyphen** (`NeedCard.drawnTitle`; pictures
    /// 1 and 7 of F9 broke a name as "DOOR_EXAMPLE_PROVI-" over "DER_KEY" does): the title as the card draws it breaks into
    /// lines only after a space or after an underscore of the name, in the title's own width and type, and VoiceOver reads
    /// the title as the hub wrote it. The bug that this stops: a name with no place to break, which the system cut inside
    /// with a hyphen that is not part of it, so he read or copied a wrong name.
    @MainActor @Test("a key's long name in a card's title breaks after an underscore, with no hyphen",
                     .timeLimit(.minutes(1)))
    func aKeysNameInATitleBreaksAtItsUnderscores() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            let title = "Enter the API key SHOP_MAIL_PROVIDER_ACCOUNT_SENDING_KEY_FOR_THE_WEST for mail.example.com"
            let need = try Self.card(["id": 44, "title": title, "why": "The shop's mail key ends today."])
            let window = CardWindow(NeedCard(store: store, need: need, header: false))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(400))
            let frame = try #require(window.frame(of: "need-title-44"), "the card shows no title")
            #expect(window.parts["need-title-44"]?.accessibilityLabel == title, "VoiceOver reads other characters")

            // the drawn title's lines, in the title's width and type: each breaks after a space or an underscore
            let drawn = NeedCard.drawnTitle(title)
            let units = Array(drawn.utf16)
            let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(
                string: drawn, attributes: [.font: UIFont.preferredFont(forTextStyle: .headline)]))
            var start = 0
            var breaks: [Int] = []
            while start < units.count {
                let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(frame.width))
                guard count > 0 else { break }
                start += count
                if start < units.count { breaks.append(start) }
            }
            try #require(breaks.count >= 2, "the name fits one line here: the check proves nothing")
            for index in breaks {
                let line = String(decoding: units[max(0, index - 8)..<index], as: UTF16.self)
                #expect(units[index - 1] == 0x20 || units[index - 1] == 0x200B, "a line ends inside a word: \(line)")
            }
            // nothing but those breaks is added: the drawn title is the title with a zero-width space after the
            // name's underscores
            #expect(drawn.replacingOccurrences(of: "\u{200B}", with: "") == title)
        }
    }

    /// **The door card's script stands behind the link Script** (the owner's "Yes, as drawn" to picture 11 of F9,
    /// "Behind a Script link, as on the Mac"): on Needs you, with no press, the card shows its reason, the link Script,
    /// collapsed, and Run it once, and no line of the script (his picture 11a: the card stands open); a press of
    /// Script shows the script whole. The bugs that this stops: a script that he cannot read before he signs Run it
    /// once, because nothing opens it, and the door card at rest with Run it once and no Script (the readers of 22
    /// November 2026).
    @MainActor @Test("the door card's script stands behind Script, which shows it whole", .timeLimit(.minutes(1)))
    func aDoorCardsScriptStandsBehindScript() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            let script = "systemctl reload nginx\ndate -u\n"
            let call = DoorCall.hash(target: "web-1", action: DoorCall.run, arguments: [], content: Data(script.utf8))
            let door = try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(withJSONObject: [
                "id": 45, "by": "manager", "title": DoorCall.title(host: "web-1"), "raised": 20, "todo": "",
                "why": "The certificate of web-1 ends on Friday.", "options": DoorCall.answers(host: "web-1"),
                "door_call": call, "door_fleet": "fleet-1", "door_host": "web-1", "door_script": script,
                "details": DoorCall.details(script: script),
            ] as [String: Any]))
            let window = CardWindow(NeedCard(store: store, need: door, header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(400))
            #expect(!window.labels.contains { $0.contains("systemctl reload nginx") }, "the script stands at rest")
            #expect(window.parts["need-details-45"]?.accessibilityLabel?.contains("Script") == true)
            #expect(window.parts["need-details-45"]?.accessibilityValue == "Collapsed")
            #expect(window.parts.keys.contains("need-option-45-0"), "no Run it once")
            #expect(window.press("need-details-45"), "the card has no link Script")
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.labels.contains { $0.contains("systemctl reload nginx") && $0.contains("date -u") },
                    "Script does not show the script whole")
        }
    }

    /// **An answered card in a chat has the open card's form** (the owner's "Yes, as drawn" to picture 12 of F9): its
    /// whole request shows the reason and the task with no label "Why" or "What it wants", his answer under "Your
    /// answer", and "Answered" at the end of its title line. The bug that this stops: the answered card kept the labels
    /// that the open card no longer has.
    @MainActor @Test("an answered card in a chat shows its words with no label, as the open card",
                     .timeLimit(.minutes(1)))
    func anAnsweredCardHasTheOpenCardsForm() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            let answered = try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(withJSONObject: [
                "id": 46, "by": "manager", "title": "Which server?", "raised": 22, "todo": "Pick one of the two.",
                "why": "The shop needs one server for its sale.", "answer": "Use the second one.", "answered": 30,
            ] as [String: Any]))
            let window = CardWindow(NeedCard(store: store, need: answered))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.press("need-folded-46"), "the answered card does not open")
            try await Task.sleep(for: .milliseconds(400))
            let words = window.labels
            #expect(words.contains { $0.contains("The shop needs one server") })
            #expect(words.contains { $0.contains("Pick one") })
            #expect(!words.contains("Why") && !words.contains("What it wants"), "the answered card keeps its labels")
            #expect(window.parts["need-fold-46"]?.accessibilityLabel?.contains("Answered") == true)
        }
    }

    /// **A card on Needs you stands alone at rest, with one line of its reason and its options, and a press opens it**
    /// (the owner's "Form A: each card alone" of 22 November 2026: "It has to be simpler"; `NeedCard.atRest`): at rest
    /// the card shows its question, one line of a long reason and its options, and no Your answer and no Details; a
    /// press of the card opens it as the single card, with the reason in more lines, Details and Your answer. The bugs
    /// that this stops: a card at rest that shows more than one line of its reason, and a press that does not open it.
    @MainActor @Test("a card at rest on Needs you shows one line of its reason and its options, and a press opens it",
                     .timeLimit(.minutes(1)))
    func aCardAtRestShowsOneLineAndAPressOpensIt() async throws {
        try await Self.withoutHub {
            let store = MobileStore()
            let why = "The search key works, but the provider answers that its credits are gone, so the agents' checks "
                + "of mentions and buyer words read nothing."
            let need = try Self.card(["id": 47, "why": why, "todo": "Decide on the provider's billing page.",
                                      "details": "Marketing's estimate, not yet measured."])
            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(400))
            let rest = try #require(window.frame(of: "need-reason-47"), "the card at rest shows no reason")
            let line = Self.height("A", width: rest.width)
            try #require(Self.height(why, width: rest.width) > line * 1.5, "the reason fits one line here")
            #expect(rest.height < line * 1.5, "the card at rest shows \(rest.height) points of its reason")
            #expect(window.parts.keys.contains("need-option-47-0") && window.parts.keys.contains("need-option-47-1"),
                    "the card at rest has no options to press")
            #expect(window.parts["answer-47"] == nil && window.parts["need-details-47"] == nil,
                    "the card at rest shows more than its question, its reason and its options")

            #expect(window.press("need-rest-47"), "the card at rest has no press that opens it")
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.parts.keys.contains("answer-47") && window.parts.keys.contains("need-details-47"),
                    "a press does not open the card")
            #expect((window.frame(of: "need-reason-47")?.height ?? 0) > line * 1.5,
                    "the open card shows one line of its reason")

            // a card that holds his words stands open with no press; one with nothing to press has its box at rest
            store.setAnswerDraft("Only the search agent, please", for: 48)
            defer { store.setAnswerDraft("", for: 48) }
            let drafted = CardWindow(NeedCard(store: store, need: try Self.card(["id": 48, "why": why]), header: true))
            defer { drafted.close() }
            let bare = CardWindow(NeedCard(store: store, need: try Self.card(["id": 49, "why": why, "options": []]),
                                           header: true))
            defer { bare.close() }
            try await Task.sleep(for: .milliseconds(400))
            #expect(drafted.parts.keys.contains("answer-48"), "a card with his words in its box stands at rest")
            // once open, it stays open when his words go from the box
            store.setAnswerDraft("", for: 48)
            try await Task.sleep(for: .milliseconds(400))
            #expect(drafted.parts.keys.contains("answer-48") && drafted.parts.keys.contains("need-title-48")
                    && drafted.parts["need-rest-48"] == nil, "the card went back to rest when its box emptied")
            #expect(bare.parts.keys.contains("need-rest-49") && bare.parts.keys.contains("answer-49")
                    && bare.parts["need-details-49"] == nil,
                    "a card with nothing to press has no box at rest, or stands open")
            #expect(bare.press("need-rest-49"), "the card with its box at rest does not open")
            try await Task.sleep(for: .milliseconds(500))
            #expect(bare.parts.keys.contains("need-title-49") && bare.parts["need-rest-49"] == nil,
                    "a press does not open the card with its box at rest")
        }
    }

    /// **A press on the agent's recommended words at rest folds the card from its rest, and Undo puts it back at rest**
    /// (the second reading of the fix round, 22 November 2026; `NeedCard.standsOpen`): the press puts the words in the
    /// answer's box while they wait 5 seconds with Undo, which is no reason to open the card. The bug that this stops:
    /// the words in the box opened the card in the frame of the press, so its fold began from the open form while the
    /// card on screen was at rest, and after Undo it stood open for good.
    @MainActor @Test("a press on the recommended words at rest, then Undo, leaves the card at rest",
                     .timeLimit(.minutes(1)))
    func recommendedWordsAndUndoLeaveTheCardAtRest() async throws {
        try await Self.withAnswerHub { store, hub in
            hub.recommendsWords = true
            await store.refresh()
            let need = try #require(store.openNeeds.first { $0.id == 8 })
            try #require(NeedOptions.recommendedWords(need, store: store) != nil, "card 8 has no recommended words")
            store.answerWait = .seconds(3)
            defer { store.setAnswerDraft("", for: 8) }
            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            try #require(window.parts.keys.contains("need-rest-8"), "card 8 does not stand at rest")
            #expect(window.press("need-recommended-8"))
            try await Task.sleep(for: .milliseconds(400))
            #expect(window.press("need-undo-8"), "the folded card has no Undo")
            try await Task.sleep(for: .milliseconds(700))
            #expect(window.parts.keys.contains("need-rest-8") && window.parts["answer-8"] == nil,
                    "Undo left the card open")
            #expect(hub.tries.isEmpty && store.answerDraft(for: 8).isEmpty)
        }
    }

    /// **The options that he ticked stay when the card opens** (`NeedCard.ticked`; the readers of 22 November 2026):
    /// on Needs you he ticks two options of a card whose options combine, at rest, and opens the card; the same two
    /// stand ticked and Send counts them, on the card of pictures (9) and on the card of plain rows (10). The bug that
    /// this stops: the card at rest and the open card each drew rows of their own, so a press that opened the card took
    /// his ticks away.
    @MainActor @Test("the options that he ticked at rest stay when the card opens", .timeLimit(.minutes(1)),
                     arguments: [9, 10])
    func ticksStayWhenTheCardOpens(card: Int) async throws {
        try await Self.withPictureHub { store, _ in
            let need = try #require(store.openNeeds.first { $0.id == card })
            let window = CardWindow(NeedCard(store: store, need: need, header: true))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            try #require(!window.parts.keys.contains("answer-\(card)"), "the card does not stand at rest")
            #expect(window.press("need-tick-\(card)-2") && window.press("need-tick-\(card)-0"))
            try await Task.sleep(for: .milliseconds(200))
            #expect(window.press("need-rest-\(card)"), "the card at rest has no press that opens it")
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.parts.keys.contains("answer-\(card)"), "the press did not open the card")
            #expect(window.has("need-tick-\(card)-0", .selected) && window.has("need-tick-\(card)-2", .selected),
                    "the ticks went when the card opened")
            #expect(!window.has("need-tick-\(card)-1", .selected))
            #expect(window.parts["need-send-ticked-\(card)"]?.accessibilityLabel?.contains("2") == true,
                    "Send does not count the two ticks")
        }
    }
}

/// **A hub with two cards whose first option starts a step on the Mac**: card 7 makes a GitHub App (`github_app`),
/// card 8 opens the Add device picture (`add_device`), each with "Not now" as its second option. It takes an answer
/// with the hub's receipt, as the hub does from a phone, and keeps the route and the option of each one, in order.
private final class MacStepHub: LoopbackHub, @unchecked Sendable {
    private var routes: [String] = []
    private var options: [Int] = []

    init() { super.init(label: "founderizer.check.mac-step-hub") }

    /// The route of each answer that came, in order.
    var answers: [String] { lock.withLock { routes } }
    /// The option of each answer that came, in order.
    var choices: [Int] { lock.withLock { options } }

    override func answer(_ request: Request, on connection: NWConnection) {
        let route = "\(request.method) \(request.path)"
        note(route)
        switch route {
        case "GET /ui/mobile":
            send(Self.reply(200, Self.fleet), on: connection)
        case "POST /ui/needs/7", "POST /ui/needs/8":
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            lock.withLock {
                routes.append(request.path)
                options.append(fields["choice"] as? Int ?? -1)
            }
            let receipt: [String: Any] = ["ok": true, "request_id": fields["request_id"] as? String ?? "",
                                          "event_id": 101, "replayed": false, "created": 1_800_000_100,
                                          "client": request.headers["x-fleet-client"] ?? ""]
            let body = (try? JSONSerialization.data(withJSONObject: receipt))
                .map { String(decoding: $0, as: UTF8.self) }
            send(Self.reply(200, body ?? "{}"), on: connection)
        default:
            send(Self.reply(404, #"{"error": "not found"}"#), on: connection)
        }
    }

    private static let fleet: String = {
        func card(_ id: Int, _ title: String, _ first: String, _ step: [String: Any]) -> [String: Any] {
            ["id": id, "by": "manager", "title": title, "why": "The door holds no way in yet.", "todo": "",
             "raised": 1_799_999_000 + id, "answer": NSNull(), "answered": NSNull(), "options": [first, "Not now"]]
                .merging(step) { _, new in new }
        }
        let fleet: [String: Any] = [
            "schema_version": 1, "db": "gen-mac-step", "time": 1_800_000_000,
            "ui_features": ["mobile", "need_options"], "agents": [],
            "needs": [card(7, "Make the shop's own GitHub App in acme", "Make the App", ["github_app": "acme"]),
                      card(8, "Scan the Add device picture again", "Scan it again", ["add_device": 1])],
            "tasks": [], "recent": [], "holds": [], "outcomes": [],
        ]
        return (try? JSONSerialization.data(withJSONObject: fleet)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }()
}

extension SampleFleetTests {
    /// **A GitHub App's and an Add device card's first option is drawn, grey, and takes no press on the phone**
    /// (`OwnerNeed.firstOptionStartsOnTheMac`; rows 19 and 21 of the owner's list of 22 November 2026, and his answer:
    /// "we need to enable it so everything can be done on the phone!", with no new line for the time between): a press
    /// of it, by the card, by each of the store's routes (a wait with Undo, a press, a send) or by a ping's button
    /// (`NeedPress.answer`), holds and sends nothing, and the card stays with its other options and Your answer, which
    /// still go: "Not now" goes as its own option, from the card and from a ping.
    /// The bugs that this stops: the press answered the card, closed it, and started nothing, because only the Mac's
    /// press makes the App or opens the picture; and a route of the store that the guard of one route did not cover.
    @MainActor @Test("a first option that only the Mac starts is grey on the phone and sends nothing",
                     .timeLimit(.minutes(1)))
    func aFirstOptionThatOnlyTheMacStartsSendsNothing() async throws {
        try await Self.withoutHub {
            try await Self.keepingReadings {
                let hub = MacStepHub()
                defer { hub.stop() }
                let address = try await hub.start()
                let holder = DeviceKey(account: "device-key-mac-step-check")
                try holder.remove()
                defer { try? holder.remove() }
                let store = MobileStore(deviceKey: holder)
                try #require(store.pending == nil, "the simulator holds a request of its own")
                defer { Self.clearOutbox() }
                store.addressText = address
                await store.connect()
                try #require(store.canWrite && store.openNeeds.map(\.id).sorted() == [7, 8])
                store.answerWait = .milliseconds(100)

                for id in [7, 8] {
                    let need = try #require(store.openNeeds.first { $0.id == id })
                    let window = CardWindow(NeedCard(store: store, need: need, header: true))
                    defer { window.close() }
                    try await Task.sleep(for: .milliseconds(300))
                    #expect(window.parts["need-option-\(id)-0"] != nil, "card \(id): its first option is not drawn")
                    #expect(window.has("need-option-\(id)-0", .notEnabled),
                            "card \(id): its first option takes a press")
                    _ = window.press("need-option-\(id)-0")
                    store.hold(needID: id, choice: 0)
                    store.press(needID: id, choice: 0)
                    await store.send(needID: id, choice: 0)
                    try await Task.sleep(for: .milliseconds(600))
                    #expect(store.heldAnswer(to: id) == nil && store.waitingPresses.isEmpty && hub.answers.isEmpty,
                            "card \(id): a press of its first option held or sent an answer")
                    #expect(store.pending == nil && store.openNeeds.contains { $0.id == id })
                    #expect(window.parts["need-option-\(id)-1"] != nil, "card \(id): its other option is not drawn")
                    // the open card has its answer's box too
                    #expect(window.press("need-rest-\(id)"), "card \(id): the card at rest does not open")
                    try await Task.sleep(for: .milliseconds(500))
                    #expect(window.parts["answer-\(id)"] != nil, "card \(id): the open card has no Your answer")
                }

                // a ping's button: the first option is not sent, and "Not now" is, as itself
                let options = ["Scan it again", "Not now"]
                await NeedPress.answer(need: 8, choice: 0, options: options, keys: holder)
                #expect(hub.answers.isEmpty, "a ping's press of the first option sent it")
                await NeedPress.answer(need: 8, choice: 1, options: options, keys: holder)
                #expect(hub.answers == ["/ui/needs/8"] && hub.choices == [1], "a ping's Not now went as \(hub.choices)")
                // the line that the refused press posted ("Open Founderizer to answer.") leaves the simulator
                let center = UNUserNotificationCenter.current()
                let posted = await center.deliveredNotifications().map(\.request.identifier)
                center.removeDeliveredNotifications(withIdentifiers: posted.filter { $0.hasPrefix("answer-8-") })
                let queued = await center.pendingNotificationRequests().map(\.identifier)
                center.removePendingNotificationRequests(withIdentifiers: queued.filter { $0.hasPrefix("answer-8-") })

                // its other option still goes from the card, as itself
                store.hold(needID: 7, choice: 1)
                try await Self.until { hub.answers.count == 2 && store.pending == nil && !store.sending }
                #expect(hub.answers == ["/ui/needs/8", "/ui/needs/7"] && hub.choices == [1, 1],
                        "Not now went as \(hub.choices)")
            }
        }
    }
}
/// **A suite of the phone's kept state has it to itself** (`.sharedPhoneState`): the app's settings
/// (`UserDefaults.standard`: the hub's address, the saved hubs, the drafts, the seen marks, the staged files), its files in
/// Application Support (`FleetMobile/`: the kept fleet, the chats, the Outbox) and the sample fleet's clock
/// (`SampleHub.begin`), which each `MobileStore()` reads and writes. `.serialized` orders only the tests of its own suite,
/// and Swift Testing runs the suites beside each other, so a suite that changed that state between a check's look before
/// and its look after failed the check, in another test each run (3 December 2026: "Multi-hub & owner claim" kept its hub,
/// its fleet and its seen marks in the middle of "opens, refuses a message and a file, and leaves nothing of itself
/// behind", and `MobileQuoteTests` began the sample again in the middle of "reads as a hub answers it"). A suite with this
/// trait waits for its turn and keeps it until its last test has ended; a suite that touches none of that state has no
/// trait and runs beside them as before. A new suite that makes a `MobileStore` with the app's own settings, writes one of
/// them or begins the sample takes it too.
struct SharedPhoneState: SuiteTrait, TestScoping {
    typealias TestScopeProvider = SharedPhoneState

    var isRecursive: Bool { false }

    /// The turn is the whole suite's, taken once around all its tests, and none of its tests takes it again.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> SharedPhoneState? {
        test.isSuite && testCase == nil ? self : nil
    }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        await PhoneStateTurn.shared.take()
        do {
            try await function()
        } catch {
            await PhoneStateTurn.shared.give()
            throw error
        }
        await PhoneStateTurn.shared.give()
    }
}

extension Trait where Self == SharedPhoneState {
    /// The suite reads or writes the phone's kept state, and has it to itself while it runs (`SharedPhoneState`).
    static var sharedPhoneState: Self { SharedPhoneState() }
}

/// The turn of `SharedPhoneState`: one suite holds it, and the others wait for it in the order in which they came. A
/// waiting suite holds no thread: its task waits on a continuation, which the holder's `give` resumes.
private actor PhoneStateTurn {
    static let shared = PhoneStateTurn()
    private var held = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func take() async {
        guard held else {
            held = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// The turn goes to the suite that waited longest, else it is free.
    func give() {
        if waiting.isEmpty { held = false } else { waiting.removeFirst().resume() }
    }
}

extension SampleFleetTests {
    /// **A recovery hold stays owed across every refusal and ends when the hub's GET shows no box**
    /// (`MobileStore.takeRecoveryCopy`, `RecoveryCodeCopy.owed`; #192). The bugs that this stops: a refusal on GET or
    /// POST (409 `hub_changed` / `hub_changed_sending`, 403, 404, 429, or 503 from a full hub) clearing `owed` and
    /// leaving the sealed box on the hub for ever; a copy kept by an earlier build (with no `owed` record) never
    /// looking once per launch; and a hold sent blind deleting a newer box whose code this phone never kept.
    @MainActor @Test("a recovery hold stays owed on refusals and ends when the hub shows no box",
                     .timeLimit(.minutes(1)))
    func anOwedRecoveryHoldEnds() async throws {
        try await Self.withoutHub {
            UserDefaults.standard.set("http://\(RecoveryHubNetwork.host):8765", forKey: "hubAddress")
            let recovery = DeviceRecoveryKey(account: "recovery-key-owed-check")
            let copy = RecoveryCodeCopy(account: "recovery-code-owed-check")
            func clear() {
                try? recovery.remove()
                copy.remove()
            }
            clear()
            defer { clear() }
            let publicKey = try recovery.make()
            let store = MobileStore(deviceKey: DeviceKey(account: "device-key-owed-check"), recoveryKey: recovery,
                                    recoveryCopy: copy,
                                    client: MobileClient(answering: RecoveryHubNetwork.host, with: RecoveryHubNetwork.self))
            store.snapshot = try MobileSnapshot.decode(JSONSerialization.data(withJSONObject: [
                "schema_version": 1, "db": "gen-recovery", "time": 1000.0, "agents": [], "needs": [], "tasks": [],
                "recent": [], "holds": [], "outcomes": [],
                "counts": ["tasks_open": 0, "needs_open": 0, "messages": 0, "reports": 0]] as [String: Any]))
            store.features = ["recovery_copy"]
            store.key = "a-key-of-the-check"
            store.device = try JSONDecoder().decode(MobileDevice.self, from: Data(
                #"{"device": "phone-check", "label": "iPhone", "address": "100.84.1.2", "this_device": true}"#.utf8))
            let box = "GET /ui/owner/devices/phone-check/recovery", hold = "POST /ui/owner/devices/phone-check/recovery/held"
            let place = RecoveryCodeCopy.place(hub: store.hub, device: "phone-check")

            // the hold went and its answer was lost: the hub deleted the box, so nothing more goes
            try copy.keep(Data("a recovery code".utf8))
            copy.owe(place)
            RecoveryHubNetwork.reset(box: nil)
            await store.takeRecoveryCopy()
            #expect(copy.owed == nil && store.recoveryTaken && RecoveryHubNetwork.log == [box],
                    "a hold that the hub heard is still owed, or went again")

            // refusals on GET or POST (409 with a code, 403, 503 from a full hub, 429, 404) never end what is owed
            let sealed = try RecoverySeal.seal(Data("a busy hub code".utf8), to: publicKey, device: "phone-check")
            let refusals: [(label: String, boxStatus: Int, boxCode: String?, holdStatus: Int, holdCode: String?)] = [
                ("GET 409 hub_changed", 409, "hub_changed", 200, nil),
                ("POST 409 hub_changed_sending", 200, nil, 409, "hub_changed_sending"),
                ("GET 403", 403, nil, 200, nil),
                ("GET 503 hub_busy", 503, "hub_busy", 200, nil),
                ("POST 429", 200, nil, 429, nil),
                ("POST 404", 200, nil, 404, nil),
            ]
            for refusal in refusals {
                try copy.keep(Data("a kept code".utf8))
                copy.owe(place)
                store.recoveryTaken = false
                store.recoveryLooked = 0
                RecoveryHubNetwork.reset(box: sealed, boxStatus: refusal.boxStatus, boxCode: refusal.boxCode,
                                         holdStatus: refusal.holdStatus, holdCode: refusal.holdCode)
                await store.takeRecoveryCopy()
                #expect(copy.owed == place && !store.recoveryTaken, "\(refusal.label) ended an owed recovery hold")
                store.recoveryLooked = 0
                let countBefore = RecoveryHubNetwork.log.count
                await store.takeRecoveryCopy()
                #expect(RecoveryHubNetwork.log.count > countBefore && RecoveryHubNetwork.log[countBefore] == box,
                        "after \(refusal.label), the next look did not read the box again")
            }

            // a race where GET saw a box and POST met 409 "no sealed copy" (box gone): look 1 keeps owed, look 2's GET
            // sees no box and settles with no third request
            copy.remove()
            store.recoveryTaken = false
            store.recoveryLooked = 0
            RecoveryHubNetwork.reset(box: try RecoverySeal.seal(Data("a raced code".utf8), to: publicKey,
                                                                device: "phone-check"),
                                     holdStatus: 409, clearBoxOnHold: true)
            await store.takeRecoveryCopy()
            #expect(copy.held && copy.owed == place && !store.recoveryTaken && RecoveryHubNetwork.log == [box, hold],
                    "a 409 on the hold did not wait for the next GET to settle")
            store.recoveryLooked = 0
            await store.takeRecoveryCopy()
            #expect(copy.held && copy.owed == nil && store.recoveryTaken && RecoveryHubNetwork.log == [box, hold, box],
                    "the next GET after the box vanished did not settle")
            store.recoveryLooked = 0
            await store.takeRecoveryCopy()
            #expect(RecoveryHubNetwork.log == [box, hold, box], "a settled hold sent a third look")

            // a copy kept by an earlier build (with no owed record) and a box still on the hub: look 1 reads and tells
            // the hub, deleting the box; the next launch looks once (one GET, no POST) and settles
            copy.remove()
            try copy.keep(Data("an earlier build code".utf8))
            copy.owe(nil)
            store.recoveryTaken = false
            store.recoveryLooked = 0
            RecoveryHubNetwork.reset(box: try RecoverySeal.seal(Data("the box left on the hub".utf8), to: publicKey,
                                                                device: "phone-check"),
                                     holdStatus: 200, clearBoxOnHold: true)
            await store.takeRecoveryCopy()
            #expect(copy.held && copy.owed == nil && store.recoveryTaken && RecoveryHubNetwork.log == [box, hold],
                    "a held copy with no owed record did not clear the hub's box")
            store.recoveryTaken = false
            store.recoveryLooked = 0
            await store.takeRecoveryCopy()
            #expect(copy.owed == nil && store.recoveryTaken && RecoveryHubNetwork.log == [box, hold, box],
                    "the next launch did not make one GET and no POST")
        }
    }

    /// **The end of one leave's hold never ends a later leave's** (`MobileStore.endLeaveTime`, `watchLeave`,
    /// `LeaveHold`; #181). The bug that this stops: the watch of an earlier leave, which polled with no mark, ended the
    /// background time and the key's hold of the leave after it, while its answers still went.
    @MainActor @Test("an earlier leave's watch or time's end never ends a later leave's hold")
    func anEarlierLeaveEndsNoLaterOne() async {
        let store = MobileStore(deviceKey: DeviceKey(account: "device-key-leave-mark-check"))
        let earlier = UUID(), later = UUID()
        let watch = Task<Void, Never> {}
        let time = UIApplication.shared.beginBackgroundTask(withName: "Founderizer check") {}
        store.leaveHold = .awaitsReceipts(time: time, mark: later, watch: watch)
        await store.watchLeave(earlier)
        store.endLeaveTime(earlier)
        #expect(store.holdsBackgroundTime && store.leaveHold.mark == later, "an earlier leave ended a later leave's hold")
        store.endLeaveTime(later)
        #expect(!store.holdsBackgroundTime && watch.isCancelled)
    }
}

/// **A hub's recovery routes for a check** (`MobileStore.takeRecoveryCopy`), in this process: configurable status and
/// optional error `code` for both GET `/recovery` and POST `/recovery/held`, plus optional box deletion on POST.
private final class RecoveryHubNetwork: URLProtocol {
    struct State: Sendable {
        var box: String? = nil
        var boxStatus = 200
        var boxCode: String? = nil
        var holdStatus = 200
        var holdCode: String? = nil
        var clearBoxOnHold = false
        var log: [String] = []
    }
    static let host = "100.84.1.2"
    private static let state = Mutex<State>(State())
    /// Each request, "METHOD /path", in order.
    static var log: [String] { state.withLock { $0.log } }
    static func reset(box: String?, boxStatus: Int = 200, boxCode: String? = nil,
                      holdStatus: Int = 200, holdCode: String? = nil, clearBoxOnHold: Bool = false) {
        state.withLock {
            $0 = State(box: box, boxStatus: boxStatus, boxCode: boxCode,
                       holdStatus: holdStatus, holdCode: holdCode, clearBoxOnHold: clearBoxOnHold, log: [])
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.path ?? "", method = request.httpMethod ?? "GET"
        let held = path.hasSuffix("/recovery/held")
        let snapshot = Self.state.withLock { state -> State in
            state.log.append("\(method) \(path)")
            let current = state
            if held, state.clearBoxOnHold { state.box = nil }
            return current
        }
        let status = held ? snapshot.holdStatus : snapshot.boxStatus
        let code = held ? snapshot.holdCode : snapshot.boxCode
        var body: [String: Any]
        if status >= 400 {
            body = ["error": held && status == 409 && code == nil
                ? "the hub holds no sealed copy for this device" : "hub refusal \(status)"]
            if let code { body["code"] = code }
        } else if held {
            body = ["ok": true]
        } else {
            body = ["device": "phone-check", "sealed": snapshot.box.map { $0 as Any } ?? NSNull()]
        }
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status,
                                                                    httpVersion: "HTTP/1.1",
                                                                    headerFields: ["Content-Type": "application/json"])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
