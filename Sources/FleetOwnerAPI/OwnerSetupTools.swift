import Foundation

/// **The setup tools of the set `owner`, on the link to the running app** (the plan's section 3.2): `setup_state`,
/// where the setup stands, `setup_show`, the app on one of its own pages, and `setup_diagnosis`, why the hub does not
/// answer and where the window stands (`SetupDiagnosis`). They are no tools of `owner_mcp.py` and not in its table:
/// their words and fields are here. All are reads (`readOnlyHint`): they change no fleet, no server and no file, so
/// `founderizer-cli call` takes them. None takes the command lock of `~/.founderizer/lock`, and none needs a hub.
public enum OwnerSetupTools {
    public static let state = "setup_state"
    public static let show = "setup_show"
    public static let diagnosis = "setup_diagnosis"
    public static let names = [state, show, diagnosis]

    /// The set of the program that sends them.
    public static let set = "owner"

    public static let tools = names.map(OwnerTable.programTool)

}

// ------------------------------------------------------------ the facts

/// **A page of the first run, by its fixed name**: what `setup_state` gives and `setup_show` takes, so that an agent
/// never reads a page's words to know where the owner stands.
public enum FirstRunPage: String, CaseIterable, Sendable {
    case welcome, paste
    /// "Help improve Founderizer", the first page of the first way, before the name (the owner's "Yes, build it" of 18
    /// November 2026): the owner sends error reports, or not.
    case errorReports = "error_reports"
    case name
    /// The manager's AI provider, after its name (the lane "One wizard and the build page", 16 November 2026).
    case aiProvider = "ai_provider"
    case servers, vps, tailscale
    case tailscaleKey = "tailscale_key"
    case token, building
    case otherVPS = "other_vps"
    case machine, installing, address, done

    /// **The name of each step of the first run** (`FirstRunModel.Step` in the app, by its case's name). A step of a
    /// provider's token is `building` while its server is made (the app decides). A test holds each case of
    /// `FirstRunModel.Step` to this table.
    public static let ofStep: [String: FirstRunPage] = [
        "welcome": .welcome, "paste": .paste, "errorReports": .errorReports, "name": .name, "aiProvider": .aiProvider, "servers": .servers, "network": .tailscale, "machine": .machine, "installing": .installing,
        "done": .done, "address": .address, "key": .tailscaleKey, "cloud": .vps, "token": .token,
        "vps": .otherVPS,
    ]

    /// **The titles that `setup_state` may give**, each a key of the app's string table in English. A title that the app
    /// shows and that is not here (a server's address as a title) is given as none.
    public static let titles: Set<String> = [
        "Your own team of AI agents", "Your setup prompt", "Help improve Founderizer", "Name your manager", "%@’s AI provider", "Your team’s servers", "A VPS for your fleet", "Connect your Mac",
        "Waiting for Tailscale", "Connecting your network", "Your Tailscale key", "Building your fleet", "Your fleet",
        "Your hub's server at %@", "Your %@ token", "Your VPS", "Checking %@", "Waiting for %@", "Password for %@@%@",
        "Your hub did not install", "Connecting to your hub", "Your hub is installed", "Your server",
        "Checking your fleet", "Your hub's address",
    ]
}

/// **The layout of the fleet's servers that the owner chose in the first run**, by its fixed name: the step of the
/// slider of "Your team’s servers" (`ServersStep` in the app, by its raw value; a test of the app's lane holds the
/// two).
public enum FirstRunLayout: String, CaseIterable, Sendable {
    case one, two, each
}

/// **The manager's AI provider that the owner chose in the first run**, by its fixed name: the card of the page
/// `ai_provider`, by the name of its program on a server (`hub.sh --runtime`, and `runtime` of `install_hub`).
public enum FirstRunAI: String, CaseIterable, Sendable {
    case claude, codex
}

/// **What the first run shows**, as the app's window copy of it keeps it (`FleetStore.setupSnapshot`): typed values,
/// with no value of a field.
public struct SetupFirstRun: Equatable, Sendable {
    public var shows: Bool
    public var page: FirstRunPage?
    /// A key of `FirstRunPage.titles`, or nil.
    public var title: String?
    /// Work of the first run runs now: a check, a build, an install, a connection, Tailscale's sign-in, the key.
    public var works: Bool
    /// An install of this first run began.
    public var began: Bool
    /// The first run holds the window (`FleetStore.firstRunHolds`).
    public var holdsWindow: Bool
    /// The VPS provider of a provider's page (`hetzner`, `digitalocean`, `vultr`, `akamai`), or nil.
    public var provider: String?
    /// The page is one of the first run's start pages (`WelcomeRules.atStart`): not given, it decides `setup_show`.
    public var atStart: Bool
    /// The owner's choice on the page `servers`, or nil until the owner went on from that page in this first run.
    public var layout: FirstRunLayout?
    /// The owner's choice on the page `ai_provider`, or nil until the owner went on from that page in this first run.
    public var aiProvider: FirstRunAI?

    public init(shows: Bool, page: FirstRunPage?, title: String?, works: Bool, began: Bool, holdsWindow: Bool,
                provider: String?, atStart: Bool, layout: FirstRunLayout? = nil, aiProvider: FirstRunAI? = nil) {
        self.layout = layout
        self.aiProvider = aiProvider
        self.shows = shows
        self.page = page
        self.title = title
        self.works = works
        self.began = began
        self.holdsWindow = holdsWindow
        self.provider = provider
        self.atStart = atStart
    }

    /// No first run shows.
    public static let none = SetupFirstRun(shows: false, page: nil, title: nil, works: false, began: false,
                                           holdsWindow: false, provider: nil, atStart: false)

    /// **The short form of `setup_show`'s `seen`, of before the map**: the first run's page alone, or `none` while
    /// no first run shows. `seen` is the place of `setup_state` now (`first_run.<page>`, `tasks`); for `front`,
    /// `welcome` and `name` this form still passes (`SetupShow.refusal`).
    public var seenName: String { shows ? page?.rawValue ?? "none" : "none" }
}

/// **Every fact of `setup_state`.**
public struct SetupFacts: Equatable, Sendable {
    public enum Hub: String, Sendable {
        /// The app has no hub's address.
        case none
        /// It has one, and that hub did not answer its last read.
        case set
        /// It has one, and that hub answered its last read.
        case answers
    }

    public var version: String
    public var build: Int?
    public var hub: Hub
    public var firstRun: SetupFirstRun
    /// The programs of the owner's own agent on this Mac (`AgentPrograms`), by `programs`' names.
    public var programs: [String]
    /// **The place that the window shows** (`AppPlace`), and the places that the fleet has now (`AppPlace.places`).
    /// Only the set `owner` gives them (`json`'s `map`).
    public var place: AppPlace
    public var places: [AppPlace]
    /// **What the app has open over the page or beside it** (`AppOver`): a card, a panel, a menu, a second window.
    /// `place` does not name these, so the two go together (`json`'s `map`).
    public var over: AppOver
    /// **Whether `setup_show` can change the page now** (`SetupShow.now`, from the store's own state), and whether
    /// the Founderizer window is in front (`AppInFront.of`, from AppKit at each read). Both go with the map.
    public var show: ShowNow
    public var inFront: Bool

    public init(version: String, build: Int?, hub: Hub, firstRun: SetupFirstRun, programs: [String],
                place: AppPlace = .none, places: [AppPlace] = [], over: AppOver = .nothing,
                show: ShowNow = .noReading, inFront: Bool = false) {
        self.version = version
        self.build = build
        self.hub = hub
        self.firstRun = firstRun
        self.programs = programs
        self.place = place
        self.places = places
        self.over = over
        self.show = show
        self.inFront = inFront
    }

    /// The VPS providers by the names that `setup_state` gives (`CloudProvider`'s raw values; a test holds them).
    public static let providers: Set<String> = ["hetzner", "digitalocean", "vultr", "akamai", "contabo", "hostinger"]
    /// The programs by the names that `setup_state` gives, for `AgentPrograms.Program`'s cases (a test holds them).
    public static let programNames = ["claudeCode": "claude_code", "codex": "codex"]

    /// **The answer of `setup_state`.** Each value is a fixed name, a boolean, a number, or a text from a fixed list;
    /// a title, a provider or a program that is not on its list is left out, so a value of a field cannot pass here.
    /// `map`: the answer has `place`, `places`, `over`, `show` and `in_front`. **False unless the caller says true**:
    /// only the set `owner` says it today (`SetupBoard`), and a set that comes later (the guide inside the app's
    /// window must read no agent's name) gets the answer of before the map unless its own route asks for the map.
    public func json(change: Int64, noChange: Bool = false, map: Bool = false) -> JSONValue {
        let version = version.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || $0 == "." } ? version : ""
        var first: [String: JSONValue] = [
            "shows": .bool(firstRun.shows),
            "page": firstRun.shows ? firstRun.page.map { .string($0.rawValue) } ?? .null : .null,
            "title": firstRun.shows ? firstRun.title.flatMap { FirstRunPage.titles.contains($0) ? .string($0) : nil }
                ?? .null : .null,
            "works": .bool(firstRun.shows && firstRun.works),
            "began": .bool(firstRun.shows && firstRun.began),
            "holds_window": .bool(firstRun.shows && firstRun.holdsWindow),
        ]
        first["provider"] = firstRun.shows ? firstRun.provider.flatMap { Self.providers.contains($0) ? .string($0) : nil }
            ?? .null : .null
        first["layout"] = firstRun.shows ? firstRun.layout.map { .string($0.rawValue) } ?? .null : .null
        first["ai_provider"] = firstRun.shows ? firstRun.aiProvider.map { .string($0.rawValue) } ?? .null : .null
        let known = Set(Self.programNames.values)
        var answer: [String: JSONValue] = [
            "change": .int(change),
            "app": .object(["version": .string(version), "build": build.map { .int(Int64($0)) } ?? .null]),
            "hub": .string(hub.rawValue),
            "first_run": .object(first),
            "programs": .array(programs.filter(known.contains).sorted().map(JSONValue.string)),
        ]
        if map {
            // Each name is made by `AppPlace.name`: fixed words, a name part in its narrow alphabet, a number.
            answer["place"] = .string(place.name)
            answer["places"] = .array(places.map { .string($0.name) })
            answer["over"] = .string(over.rawValue)
            answer["show"] = .string(show.rawValue)
            answer["in_front"] = .bool(inFront)
        }
        if noChange { answer["no_change"] = .bool(true) }
        return .object(answer)
    }
}

// ------------------------------------------------------------ setup_show's rules

public enum SetupShow {
    /// `front`, and the pages of the first run that `setup_show` shows. Every other `page` is a place of the fleet's
    /// own pages (`targetForms` in `OwnerShowRules.swift`, with its rules).
    /// `name` is "Name your manager": the VPS page comes after its Continue, so a first run that the owner's own agent
    /// leads asks for the manager's name as the owner's own press does. (Until 15 November 2026 the second page was
    /// `vps`, which went past the name.) The app opens "Help improve Founderizer" for it first, the page before the
    /// name since 18 November 2026, as the owner's own press on the welcome page does.
    public static let pages = ["front", "welcome", "name"]
    /// The first run's start pages: the only pages that `setup_show` changes (round 2, S1).
    public static let startPages: Set<FirstRunPage> = [.welcome, .paste, .vps]

    /// **Whether an ask that `refusal` let pass changes the wizard's page**: not for the page that shows already (round
    /// 3, P3), which only answers and asks for the front, so that nothing on it (a failure line) is cleared.
    public static func changesPage(to page: String, from firstRun: SetupFirstRun) -> Bool {
        page != "front" && firstRun.page?.rawValue != page
    }

    /// **Why `setup_show` does not show `front` or a page of the first run now**, or nil when it may. The app asks it
    /// twice: when the request comes, and again in the first run's window when it takes the ask, so that a change
    /// between the two counts.
    ///
    /// **`seen` is the place that `setup_state` gave last** (`place`). `place`: the place that the window shows; the
    /// first run's window gives none, and then it is the first run's own page. For these three pages the short form
    /// of before the map passes too (`SetupFirstRun.seenName`: the first run's page alone, or `none` while no first
    /// run shows), so that a caller of an earlier version still works. The refusals name the place.
    public static func refusal(page: String, seen: String, firstRun: SetupFirstRun, place: AppPlace? = nil) -> String? {
        guard pages.contains(page) else { return pageWords }
        let now = (place ?? (firstRun.shows ? .firstRun(firstRun.page) : AppPlace.none)).name
        guard seen == now || seen == firstRun.seenName else { return notSeen(now) }
        if page == "front" { return nil }
        guard firstRun.shows else {
            return "No page of the first run shows: the app shows the fleet's own pages, or its window is closed. "
                + "setup_show front asks macOS to bring the app to the front."
        }
        // Only from a start page: on every other page the owner can be in the middle of an entry (a token, a key, a
        // password) that a change of page would erase (round 2, S1).
        guard let shown = firstRun.page, startPages.contains(shown) else {
            return "The first run shows its page \(now), where the owner may be typing or choosing: setup_show "
                + "changes the page only from first_run.welcome, first_run.paste or first_run.vps. The owner goes on "
                + "there, or presses Back."
        }
        if firstRun.holdsWindow {
            return "The first run holds the window on its page \(now): it ends its own work there, and its page does "
                + "not change from outside."
        }
        if firstRun.works {
            return "Work of the first run runs now on its page \(now) (a check, a build, an install, a connection, "
                + "Tailscale's sign-in or the key), so the page does not change while it runs. Call setup_state with "
                + "after to wait for the next change."
        }
        if firstRun.began && !firstRun.atStart {
            return "An install of this first run began, so its page \(now) does not change from outside: the owner "
                + "goes on there, or presses Back."
        }
        return nil
    }
}

// ------------------------------------------------------------ the app's side of the link's reads

/// **The app's side of the link's tools**, on the main actor: the facts as the app gives them (`read`), the change
/// number, the waits of `setup_state`, and `setup_show`'s check and its one effect (`show`, which the app does). A later
/// tool of the link is one more entry of `entries` (`add`). A test gives its own `read` and `show`, and a short `waitMax`.
@MainActor
public final class SetupBoard {
    /// One tool: its fields, and its value part when the request has one.
    public typealias Entry = @MainActor ([String: JSONValue], OwnerChannel.Value?) async -> OwnerChannel.Answer

    /// **Whether a tool takes a value part.** The board refuses a value part for a tool that takes none, and a
    /// request with none for a tool that needs one, before the tool runs. `optional`: the tool decides (a save takes
    /// one, a delete none).
    public enum ValuePart: Sendable {
        case none, optional, required
    }

    /// The longest wait of `setup_state` or `setup_diagnosis` with `after`. It ends no work and judges none: it only
    /// stays under a client's own time limit, as the hub's own `/ui/wait` does.
    public static let waitLimit = Duration.seconds(50)
    /// **The waits of `setup_state` and `setup_diagnosis` at one time, together.** One more answers "no change" at
    /// once, so that many waiting calls
    /// never take the link's places from another caller (round 2, S2). One tool takes at most `waitsMax - 1` of them,
    /// so the calls of one tool never take every place from the other's.
    public static let waitsMax = 4
    /// **The longest wait of `setup_diagnosis`**: 40 seconds, because the Tailscale read after it can take about 15
    /// more, and the program stops reading after 60 quiet seconds (`ChannelClient.quietReads`).
    public static let diagnosisWaitLimit = Duration.seconds(40)
    /// The longest Tailscale read, with its end (`ReachFacts.tailscaleLimit`, 5 seconds, then up to 5 for the end
    /// signal and up to 5 for the reader).
    public static let networkReadLimit = Duration.seconds(15)

    /// **A value with its change number**: the number goes up at each change of the value, and only there. The facts
    /// and the diagnosis each have one (the plan's version 2, point 1): a change of the diagnosis never ends a wait of
    /// `setup_state`, and a change of the facts never ends a wait of `setup_diagnosis`.
    struct Numbered<Value: Equatable> {
        private(set) var value: Value
        private(set) var change: Int64 = 1

        init(_ value: Value) { self.value = value }

        /// Takes a reading: true when it changed the value, and with it the number.
        mutating func take(_ now: Value) -> Bool {
            guard now != value else { return false }
            value = now
            change += 1
            return true
        }
    }

    private var factsNow: Numbered<SetupFacts>
    private var diagnosisNow: Numbered<SetupDiagnosis>
    public var facts: SetupFacts { factsNow.value }
    /// The change number: it goes up at each change of the facts.
    public var change: Int64 { factsNow.change }
    public var diagnosis: SetupDiagnosis { diagnosisNow.value }
    public var diagnosisChange: Int64 { diagnosisNow.change }
    let read: @MainActor () -> SetupFacts
    let show: @MainActor (String, String) async -> String?
    let diagnose: @MainActor () -> SetupDiagnosis
    let network: @MainActor () async -> SetupNetwork
    let ages: @MainActor () -> Int?
    let workAges: @MainActor () -> SetupWorkSeconds
    let diskBuild: @MainActor () -> Int?
    let waitMax: Duration
    /// Which number a wait waits on.
    private enum Kind { case facts, diagnosis }
    /// The waits, each answered once: true for a change of its number, false at its limit, at its call's cancel or at
    /// the board's end (`CallWaits`).
    private let waits = CallWaits<Kind, Bool> { _ in false }
    /// The tools of each set.
    private var entries: [String: [String: (part: ValuePart, run: Entry)]] = [:]

    /// `read`: the facts now. `show`: the app's one effect of `setup_show` for a page, with the page that the agent
    /// saw: nil when it showed, else the words of its refusal. `diagnose`: the diagnosis now, from stored values only.
    /// `network`: Tailscale's facts, asked only while `hub` is `set` (a hub that did not answer its last read, or a
    /// launch whose first read has not ended). `ages`: the seconds since the
    /// hub's last answer. `workAges`: the seconds in each build's stage and in the install's step. `diskBuild`: the
    /// build number of the app's bundle on the disk (`app_build.on_disk`). The last four are read only when an answer is
    /// written, so they never move a number. Each of the five has a default, so a board of the facts alone needs none.
    public init(read: @escaping @MainActor () -> SetupFacts,
                show: @escaping @MainActor (_ page: String, _ seen: String) async -> String?,
                diagnose: @escaping @MainActor () -> SetupDiagnosis = { .unknown },
                network: @escaping @MainActor () async -> SetupNetwork = { .notRead },
                ages: @escaping @MainActor () -> Int? = { nil },
                workAges: @escaping @MainActor () -> SetupWorkSeconds = { .none },
                diskBuild: @escaping @MainActor () -> Int? = { nil },
                waitMax: Duration = SetupBoard.waitLimit) {
        self.read = read
        self.show = show
        self.diagnose = diagnose
        self.network = network
        self.ages = ages
        self.workAges = workAges
        self.diskBuild = diskBuild
        self.waitMax = waitMax
        factsNow = Numbered(read())
        diagnosisNow = Numbered(diagnose())
        entries[OwnerSetupTools.set] = [
            OwnerSetupTools.state: (.none, { [unowned self] fields, _ in await self.state(fields) }),
            OwnerSetupTools.show: (.none, { [unowned self] fields, _ in await self.showPage(fields) }),
            OwnerSetupTools.diagnosis: (.none, { [unowned self] fields, _ in await self.diagnosisAnswer(fields) }),
        ]
    }

    /// **One more tool of a set, from the app** (`LinkTools` adds the link's write tools to the set `owner`). A tool
    /// that the board has already keeps its entry: false.
    @discardableResult
    public func add(set: String, tool: String, value: ValuePart, entry: @escaping Entry) -> Bool {
        guard entries[set]?[tool] == nil else { return false }
        entries[set, default: [:]][tool] = (value, entry)
        return true
    }

    /// Reads the facts and the diagnosis again; a change of one moves its own number and ends its own waits.
    public func refresh() {
        if factsNow.take(read()) { waits.end(where: { $0 == .facts }, with: { _ in true }) }
        if diagnosisNow.take(diagnose()) { waits.end(where: { $0 == .diagnosis }, with: { _ in true }) }
    }

    /// The waits of `setup_state` and `setup_diagnosis` that run now: for a test.
    public var waiting: Int { waits.count }

    /// **One request of the link**: its set, then its tool, then whether the tool takes the value part that came.
    public func answer(_ request: OwnerChannel.Request, value: OwnerChannel.Value? = nil) async -> OwnerChannel.Answer {
        guard let tools = entries[request.set] else {
            return .refused("The Founderizer app's link has no set \(request.set).")
        }
        guard let entry = tools[request.tool] else {
            return .refused("The Founderizer app's link has no tool \(request.tool) for the set \(request.set): "
                            + "this version of the app has " + tools.keys.sorted().joined(separator: " and ") + ".")
        }
        switch (entry.part, value) {
        case (.none, _?):
            return .refused("\(request.tool) takes no value part after its request line, so the app did nothing.")
        case (.required, nil):
            return .refused("\(request.tool) needs a value part after its request line, which founderizer-cli reads "
                            + "on this Mac with from. The app did nothing.")
        default:
            // the session of the request, for a write that the app relays to the hub (owner API 1.395)
            return await OwnerChannel.$callerSession.withValue(request.session) { await entry.run(request.fields, value) }
        }
    }

    /// `setup_state`.
    func state(_ fields: [String: JSONValue]) async -> OwnerChannel.Answer {
        if let other = fields.keys.sorted().first(where: { $0 != "after" }) {
            return .refused("setup_state takes only after, not \(other).")
        }
        var after: Int64?
        switch fields["after"] {
        case nil, .null?: break
        case .int(let number)? where number >= 0: after = number
        default:
            return .refused("after must be a whole number of 0 or more: the change of an earlier setup_state.")
        }
        refresh()
        // The same number waits for the next change. Any other number answers at once: the facts changed since, or
        // the app started again and counts from 1.
        if let after, after == change {
            let changed = await waitForChange(.facts)
            if !changed {
                // **The end of a wait reads the facts once more.** No watch tells every fact (`over`: a menu and a
                // hover's words change no key window), so an answer of "no change" with a fact that did change
                // would be an answer of 50 seconds ago.
                refresh()
                if after == change { return .result(facts.json(change: change, noChange: true, map: true)) }
            }
        }
        return .result(facts.json(change: change, map: true))            // the set owner: with the map
    }

    /// `setup_diagnosis`: the stored facts and their own number, then Tailscale (asked only while a hub is set and does
    /// not answer) and the seconds, which move no number.
    func diagnosisAnswer(_ fields: [String: JSONValue]) async -> OwnerChannel.Answer {
        // A fixed sentence: the name that the caller sent is not said back.
        if fields.keys.contains(where: { $0 != "after" }) {
            return .refused("setup_diagnosis takes only after.")
        }
        var after: Int64?
        switch fields["after"] {
        case nil, .null?: break
        case .int(let number)? where number >= 0: after = number
        default:
            return .refused("after must be a whole number of 0 or more: the change of an earlier setup_diagnosis.")
        }
        refresh()
        var waitedInVain = false
        if let after, after == diagnosisChange {
            waitedInVain = !(await waitForChange(.diagnosis))
        }
        let read = diagnosis.hub == .set && !Task.isCancelled ? await network() : .notRead
        // The read of the network can take seconds: the answer gives the stored facts as they are at its end, and says
        // no_change only when the number is still the one that the caller gave.
        refresh()
        let noChange = waitedInVain && after == diagnosisChange
        return .result(diagnosis.json(change: diagnosisChange, noChange: noChange, network: read,
                                      secondsSinceAnswer: ages(), workSeconds: workAges(), diskBuild: diskBuild()))
    }

    /// `setup_show`.
    func showPage(_ fields: [String: JSONValue]) async -> OwnerChannel.Answer {
        // A fixed sentence: the name of a field that the caller sent is not said back.
        if fields.keys.contains(where: { $0 != "page" && $0 != "seen" }) { return .refused(SetupShow.fieldsWords) }
        guard case .string(let page)? = fields["page"] else { return .refused(SetupShow.pageWords) }
        guard case .string(let seen)? = fields["seen"] else { return .refused(SetupShow.seenWords) }
        refresh()
        // The first ask, with what the facts can tell. The app asks again with its store's own state, on the main
        // actor, right before the page changes (`show`).
        if let words = SetupShow.refusal(page: page, seen: seen, facts: ShowFacts(facts)) { return .refused(words) }
        if let words = await show(page, seen) { return .refused(words) }
        refresh()
        // What happened, and no more: macOS was asked to bring the app to the front (it may keep another app there).
        guard case .object(var answer) = facts.json(change: change, map: true) else { return .refused("No state.") }
        answer["front"] = .string("asked")
        return .result(.object(answer))
    }

    /// **The longest wait of one call**: the board's `waitMax` for `setup_state`, and for `setup_diagnosis` never more
    /// than `diagnosisWaitLimit`, because its Tailscale read comes after the wait.
    static func limit(diagnosis: Bool, waitMax: Duration) -> Duration {
        diagnosis ? min(waitMax, diagnosisWaitLimit) : waitMax
    }

    /// Waits for the next change, or `waitMax`: true for a change. The call's cancellation (its connection ended) ends
    /// the wait at once. A call that finds no place (`waitsMax`, and one tool's share of it) gets false at once.
    private func waitForChange(_ kind: Kind) async -> Bool {
        guard !Task.isCancelled, waits.count < Self.waitsMax,
              waits.count(where: { $0 == kind }) < Self.waitsMax - 1 else { return false }
        return await waits.wait(kind, limit: Self.limit(diagnosis: kind == .diagnosis, waitMax: waitMax))
    }
}

// ------------------------------------------------------------ the program's side

/// **How the program reaches the running app** (`OwnerContext.appLink`): one exchange, the start of the app of its own
/// bundle, and the pause between two tries. `main` gives this Mac's (`mac`); a test gives its own, so no test starts the
/// real app.
public struct AppLink: Sendable {
    /// One exchange: the request, and its value part when it has one.
    public var exchange: @Sendable (OwnerChannel.Request, OwnerChannel.Value?) -> ChannelClient.Reach
    /// Starts the app of this program's own bundle: false when it cannot.
    public var start: @Sendable () -> Bool
    public var pause: @Sendable () -> Void
    /// The tries after a start, one `pause` before each.
    public var tries: Int
    /// **Asks macOS to bring the app of this program's own bundle to the front**, from this process: after a
    /// `setup_show` that the app took, and after `guide`'s sign. Measured on a test Mac on 14 November 2026 (round 2,
    /// R2): the app's own `NSApp.activate()` left Terminal in front 5 times of 5, and `/usr/bin/open` on the bundle from
    /// another process brought the app to the front 3 times of 3. The app's own activate stays as the second way.
    public var front: @Sendable () -> Void
    /// **The AI session that runs this program** (`SessionLabel.current`), which a link write carries in its envelope
    /// (`OwnerChannel.Request.session`), so that the app's relay to the hub keeps it (owner API 1.395). nil for none.
    public var session: @Sendable () -> String?

    public init(exchange: @escaping @Sendable (OwnerChannel.Request, OwnerChannel.Value?) -> ChannelClient.Reach,
                start: @escaping @Sendable () -> Bool, pause: @escaping @Sendable () -> Void, tries: Int,
                front: @escaping @Sendable () -> Void = {}, session: @escaping @Sendable () -> String? = { nil }) {
        self.exchange = exchange
        self.start = start
        self.pause = pause
        self.tries = tries
        self.front = front
        self.session = session
    }

    /// **The bound of the wait for a started app**: 40 tries, a quarter of a second apart, about 10 seconds.
    public static let startTries = 40

    /// A program with no app's bundle around it (a build of the library alone): nothing to ask, nothing to start.
    public static let none = AppLink(exchange: { _, _ in .failed(AppLink.noBundle) }, start: { false }, pause: {},
                                     tries: 0)

    static let noBundle = "This program is not inside the Founderizer app's bundle, so it has no app to ask. Use the "
        + "program inside the app: ~/.founderizer/cli."
    static let notStarted = "The Founderizer app does not run, and this program could not start it. Ask the owner to "
        + "open Founderizer from Applications, then call this tool again."
    static let noAnswer = "The Founderizer app was started and did not answer on its link. Ask the owner whether the "
        + "app's window shows: if not, to open Founderizer from Applications; then call this tool again."
    static let busy = "The Founderizer app runs and is busy on its link now (it is starting, or it takes other calls). "
        + "Call this tool again."
    static let notTheApp = "Another copy of the Founderizer app answers on this Mac, not the app of this program, so "
        + "this program asked it nothing. Ask the owner to quit the other copy and to open Founderizer from "
        + "Applications, then call this tool again."

    /// **One tool on the link**: the app's answer as JSON text, or a refusal in words. When nothing listens, the app of
    /// this program's own bundle starts, and the request goes again after each `pause`, `tries` times at most; nothing
    /// was sent before, so nothing is done twice. `value`: the value part, kept for those tries too.
    ///
    /// `notKnown`: the words for a link write whose request went out and got no answer, when the caller has words
    /// for this one call (`save_secret` with an id that the program made: the words then hold that id; and a read
    /// of a save's state, which began no save). nil for the tool's own words (`OwnerLinkTools.notKnownHere`). The
    /// words are used only in that one case: an answer of the app goes back as it is, and this function searches
    /// no answer's text and adds nothing to one.
    public func call(tool: String, fields: [String: JSONValue], value: OwnerChannel.Value? = nil,
                     notKnown: String? = nil) -> (text: String, isError: Bool) {
        let request = OwnerChannel.Request(set: OwnerSetupTools.set, tool: tool, fields: fields,
                                           session: OwnerLinkTools.writes.contains(tool) ? session() : nil)
        var reach = exchange(request, value)
        if reach == .nothingListens {
            guard start() else { return (Self.notStarted, true) }
            var left = tries
            // A started app holds its lock before it listens: busy is a start that has not ended yet.
            while (reach == .nothingListens || reach == .busy) && left > 0 {
                pause()
                reach = exchange(request, value)
                left -= 1
            }
            if reach == .busy { reach = .nothingListens }
        }
        // **A link write whose request went out and got no answer** may have done its work (a token sent, a report
        // shown, a save of a secret begun): it gets the caller's words for this call (`notKnown`), or its tool's own
        // "not known" words (`OwnerLinkTools.notKnownHere`), never "call the tool again" alone. The setup tools keep
        // their words, whatever the caller gave.
        if OwnerLinkTools.writes.contains(tool), case .failed(let words) = reach,
           [ChannelClient.noAnswer, ChannelClient.closedNoAnswer, ChannelClient.unreadable].contains(words) {
            return (notKnown ?? OwnerLinkTools.notKnownHere(tool), true)
        }
        switch reach {
        case .answer(.result(let value)):
            if tool == OwnerSetupTools.show { front() }
            return (value.dumps(indent: 1), false)
        case .answer(.refused(let words)): return (words, true)
        case .nothingListens: return (Self.noAnswer, true)
        case .busy: return (Self.busy, true)
        case .notTheApp: return (Self.notTheApp, true)
        case .failed(let words): return (words, true)
        }
    }

    /// **This Mac's link**, for the program in `bundle`: the socket in this user's Library, the app checked by its code
    /// signature (`SignatureCheck.of`: in a release build the identifier is the program's own constant,
    /// `OwnerChannel.appIdentifier`, never one read from the disk; in a test build the app's executable of this own
    /// bundle), and `/usr/bin/open` on the bundle to start it and to bring it to the front: no shell, and no word of a
    /// request in its arguments.
    public static func mac(bundle: URL?) -> AppLink {
        guard let bundle, let executable = ProgramPlace.info("CFBundleExecutable", of: bundle) else { return .none }
        let path = OwnerChannel.place(home: OwnerChannel.userHome())
        let expected = bundle.appendingPathComponent("Contents/MacOS").appendingPathComponent(executable)
        let open: @Sendable () -> Bool = { openBundle(bundle) }
        return AppLink(exchange: { request, value in
            let check: PeerCheck = SignatureCheck.of(identifier: OwnerChannel.appIdentifier, expected: expected)
                ?? RefuseEveryPeer()
            return ChannelClient.exchange(path: path, request: request, value: value, check: check)
        }, start: open, pause: { usleep(250_000) }, tries: startTries, front: { _ = open() },
           session: { SessionLabel.current() })
    }

    /// The word that a start of the app by this program carries in its arguments: the app then knows that it came to
    /// the front from outside, and takes no key press until the owner's first click (`OutsideFront`). It is a fixed
    /// word and no word of a request. `open` gives arguments only to an app that it starts, so a running app gets none.
    public static let fromOutside = "startedByProgram"

    /// `/usr/bin/open` on a bundle: it starts the app, or asks macOS to bring the running one to the front.
    static func openBundle(_ bundle: URL) -> Bool {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [bundle.path, "--args", "-" + fromOutside, "YES"]
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        do { try open.run() } catch { return false }
        open.waitUntilExit()
        return open.terminationStatus == 0
    }
}
