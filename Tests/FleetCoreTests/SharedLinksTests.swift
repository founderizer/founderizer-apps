import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import FleetCore

/// **A stand-in of the hub's side of one link after its join**, with the vectors' fixed keys: it opens what the app
/// puts into `box_up`, and seals what a hub answers (agent-sharing-spec.md 3.5 to 3.7). No network: the tests hand the
/// bytes across.
struct StandInHub {
    let keys: SharedLinkWire.LinkKeys
    /// What the join's client half gives the store: the vectors' salt, `K` and device key.
    let join: SharedLinkJoin

    /// `firstFind` is now by default: the store reads its files at the real time, so the ask of a store test must not
    /// be past its 8 days there.
    init(from: String = "Sam Rivera", firstFind: Date = Date()) throws {
        let v = try SharedLinksVectorsTests.vectors()
        let inv = try SharedLinksVectorsTests.bytes(v, "inv"), k = try SharedLinksVectorsTests.bytes(v, "K")
        keys = SharedLinkWire.linkKeys(inv: inv, k: k)
        join = SharedLinkJoin(inv: inv, k: k, deviceKey: try SharedLinksVectorsTests.bytes(v, "device_key"), from: from,
                              first: SharedAgentName(name: "Atlas", role: "Customer Support"), firstFind: firstFind)
    }

    /// The request of a put into box_up.
    func request(_ put: SharedLinkPut) throws -> SharedLinkMessage {
        #expect(put.box == keys.boxUp)
        return try linkNeed(SharedLinkWire.open(keys.up, put.data))
    }

    /// An answer or an event, sealed with k_down.
    func down(_ fields: [(String, SharedLinkJSON)]) throws -> Data {
        try SharedLinkWire.seal(keys.down, SharedLinkJSON.object(fields).written)
    }

    /// A k_end answer (`refused` or `ended`).
    func end(_ state: String) throws -> Data {
        try SharedLinkWire.seal(keys.end, SharedLinkJSON.object([("state", .text(state))]).written)
    }

    static func agent(_ id: String, _ name: String, _ role: String, newest: Int) -> SharedLinkJSON {
        .object([("agent", .text(id)), ("name", .text(name)), ("role", .text(role)),
                 ("label", .text(role.isEmpty ? name : "\(name) (\(role))")), ("newest", .number(newest))])
    }

    /// The answer to a `list` request of an active device.
    func active(_ id: String, db: String = "0a1b2c3d4e5f", agents: [SharedLinkJSON]? = nil, count: Int = 0,
                company: SharedLinkJSON? = nil) throws -> Data {
        var fields: [(String, SharedLinkJSON)] = [("id", .text(id)), ("state", .text("active")), ("db", .text(db)),
                                                  ("person", .text("Ana")),
                                                  ("agents", .list(agents ?? [Self.agent("atlas", "Atlas", "Customer Support", newest: 0)])),
                                                  ("count", .number(count))]
        if let company { fields.append(("company", company)) }
        return try down(fields)
    }
}

/// The member's side of a link, against the stand-in hub, on a clock of the test's own: each rule of
/// agent-sharing-spec.md 3.5, 3.6 and 6.2 and of design 4's 3.3, 3.6 and 3.7 that a member depends on.
struct SharedLinksTests {
    let t0 = Date(timeIntervalSince1970: 1_794_400_000)

    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    /// All the puts that the engine has now, at its pace.
    func puts(_ engine: inout SharedLinkEngine, from start: TimeInterval) -> [SharedLinkPut] {
        var out: [SharedLinkPut] = [], clock = start
        while let put = engine.takePut(now: at(clock)) {
            out.append(put)
            clock += SharedLinkEngine.putGap
        }
        return out
    }

    /// The requests that the engine has now, at its pace, opened by the hub.
    func requests(_ engine: inout SharedLinkEngine, _ hub: StandInHub, from start: TimeInterval) -> [SharedLinkMessage] {
        puts(&engine, from: start).compactMap { try? hub.request($0) }
    }

    /// The hub answers each `work` and `read` that waits with an empty answer, so that only the test's own requests wait.
    func settle(_ engine: inout SharedLinkEngine, _ hub: StandInHub, at clock: TimeInterval) throws {
        for request in requests(&engine, hub, from: clock) {
            let id = try linkNeed(request.text("id"))
            if request.text("op") == "work" {
                engine.received(try hub.down([("id", .text(id)), ("ok", .flag(true)), ("jobs", .list([])), ("more", .flag(false))]),
                                now: at(clock))
            } else if request.text("op") == "read" {
                engine.received(try hub.down([("id", .text(id)), ("ok", .flag(true)), ("messages", .list([])),
                                              ("more", .flag(false)), ("replying", .flag(false))]), now: at(clock))
            }
        }
    }

    /// An engine of the ask that the join gave (the seam), whose first `list` is out.
    func waiting(_ hub: StandInHub) throws -> SharedLinkEngine {
        var engine = try linkNeed(SharedLinkEngine(join: hub.join, now: t0))
        engine.start(now: t0)
        return engine
    }

    /// An engine whose device the owner let in, and whose first `list` the hub answered.
    func joined(_ hub: inout StandInHub, agents: [SharedLinkJSON]? = nil, company: SharedLinkJSON? = nil) throws
        -> SharedLinkEngine {
        var engine = try waiting(hub)
        let list = try hub.request(try linkNeed(engine.takePut(now: t0)))
        engine.received(try hub.active(try linkNeed(list.text("id")), agents: agents, company: company), now: at(4))
        #expect(engine.link.phase == .active)
        return engine
    }

    // ------------------------------------------------------------------------------------------- the join's seam

    /// **The seam of the join**: an ask that the join's client half hands over waits, asks `list` again each 5 seconds
    /// while the hub says `offered` or `waiting`, and is active at `active`, with no step of its own. Keys of another
    /// length or a name with a direction character are no ask.
    @Test func anAdoptedAskWaitsAndJoins() throws {
        let hub = try StandInHub()
        var engine = try waiting(hub)
        #expect(engine.link.phase == .waiting && engine.link.from == "Sam Rivera")
        var clock: TimeInterval = 0
        for state in ["offered", "waiting"] {
            let list = try linkNeed(requests(&engine, hub, from: clock).first { $0.text("op") == "list" })
            engine.received(try hub.down([("id", .text(try linkNeed(list.text("id")))), ("state", .text(state))]),
                            now: at(clock + 1))
            #expect(engine.link.phase == .waiting)
            engine.tick(now: at(clock + 5.5))
            #expect(requests(&engine, hub, from: clock + 5.5).isEmpty, "not before 5 seconds")
            clock += 6
            engine.tick(now: at(clock))
        }
        let list = try linkNeed(requests(&engine, hub, from: clock).first { $0.text("op") == "list" })
        engine.received(try hub.active(try linkNeed(list.text("id"))), now: at(clock + 1))
        #expect(engine.link.phase == .active && engine.link.agents.map(\.agent) == ["atlas"])
        let bad = hub.join
        #expect(SharedLinkEngine(join: SharedLinkJoin(inv: Data(count: 31), k: bad.k, deviceKey: bad.deviceKey, from: "Sam",
                                                      first: nil, firstFind: t0), now: t0) == nil)
        #expect(SharedLinkEngine(join: SharedLinkJoin(inv: bad.inv, k: bad.k, deviceKey: bad.deviceKey,
                                                      from: "Sam\u{202E}Rivera", first: nil, firstFind: t0), now: t0) == nil)
    }

    /// **The ends** (a-join-wire.md 5): the owner's Refuse, three wrong numbers (`again`) and an ask that ended before
    /// its join each end the ask; a share that ends after the join is `ended`. Nothing more goes after any of them.
    @Test func theEndsOfALink() throws {
        let hub = try StandInHub()
        for (state, phase) in [("refused", SharedLinkPhase.refused), ("again", .again), ("ended", .failed)] {
            var ask = try waiting(hub)
            ask.received(try hub.end(state), now: at(3))
            #expect(ask.link.phase == phase && ask.boxes.isEmpty, "\(state)")
        }
        var hub3 = try StandInHub()
        var active = try joined(&hub3)
        _ = active.send(agent: "atlas", text: "Are you there?", now: at(5))
        active.received(try hub3.end("refused"), now: at(5))
        #expect(active.link.phase == .active, "a joined device is never refused")
        active.received(try hub3.end("ended"), now: at(5))
        #expect(active.link.phase == .ended && active.boxes.isEmpty)
        #expect(active.link.conversations["atlas"]?.outbox.first?.state == .refused("unknown"),
                "the message in flight keeps its text, with the line Not sent.")
        #expect(active.send(agent: "atlas", text: "Hi", now: at(6)) == .refused("unknown"))
        active.tick(now: at(100))
        #expect(active.takePut(now: at(100)) == nil)
    }

    /// **A name from the other side**: 60 characters at most, with no control, format or direction character, refused
    /// and never cleaned (spec 6.2). An agent of `list` with such a name is left out.
    @Test func aNameOf61CharactersOrWithADirectionCharacterIsRefused() throws {
        let sixty = String(repeating: "a", count: 60)
        #expect(SharedLinkNames.ok(sixty))
        #expect(!SharedLinkNames.ok(sixty + "a"))
        #expect(!SharedLinkNames.ok("Sam\u{202E}Rivera") && !SharedLinkNames.ok("Sam\u{200F}") && !SharedLinkNames.ok("  "))
        #expect(SharedLinkNames.ok("José Núñez 東京"))
        let thirty = String(repeating: "e\u{301}", count: 30), thirtyOne = thirty + "e\u{301}"
        #expect(SharedLinkNames.ok(thirty) && thirty.count == 30, "60 code points")
        #expect(!SharedLinkNames.ok(thirtyOne) && thirtyOne.count == 31, "62 code points are past 60, though 31 graphemes")
        var hub = try StandInHub()
        let listed = try joined(&hub, agents: [StandInHub.agent("atlas", "Atlas", "", newest: 0),
                                               StandInHub.agent("nova", sixty + "a", "", newest: 0),
                                               StandInHub.agent("mia", "Mia\u{2066}", "", newest: 0)])
        #expect(listed.link.agents.map(\.agent) == ["atlas"])
    }

    /// **The join's offer model** (a-join-wire.md 5 and 10): it takes an offer with a role and a person of null, its
    /// agents and its company, and keeps its bytes as they opened, with the pad taken off. It takes no offer that names
    /// another device's key or another commit, or whose `digits` is not the owner's 10 (his answer to q29). Each text of
    /// the join page holds 60 characters and 4 digit characters at most, so no number can stand in a name; and one bad
    /// agent or a bad company name refuses the whole offer, not only that part.
    @Test func theOfferModelTakesAgentsAndANullRole() throws {
        let deviceKey = Data(repeating: 7, count: 32), commit = Data(repeating: 9, count: 32)
        let atlas = SharedLinkJSON.object([("name", .text("Atlas")), ("role", .text("Customer Support")),
                                           ("label", .text("Atlas (Customer Support)")), ("ai", .object([("maker", .text("anthropic"))]))])
        let nova = SharedLinkJSON.object([("name", .text("Nova")), ("role", .text("")), ("label", .text("Nova"))])
        func offer(to: Data = deviceKey, commit given: Data = commit, from: String = "Sam Rivera", role: SharedLinkJSON = .null,
                   company: SharedLinkJSON = .object([("name", .text("Acme")), ("logo", .null), ("logo128", .null)]),
                   agents: [SharedLinkJSON]? = nil, fleet: SharedLinkJSON? = .text("0a1b2c3d4e5f6a7b"), digits: Int = 10) -> Data {
            SharedLinkWire.pad(SharedLinkJSON.object([
                ("t", .text("offer")), ("to", .text(SharedLinkWire.b64u(to))), ("commit", .text(SharedLinkWire.b64u(given))),
                ("key", .text(SharedLinkWire.b64u(Data(repeating: 1, count: 32)))),
                ("value", .text(SharedLinkWire.b64u(Data(repeating: 2, count: 32)))), ("for", .text("join")),
                ("from", .text(from)), ("company", company), ("role", role), ("person", .null),
                ("agents", .list(agents ?? [atlas, nova])),
                ("signin", .null), ("digits", .number(digits))] + (fleet.map { [("fleet", $0)] } ?? [])).written)
        }
        func taken(_ plain: Data) -> SharedLinkOffer? { SharedLinkOffer(plain: plain, deviceKey: deviceKey, commit: commit) }
        let plain = offer()
        let one = try linkNeed(taken(plain))
        #expect(SharedLinkOffer.digits == 10)
        #expect(one.role == nil && one.person == nil && one.from == "Sam Rivera" && one.purpose == .join)
        #expect(one.agents.map(\.words) == [SharedAgentName(name: "Atlas", role: "Customer Support"), SharedAgentName(name: "Nova", role: "")])
        #expect(one.agents.map(\.ai) == [SharedAgentAI(maker: "anthropic", via: nil), nil], "an agent's ai, and none from an older hub")
        #expect(one.fleet == "0a1b2c3d4e5f6a7b")
        #expect(taken(offer(fleet: nil)).map { $0.fleet == nil } == true, "an offer of a fleet with no licence has no fleet")
        #expect(taken(offer(fleet: .text("0A1B2C3D4E5F6A7B"))) == nil, "a fleet's id of another form refuses the offer")
        #expect(one.company == SharedLinkCompany(name: "Acme", logo: nil, logo128: nil))
        #expect(one.bytes.last != 0x20 && plain.starts(with: one.bytes) && plain.count > one.bytes.count)
        #expect(taken(offer(role: .text("Sales")))?.role == "Sales")
        #expect(taken(offer(to: Data(repeating: 8, count: 32))) == nil)
        #expect(taken(offer(commit: Data(repeating: 8, count: 32))) == nil)
        #expect(taken(offer(digits: 8)) == nil && taken(offer(digits: 6)) == nil, "only the owner's 10 digits")
        #expect(taken(offer(from: String(repeating: "a", count: 61))) == nil)
        // the page's texts: 4 digit characters at most, of each script
        #expect(taken(offer(role: .text("Studio 2024"))) != nil && taken(offer(role: .text("Level 2"))) != nil)
        #expect(taken(offer(role: .text("Studio 20245"))) == nil)
        #expect(taken(offer(from: "Sam \u{0664}\u{0668}\u{0662}\u{0669}\u{0661}")) == nil, "five Arabic-Indic digits")
        #expect(taken(offer(company: .object([("name", .text("Acme 48291")), ("logo", .null)]))) == nil)
        #expect(taken(offer(company: .object([("name", .text("Acme\u{202E}")), ("logo", .null)]))) == nil,
                "a bad company name refuses the whole offer")
        #expect(taken(offer(company: .null))?.company == nil)
        let label61 = SharedLinkJSON.object([("name", .text("Lena")), ("role", .text("")),
                                             ("label", .text(String(repeating: "a", count: 61)))])
        let badAgent = SharedLinkJSON.object([("name", .text("Mia\u{2066}")), ("role", .text("")), ("label", .text("Mia"))])
        #expect(taken(offer(agents: [atlas, badAgent])) == nil, "one bad agent refuses the whole offer")
        let ops = SharedLinkJSON.object([("name", .text("Ops 2024")), ("role", .text("Team 12")), ("label", .text("Ops 2024 (Team 12)"))])
        #expect(taken(offer(agents: [atlas, label61])) != nil && taken(offer(agents: [ops])) != nil,
                "the label is never drawn: the page's rule is for the name and the role")
    }

    // ------------------------------------------------------------------------------------------- messages (3.6)

    /// **Each answer of `send`** (spec 3.6, 7.2): a stored message leaves the outbox and is read; `slow` keeps it, with no
    /// line, and sends the same request (id and count) after 60 seconds; `newer` reads first and gives the text back to
    /// the composer; each other code is final, with the app's own line.
    @Test func eachCodeOfSend() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        try settle(&engine, hub, at: 5)
        var clock: TimeInterval = 10
        func sendOne(_ text: String) throws -> (String, SharedLinkMessage) {
            guard case .sending(let id) = engine.send(agent: "atlas", text: text, now: at(clock)) else {
                Issue.record("not sent")
                throw CancellationError()
            }
            var request: SharedLinkMessage?
            while let put = engine.takePut(now: at(clock)) {
                let message = try hub.request(put)
                if message.text("id") == id { request = message }
                clock += 1
            }
            return (id, try linkNeed(request))
        }
        let (stored, first) = try sendOne("Thank you.")
        #expect(first.whole("count") == 1 && first.text("text") == "Thank you.")
        engine.received(try hub.down([("id", .text(stored)), ("ok", .flag(true)), ("n", .number(3))]), now: at(clock))
        #expect(engine.link.conversations["atlas"]?.outbox.isEmpty == true)
        let read = try hub.request(try linkNeed(engine.takePut(now: at(clock + 1))))
        #expect(read.text("op") == "read" && read.whole("after") == 0)
        engine.received(try hub.down([("id", .text(try linkNeed(read.text("id")))), ("ok", .flag(true)),
                                      ("messages", .list([.object([("n", .number(3)), ("who", .text("you")),
                                                                   ("text", .text("Thank you.")), ("at", .number(3))])])),
                                      ("more", .flag(false)), ("replying", .flag(false))]), now: at(clock + 1))
        clock += 2

        let (slow, slowRequest) = try sendOne("Again")
        engine.received(try hub.down([("id", .text(slow)), ("ok", .flag(false)), ("code", .text("slow"))]), now: at(clock))
        #expect(engine.link.conversations["atlas"]?.outbox.last?.state == .sending)
        engine.tick(now: at(clock + 59))
        #expect(!requests(&engine, hub, from: clock + 59).contains { $0.text("id") == slow }, "not before 60 seconds")
        clock += 70
        engine.tick(now: at(clock))
        let resent = try linkNeed(requests(&engine, hub, from: clock).first { $0.text("id") == slow })
        #expect(resent.whole("count") == slowRequest.whole("count") && resent.text("text") == "Again")
        clock += 20
        engine.received(try hub.down([("id", .text(slow)), ("ok", .flag(false)), ("code", .text("cannot_chat"))]), now: at(clock))
        #expect(engine.link.conversations["atlas"]?.outbox.last?.state == .refused("cannot_chat"))
        let atlas = try linkNeed(engine.link.agents.first?.words)
        #expect(SharedLinkWords.notSent("cannot_chat", agent: atlas) == "Not sent. Atlas (Customer Support) cannot chat now.")

        let (newer, _) = try sendOne("Late")
        engine.received(try hub.down([("id", .text(newer)), ("ok", .flag(false)), ("code", .text("newer"))]), now: at(clock))
        #expect(engine.link.conversations["atlas"]?.outbox.last?.state == .newer)
        #expect(requests(&engine, hub, from: clock + 1).contains { $0.text("op") == "read" })

        for (code, line) in [("too_long", "Not sent. The limit is 4,000 characters."), ("limit", "Not sent. You reached today's limit."),
                             ("secret", "Not sent. The message held a saved secret."), ("order", "Not sent."),
                             ("held", "Not sent."), ("busy", "Not sent."), ("unknown", "Not sent."), ("command", "Not sent.")] {
            #expect(SharedLinkWords.notSent(code, agent: atlas) == line, "\(code)")
        }
        #expect(SharedLinkWords.notSent("newer", agent: atlas) == nil && SharedLinkWords.notSent("slow", agent: atlas) == nil)
    }

    /// The app refuses before anything goes what the hub would refuse by its size: an empty text, a text of 4,001 code
    /// points, and one whose sealed form does not fit (the hub counts code points, never graphemes).
    @Test func aTextThatTheHubWouldRefuseDoesNotGo() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        _ = puts(&engine, from: 5)
        #expect(engine.send(agent: "atlas", text: "", now: at(10)) == .refused("not_text"))
        #expect(engine.send(agent: "atlas", text: String(repeating: "a", count: 3999) + "e\u{301}", now: at(10))
                == .refused("too_long"), "4,001 code points are 4,000 characters for Swift")
        #expect(engine.send(agent: "atlas", text: String(repeating: "\u{1}", count: 4000), now: at(10)) == .refused("too_long"))
        #expect(engine.send(agent: "nobody", text: "Hi", now: at(10)) == .refused("unknown"))
        #expect(engine.takePut(now: at(20)) == nil)
    }

    /// A request with no answer goes again with its id, after 5 seconds and then longer, sealed anew; and the puts of one
    /// link go at most one each second (the coordinator's D73 c).
    @Test func aRequestGoesAgainWithItsIdAndPutsAreOneASecond() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        try settle(&engine, hub, at: 5)
        guard case .sending(let id) = engine.send(agent: "atlas", text: "One", now: at(20)) else { throw CancellationError() }
        engine.start(now: at(20))       // a `list` beside it: two puts of one link
        let one = try linkNeed(engine.takePut(now: at(20)))
        #expect(engine.takePut(now: at(20.5)) == nil, "a second put of the link waits a second")
        #expect(engine.takePut(now: at(21)) != nil)
        engine.tick(now: at(25))
        let again = try linkNeed(puts(&engine, from: 25).first { (try? hub.request($0))?.text("id") == id })
        #expect(again.data != one.data, "sealed anew")
    }

    /// **Many news events make one read** (D73 c): a read waits while another of the same conversation is out, and
    /// `work` is asked once for the news that came while it was out.
    @Test func manyNewsMakeOneRead() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        _ = puts(&engine, from: 5)
        for n in 1...5 {
            engine.received(try hub.down([("ev", .text("news")), ("agent", .text("atlas")), ("n", .number(n))]), now: at(10))
        }
        let out = puts(&engine, from: 10).map { try? hub.request($0) }
        #expect(out.filter { $0?.text("op") == "read" }.count == 1)
        #expect(out.filter { $0?.text("op") == "work" }.count <= 1)
    }

    /// `read` fills the copy in the order of `n`, reads the next page while `more`, and keeps 2,000 messages.
    @Test func readFillsTheCopyAndKeeps2000() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub, agents: [StandInHub.agent("atlas", "Atlas", "Customer Support", newest: 2100)])
        var clock: TimeInterval = 5
        var n = 0, steps = 0
        while n < 2100, steps < 10_000 {
            steps += 1
            guard let put = engine.takePut(now: at(clock)) else { engine.tick(now: at(clock)); clock += 1; continue }
            clock += 1
            let request = try hub.request(put)
            guard request.text("op") == "read" else { continue }
            #expect(request.whole("after") == n)
            let page = (n + 1...min(n + 300, 2100)).map { SharedLinkJSON.object([("n", .number($0)), ("who", .text("agent")),
                                                                                 ("text", .text("m\($0)")), ("at", .number($0))]) }
            n = min(n + 300, 2100)
            engine.received(try hub.down([("id", .text(try linkNeed(request.text("id")))), ("ok", .flag(true)),
                                          ("messages", .list(page)), ("more", .flag(n < 2100)), ("replying", .flag(false))]),
                            now: at(clock))
        }
        let copy = try linkNeed(engine.link.conversations["atlas"])
        #expect(copy.messages.count == 2000 && copy.messages.first?.n == 101 && copy.newest == 2100)
    }

    /// **A new `db` drops the copies** of the link's conversations and reads them again from the start (spec 6.2: a
    /// restore of the hub), also of an agent that `list` still names; and an agent that `list` no longer names (removed,
    /// or renamed: D3) loses its copy in the same generation.
    @Test func aNewGenerationDropsTheCopies() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub, agents: [StandInHub.agent("atlas", "Atlas", "", newest: 1),
                                               StandInHub.agent("nova", "Nova", "", newest: 0)])
        var clock: TimeInterval = 5
        for request in requests(&engine, hub, from: clock) where request.text("op") == "read" {
            engine.received(try hub.down([("id", .text(try linkNeed(request.text("id")))), ("ok", .flag(true)),
                                          ("messages", .list([.object([("n", .number(1)), ("who", .text("agent")),
                                                                        ("text", .text("Hello")), ("at", .number(1))])])),
                                          ("more", .flag(false)), ("replying", .flag(false))]), now: at(clock))
        }
        #expect(engine.link.conversations["atlas"]?.newest == 1)
        clock += 10
        engine.start(now: at(clock))
        let list = try linkNeed(requests(&engine, hub, from: clock).first { $0.text("op") == "list" })
        engine.received(try hub.active(try linkNeed(list.text("id")), db: "ffff0000",
                                       agents: [StandInHub.agent("atlas", "Atlas", "", newest: 1)]), now: at(clock + 5))
        #expect(engine.link.conversations["atlas"] == nil && engine.link.db == "ffff0000",
                "the copy of the old generation is gone, though its agent is still listed")
        let reread = try linkNeed(requests(&engine, hub, from: clock + 5).first { $0.text("op") == "read" })
        #expect(reread.text("agent") == "atlas" && reread.whole("after") == 0, "and it is read again from the start")

        var hub2 = try StandInHub()
        var renamed = try joined(&hub2, agents: [StandInHub.agent("atlas", "Atlas", "", newest: 1)])
        for request in requests(&renamed, hub2, from: 5) where request.text("op") == "read" {
            renamed.received(try hub2.down([("id", .text(try linkNeed(request.text("id")))), ("ok", .flag(true)),
                                            ("messages", .list([.object([("n", .number(1)), ("who", .text("agent")),
                                                                          ("text", .text("Hello")), ("at", .number(1))])])),
                                            ("more", .flag(false)), ("replying", .flag(false))]), now: at(5))
        }
        renamed.start(now: at(20))
        let again = try linkNeed(requests(&renamed, hub2, from: 20).first { $0.text("op") == "list" })
        renamed.received(try hub2.active(try linkNeed(again.text("id")),
                                         agents: [StandInHub.agent("atlas2", "Atlas", "", newest: 1)]), now: at(25))
        #expect(renamed.link.conversations["atlas"] == nil && renamed.link.db == "0a1b2c3d4e5f")
    }

    /// **`work`** (design 4, 3.6): the jobs decode with a key that the app does not know, and a job with a state that the
    /// app does not know is left out; a hub that does not know the op (D6, `unknown`) gives no list and no fault, and is
    /// asked no more for it at the next news.
    @Test func workDecodesWithAnUnknownKeyAndAnOlderHubGivesNoList() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        let work = try linkNeed(puts(&engine, from: 5).compactMap { try? hub.request($0) }.first { $0.text("op") == "work" })
        engine.received(try hub.down([
            ("id", .text(try linkNeed(work.text("id")))), ("ok", .flag(true)), ("later", .text("a key of a newer hub")),
            ("jobs", .list([.object([("n", .number(2)), ("agent", .text("atlas")), ("title", .text("Check the March invoices")),
                                     ("state", .text("done")), ("line", .text("All paid.")), ("at", .number(5)),
                                     ("priority", .number(1))]),
                            .object([("n", .number(1)), ("agent", .text("atlas")), ("title", .text("Something")),
                                     ("state", .text("paused")), ("at", .number(4))]),
                            .object([("n", .number(3)), ("agent", .text("atlas")), ("title", .text("")),
                                     ("state", .text("working")), ("at", .number(6))])])),
            ("more", .flag(false))]), now: at(20))
        #expect(engine.link.jobs == [SharedJob(n: 2, agent: "atlas", title: "Check the March invoices", state: .done,
                                               line: "All paid.", at: 5),
                                     SharedJob(n: 3, agent: "atlas", title: "", state: .working, line: nil, at: 6)])
        #expect(engine.link.jobs?.last?.shownTitle == "Task", "a job with no title keeps its place, with the app's word")
        #expect(SharedLinkWords.state(.done) == "Done")

        var older = try StandInHub()
        var old = try joined(&older)
        let ask = try linkNeed(puts(&old, from: 5).compactMap { try? older.request($0) }.first { $0.text("op") == "work" })
        old.received(try older.down([("id", .text(try linkNeed(ask.text("id")))), ("ok", .flag(false)), ("code", .text("unknown"))]),
                     now: at(20))
        #expect(old.link.jobs == nil && !old.silent)
        old.received(try older.down([("ev", .text("news")), ("agent", .text("atlas")), ("n", .number(1))]), now: at(21))
        #expect(!puts(&old, from: 21).compactMap { try? older.request($0) }.contains { $0.text("op") == "work" })
    }

    /// **D7**: an active link does not answer after six `list` in a row with no answer (about 3 minutes), or after
    /// `closed` for its box for 3 minutes; the first answer takes it away.
    @Test func sixListsWithNoAnswerOrThreeMinutesClosedDoNotAnswer() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        try settle(&engine, hub, at: 5)
        engine.start(now: at(10))
        var clock: TimeInterval = 10
        var id: String?
        for wait in [5.0, 10, 20, 40, 60] {
            id = requests(&engine, hub, from: clock).first { $0.text("op") == "list" }?.text("id") ?? id
            clock += wait
            engine.tick(now: at(clock))
            #expect(!engine.silent, "\(clock) seconds")
        }
        _ = requests(&engine, hub, from: clock)
        clock += 60
        engine.tick(now: at(clock))
        #expect(engine.silent, "six lists with no answer")
        engine.received(try hub.active(try linkNeed(id)), now: at(clock))
        #expect(!engine.silent, "the first answer takes it away")

        var hub2 = try StandInHub()
        var closed = try joined(&hub2)
        closed.closed(since: at(10), now: at(189))
        #expect(!closed.silent)
        closed.closed(since: at(10), now: at(190))
        #expect(closed.silent)
        closed.closed(since: nil, now: at(200))
        #expect(puts(&closed, from: 200).contains { (try? hub2.request($0))?.text("op") == "list" },
                "a box that comes back is a wait that connects: list again")
    }

    /// **`closed` and its waits** (design 4, 3.3): a closed box is left out of the next wait, and named again after 5
    /// seconds, then 10, 20, 40 and each 60; a box that the mailbox holds again is named at once. A new `start` sets each
    /// `after` to 0 (spec 4.2).
    @Test func aClosedBoxIsAskedAgainAfterItsWaitsAndANewStartResetsAfter() throws {
        let box = String(repeating: "ab", count: 16), other = String(repeating: "cd", count: 16)
        var boxes = SharedLinkBoxes()
        boxes.took(.init(start: "s1", messages: [], newest: [box: 7, other: 3], closed: []), named: [box, other], now: t0)
        #expect(boxes.toWait([box, other], now: t0) == [box: 7, other: 3])
        var clock: TimeInterval = 0
        boxes.allClosed([box], now: at(clock))
        for wait in [5.0, 10, 20, 40, 60, 60] {
            #expect(boxes.toWait([box, other], now: at(clock + wait - 0.1)).keys.sorted() == [other], "\(wait)")
            clock += wait
            #expect(boxes.toWait([box, other], now: at(clock))[box] != nil)
            boxes.took(.init(start: "s1", messages: [], newest: [:], closed: [box]), named: [box], now: at(clock))
        }
        #expect(boxes.closedSince(box) == t0)
        boxes.took(.init(start: "s2", messages: [], newest: [other: 1], closed: []), named: [box, other], now: at(clock + 60))
        #expect(boxes.closedSince(box) == nil)
        #expect(boxes.toWait([box, other], now: at(clock + 60)) == [box: 0, other: 1], "a new start counts from 0")
    }

    /// **The company of `list`** (D87): its name heads the group in place of "Shared by …" (D88); a new logo's value is
    /// asked with `logo`, and only a PNG of at most 12,288 bytes and 128 pixels a side is kept; `changed` keeps nothing,
    /// and a hub that does not know `logo` is asked no more.
    @Test func theCompanyAndItsLogo() throws {
        var hub = try StandInHub()
        #expect(try waiting(hub).link.heading == "Shared by Sam Rivera")
        var engine = try joined(&hub, company: .object([("name", .text("Acme")), ("logo", .text("0123456789abcdef")),
                                                        ("logo128", .null)]))
        #expect(engine.link.heading == "Acme")
        #expect(engine.link.company == SharedLinkCompany(name: "Acme", logo: "0123456789abcdef", logo128: nil),
                "a logo with no large picture is a normal state")
        let logo = try linkNeed(requests(&engine, hub, from: 4).first { $0.text("op") == "logo" })
        #expect(logo.text("logo") == "0123456789abcdef")
        let png = Self.png(width: 64, height: 64)
        engine.received(try hub.down([("id", .text(try linkNeed(logo.text("id")))), ("ok", .flag(true)),
                                      ("png", .text(png.base64EncodedString()))]), now: at(10))
        #expect(engine.logoToKeep?.png == png && engine.logoToKeep?.value == "0123456789abcdef")
        #expect(SharedLinkEngine.logoPNG(Self.png(width: 129, height: 10).base64EncodedString()) == nil)
        #expect(SharedLinkEngine.logoPNG((Self.png(width: 64, height: 64) + Data(count: 12288)).base64EncodedString()) == nil)
        #expect(SharedLinkEngine.logoPNG(Data("not a png at all, no header here".utf8).base64EncodedString()) == nil)
        #expect(SharedLinkEngine.logoPNG(png.base64EncodedString() + "\n") == nil, "strict base64")

        var older = try StandInHub()
        var old = try joined(&older, company: .object([("name", .null), ("logo", .text("0123456789abcdef"))]))
        #expect(old.link.heading == "Shared by Sam Rivera", "no name: the heading stays")
        let ask = try linkNeed(requests(&old, older, from: 4).first { $0.text("op") == "logo" })
        old.received(try older.down([("id", .text(try linkNeed(ask.text("id")))), ("ok", .flag(false)), ("code", .text("unknown"))]),
                     now: at(10))
        #expect(old.logoToKeep == nil)
        old.start(now: at(11))      // a later list with the same value: an older hub is asked no more by this engine
        let relist = try linkNeed(requests(&old, older, from: 11).first { $0.text("op") == "list" })
        old.received(try older.active(try linkNeed(relist.text("id")),
                                      company: .object([("name", .null), ("logo", .text("0123456789abcdef"))])), now: at(20))
        #expect(!requests(&old, older, from: 20).contains { $0.text("op") == "logo" })
    }

    /// A PNG's signature and header with the given sides.
    static func png(width: Int, height: Int) -> Data {
        var data = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13]) + Data("IHDR".utf8)
        for side in [width, height] { data += Data([UInt8(side >> 24 & 255), UInt8(side >> 16 & 255), UInt8(side >> 8 & 255), UInt8(side & 255)]) }
        return data + Data([8, 6, 0, 0, 0, 0, 0, 0, 0])
    }

    // ------------------------------------------------------------------------------------------- names and words

    /// **D75 and D78**: "Name · Role" in a list, with the role in grey, and "Name (Role)" in a sentence; the name alone
    /// with no role; the role alone where one word of it is the name.
    @Test func anAgentReadsAsNameAndRole() {
        let atlas = SharedAgentName(name: "Atlas", role: "Customer Support")
        #expect(atlas.title == "Atlas" && atlas.grey == "Customer Support")
        #expect(atlas.line == "Atlas · Customer Support" && atlas.sentence == "Atlas (Customer Support)")
        let studio = SharedAgentName(name: "Studio", role: "Studio Ops")
        #expect(studio.title == "Studio Ops" && studio.grey == nil && studio.sentence == "Studio Ops")
        let nova = SharedAgentName(name: "Nova", role: "")
        #expect(nova.line == "Nova" && nova.sentence == "Nova")
    }

    /// **The join item's words come from the app's own catalog** (D12): its title and reason with the person's name, its
    /// option, and its three answers, in Spanish on a Spanish Mac; "Ended" of a join item is not the plural "Ended" of the
    /// tasks' lane. An item of another kind keeps the hub's words.
    @Test func theJoinItemsWordsAreTheAppsOwn() throws {
        let item = try JSONDecoder().decode(OwnerNeed.self, from: Data("""
            {"id":7,"title":"Ana's device asks to join","why":"Type the code that Ana sees in Founderizer.","todo":"",
             "raised":1,"by":"atlas","answer":null,"answered":null,"options":["Refuse"],"chosen":null,"kind":"join",
             "join":{"person":"Ana"}}
            """.utf8))
        let words = try linkNeed(NeedJoinWords(item))
        #expect(words.title == "Ana's device asks to join" && words.why == "Type the code that Ana sees in Founderizer.")
        #expect(words.answer("Ended") == "Ended" && words.option("Refuse") == "Refuse")
        let spanish = try SpanishTable.run {
            (words: NeedJoinWords(item)!, ended: NeedJoinWords(item)!.answer("Ended"), allowed: NeedJoinWords(item)!.answer("Allowed"),
             refuse: NeedJoinWords(item)!.option("Refuse"))
        }
        #expect(spanish.words.title == "El dispositivo de Ana pide unirse")
        #expect(spanish.words.why == "Escribe el código que Ana ve en Founderizer.")
        #expect(spanish.refuse == "Rechazar" && spanish.allowed == "Permitido")
        #expect(spanish.ended == "Terminado", "not the tasks' lane \"Terminadas\"")
        let other = try JSONDecoder().decode(OwnerNeed.self, from: Data("""
            {"id":8,"title":"T","why":"W","todo":"","raised":1,"by":"atlas","answer":null,"answered":null,"kind":"secret"}
            """.utf8))
        #expect(NeedJoinWords(other) == nil)
    }

    /// **A join item of a-join-wire.md v19's form, or of a form that this build cannot read, never stops the owner's
    /// state** (the validator's T5a-M4): v19's `join` has no `person`, and a strict decode of it made `HubState.decode`
    /// fail, so each Mac and iPhone of the release read no state while one such item was in it. Its fields are read, its
    /// words are the hub's (the app writes none with no person), and a `join` of another shape keeps the item's other
    /// fields and gives no join field. An ended item of that hub names its person, and it must not read as an ask that
    /// is open ("<name>'s device asks to join" on a code that is over); nor may an open item of an ask that a later hub
    /// gives a person read "Type the code", where it asks for a number.
    @Test func aJoinItemOfAnyFormKeepsTheOwnersState() throws {
        func item(_ id: Int, _ join: String) -> String {
            #"{"id":\#(id),"title":"Ana García asks to join as Sales","why":"Type the number that this person sees.","todo":"","#
                + #""raised":1,"by":"atlas","answer":null,"answered":null,"options":["Refuse"],"chosen":null,"kind":"join","join":"#
                + join + "}"
        }
        let needs = [
            item(1, #"{"ask":"a1","name":"Ana García","role":"Sales","kind":"mac","asked":1794400000.5,"alone":true,"digits":10,"#
                 + #""licence":{"counts":true,"free":2},"proved":null,"on":"role"}"#),
            item(2, #"{"ask":"a2","name":"Ana García","role":"Sales","kind":"iphone","asked":1794400100,"alone":false,"#
                 + #""digits":10,"licence":{"counts":false,"free":0},"proved":{"by":"google","at":1794400050,"#
                 + #""for":"ana@example.com"},"on":"person","confirm":"5731"}"#),
            item(3, #""Ana García""#),
            item(4, #"{"person":5,"name":["Ana"],"licence":"two","proved":true,"digits":"10"}"#),
            #"{"id":5,"title":"T","why":"W","todo":"","raised":1,"by":"atlas","answer":null,"answered":null,"kind":"secret"}"#,
            item(6, #"{"ended":true,"person":"Ana García","role":"Sales","day":1794400000}"#),
            item(7, #"{"ended":true,"person":"Ana García","role":"Sales","day":1794400000,"check":"wrong"}"#),
            item(8, #"{"ask":"a3","person":"Ana García","name":"Ana García","role":"Sales","kind":"pc","digits":10}"#),
        ]
        let state = try HubState.decode(Data(("""
            {"schema_version":1,"db":"db","time":200,"agents":[],"notes":[],"permissions":[],"messages":[],"reports":[],
             "tasks":[],"needs":[
            """ + needs.joined(separator: ",") + "]}").utf8))
        #expect(state.needs.map(\.id) == [1, 2, 3, 4, 5, 6, 7, 8], "each item is read")
        let byID = Dictionary(uniqueKeysWithValues: state.needs.map { ($0.id, $0) })
        let first = try linkNeed(byID[1]?.join), second = try linkNeed(byID[2]?.join)
        #expect(first.person == nil && first.ask == "a1" && first.name == "Ana García" && first.role == "Sales")
        #expect(first.kind == "mac" && first.asked == 1_794_400_000.5 && first.alone == true && first.digits == 10)
        #expect(first.licence?.counts == true && first.licence?.free == 2 && first.proved == nil && first.on == "role")
        #expect(second.proved?.by == "google" && second.proved?.address == "ana@example.com" && second.proved?.at == 1_794_400_050)
        #expect(second.confirm == "5731" && second.on == "person" && second.alone == false)
        #expect(state.needs.allSatisfy { NeedJoinWords($0) == nil },
                "no person, an ended item, or an item of an ask (a later hub's person too): the hub's words stand")
        #expect(byID[8]?.join?.person == "Ana García" && byID[8]?.join?.ask == "a3")
        #expect(byID[6]?.join?.ended == true && byID[6]?.join?.person == "Ana García" && byID[7]?.join?.ended == true)
        #expect(first.ended == nil)
        #expect(byID[1]?.title == "Ana García asks to join as Sales" && byID[3]?.options == ["Refuse"])
        let broken = try linkNeed(byID[4]?.join)
        #expect(broken.person == nil && broken.name == nil && broken.digits == nil)
        #expect(broken.licence == nil && broken.proved == nil, "a licence or a proof that is no object is none")
        #expect(byID[3]?.join?.person == nil && byID[3]?.join?.name == nil)
    }

    /// **The bin on "This Mac"** (B9 10.21, point 2): the link shows no row from the press; its `leave` goes again at
    /// 5, 10, 20, 40 and then each 60 seconds, for as long as the hub does not answer (no wait of 120 seconds ends it),
    /// and the link keeps its keys; the hub's answer or its `ended` makes it `left`. A message in flight at the press
    /// keeps its text with the line "Not sent.".
    @Test func theBinOnThisMacLeavesUntilTheHubAnswers() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        try settle(&engine, hub, at: 5)
        _ = engine.send(agent: "atlas", text: "One more thing", now: at(9))
        engine.leave(now: at(10))
        #expect(engine.link.phase == .leaving && !engine.shown && !engine.boxes.isEmpty)
        #expect(engine.link.conversations["atlas"]?.outbox.first?.state == .refused("unknown"))
        var sent: [TimeInterval] = []
        var clock: TimeInterval = 10
        while clock <= 400 {
            engine.tick(now: at(clock))
            for request in requests(&engine, hub, from: clock) {
                #expect(request.text("op") == "leave", "only the leave goes")
                sent.append(clock)
            }
            clock += 1
        }
        #expect(sent == [10, 15, 25, 45, 85, 145, 205, 265, 325, 385], "the waits of a request with no answer")
        #expect(engine.link.phase == .leaving, "no time ends it")
        let leave = try linkNeed(requests(&engine, hub, from: 401).first ?? {
            engine.tick(now: at(445))
            return requests(&engine, hub, from: 445).first
        }())
        engine.received(try hub.down([("id", .text(try linkNeed(leave.text("id")))), ("ok", .flag(true)),
                                      ("state", .text("ended"))]), now: at(450))
        #expect(engine.link.phase == .left && engine.over)

        var hub2 = try StandInHub()
        var ended = try joined(&hub2)
        ended.leave(now: at(10))
        ended.received(try hub2.end("ended"), now: at(11))
        #expect(ended.link.phase == .left, "an ended of the hub ends the pending leave")
    }

    /// **A read after `newer` ends when its page adds no row** (the reader's must 1): the row may be in the copy already,
    /// so the read must not be made again and again.
    @Test func aReadAfterNewerEndsWhenItAddsNoRow() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        try settle(&engine, hub, at: 5)
        guard case .sending(let id) = engine.send(agent: "atlas", text: "Late", now: at(10)) else { throw CancellationError() }
        _ = requests(&engine, hub, from: 10)
        engine.received(try hub.down([("id", .text(id)), ("ok", .flag(false)), ("code", .text("newer"))]), now: at(12))
        let read = try linkNeed(requests(&engine, hub, from: 12).first { $0.text("op") == "read" })
        engine.received(try hub.down([("id", .text(try linkNeed(read.text("id")))), ("ok", .flag(true)), ("messages", .list([])),
                                      ("more", .flag(true)), ("replying", .flag(false))]), now: at(13))
        var reads = 0
        for clock in stride(from: 14.0, through: 200, by: 1) {
            engine.tick(now: at(clock))
            reads += requests(&engine, hub, from: clock).filter { $0.text("op") == "read" }.count
        }
        #expect(reads == 0, "no read after a page that added no row")
    }

    /// **A new generation with a read in flight reads again from 0** (the reader's must A): the old read's `after`
    /// would fill the empty copy from its middle, and the first rows would never come.
    @Test func aNewGenerationWithAReadPendingReadsFromZero() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub, agents: [StandInHub.agent("atlas", "Atlas", "", newest: 3)])
        for request in requests(&engine, hub, from: 5) where request.text("op") == "read" {
            let rows: [SharedLinkJSON] = (1...3).map { .object([("n", .number($0)), ("who", .text("agent")),
                                                                ("text", .text("m\($0)")), ("at", .number($0))]) }
            engine.received(try hub.down([("id", .text(try linkNeed(request.text("id")))), ("ok", .flag(true)),
                                          ("messages", .list(rows)), ("more", .flag(false)), ("replying", .flag(false))]),
                            now: at(6))
        }
        engine.received(try hub.down([("ev", .text("news")), ("agent", .text("atlas")), ("n", .number(9))]), now: at(20))
        let old = try linkNeed(requests(&engine, hub, from: 20).first { $0.text("op") == "read" })
        #expect(old.whole("after") == 3)
        engine.start(now: at(30))
        let list = try linkNeed(requests(&engine, hub, from: 30).first { $0.text("op") == "list" })
        engine.received(try hub.active(try linkNeed(list.text("id")), db: "ffff0000",
                                       agents: [StandInHub.agent("atlas", "Atlas", "", newest: 9)]), now: at(31))
        let fresh = try linkNeed(requests(&engine, hub, from: 31).first { $0.text("op") == "read" })
        #expect(fresh.whole("after") == 0 && fresh.text("id") != old.text("id"))
        engine.received(try hub.down([("id", .text(try linkNeed(old.text("id")))), ("ok", .flag(true)),
                                      ("messages", .list([.object([("n", .number(4)), ("who", .text("agent")),
                                                                   ("text", .text("old")), ("at", .number(4))])])),
                                      ("more", .flag(false)), ("replying", .flag(false))]), now: at(32))
        #expect(engine.link.conversations["atlas"]?.messages.isEmpty ?? true, "the old read's answer fills nothing")
    }

    /// **News of an agent that `list` does not name** (the agent writes first, design 4 3.11) asks `list` again, once a
    /// minute at most; an `order` refusal asks `list` too, which gives the hub's count.
    @Test func newsOfAnUnknownAgentAndAnOrderAskList() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        try settle(&engine, hub, at: 5)
        var lists = 0
        for clock in stride(from: 10.0, through: 75, by: 5) {
            engine.received(try hub.down([("ev", .text("news")), ("agent", .text("nova")), ("n", .number(1))]), now: at(clock))
            for request in requests(&engine, hub, from: clock) where request.text("op") == "list" {
                lists += 1
                engine.received(try hub.active(try linkNeed(request.text("id"))), now: at(clock))
            }
        }
        #expect(lists == 2, "at 10 and at 70")
        try settle(&engine, hub, at: 80)
        guard case .sending(let id) = engine.send(agent: "atlas", text: "Hi", now: at(90)) else { throw CancellationError() }
        _ = requests(&engine, hub, from: 90)
        engine.received(try hub.down([("id", .text(id)), ("ok", .flag(false)), ("code", .text("order"))]), now: at(92))
        #expect(requests(&engine, hub, from: 92).contains { $0.text("op") == "list" })
    }

    /// An ask ends 8 days after its first `find` (a-join-wire.md 10), so that a device that missed its end does not wait
    /// for ever; a request of an op that the hub does not repeat by its id goes no more after 600 seconds.
    @Test func anAskEndsAfterEightDaysAndAnOpIsGivenUpAfter600Seconds() throws {
        let hub = try StandInHub()
        let join = SharedLinkJoin(inv: hub.join.inv, k: hub.join.k, deviceKey: hub.join.deviceKey, from: "Sam", first: nil,
                                  firstFind: t0)
        var ask = try linkNeed(SharedLinkEngine(join: join, now: t0))
        ask.tick(now: at(8 * 86400 - 1))
        #expect(ask.link.phase == .waiting)
        ask.tick(now: at(8 * 86400))
        #expect(ask.link.phase == .failed)

        var other = try StandInHub()
        var engine = try joined(&other)
        try settle(&engine, other, at: 5)
        let id = try linkNeed(engine.ask(op: "device_code", fields: [], now: at(10)))
        engine.tick(now: at(609))
        #expect(!engine.givenUp.contains(id))
        engine.tick(now: at(610))
        #expect(engine.givenUp.contains(id))
        for clock in stride(from: 611.0, through: 800, by: 30) {
            engine.tick(now: at(clock))
            #expect(!requests(&engine, other, from: clock).contains { $0.text("id") == id })
        }
    }

    /// **The engine's own requests are the hub's bytes** (the vectors' `list`, `read`, `work`, `send` and `leave`), with
    /// the vectors' ids: a key of a wrong name or order in a writer of the engine fails here.
    @Test func theEnginesRequestsAreTheFilesBytes() throws {
        let v = try SharedLinksVectorsTests.vectors()
        let messages = try linkNeed(v["messages"] as? [[String: Any]])
        func json(_ name: String) throws -> String {
            // the request `list` of 11 November is the file's `list_json`; each other message is in `messages`
            if name == "list" { return try linkNeed(v["list_json"] as? String) }
            return try linkNeed(messages.first { $0["name"] as? String == name }?["json"] as? String)
        }
        func id(_ name: String) throws -> String {
            try linkNeed(SharedLinkMessage(json: Data(try json(name).utf8))?.text("id"))
        }
        let ids = IDs()
        let hub = try StandInHub()
        var engine = try linkNeed(SharedLinkEngine(join: hub.join, now: t0, newID: { ids.next() }))
        func plain(_ put: SharedLinkPut) throws -> String {
            var bytes = try linkNeed(SharedLinkWire.openBytes(hub.keys.up, put.data))
            while bytes.last == 0x20 { bytes.removeLast() }
            return try linkNeed(String(data: bytes, encoding: .utf8))
        }
        ids.queue([try id("list")])
        engine.start(now: t0)
        #expect(try plain(try linkNeed(engine.takePut(now: t0))) == (try json("list")))
        ids.queue([try id("read"), try id("work")])
        engine.received(try hub.active(try id("list"), agents: [StandInHub.agent("atlas", "Atlas", "", newest: 2)]), now: at(1))
        #expect(try plain(try linkNeed(engine.takePut(now: at(1)))) == (try json("read")))
        #expect(try plain(try linkNeed(engine.takePut(now: at(2)))) == (try json("work")))
        let rows: [SharedLinkJSON] = (1...2).map { .object([("n", .number($0)), ("who", .text("agent")), ("text", .text("m")),
                                                            ("at", .number($0))]) }
        engine.received(try hub.down([("id", .text(try id("read"))), ("ok", .flag(true)), ("messages", .list(rows)),
                                      ("more", .flag(false)), ("replying", .flag(false))]), now: at(3))
        engine.drew(agent: "atlas")
        ids.queue([try id("send")])
        _ = engine.send(agent: "atlas", text: "Thank you.", now: at(4))
        #expect(try plain(try linkNeed(engine.takePut(now: at(4)))) == (try json("send")))
        engine.received(try hub.down([("id", .text(try id("send"))), ("ok", .flag(true)), ("n", .number(3))]), now: at(5))
        let read = try linkNeed(SharedLinkWire.open(hub.keys.up, try linkNeed(engine.takePut(now: at(5))).data))
        engine.received(try hub.down([("id", .text(try linkNeed(read.text("id")))), ("ok", .flag(true)),
                                      ("messages", .list([.object([("n", .number(3)), ("who", .text("you")), ("text", .text("Thank you.")),
                                                                   ("at", .number(3))])])),
                                      ("more", .flag(false)), ("replying", .flag(false))]), now: at(6))
        engine.drew(agent: "atlas")
        engine.start(now: at(7))        // the hub's count 3 comes with list, so the next messages are 4 and 5
        let relist = try linkNeed(SharedLinkWire.open(hub.keys.up, try linkNeed(engine.takePut(now: at(7))).data))
        engine.received(try hub.active(try linkNeed(relist.text("id")), agents: [StandInHub.agent("atlas", "Atlas", "", newest: 3)],
                                       count: 3), now: at(8))
        while engine.takePut(now: at(9)) != nil {}
        // a text that is not ASCII, and one of control characters, which Python's JSON writes as six bytes each
        for (name, clock) in [("not ascii", 20.0), ("send 4000 at the edge", 30.0)] {
            let text = try linkNeed(SharedLinkMessage(json: Data(try json(name).utf8))?.text("text"))
            ids.queue([try id(name)])
            _ = engine.send(agent: "atlas", text: text, now: at(clock))
            #expect(try plain(try linkNeed(engine.takePut(now: at(clock)))) == (try json(name)), "\(name)")
            engine.received(try hub.down([("id", .text(try id(name))), ("ok", .flag(true)), ("n", .number(Int(clock)))]),
                            now: at(clock + 1))
            while engine.takePut(now: at(clock + 2)) != nil {}
        }
        ids.queue([try id("leave")])
        engine.leave(now: at(40))
        let puts = [engine.takePut(now: at(40)), engine.takePut(now: at(41))].compactMap { $0 }
        #expect(try puts.map(plain).contains(try json("leave")))
    }

    /// **A row of a `who` that the app does not know is passed, and the read goes on** (the validator's M1): the next
    /// `read` starts after it, so a `more` page of such rows reads on, and a page that serves no row past the last ends.
    @Test func aRowOfAnUnknownWhoIsPassedAndTheReadGoesOn() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub, agents: [StandInHub.agent("atlas", "Atlas", "", newest: 3)])
        let first = try linkNeed(requests(&engine, hub, from: 5).first { $0.text("op") == "read" })
        #expect(first.whole("after") == 0)
        engine.received(try hub.down([("id", .text(try linkNeed(first.text("id")))), ("ok", .flag(true)),
                                      ("messages", .list([.object([("n", .number(1)), ("who", .text("system")),
                                                                   ("text", .text("?")), ("at", .number(1))])])),
                                      ("more", .flag(true)), ("replying", .flag(false))]), now: at(6))
        let second = try linkNeed(requests(&engine, hub, from: 7).first { $0.text("op") == "read" })
        #expect(second.whole("after") == 1, "after the row of an unknown who")
        engine.received(try hub.down([("id", .text(try linkNeed(second.text("id")))), ("ok", .flag(true)),
                                      ("messages", .list([.object([("n", .number(2)), ("who", .text("agent")),
                                                                   ("text", .text("Hi")), ("at", .number(2))]),
                                                          .object([("n", .number(3)), ("who", .text("robot")),
                                                                   ("text", .text("?")), ("at", .number(3))])])),
                                      ("more", .flag(false)), ("replying", .flag(false))]), now: at(8))
        #expect(engine.link.conversations["atlas"]?.messages.map(\.n) == [2])
        var reads = 0
        for clock in stride(from: 9.0, through: 200, by: 1) {
            engine.tick(now: at(clock))
            reads += requests(&engine, hub, from: clock).filter { $0.text("op") == "read" }.count
        }
        #expect(reads == 0, "the newest of list is served: no more reads")
    }

    /// **One message of a link at a time** (the validator's S2): a second message waits until the first has its final
    /// answer, as two puts in flight can reach the hub out of order, and the first would then get `order`; a `slow`
    /// first keeps the second waiting.
    @Test func oneMessageOfALinkGoesAtATime() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        try settle(&engine, hub, at: 5)
        guard case .sending(let one) = engine.send(agent: "atlas", text: "One", now: at(10)),
              case .sending(let two) = engine.send(agent: "atlas", text: "Two", now: at(10)) else { throw CancellationError() }
        var ids: [String] = []
        for clock in stride(from: 10.0, through: 40, by: 1) {
            engine.tick(now: at(clock))
            ids += requests(&engine, hub, from: clock).compactMap { $0.text("id") }
        }
        #expect(ids.contains(one) && !ids.contains(two), "the second waits")
        engine.received(try hub.down([("id", .text(one)), ("ok", .flag(false)), ("code", .text("slow"))]), now: at(41))
        engine.tick(now: at(42))
        #expect(!requests(&engine, hub, from: 42).contains { $0.text("id") == two }, "slow is no final answer")
        engine.tick(now: at(101))
        _ = requests(&engine, hub, from: 101)
        engine.received(try hub.down([("id", .text(one)), ("ok", .flag(true)), ("n", .number(1))]), now: at(102))
        let next = try linkNeed(requests(&engine, hub, from: 102).first { $0.text("id") == two })
        #expect(next.whole("count") == 2 && next.text("text") == "Two")
    }

    /// **A kept file of another version keeps what this version knows** (the supervisor's check of 10b): in `link.json`
    /// a key that a later version adds is passed, a key that is not there takes its default, and a phase that this
    /// version does not know (`checking`) reads as `unknown`: kept, not run and not shown, never "No longer shared"
    /// (a-join-wire.md v19, 10b; the store's side is `aLinkOfALaterPhaseIsKeptAndNotRun`); in a conversation's file a
    /// message of an unknown form is left out and a member's message of an unknown state keeps its text.
    @Test func aKeptFileOfAnotherVersionKeepsWhatItKnows() throws {
        let id = UUID(), conversation = UUID()
        let link = try JSONDecoder().decode(SharedLink.self, from: Data("""
            {"id":"\(id.uuidString)","phase":"checking","from":"Sam","made":0,"later":{"a":1},
             "agents":[{"agent":"atlas","words":{"name":"Atlas","role":""},"newest":2},{"agent":7}]}
            """.utf8))
        #expect(link.id == id && link.phase == .unknown && link.from == "Sam", "kept, not run: never taken as waiting or active")
        #expect(link.count == 0 && link.conversations.isEmpty && link.jobs == nil && link.agents.map(\.agent) == ["atlas"])
        let copy = try JSONDecoder().decode(SharedConversation.self, from: Data("""
            {"id":"\(conversation.uuidString)","messages":[{"n":1,"who":"agent","text":"Hi","at":1},
             {"n":2,"who":"system","text":"?","at":2}],
             "outbox":[{"id":"a","count":3,"seen":1,"text":"Still mine","state":{"queued":{}}}],"later":true}
            """.utf8))
        #expect(copy.messages.map(\.n) == [1] && copy.served == 0 && copy.seen == 0)
        #expect(copy.outbox.first?.text == "Still mine" && copy.outbox.first?.state == .refused("unknown"))
        var known = link
        known.phase = .waiting
        let again = try JSONDecoder().decode(SharedLink.self, from: try JSONEncoder().encode(known))
        #expect(again == known, "this version reads its own form whole")
    }

    /// **`ai` and `fleet` of `list`** (agent-sharing-spec.md 3.6 notes, B9's m12x): the vectors' `list active` gives
    /// its agent's ai and the licence's fleet; an ai that the app does not know reads as `{"maker":"none"}`, an agent
    /// with no ai and a list with no fleet (a fleet with no licence) keep nil, and a fleet's id of another form is none.
    @Test func listGivesEachAgentsAIAndTheFleet() throws {
        let v = try SharedLinksVectorsTests.vectors()
        let entry = try linkNeed((v["messages"] as? [[String: Any]])?.first { $0["name"] as? String == "list active" })
        let listID = try linkNeed(SharedLinkMessage(json: Data(try linkNeed(entry["json"] as? String).utf8))?.text("id"))
        var hub = try StandInHub()
        var engine = try linkNeed(SharedLinkEngine(join: hub.join, now: t0, newID: { listID }))
        engine.start(now: t0)
        _ = engine.takePut(now: t0)
        engine.received(try linkNeed(Data(base64Encoded: try linkNeed(entry["sealed_base64"] as? String))), now: at(1))
        #expect(engine.link.phase == .active && engine.link.fleet == "0123456789abcdef")
        #expect(engine.link.agents.first?.ai == SharedAgentAI(maker: "deepseek", via: "openrouter"))

        let agents: [SharedLinkJSON] = [
            .object([("agent", .text("atlas")), ("name", .text("Atlas")), ("role", .text("")), ("newest", .number(0)),
                     ("ai", .object([("maker", .text("a maker of tomorrow"))]))]),
            .object([("agent", .text("nova")), ("name", .text("Nova")), ("role", .text("")), ("newest", .number(0)),
                     ("ai", .object([("maker", .null), ("via", .text("ollama-cloud"))]))]),
            .object([("agent", .text("mia")), ("name", .text("Mia")), ("role", .text("")), ("newest", .number(0))])]
        var other = try joined(&hub, agents: agents)
        #expect(other.link.agents.map(\.ai) == [.unknown, SharedAgentAI(maker: nil, via: "ollama-cloud"), nil])
        #expect(other.link.fleet == nil, "a fleet with no licence")
        other.start(now: at(10))
        let list = try linkNeed(requests(&other, hub, from: 10).first { $0.text("op") == "list" })
        other.received(try hub.down([("id", .text(try linkNeed(list.text("id")))), ("state", .text("active")),
                                     ("db", .text("0a1b2c3d4e5f")), ("agents", .list([])), ("count", .number(0)),
                                     ("fleet", .text("not a fleet id"))]), now: at(11))
        #expect(other.link.fleet == nil)
    }

    /// **A pending Leave after its first hour** (a-join-wire.md v18, 10b point 8) goes once an hour, the link ends 30
    /// days after the press, and a `refused` or `again` of the hub while it leaves ends it at once: such an ask owes no
    /// leave.
    @Test func aPendingLeaveGoesHourlyAndEnds() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        try settle(&engine, hub, at: 5)
        engine.leave(now: at(10))
        var sent: [TimeInterval] = []
        var clock: TimeInterval = 10
        while clock <= 10 + 3 * 3600 + 100 {
            engine.tick(now: at(clock))
            if requests(&engine, hub, from: clock).contains(where: { $0.text("op") == "leave" }) { sent.append(clock) }
            clock += 10
        }
        let late = sent.filter { $0 > 10 + 3600 }
        #expect(sent.count - late.count > 10, "the first hour at the pace of a request with no answer: \(sent.count - late.count)")
        #expect(late.count == 3 && zip(late, late.dropFirst()).allSatisfy { $1 - $0 == 3600 }, "then once an hour: \(late)")
        engine.tick(now: at(10 + 30 * 86400 - 1))
        #expect(engine.link.phase == .leaving)
        engine.tick(now: at(10 + 30 * 86400))
        #expect(engine.link.phase == .left, "30 days after the press")
        // the 30-day end wakes the store also with no request in flight
        let idle = SharedLinkEngine(link: SharedLink(id: UUID(), phase: .leaving, from: "Sam", first: nil, made: t0,
                                                     leaveAsked: at(10)),
                                    secrets: SharedLinkSecrets(inv: hub.join.inv, k: hub.join.k, deviceKey: hub.join.deviceKey))
        #expect(idle.nextDue == at(10 + 30 * 86400))

        for state in ["refused", "again"] {
            var other = try StandInHub()
            var leaving = try joined(&other)
            leaving.leave(now: at(10))
            leaving.received(try other.end(state), now: at(12))
            #expect(leaving.link.phase == .left, "\(state) owes no leave")
        }
    }

    /// **A request that leaves the pending list goes no more**, also a copy that its last repeat put in the line: after
    /// its answer (an op that acts at each copy, such as `device_code`, must act once), and after it is given up.
    @Test func aRequestThatIsAnsweredGoesNoMore() throws {
        var hub = try StandInHub()
        var engine = try joined(&hub)
        try settle(&engine, hub, at: 5)
        let id = try linkNeed(engine.ask(op: "device_code", fields: [], now: at(10)))
        _ = engine.takePut(now: at(10))
        engine.tick(now: at(15))            // its repeat waits in the line
        engine.received(try hub.down([("id", .text(id)), ("ok", .flag(true))]), now: at(15))
        #expect(engine.answers[id] != nil)
        #expect(!requests(&engine, hub, from: 15).contains { $0.text("id") == id }, "the copy in the line goes no more")
    }

    /// **A new generation drops each message in flight with its put** (round 3, note a): a "Not sent." message must
    /// never be stored later by the new generation. **A put that was already on its way** can still be stored by the
    /// restored hub (the validator's T5a-S9): its `ok` within 240 seconds (its put can wait 120 seconds in the mailbox,
    /// and its answer 120 more) takes the message as stored (it leaves the outbox and `read` brings its row), so that the
    /// member does not type it again and the agent does not get it twice; a later `ok`, or another answer, leaves
    /// "Not sent.".
    @Test func aNewGenerationDropsTheMessagesInFlight() throws {
        var hub = try StandInHub()
        func renewed() throws -> (SharedLinkEngine, String) {
            var engine = try joined(&hub)
            try settle(&engine, hub, at: 5)
            guard case .sending(let id) = engine.send(agent: "atlas", text: "Late", now: at(10)) else { throw CancellationError() }
            engine.start(now: at(10))
            let list = try linkNeed(requests(&engine, hub, from: 11).first { $0.text("op") == "list" })   // the send's put went
            engine.tick(now: at(16))            // the message's repeat waits in the line
            engine.received(try hub.active(try linkNeed(list.text("id")), db: "ffff0000"), now: at(16))
            #expect(engine.link.conversations["atlas"]?.outbox.first?.state == .refused("unknown"))
            return (engine, id)
        }
        let first = try renewed()
        var engine = first.0
        let id = first.1
        var ids: [String] = []
        for clock in stride(from: 16.0, through: 59, by: 1) {
            engine.tick(now: at(clock))
            ids += requests(&engine, hub, from: clock).compactMap { $0.text("id") }
        }
        engine.received(try hub.down([("id", .text(id)), ("ok", .flag(true)), ("n", .number(1))]), now: at(60))
        #expect(engine.link.conversations["atlas"]?.outbox.isEmpty == true, "the put that went was stored after all")
        var reads = 0
        for clock in stride(from: 60.0, through: 200, by: 1) {
            engine.tick(now: at(clock))
            let sent = requests(&engine, hub, from: clock)
            ids += sent.compactMap { $0.text("id") }
            reads += sent.filter { $0.text("op") == "read" && $0.text("agent") == "atlas" }.count
        }
        #expect(!ids.contains(id), "the message of the old generation never goes")
        #expect(reads > 0, "read brings its row")

        let second = try renewed()
        var late = second.0
        let lateID = second.1
        late.received(try hub.down([("id", .text(lateID)), ("ok", .flag(true)), ("n", .number(1))]), now: at(16 + 241))
        #expect(late.link.conversations["atlas"]?.outbox.first?.state == .refused("unknown"), "past 240 seconds")
        let third = try renewed()
        var slow = third.0
        slow.received(try hub.down([("id", .text(third.1)), ("ok", .flag(true)), ("n", .number(1))]), now: at(16 + 239))
        #expect(slow.link.conversations["atlas"]?.outbox.isEmpty == true, "an answer that waited in the mailbox too")
        var refused = try renewed()
        refused.0.received(try hub.down([("id", .text(refused.1)), ("ok", .flag(false)), ("code", .text("unknown"))]), now: at(20))
        refused.0.received(try hub.down([("id", .text(refused.1)), ("ok", .flag(true)), ("n", .number(1))]), now: at(21))
        #expect(refused.0.link.conversations["atlas"]?.outbox.first?.state == .refused("unknown"),
                "the hub's first answer of an id stands")
    }

    /// The ids that a test gives the engine, in order.
    final class IDs: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [String] = []
        func queue(_ ids: [String]) { lock.lock(); waiting += ids; lock.unlock() }
        func next() -> String {
            lock.lock(); defer { lock.unlock() }
            return waiting.isEmpty ? UUID().uuidString.lowercased() : waiting.removeFirst()
        }
    }

    /// Connect at the launch (B9 10.21, points 4 and 5): no Discord in a member's app, and the language of the app's own
    /// screens: Spanish only where the build carries it and the person reads it.
    @Test func connectLeavesDiscordOutAndSendsTheScreensLanguage() {
        #expect(SharedLinkConnect.offered(["whatsapp", "Discord", "telegram"]) == ["whatsapp", "telegram"])
        #expect(SharedLinkConnect.language(localizations: ["en", "es"], preferences: ["es-ES", "en"]) == "es")
        #expect(SharedLinkConnect.language(localizations: ["en"], preferences: ["es-ES"]) == "en")
        #expect(SharedLinkConnect.language(localizations: ["en", "es"], preferences: ["fr-FR", "en"]) == "en")
    }

    /// The 4-digit step's seam: no op of it goes before Chat and files names them; four ASCII digits, spaces aside.
    @Test func theFourDigitStepTakesFourDigitsAndSendsNoOpYet() throws {
        #expect(SharedLinkConnect.ops == nil)
        #expect(SharedLinkConnect.digits("4 8 2 1") == "4821")
        #expect(SharedLinkConnect.digits("48٢1") == nil && SharedLinkConnect.digits("482") == nil)
        var hub = try StandInHub()
        var engine = try joined(&hub)
        let id = try linkNeed(engine.ask(op: "connect", fields: [("app", .text("whatsapp"))], now: at(5)))
        #expect(engine.ask(op: "send", fields: [], now: at(5)) == nil, "an op of the engine's own is not asked this way")
        let request = try linkNeed(puts(&engine, from: 5).compactMap { try? hub.request($0) }.first { $0.text("id") == id })
        engine.received(try hub.down([("id", .text(id)), ("ok", .flag(false)), ("code", .text("unknown"))]), now: at(9))
        #expect(request.text("op") == "connect" && engine.answers[id]?.text("code") == "unknown")
    }

    /// **The link rule of a shared chat** (spec 6.2): only `http` or `https`, with a host and no user part, opens.
    @Test func onlyAPlainWebLinkOpensInASharedChat() throws {
        for text in ["https://example.com/a?b=c", "http://example.com"] {
            #expect(SharedChatLinks.opens(try linkNeed(URL(string: text))), "\(text)")
        }
        for text in ["https://user@example.com/", "https://user:pw@example.com/", "javascript:alert(1)", "file:///etc/hosts",
                     "founderizer://claim?token=abc", "mailto:ana@example.com", "ftp://example.com/file"] {
            #expect(!SharedChatLinks.opens(try linkNeed(URL(string: text))), "\(text)")
        }
    }
}

/// The store: its files, its keys, and its one client of the mailbox.
struct SharedLinksStoreTests {
    let t0 = Date(timeIntervalSince1970: 1_794_400_000)

    func store(_ folder: URL, _ keyring: SharedLinkKeyring) -> SharedLinks {
        SharedLinks(folder: folder, keyring: keyring, mailbox: SharedLinkMailbox(transport: { _, _ in throw URLError(.cancelled) }))
    }

    /// **An adopted link is kept, and comes back after a start of the app**: its key in its keyring (the keychain in the
    /// app), its record in a folder named by the app's own id, so no file of it has a name from the other side; Remove
    /// takes both away. With nothing adopted the store holds no link and calls nobody (dormant).
    @Test func anAdoptedLinkIsKeptAndComesBackAfterAStart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let keyring = SharedLinkMemoryKeyring()
        let first = store(folder, keyring)
        #expect(first.links.isEmpty && first.startWait(now: t0) == nil && first.duePuts(now: t0).isEmpty)
        let hub = try StandInHub()
        let id = try linkNeed(first.adopt(hub.join, now: t0))
        #expect(first.links.first?.phase == .waiting)
        first.flush()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [id.uuidString.lowercased()])
        let again = store(folder, keyring)
        #expect(again.links.map(\.id) == [id] && again.links.first?.phase == .waiting)
        #expect(!again.duePuts(now: t0).isEmpty, "it asks list again at its start")
        again.remove(id)
        again.flush()
        #expect(again.links.isEmpty && !FileManager.default.fileExists(atPath: again.linkFolder(id).path))
        if case .value = keyring.read(id) { Issue.record("the key stays after Remove") }
    }

    /// A store with one link whose ask waits, and whose first `list` is answered `waiting` (no `list` waits then).
    func waitingStore(_ folder: URL, _ keyring: SharedLinkKeyring = SharedLinkMemoryKeyring()) throws
        -> (SharedLinks, UUID, StandInHub) {
        let links = store(folder, keyring)
        let hub = try StandInHub()
        let id = try linkNeed(links.adopt(hub.join, now: t0))
        let list = try hub.request(try linkNeed(links.duePuts(now: t0).first?.1))
        let call = try linkNeed(links.startWait(now: t0))
        links.took(.init(start: "s1", messages: [.init(box: hub.keys.boxDown, n: 1, data: try hub.down([
            ("id", .text(try linkNeed(list.text("id")))), ("state", .text("waiting"))]))], newest: [:], closed: []),
                   call: call.0, now: t0.addingTimeInterval(1))
        return (links, id, hub)
    }

    /// The requests that a store puts from `start`, a second apart, opened by the hub.
    func requests(_ links: SharedLinks, _ hub: StandInHub, from start: TimeInterval, seconds: Int = 3) -> [SharedLinkMessage] {
        (0..<seconds).flatMap { i in links.duePuts(now: t0.addingTimeInterval(start + Double(i))) }
            .compactMap { try? hub.request($0.1) }
    }

    /// **A wait that connects again asks `list`** (spec 6.2 and 3.7; the reader's must 2): after a wait that failed,
    /// after a new `start` of the mailbox, and after more than 60 seconds with no good wait; a wait that just goes on
    /// asks nothing. After a fast wait with no message the next one waits 5 seconds.
    @Test func aWaitThatConnectsAgainAsksList() throws {
        for case_ in ["failed", "start", "gap", "goes on"] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let (links, _, hub) = try waitingStore(folder)
            var clock: TimeInterval = 2
            if case_ == "failed" {
                let call = try linkNeed(links.startWait(now: t0.addingTimeInterval(clock)))
                links.waitFailed(SharedLinkMailbox.Failure.noAnswer, call: call.0, now: t0.addingTimeInterval(clock))
                clock += 5
            }
            if case_ == "gap" { clock += 61 }
            let call = try linkNeed(links.startWait(now: t0.addingTimeInterval(clock)))
            links.took(.init(start: case_ == "start" ? "s2" : "s1", messages: [], newest: [:], closed: []), call: call.0,
                       now: t0.addingTimeInterval(clock + 2))
            let lists = requests(links, hub, from: clock + 2).filter { $0.text("op") == "list" }.count
            #expect(lists == (case_ == "goes on" ? 0 : 1), "\(case_)")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (links, _, _) = try waitingStore(folder)
        let call = try linkNeed(links.startWait(now: t0.addingTimeInterval(2)))
        links.took(.init(start: "s1", messages: [], newest: [:], closed: []), call: call.0, now: t0.addingTimeInterval(2.5))
        #expect(links.startWait(now: t0.addingTimeInterval(7)) == nil, "a fast empty wait holds the next one")
        #expect(links.startWait(now: t0.addingTimeInterval(7.5)) != nil)
    }

    /// **Holds** (the validator's S1): waits in a row that fail wait 5, 10, 20, 40 and then 60 seconds; a 429 of a put
    /// stops each put and each wait until its time.
    @Test func failedWaitsWaitLongerAndA429StopsEachCall() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (links, _, _) = try waitingStore(folder)
        var clock: TimeInterval = 2
        for pause in [5.0, 10, 20, 40, 60, 60] {
            let call = try linkNeed(links.startWait(now: t0.addingTimeInterval(clock)))
            links.waitFailed(SharedLinkMailbox.Failure.noAnswer, call: call.0, now: t0.addingTimeInterval(clock))
            #expect(links.startWait(now: t0.addingTimeInterval(clock + pause - 0.5)) == nil, "\(pause)")
            clock += pause
        }
        let (other, id, _) = try waitingStore(folder.appendingPathComponent("b"))
        other.putFailed(SharedLinkMailbox.Failure.held(30), link: id, now: t0.addingTimeInterval(2))
        other.tick(now: t0.addingTimeInterval(10))          // the waiting ask's list is due again
        #expect(other.duePuts(now: t0.addingTimeInterval(10)).isEmpty && other.startWait(now: t0.addingTimeInterval(10)) == nil)
        #expect(!other.duePuts(now: t0.addingTimeInterval(32)).isEmpty && other.startWait(now: t0.addingTimeInterval(32)) != nil)
    }

    /// **The keys** (the reader's must 4): a build with its Developer ID never keeps a key in memory, and an ask whose
    /// key the keychain refuses is not made; a link's key leaves the keychain at its end; a key that is not there gives
    /// "No longer shared"; a keychain that cannot answer now keeps the link, does not run it, and is asked again.
    @Test func theKeysOfALink() throws {
        #expect(throws: (any Error).self) { try SharedLinkKeychain(signed: true).keep(SharedLinkSecrets(inv: Data(), k: Data(), deviceKey: Data()), UUID()) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let refusing = store(folder.appendingPathComponent("refused"), Keyring(refuse: true))
        #expect(refusing.adopt(try StandInHub().join, now: t0) == nil && refusing.links.isEmpty)

        let keyring = SharedLinkMemoryKeyring()
        let (links, id, hub) = try waitingStore(folder.appendingPathComponent("ends"), keyring)
        let call = try linkNeed(links.startWait(now: t0.addingTimeInterval(3)))
        links.took(.init(start: "s1", messages: [.init(box: hub.keys.boxDown, n: 2, data: try hub.end("ended"))], newest: [:],
                         closed: []), call: call.0, now: t0.addingTimeInterval(4))
        #expect(links.links.first?.phase == .failed)
        if case .value = keyring.read(id) { Issue.record("the key stays after the link's end") }

        let (kept, keptID, _) = try waitingStore(folder.appendingPathComponent("kept"), keyring)
        kept.flush()
        keyring.remove(keptID)
        #expect(store(folder.appendingPathComponent("kept"), keyring).links.first?.phase == .ended)

        let locked = Keyring(refuse: false)
        let (first, lockedID, _) = try waitingStore(folder.appendingPathComponent("locked"), locked)
        first.flush()
        locked.locked = true
        let later = store(folder.appendingPathComponent("locked"), locked)
        #expect(later.links.map(\.id) == [lockedID] && later.silent(lockedID) && later.startWait(now: t0) == nil)
        locked.locked = false
        later.tick(now: Date().addingTimeInterval(61))
        #expect(later.startWait(now: Date().addingTimeInterval(61)) != nil, "its key is read again, and it runs")
    }

    /// **The bin on "This Mac"** leaves no row; when the hub answers, the link, its files and its key go. A second
    /// adopt of the same keys gives the same link.
    @Test func aLeftLinkGoesWholeAndTheSameKeysAreOneLink() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let keyring = SharedLinkMemoryKeyring()
        let (links, id, hub) = try waitingStore(folder, keyring)
        #expect(links.adopt(hub.join, now: t0) == id, "the same keys are the same link")
        links.leave(id, now: t0.addingTimeInterval(3))
        #expect(links.links.isEmpty, "no row from the press")
        let leave = try linkNeed(requests(links, hub, from: 3).first { $0.text("op") == "leave" })
        let call = try linkNeed(links.startWait(now: t0.addingTimeInterval(6)))
        links.took(.init(start: "s1", messages: [.init(box: hub.keys.boxDown, n: 3, data: try hub.down([
            ("id", .text(try linkNeed(leave.text("id")))), ("ok", .flag(true)), ("state", .text("ended"))]))], newest: [:],
                         closed: []), call: call.0, now: t0.addingTimeInterval(7))
        links.flush()
        #expect(links.startWait(now: t0.addingTimeInterval(20)) == nil, "nothing is read for it any more")
        #expect(!FileManager.default.fileExists(atPath: links.linkFolder(id).path))
        if case .value = keyring.read(id) { Issue.record("the key stays after the hub answered the leave") }
    }

    /// **A run.sh copy, with no Developer ID**, reads a key that its memory does not hold as "cannot read now", never as
    /// "not there": such a copy shares the released app's folder, and would show each link as "No longer shared".
    @Test func aCopyWithNoDeveloperIDCannotReadAKeyItDoesNotHold() {
        guard case .notNow = SharedLinkKeychain(signed: false).read(UUID()) else {
            Issue.record("a key that a copy does not hold reads as not there")
            return
        }
    }

    /// **A link of a later version's phase is kept as it is, not run and not shown** (a-join-wire.md v19, 10b points 7
    /// and 9): no row (the bug: a later build's link drawn as a row of this build, and the member's sidebar drawn for it
    /// with no fleet, whose Remove would delete a link that the later build holds active), no call goes for it, it wakes
    /// nobody, and its file and its key keep their bytes after a start of the app, after the key's read again and after
    /// a write of another link, so that the build that knows the phase reads it as it was.
    @Test func aLinkOfALaterPhaseIsKeptAndNotRun() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let keyring = Keyring(refuse: false)
        let (links, id, _) = try waitingStore(folder, keyring)
        links.flush()
        guard case .value(let secrets) = keyring.read(id) else { throw CancellationError() }
        keyring.touched = []
        let file = links.linkFolder(id).appendingPathComponent("link.json")
        var json = try linkNeed(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["phase"] = "checking"
        json["checks"] = 2          // a key of the later version
        let later = try JSONSerialization.data(withJSONObject: json)
        try later.write(to: file)
        let again = store(folder, keyring)
        #expect(again.links.isEmpty && !again.hasLinks && !again.silent(id), "no row, and no sidebar for it")
        #expect(FileManager.default.fileExists(atPath: again.linkFolder(id).path))
        #expect(again.startWait(now: t0) == nil && again.duePuts(now: t0).isEmpty)
        again.tick(now: Date().addingTimeInterval(120))         // past the minute of a key's read again
        again.flush()
        #expect(again.startWait(now: Date().addingTimeInterval(120)) == nil)
        #expect(try Data(contentsOf: file) == later, "its file is never written over")
        #expect(again.links.isEmpty)
        #expect(again.nextPass(after: t0) == 3600, "a link with no work wakes nobody")
        // a write of another link, and another start of the app
        let other = try linkNeed(again.adopt(SharedLinkJoin(inv: Data(repeating: 3, count: 32), k: Data(repeating: 4, count: 32),
                                                            deviceKey: Data(repeating: 5, count: 32), from: "Lee Park", first: nil,
                                                            firstFind: Date()), now: t0))
        again.tick(now: t0.addingTimeInterval(6))
        _ = again.duePuts(now: t0.addingTimeInterval(6))
        again.flush()
        let third = store(folder, keyring)
        #expect(third.links.map(\.id) == [other], "only the other link has a row")
        third.tick(now: Date().addingTimeInterval(120))
        third.flush()
        #expect(try Data(contentsOf: file) == later && FileManager.default.fileExists(atPath: links.linkFolder(id).path))
        #expect(!keyring.touched.contains(id), "its key is never written or removed")
        guard case .value(let kept) = keyring.read(id), kept == secrets else {
            Issue.record("its key is not as it was")
            return
        }
    }

    /// **The client sleeps an hour with no work** (round 3, note f: an ended link has none), and a nap ends at the
    /// cancel of its task (note g), within a bound.
    @Test func theClientSleepsWithNoWorkAndANapEndsAtItsCancel() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (links, _, hub) = try waitingStore(folder)
        #expect(links.nextPass(after: t0.addingTimeInterval(2)) <= 5)
        let call = try linkNeed(links.startWait(now: t0.addingTimeInterval(3)))
        links.took(.init(start: "s1", messages: [.init(box: hub.keys.boxDown, n: 2, data: try hub.end("ended"))], newest: [:],
                         closed: []), call: call.0, now: t0.addingTimeInterval(4))
        #expect(links.links.first?.phase == .failed && links.nextPass(after: t0.addingTimeInterval(5)) == 3600)
        // a nap of 20 seconds that waits, then its cancel: it ends within 5 seconds (a fault waits its 20 seconds)
        await links.nap(0.05)           // takes a wake that an earlier step left
        let started = Date()
        let napping = Task { await links.nap(20) }
        try await Task.sleep(for: .milliseconds(500))
        napping.cancel()
        await napping.value
        #expect(Date().timeIntervalSince(started) < 5, "the nap ended at its cancel")
    }

    /// **A restart goes through the files and a new store** (round 3, note i): a message in flight goes again with its
    /// id, count and text (the hub keeps the first answer of an id, so the repeat stores nothing twice), and a Leave
    /// that was pressed goes again, with no row.
    @Test func aRestartThroughTheFilesSendsWhatWasInFlight() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let keyring = SharedLinkMemoryKeyring()
        let (links, id, hub) = try waitingStore(folder, keyring)
        links.tick(now: t0.addingTimeInterval(6))           // the waiting ask's list is due again
        let call = try linkNeed(links.startWait(now: t0.addingTimeInterval(6)))
        let list = try linkNeed(requests(links, hub, from: 6).first { $0.text("op") == "list" })
        links.took(.init(start: "s1", messages: [.init(box: hub.keys.boxDown, n: 2, data: try hub.active(try linkNeed(list.text("id"))))],
                         newest: [:], closed: []), call: call.0, now: t0.addingTimeInterval(9))
        guard case .sending(let sent) = links.send(id, agent: "atlas", text: "Still there?", now: t0.addingTimeInterval(10)) else {
            throw CancellationError()
        }
        links.flush()
        let again = store(folder, keyring)
        #expect(again.links.first?.phase == .active)
        again.tick(now: t0.addingTimeInterval(20))
        let resent = try linkNeed(requests(again, hub, from: 20, seconds: 6).first { $0.text("id") == sent },
                                  "the message goes again with its id")
        #expect(resent.text("op") == "send" && resent.whole("count") == 1 && resent.text("text") == "Still there?")
        again.leave(id, now: t0.addingTimeInterval(30))
        again.flush()
        let third = store(folder, keyring)
        #expect(third.links.isEmpty, "no row while it leaves")
        #expect(requests(third, hub, from: 40, seconds: 4).contains { $0.text("op") == "leave" })
    }

    /// A keyring of a test: it can refuse each write, or answer that it cannot read now.
    final class Keyring: SharedLinkKeyring, @unchecked Sendable {
        let memory = SharedLinkMemoryKeyring()
        let refuse: Bool
        var locked = false
        /// The ids of each write and each removal, in order.
        var touched: [UUID] { get { marks.withLock { $0 } } set { marks.withLock { $0 = newValue } } }
        let marks = Mutex<[UUID]>([])
        init(refuse: Bool) { self.refuse = refuse }
        func read(_ id: UUID) -> FleetKeychainItem.Held<SharedLinkSecrets> {
            locked ? .notNow(FleetKeychainItem.Failure(label: "test", status: -25308)) : memory.read(id)
        }
        func keep(_ secrets: SharedLinkSecrets, _ id: UUID) throws {
            if refuse { throw FleetKeychainItem.Failure(label: "test", status: -25308) }
            marks.withLock { $0.append(id) }
            try memory.keep(secrets, id)
        }
        func remove(_ id: UUID) {
            marks.withLock { $0.append(id) }
            memory.remove(id)
        }
    }

    /// **One wait for all boxes, and never two calls on one box** (D73 c): a second call names only a box that the held
    /// call does not; a `closed` answer leaves the box out until its next try.
    @Test func oneHeldCallForEachBox() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let links = store(folder, SharedLinkMemoryKeyring())
        _ = links.adopt(try StandInHub().join, now: t0)
        let call = try linkNeed(links.startWait(now: t0))
        #expect(links.startWait(now: t0) == nil, "the held call names the one box")
        links.waitFailed(SharedLinkMailbox.Failure.closed, call: call.0, now: t0)
        #expect(links.startWait(now: t0.addingTimeInterval(4)) == nil, "closed: not before 5 seconds")
        #expect(links.startWait(now: t0.addingTimeInterval(5)) != nil)
    }
}

/// The mailbox's two calls, through a stand-in of the network.
struct SharedLinksMailboxTests {
    let box = String(repeating: "ab", count: 16)

    /// **A member's call carries no bearer and never `open`** (design 4, 3.3), and the answers: `closed` of a wait, the
    /// boxes that a 200 names closed, a put with no reader, the Retry-After of a 429 and of a 503, and a redirect, which
    /// is never followed.
    @Test func noBearerNoOpenAndEachAnswer() async throws {
        let seen = Recorder()
        func mailbox(_ status: Int, _ body: String, retry: String? = nil) -> SharedLinkMailbox {
            SharedLinkMailbox(channel: "https://platform.example.com") { request, _ in
                seen.add(request)
                return (status, retry, Data(body.utf8))
            }
        }
        let answer = try await mailbox(200, #"{"start":"p1","messages":[],"closed":["\#(box)"]}"#).wait(boxes: [box: 0])
        #expect(answer.closed == [box] && answer.start == "p1")
        let request = try linkNeed(seen.all.last)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.url?.absoluteString == "https://platform.example.com/api/link/wait")
        let body = try linkNeed(JSONSerialization.jsonObject(with: try linkNeed(request.httpBody)) as? [String: Any])
        #expect(body["open"] == nil && body["wait"] as? Int == 25)
        await #expect(throws: SharedLinkMailbox.Failure.closed) {
            try await mailbox(404, #"{"error":"closed","says":"x"}"#).wait(boxes: [box: 0])
        }
        await #expect(throws: SharedLinkMailbox.Failure.noReader) {
            try await mailbox(404, #"{"error":"no_reader","says":"x"}"#).put(box: box, data: Data([1]))
        }
        await #expect(throws: SharedLinkMailbox.Failure.held(30)) {
            try await mailbox(429, #"{"error":"too_many"}"#, retry: "30").wait(boxes: [box: 0])
        }
        await #expect(throws: SharedLinkMailbox.Failure.held(600)) {
            try await mailbox(503, #"{"error":"unavailable"}"#, retry: "600").put(box: box, data: Data([1]))
        }
        await #expect(throws: SharedLinkMailbox.Failure.refused(302, nil)) {
            try await mailbox(302, "").wait(boxes: [box: 0])
        }
        await #expect(throws: SharedLinkMailbox.Failure.refused(204, nil), "the end of a wait is a 200 with its start") {
            try await mailbox(204, "").wait(boxes: [box: 0])
        }
        #expect(SharedLinkMailbox.address("http://example.com", "/api/link/wait") == nil)
        #expect(SharedLinkMailbox.address("https://user@example.com", "/api/link/wait") == nil)
    }

    /// The member's calls go to the app's own channel (design 4, 3.2, as Chat and files answered: the platform's name).
    @Test func theCallsGoToTheAppsOwnChannel() {
        #expect(SharedLinkMailbox().channel == "https://platform.founderizer.com")
    }

    /// **No redirect is followed**, through the system's own calls: a 302 to another host is the answer, and the call
    /// refuses it; the other host never gets the box or its bytes.
    @Test func aRedirectIsNotFollowed() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Redirecting.self]
        let mailbox = SharedLinkMailbox(channel: "https://redirect.example.com", transport: SharedLinkMailbox.network(configuration))
        await #expect(throws: SharedLinkMailbox.Failure.refused(302, nil)) {
            try await mailbox.put(box: box, data: Data([1]))
        }
    }

    /// A 302 from `redirect.example.com` to `elsewhere.example.com`, which would answer a good put.
    final class Redirecting: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool {
            ["redirect.example.com", "elsewhere.example.com"].contains(request.url?.host ?? "")
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            if url.host == "elsewhere.example.com" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(#"{"start":"p1","n":1}"#.utf8))
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            let target = URL(string: "https://elsewhere.example.com" + url.path)!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// **`own` is a strict flag** (a-join-wire.md 4 and 10): only `"own": true` marks a message whose put carried its
    /// code's put secret; a message with no `own`, with `1` or with the text `"true"` is no own message.
    @Test func ownIsAStrictFlag() async throws {
        let data = Data([1, 2, 3]).base64EncodedString()
        let body = #"{"start":"p1","messages":[{"box":"\#(box)","n":1,"data":"\#(data)","own":true},"#
            + #"{"box":"\#(box)","n":2,"data":"\#(data)"},{"box":"\#(box)","n":3,"data":"\#(data)","own":1},"#
            + #"{"box":"\#(box)","n":4,"data":"\#(data)","own":"true"}]}"#
        let mailbox = SharedLinkMailbox(channel: "https://platform.example.com") { _, _ in (200, nil, Data(body.utf8)) }
        let answer = try await mailbox.wait(boxes: [box: 0])
        #expect(answer.messages.map(\.n) == [1, 2, 3, 4] && answer.messages.map(\.own) == [true, false, false, false])
    }

    /// **A bounded read**: the system's calls read at most one byte past the call's limit, and the call then refuses
    /// the answer, so no endless or huge answer is taken whole into memory.
    @Test func anAnswerPastItsBytesIsRefused() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HugeAnswer.self]
        let mailbox = SharedLinkMailbox(channel: "https://huge.example.com", transport: SharedLinkMailbox.network(configuration))
        await #expect(throws: SharedLinkMailbox.Failure.noAnswer) {
            try await mailbox.put(box: box, data: Data([1]))
        }
    }

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []
        func add(_ request: URLRequest) { lock.lock(); requests.append(request); lock.unlock() }
        var all: [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    }

    /// An answer of 200 KiB to a put, which reads 64 KiB at most.
    final class HugeAnswer: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "huge.example.com" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: 200 * 1024))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }
}
