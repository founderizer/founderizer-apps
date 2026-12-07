import AppKit
import FleetCore
import FleetMark
import Metal
import QuartzCore
import SwiftUI
import Testing
@testable import Founderizer

/// **The first run in the look "Signal"** (the owner's "yes great! we need to implement this" of 29 November 2026): its
/// two ways go where they went, the copy goes through its one write, the unfinished setup's welcome page still hands
/// over to the manager's setup, and each page shows its title and its agents, which Reduce Motion keeps still. The
/// avatars' own views have their tests (`AvatarOnboardingTests`). Example names only. With `FOUNDERIZER_PICTURES` set,
/// the last test also saves a picture of each page there, named as the approved stills.
@Suite(.serialized, .timeLimit(.minutes(10))) struct SignalOnboardingTests {
    /// The preview's window.
    static let size = NSSize(width: 1184, height: 740)

    @MainActor final class Box { var setUp = 0, agent = 0 }

    /// A test's store and defaults: no setting of the owner's is read or written.
    @MainActor static func store() throws -> FleetStore {
        ViewHost.store(try ViewHost.reading(needs: [], features: []))
    }

    /// A page in the preview's window; `still`: as under Reduce Motion, which a test cannot set on the Mac itself (the
    /// avatars' `avatarsStill`, and the setting for the page's own moving words); `titleBar`: with the app's title bar
    /// over the page, which runs under it to the window's top edge, as in the app's window (`FleetView`'s
    /// `ignoresSafeArea`).
    @MainActor static func window<V: View>(_ view: V, still: Bool = false, titleBar: Bool = false) -> NSWindow {
        let root = view.preferredColorScheme(.dark).environment(\._accessibilityReduceMotion, still)
            .environment(\.avatarsStill, still)
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea(.container, edges: titleBar ? .top : [])
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        return ViewHost.window(showing: host, size: size, titleBar: titleBar)
    }

    @MainActor static func views<T: NSView>(_ kind: T.Type, in view: NSView) -> [T] {
        var found: [T] = [], queue = [view]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if let one = next as? T { found.append(one) }
            queue += next.subviews
        }
        return found
    }

    /// The bug: the new cards swapped or wired to nothing, so "Set it up yourself" copies a prompt, or a Mac with
    /// neither Claude Code nor Codex gets a prompt that names no program.
    @Test func theWelcomePagesTwoWaysDoWhatTheyDid() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (setUp: Int, agent: Int, alone: Bool) in
            _ = try Self.store()
            let box = Box()
            var window = Self.window(WelcomePage(programs: [.claudeCode, .codex], setUp: { box.setUp += 1 },
                                                 letAgent: { box.agent += 1 }))
            if let point = try ViewHost.middle(of: String(l10n: "Set it up yourself"), in: window) {
                ViewHost.atOnce(ViewHost.click(point, in: window))
                ViewHost.turn(3) { box.setUp > 0 }
            }
            if let point = try ViewHost.middle(of: String(l10n: "Copy a setup prompt"), in: window) {
                ViewHost.atOnce(ViewHost.click(point, in: window))
                ViewHost.turn(3) { box.agent > 0 }
            }
            ViewHost.close(window)
            window = Self.window(WelcomePage(programs: [], setUp: {}, letAgent: {}))
            defer { ViewHost.close(window) }
            let first = try ViewHost.middle(of: String(l10n: "Set it up yourself"), in: window)
            let second = try ViewHost.middle(of: String(l10n: "Copy a setup prompt"), in: window, seconds: 2)
            return (box.setUp, box.agent, first != nil && second == nil)
        }
        #expect(seen.setUp == 1, "Set it up yourself went on \(seen.setUp) times")
        #expect(seen.agent == 1, "Copy a setup prompt went on \(seen.agent) times")
        #expect(seen.alone, "with neither program the first way stands alone")
        #expect(screen.stayedHis)
    }

    /// The bug: the press copies nothing, copies to another pasteboard than the one write of the prompt
    /// (`SetupPromptCopy`), or does not open the page of the prompt.
    @Test func theCopyWayPutsThePromptOnThePasteboardAndOpensItsPage() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> (paste: Bool, copied: Bool, words: String?) in
            _ = try Self.store()
            let board = NSPasteboard(name: NSPasteboard.Name("founderizer-view-test-\(UUID().uuidString)"))
            SetupPromptCopy.board = board
            defer { SetupPromptCopy.board = .general; board.releaseGlobally() }
            let model = FirstRunModel()
            model.letAgent()
            return (model.step == .paste, model.promptCopied, board.string(forType: .string))
        }
        #expect(seen.paste && seen.copied)
        #expect(seen.words == AgentPrompt.shown)
    }

    /// The bug: the welcome page of a fleet whose setup never finished keeps the window, so "Set it up yourself" no
    /// longer opens the manager's setup where it stands.
    @Test func theUnfinishedSetupsWelcomePageStillHandsOver() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (stood: Bool, passed: Bool) in
            let store = try Self.store()
            // a start that found its hub: the welcome page can stand in front of the manager's setup (`WelcomeGate`)
            store.welcomeGate = .stands
            let window = Self.window(FirstRunView(store: store, window: false, resumes: true))
            defer { ViewHost.close(window) }
            let way = String(l10n: "Set it up yourself")
            guard let point = try ViewHost.middle(of: way, in: window) else { return (false, false) }
            // nothing but the click passes the page
            let stood = store.welcomeGate == .stands
            ViewHost.atOnce(ViewHost.click(point, in: window))
            return (stood, ViewHost.turn(3) { store.welcomePassed })
        }
        #expect(seen.stood, "the welcome page was passed before the click, or never showed")
        #expect(seen.passed, "\"Set it up yourself\" did not pass the welcome page")
        #expect(screen.stayedHis)
    }

    /// **A click on an avatar of the welcome grid or on the manager's portrait reaches that avatar**, and nothing of
    /// the page takes it (the owner, 29 November 2026: "maybe clicking on the agents could make them react? (poking?)";
    /// the renderer's clock answers the click itself). The bugs: a button, a gesture or an overlay of the page over the
    /// avatars, which takes the click from them or makes it a step of the first run.
    @Test func aClickOnAnAvatarReachesItAndGoesNoStep() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> [String] in
            AvatarClock.seesCoveredWindows = true
            defer { AvatarClock.seesCoveredWindows = false }
            _ = try Self.store()
            let box = Box()
            let welcome = WelcomePage(programs: [.codex], setUp: { box.setUp += 1 }, letAgent: { box.agent += 1 })
            let manager = SignalNamePage(name: .constant("Juno")) { box.setUp += 1 }
            var wrong: [String] = []
            let pages = [("welcome", AnyView(welcome), WelcomePage.seeds.count), ("manager", AnyView(manager), 1)]
            for (file, page, count) in pages {
                let window = Self.window(page)
                defer { ViewHost.close(window) }
                let root = window.contentView!
                // every avatar of the page shows, and has drawn its first frames
                ViewHost.turn(10) { Self.views(AvatarLayerView.self, in: root).count == count }
                ViewHost.turn(1)
                // an avatar in the grid's middle, or the portrait, pressed inside its own shape (the renderer's poke
                // takes a press on the body only, not on the corner of its square: `AvatarPokeTests`)
                let avatars = Self.views(AvatarLayerView.self, in: root)
                guard let avatar = avatars[safe: avatars.count / 2], let middle = avatar.bodyMiddle else {
                    wrong.append("\(file): \(avatars.count) of \(count) avatars")
                    continue
                }
                let pokes = AvatarPokeProbe.count
                ViewHost.atOnce(ViewHost.click(middle, in: window))
                ViewHost.turn(1) { AvatarPokeProbe.count > pokes }
                if AvatarPokeProbe.count == pokes { wrong.append("\(file): the click did not reach the avatar") }
                ViewHost.turn(0.5)
                if box.setUp + box.agent > 0 { wrong.append("\(file): the click went a step of the first run") }
            }
            return wrong
        }
        #expect(seen.isEmpty, "\(seen)")
        #expect(screen.stayedHis)
    }

    /// **The cursor stands after the manager's name, and the name is not selected** (the still `signal-manager.png`;
    /// the code readers of 2 December 2026, SHOULD 1): AppKit selects all of a field's words when the field takes the
    /// keys. The bugs: the step that moves the cursor runs before the field has the keys (a fixed wait, too short on a
    /// busy Mac) or looks for the field in no window or in another one, so "Juno" stands selected and his first key
    /// replaces it. **The cursor is the stills' light violet while the page shows, and the window's field editor has
    /// its own colour again when the page goes** (the code reader of 2 December 2026, SHOULD 5): the window's one
    /// field editor serves each of its fields. The bug: the page does not give the colour back (the give-back removed,
    /// or on a view that stays), and every field of the window keeps the violet cursor.
    @Test func theManagersNameHasTheCursorAfterItAndNothingSelected() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (range: [Int], violet: Bool, back: Bool) in
            _ = try Self.store()
            let shown = Shown()
            let window = Self.window(NamePageThatGoes(shown: shown))
            defer { ViewHost.close(window) }
            let editor = { (window.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0 : nil } }
            let after = NSRange(location: 4, length: 0)
            ViewHost.turn(5) {
                editor()?.string == "Juno" && editor()?.selectedRange() == after
                    && editor().map { Self.violet($0.insertionPointColor) } == true
            }
            ViewHost.turn(0.5)              // and it stays so
            guard let field = editor(), field.string == "Juno" else { return ([], false, false) }
            let range = [field.selectedRange().location, field.selectedRange().length]
            let violet = Self.violet(field.insertionPointColor)
            // the page goes while its field has the keys
            shown.page = false
            ViewHost.turn(3) { !Self.violet(field.insertionPointColor) }
            return (range, violet, !Self.violet(field.insertionPointColor))
        }
        #expect(seen.range == [4, 0], "the name's cursor and selection are at \(seen.range) (location, length)")
        #expect(seen.violet, "the name's cursor is not the stills' light violet")
        #expect(seen.back, "the window's field editor keeps the violet cursor after the page went")
        #expect(screen.stayedHis)
    }

    /// The name's page, while `page` is true.
    @MainActor @Observable final class Shown { var page = true }

    struct NamePageThatGoes: View {
        let shown: Shown

        var body: some View {
            if shown.page { SignalNamePage(name: .constant("Juno"), go: {}) } else { Color.clear }
        }
    }

    /// The colour is the name's cursor's (`SignalColors.cursor`), in sRGB.
    @MainActor static func violet(_ colour: NSColor) -> Bool {
        guard let mine = colour.usingColorSpace(.sRGB),
              let cursor = NSColor(SignalColors.cursor).usingColorSpace(.sRGB) else { return false }
        return abs(mine.redComponent - cursor.redComponent) < 0.01
            && abs(mine.greenComponent - cursor.greenComponent) < 0.01
            && abs(mine.blueComponent - cursor.blueComponent) < 0.01
    }

    /// **Back on the bar takes the click under the window's title bar** (the code readers of 2 December 2026,
    /// SHOULD 3a): the first run's Back stands on the 59-pt bar, on one line with the window's buttons, under the title
    /// bar of the app's window (`.windowStyle(.hiddenTitleBar)`), which the other tests' borderless windows do not
    /// have. So does the Back of "Adding <agent>", which leaves the page while the add goes on, as the wizard's × did
    /// there (the owner's "Back, as designed" of 2 December 2026): its press closes Add agent, with the leave that its
    /// three places pass (`FleetStore.closeWizard`), and the agent stays one that is being added, whose row opens its
    /// setup again. The bugs: the title bar, or the band that holds the buttons on the bar's middle line, takes the
    /// click (a drag of the window), and Back does nothing; the Adding page's bar has no Back, as before his answer, or
    /// its Back calls no leave; the leave stops the add. **Back is found by its element, not by its words**: Vision
    /// does not read the muted 15-pt "Back" on the dark bar, which the window's picture draws (the test Mac's run of 2
    /// December 2026: not read in a window with a title bar nor in one without, while a click at its element reached
    /// it).
    @Test func backOnTheBarTakesTheClickUnderTheTitleBar() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (first: Int, adding: Int, left: Bool, adds: Bool) in
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            let store = try Self.store()
            let box = Box()
            // the reading's one agent, as Add agent notes the agent that it adds (`FleetStore.noteAdding`)
            store.noteAdding("manager")
            store.destination = .addAgent
            let first = SignalPage(bar: true) {
                SetupBack { box.setUp += 1 }.accessibilityIdentifier("first-run-back")
            } content: { Color.clear }
            // as the window that Add agent fills puts it: under the band of the window's buttons
            let adding = SignalAddingPage(agent: "iris", title: "Adding Iris", begins: false) {
                box.agent += 1
                store.closeWizard()
            }
            .padding(.top, FleetSpace.lights)
            .environment(\.glyphTeam, ["manager", "iris"])
            // on the main actor: a local function inside the main loop's closure is not (Swift 6.4, the test Mac's
            // first build of 2 December)
            // -1: no Back; -2: a Back that is not on the bar
            @MainActor func backs<Page: View>(_ page: Page, _ id: String, _ count: () -> Int) -> Int {
                let window = Self.window(page, titleBar: true)
                defer { ViewHost.close(window) }
                ViewHost.turn(10) { Self.element(id, in: window) != nil }
                guard let back = Self.element(id, in: window) else { return -1 }
                // the window's points run up from its bottom edge: the bar is its top 59 points
                let place = Self.frame(of: back, in: window)
                let bar = Self.size.height - SignalMetrics.bar...Self.size.height
                guard bar.contains(place.midY) else { return -2 }
                ViewHost.atOnce(ViewHost.click(NSPoint(x: place.midX, y: place.midY), in: window))
                ViewHost.turn(3) { count() > 0 }
                return count()
            }
            let firstBacks = backs(first, "first-run-back") { box.setUp }
            let addingBacks = backs(adding, "adding-back") { box.agent }
            return (firstBacks, addingBacks, store.destination != .addAgent, store.isAdding("manager"))
        }
        #expect(seen.first == 1, "the first run's Back went \(seen.first) times (-1: no Back, -2: not on the bar)")
        #expect(seen.adding == 1, "the Adding page's Back went \(seen.adding) times (-1: no Back, -2: not on the bar)")
        #expect(seen.left, "Back on the Adding page left Add agent open")
        #expect(seen.adds, "Back on the Adding page stopped the add: the agent is no longer one being added")
        #expect(screen.stayedHis)
    }

    /// **"Adding <agent>" shows no × of the wizard, and Esc is its Back's** (the owner's "Back, as designed" of 2
    /// December 2026): Back on its bar leaves the page as × did, so Esc has one owner there. The × stands over another
    /// page of the wizard, which shows that the test sees it. The bugs: the page does not tell the wizard to hide its
    /// × (`SetupCloseHides`), or the wizard's overlay does not read it, so × and Back both stand on the page; or Esc
    /// goes to × or to nothing in place of Back.
    @Test func theAddingPageShowsNoWizardCloseAndEscIsItsBacks() async throws {
        typealias Seen = (control: Bool, back: Bool, close: Bool, leaves: Int, closes: Int)
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Seen in
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            _ = try Self.store()
            let box = Box()
            let other = Self.window(Color.clear.modifier(SetupCloseOverlay { box.setUp += 1 }))
            let control = ViewHost.turn(10) { Self.element("wizard-close", in: other) != nil }
            ViewHost.close(other)
            let page = SignalAddingPage(agent: "iris", title: "Adding Iris", begins: false) { box.agent += 1 }
                .padding(.top, FleetSpace.lights)
                .environment(\.glyphTeam, ["manager", "iris"])
                .modifier(SetupCloseOverlay { box.setUp += 1 })
            let window = Self.window(page)
            defer { ViewHost.close(window) }
            let back = ViewHost.turn(10) { Self.element("adding-back", in: window) != nil }
            ViewHost.turn(0.5)
            let close = Self.element("wizard-close", in: window) != nil
            ViewHost.atOnce(Self.escape(in: window))
            ViewHost.turn(3) { box.agent + box.setUp > 0 }
            return (control, back, close, box.agent, box.setUp)
        }
        #expect(seen.control, "the test does not see the wizard's × over another page")
        #expect(seen.back, "the Adding page has no Back")
        #expect(!seen.close, "the wizard's × shows on the Adding page")
        #expect(seen.leaves == 1 && seen.closes == 0,
                "Esc on the Adding page left it \(seen.leaves) times, and closed the wizard by × \(seen.closes) times")
        #expect(screen.stayedHis)
    }

    /// The element of this identifier in the window, or nil while the window does not show it.
    @MainActor static func element(_ identifier: String, in window: NSWindow) -> NSObject? {
        var queue: [NSObject] = [window.contentView].compactMap { $0 }
        while !queue.isEmpty {
            let object = queue.removeFirst()
            let named = NSSelectorFromString("accessibilityIdentifier")
            if object.responds(to: named), object.perform(named)?.takeUnretainedValue() as? String == identifier {
                return object
            }
            let children = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: children), let kids = object.perform(children)?.takeUnretainedValue() as? [Any] {
                queue += kids.compactMap { $0 as? NSObject }
            }
        }
        return nil
    }

    /// Where an element says that it stands, in the window's own points (as `AboutBadgePressTests` reads it).
    @MainActor static func frame(of element: NSObject, in window: NSWindow) -> NSRect {
        let frame = NSSelectorFromString("accessibilityFrame")
        typealias Frame = @convention(c) (AnyObject, Selector) -> NSRect
        return window.convertFromScreen(unsafeBitCast(element.method(for: frame), to: Frame.self)(element, frame))
    }

    /// Esc, down and up, as the keyboard sends it.
    @MainActor static func escape(in window: NSWindow) -> [NSEvent] {
        let esc = String(Character(Unicode.Scalar(UInt8(27))))
        return [NSEvent.EventType.keyDown, .keyUp].compactMap { type in
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                             context: nil, characters: esc, charactersIgnoringModifiers: esc, isARepeat: false,
                             keyCode: 53)
        }
    }

    /// **The agent's own "Adding" page goes on with the making that Add agent began** (`SignalAdding.began`,
    /// `begins`; the code readers of 2 December 2026, SHOULD 3b): Add agent's page starts the making at his press, and
    /// the page of the agent's setup that takes the window after it draws the frame that the making reached, not its
    /// first. The bugs: Add agent's page does not note when the making began, or the meaning of `begins` is turned
    /// round, and the new agent makes itself a second time when the window changes page.
    @Test func theAgentsOwnAddingPageGoesOnWithTheMakingThatAddAgentBegan() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (began: Bool, kept: Bool, at: Double) in
            AvatarClock.seesCoveredWindows = true
            let name = "iris-adding-test"
            defer { AvatarClock.seesCoveredWindows = false; SignalAdding.began[name] = nil }
            _ = try Self.store()
            SignalAdding.began[name] = nil
            let add = Self.window(SignalAdding(agent: name, title: "Adding Iris", begins: true)
                .environment(\.glyphTeam, [name]))
            let began = ViewHost.turn(5) { SignalAdding.began[name] != nil && GlyphMakingClock.showing(name) }
            let first = SignalAdding.began[name]
            ViewHost.turn(2)
            ViewHost.close(add)
            let own = Self.window(SignalAdding(agent: name, title: "Adding Iris", begins: false)
                .environment(\.glyphTeam, [name]))
            defer { ViewHost.close(own) }
            ViewHost.turn(5) { GlyphMakingClock.showing(name) }
            ViewHost.turn(0.3)
            let at = CACurrentMediaTime() - GlyphMakingClock.start(name)
            return (began, first != nil && SignalAdding.began[name] == first, at)
        }
        #expect(seen.began, "Add agent's page did not note when the making began")
        #expect(seen.kept, "the agent's own page noted a new start of the making")
        #expect(seen.at >= 2, "the agent's own page drew the making's frame of \(seen.at) s, not the one it reached")
        #expect(screen.stayedHis)
    }

    /// The bugs: a page whose agent is not drawn (the manager's band lost, a grid with a row short), whose title the
    /// bar or the window cuts, or whose agents move under Reduce Motion (an avatar that a page draws outside the
    /// avatars' own views, or a new agent that makes itself). Each page as the first run shows it, in the preview's
    /// window: still, with the pointer going over it, then moving.
    @Test func eachSignalPageShowsItsTitleAndItsAgentsWhichReduceMotionKeepsStill() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 240) { () -> [String] in
            AvatarClock.seesCoveredWindows = true
            defer { AvatarClock.seesCoveredWindows = false; AvatarClock.pointerForTests = nil }
            _ = try Self.store()
            var wrong: [String] = []
            for (file, words, agents, page) in Self.pages() {
                for still in [true, false] {
                    let window = Self.window(page, still: still)
                    defer { ViewHost.close(window) }
                    let root = window.contentView!
                    let avatars = { Self.views(AvatarLayerView.self, in: root) }
                    let makings = { Self.views(GlyphMakingView.self, in: root).count }
                    ViewHost.turn(10) { avatars().count + makings() >= agents }
                    if still {
                        let frame = window.frame
                        for step in 0..<30 {
                            AvatarClock.pointerForTests = NSPoint(x: frame.minX + 40 + Double(step) * 36,
                                                                  y: frame.minY + 100 + Double(step % 5) * 120)
                            ViewHost.turn(1.0 / 30)
                        }
                        AvatarClock.pointerForTests = nil
                        let off = avatars().map(\.eyesOffCentre).max() ?? 0
                        if off >= 0.05 { wrong.append("\(file): an eye left the middle under Reduce Motion: \(off)") }
                        if makings() > 0 { wrong.append("\(file): a making plays under Reduce Motion") }
                        if avatars().contains(where: { $0.motionShown != .rest }) {
                            wrong.append("\(file): a body moved under Reduce Motion")
                        }
                    } else {
                        let count = avatars().count + makings()
                        if count != agents { wrong.append("\(file): \(count) agents, not \(agents)") }
                        if try ViewHost.middle(of: words, in: window) == nil {
                            wrong.append("\(file): no title \(words)")
                        }
                        guard file == "signal-add" else { try SignalPicture.save(window, as: file + ".png"); continue }
                        // the approved still's moment of the making (the outline drawn in the agent's colour), and
                        // the film's start, middle and end beside it (`signal-add-at-<seconds>.png`)
                        let look = AvatarTeams.look(of: "iris", in: ["juno", "iris"])
                        try SignalPicture.save(window, as: "signal-add.png", making: (look, 7.7))
                        for moment in SignalPicture.filmMoments {
                            try SignalPicture.save(window, as: String(format: "signal-add-at-%04.1f.png", moment),
                                                   making: (look, moment))
                        }
                    }
                }
            }
            return wrong
        }
        #expect(seen.isEmpty, "\(seen)")
        #expect(screen.stayedHis)
    }

    /// Each page as `FirstRunView` and Add agent put it under the bar (or under none), with the words of one line of
    /// its title as the page breaks it, and the number of live agents that it draws (the 24-point avatars of the
    /// servers and of the name's field stand still at every time).
    @MainActor static func pages() -> [(file: String, words: String, agents: Int, page: AnyView)] {
        let steps = FirstRunSteps.names, name = Binding.constant("Juno")
        let both: Set<AgentPrograms.Program> = [.claudeCode, .codex]
        func step<Page: View>(_ index: Int?, bar: Bool = true, @ViewBuilder _ page: @escaping () -> Page) -> AnyView {
            AnyView(SignalPage(bar: bar, steps: index.map { SetupProgress(names: steps, current: $0) }) {
                SetupBack {}
            } content: { page() }
            .environment(\.signalAccent, SignalColors.accent(of: "juno")))
        }
        return [
            ("signal-welcome", "Your own team", 40, step(nil, bar: false) {
                WelcomePage(programs: both, setUp: {}, letAgent: {})
            }),
            ("signal-manager", String(l10n: "Name your manager"), 1, step(0) { SignalNamePage(name: name) {} }),
            // Vision reads the title's "AI" as "Al" and its apostrophe as another character
            ("signal-ai", "provider", 1, step(1) {
                SignalProviderPage(name: "Juno", marked: nil) { _ in }
            }),
            ("signal-servers", "servers", 0, step(2) {
                SignalServersPage(manager: "juno", shown: "Juno", step: .constant(.two)) {}
            }),
            ("signal-network", String(l10n: "Connect your Mac"), 1, step(3) {
                SignalNetworkPage(manager: "juno", title: String(l10n: "Connect your Mac")) {}
            }),
            ("signal-prompt", String(l10n: "Your setup prompt"), 1, step(nil) {
                PastePage(programs: both, manager: "juno", copied: true) {}
            }),
            // Add agent's page under the band of the window's buttons, as the window that it fills puts it
            ("signal-add", String(l10n: "Adding Iris"), 1, step(nil, bar: false) {
                SignalAddingPage(agent: "iris", title: String(l10n: "Adding Iris"), begins: true, leave: {})
                    .padding(.top, FleetSpace.lights)
                    .environment(\.glyphTeam, ["juno", "iris"])
            }),
        ]
    }
}

/// **A picture of a Signal page for a person's look**, as a PNG in the folder that `FOUNDERIZER_PICTURES` names, and
/// nothing when a run names none. The window's cached drawing leaves out a layer's own contents, so each avatar's
/// layers (`AvatarLayerView.picture`), each making's layers at their place, and the words of a moving title are drawn
/// over it. A making is drawn at a moment of its own (`making`) by Core Animation's own renderer (`CARenderer`), with
/// its masks, which a layer's `render(in:)` leaves out.
@MainActor enum SignalPicture {
    /// The moments of the approved film `creating-iris.mp4` that the pictures of Add agent compare: its start, its
    /// middle, the still's moment and its end.
    static let filmMoments = [1.5, 6.0, 7.7, 11.5]

    /// The pictures' folder: `FOUNDERIZER_PICTURES`, or on the test Mac the folder that its runner names for a run's
    /// files, which come back with its answer (`request.py run --env TEST_RUNNER_FOUNDERIZER_PICTURES --out ...`;
    /// `swift test` gets the variable with its prefix).
    static var folder: String? {
        let names = ProcessInfo.processInfo.environment
        return names["FOUNDERIZER_PICTURES"] ?? names["TEST_RUNNER_FOUNDERIZER_PICTURES"]
    }

    static func save(_ window: NSWindow, as name: String, making: (look: AvatarLook, at: Double)? = nil) throws {
        guard let folder = Self.folder else { return }
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw ViewHost.Missing(description: "no picture of the window")
        }
        // A making's layers stand at their end in the model (the face, its outline and its eyes): with a moment of
        // the making to draw, the base leaves them out, and the moment goes over it.
        let glyphs = SignalOnboardingTests.views(GlyphMakingView.self, in: view)
        if making != nil { glyphs.forEach { $0.isHidden = true } }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        if making != nil { glyphs.forEach { $0.isHidden = false } }
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        guard let base = rep.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: rep.pixelsWide, height: rep.pixelsHigh, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw ViewHost.Missing(description: "no context for the picture")
        }
        context.draw(base, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        func place(_ image: CGImage, of part: NSView) {
            let frame = part.convert(part.bounds, to: view)
            let y = view.isFlipped ? view.bounds.height - frame.maxY : frame.minY
            context.draw(image, in: CGRect(x: frame.minX * scale, y: y * scale, width: frame.width * scale,
                                           height: frame.height * scale))
        }
        // A layer draws in its view's points: y goes down in a flipped view (`AvatarPainter.context`), else up.
        func layers(_ layer: CALayer?, of part: NSView) {
            guard let layer, let drawn = AvatarPainter.context(width: part.bounds.width, height: part.bounds.height,
                                                               scale: scale) else { return }
            if !part.isFlipped {
                drawn.translateBy(x: 0, y: part.bounds.height)
                drawn.scaleBy(x: 1, y: -1)
            }
            layer.render(in: drawn)
            if let image = drawn.makeImage() { place(image, of: part) }
        }
        for avatar in SignalOnboardingTests.views(AvatarLayerView.self, in: view) {
            if let image = avatar.picture() { place(image, of: avatar) }
        }
        for glyph in glyphs {
            if let making, let image = Self.making(making.look, at: making.at, side: glyph.bounds.size, scale: scale) {
                place(image, of: glyph)
            } else {
                layers(glyph.layer, of: glyph)
            }
        }
        // a moving title's words: the first of its layers, the word in its grey, without the light that its mask cuts
        for words in SignalOnboardingTests.views(ShimmerView.self, in: view) {
            layers(words.layer?.sublayers?.first, of: words)
        }
        guard let image = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ViewHost.Missing(description: "no PNG of the window")
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }
}

extension SignalPicture {
    /// **The making of an avatar at `seconds` from its start**: a view of its own, out of every window, whose clock
    /// begins now, drawn by Core Animation's renderer at that moment of its timeline into a picture of `side` points at
    /// `scale` pixels per point. A mark at the view's own first point says which way up the renderer gave it.
    static func making(_ look: AvatarLook, at seconds: Double, side: CGSize, scale: CGFloat) -> CGImage? {
        let probe = GlyphMakingView(frame: NSRect(origin: .zero, size: side))
        probe.show(name: "picture-\(UUID().uuidString)", look: look, words: "")
        let began = CACurrentMediaTime()
        probe.layout()
        guard let layer = probe.layer, let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(), let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let width = Int((side.width * scale).rounded()), height = Int((side.height * scale).rounded())
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: width, height: height)
        // the view's layer from its own first point, at the picture's scale: its first point at the picture's
        // (a view's layer turns about its corner, not its middle)
        layer.anchorPoint = .zero
        layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        layer.position = .zero
        root.addSublayer(layer)
        func draw(mark: Bool) -> [UInt8]? {
            let marker = CALayer()
            marker.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
            marker.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            if mark { layer.addSublayer(marker) }
            defer { marker.removeFromSuperlayer() }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                      height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .managed
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            let renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: space,
                                                                     kCARendererMetalCommandQueue: queue])
            renderer.layer = root
            renderer.bounds = root.bounds
            CATransaction.flush()
            renderer.beginFrame(atTime: began + seconds, timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render()
            renderer.endFrame()
            guard let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else { return nil }
            blit.synchronize(resource: texture)
            blit.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return bytes
        }
        guard let marked = draw(mark: true), var bytes = draw(mark: false) else { return nil }
        // the mark's red in the first row of the bytes: the picture's top is the view's first point; else turn it over
        let topIsFirst = marked[2] > 200 && marked[1] < 60
        if !topIsFirst {
            let row = width * 4
            for y in 0..<(height / 2) {
                let top = y * row, bottom = (height - 1 - y) * row
                for x in 0..<row { bytes.swapAt(top + x, bottom + x) }
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                                | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
