import AppKit
import FleetCore
import FleetMark
import SwiftUI

// **The first run in the look "Signal"** (the owner's "yes great! we need to implement this" of 29 November 2026, to
// the screens and the moving preview in `founderizer-plans/macos-onboarding-designs-2026-11-29/signal-motion/`, with
// his answers in `answers/` of that folder). Each page of the first run under one bar: Back, the steps of the
// wizard and the product's name. The pages with a picture of their own show the manager alone and large over a line,
// and under it the page's title at the left and what it asks at the right (`SignalArtPage`); "Your team’s servers"
// shows its form at the left and the servers at the right (`SignalServersPage`). Every other page of the first run
// keeps its step, in the middle of the room under the bar. The welcome page is `WelcomeView.swift`.
//
// Only the look changed: the steps, the checks, the stored choices and the titles that `setup_state` gives the
// owner's own agent are the first run's (`FirstRunView`). The measures are the preview's, in points, for its window
// of 1,184 × 740; a larger window keeps them, and a lower one makes the manager smaller.

/// The measures of the Signal pages, from the preview's style sheet.
enum SignalMetrics {
    /// The preview's window: its column of words never gets wider than this, less its two margins.
    static let width: CGFloat = 1184
    /// The bar: 59 points, Back after the window's buttons, the product's name 26 points from the right edge.
    static let bar: CGFloat = 59, barLead: CGFloat = 96, barTrail: CGFloat = 26
    /// The window's close button's middle from the window's left edge, as all eight stills draw it (24.75 pt).
    static let buttonsLeading: CGFloat = 25
    /// A page's margins at its sides, and the room between its two columns (1.12 to 1).
    static let side: CGFloat = 49, columnsGap: CGFloat = 57, titleShare: CGFloat = 1.12 / 2.12
    /// The band of the manager over the line: 309 points in the preview's window (`.night-setup .night-form`, top 309
    /// under the bar), its avatar 190 with its middle 167 points down; in another window the band takes the same share
    /// of the room under the bar, between 170 and 360.
    static let art: CGFloat = 309, artAvatar: CGFloat = 190 / 309, artMiddle: CGFloat = 167 / 309
    static func artHeight(_ room: CGFloat) -> CGFloat { min(360, max(170, room * art / (740 - bar))) }
    /// From the line to the form's first words.
    static let formTop: CGFloat = 35
    /// The title and the intro of a page with the manager over it stand this much over the form's first words.
    static let headLift: CGFloat = 3.5
    /// The page's title, the line under it, and the room between them.
    static let titleSize: CGFloat = 48, titleTracking: CGFloat = -1.6
    static let titleFont = Font.system(size: titleSize, weight: .semibold)
    static let introFont = Font.system(size: 17), introGap: CGFloat = 18, introWidth: CGFloat = 424
    static let introTracking: CGFloat = -0.26
    /// A field's label, and the field: 50 high, its words 19 points, the manager's avatar 23 in it.
    static let labelFont = Font.system(size: 13, weight: .medium)
    static let fieldHeight: CGFloat = 50, fieldFont = Font.system(size: 19, weight: .medium), fieldMark: CGFloat = 23
    /// The main button: 43 high, its words 15 points, 9 round.
    static let buttonHeight: CGFloat = 43, buttonRadius: CGFloat = 9
    static let buttonFont = Font.system(size: 15, weight: .semibold)
    /// From a field to the button under it.
    static let under: CGFloat = 22
    /// The quiet line under a button, and a box's corners.
    static let noteFont = Font.system(size: 14), boxRadius: CGFloat = 11, listRadius: CGFloat = 13
    /// The steps on the bar: 12 points, a dot of 6.
    static let stepFont = Font.system(size: 12), stepDot: CGFloat = 6
    /// The product's name on the bar and on the welcome page.
    static let brandFont = Font.system(size: 16, weight: .semibold), brandMark: CGFloat = 21
    /// "Adding <agent>": the new agent at 202 points in a band of 316, and its name at 40.
    static let adding: CGFloat = 202, addingBand: CGFloat = 316, addingTitle: CGFloat = 40
}

/// **The Signal pages' own colours**, the preview's (`body.signal` of its style sheet), for the first run's own views
/// only: the stills' blue-black ground, their words, lines and fills, the cream of the main button, and the light
/// violet of the field that has the cursor. No colour of the app's (`FleetStyle`) changes. The accent of a page (the
/// dot of its step, the prompt's address) is the manager's own colour (`signalAccent`).
enum SignalColors {
    static let paper = hex(0x101315), ink = hex(0xF4F4F0), muted = hex(0xC2C5C3), faint = hex(0xA5AAA8)
    static let line = hex(0x363B3C), fill = hex(0x1C2022), soft = hex(0x262B2D)
    /// The main button: cream, its words near black.
    static let action = hex(0xF3F2E9), actionInk = hex(0x141718)
    /// The preview's own accent, for a page before a manager has a colour.
    static let accent = hex(0xE5A175)
    /// The field with the cursor: its edge, and the soft ring of 3 points around it (#9388FF at 0x22).
    static let field = hex(0xA69FEB)
    /// The cursor in the name's field: the stills' thin light violet (`.signal .namefield .cursor`), not the system's
    /// blue.
    static let cursor = hex(0xB0A7FF)
    static let fieldRing = Color(.sRGB, red: 0x93 / 255, green: 0x88 / 255, blue: 1, opacity: 0x22 / 255)
    /// "Adding <agent>": its words, and the light that passes over them (`.adding-view h1`).
    static let addingWords = hex(0xC8C9CE), addingLight = hex(0xFFFFFF)
    /// The welcome page's two cards: their fill and edge, under the pointer, and pressed; their line; the sentence
    /// over them; the line over the title.
    static let card = hex(0x202527), cardEdge = hex(0x606667), cardHover = hex(0x2C3234), cardHoverEdge = hex(0x747C79)
    static let cardPressed = hex(0x373D3E), cardLine = hex(0xB9BFBC), aside = hex(0xD8DAD5), cover = hex(0x43484A)
    /// "Your setup": its ground, a server's box and edge, its head, and what runs on it.
    static let map = hex(0x131A1C), rack = hex(0x202728), rackEdge = hex(0x465050), rackHead = hex(0xB1B6AE)
    static let rackRow = hex(0xF3F2E9)

    static func hex(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }

    /// **The accent of a page: the manager's own colour**, as its avatar wears it (the stills: orange for an orange
    /// manager).
    @MainActor static func accent(of manager: String) -> Color {
        let colour = AvatarTeams.look(of: manager, in: [manager]).colour
        return Color(.sRGB, red: colour.red / 255, green: colour.green / 255, blue: colour.blue / 255)
    }
}

extension EnvironmentValues {
    /// The accent of a first-run page (`SignalColors.accent(of:)`): the dot of its step and the prompt's address.
    @Entry var signalAccent: Color = SignalColors.accent
}

// MARK: - The bar

/// **A first-run page under its bar** (`SignalBar`), or the welcome page with none.
struct SignalPage<Back: View, Content: View>: View {
    var bar = true
    var steps: SetupProgress?
    @ViewBuilder var back: () -> Back
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            // The window's three buttons on the bar's middle line, on one line with Back (App shell's helper).
            if bar {
                SignalBar(steps: steps, back: back)
                    .windowButtonsCentred(onBarOfHeight: SignalMetrics.bar, leading: SignalMetrics.buttonsLeading)
            }
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(SignalColors.paper)
    }
}

/// **The bar of a first-run page**: Back after the window's buttons, the wizard's steps in the middle, and the
/// product's mark and name at the right, over a line.
struct SignalBar<Back: View>: View {
    var steps: SetupProgress?
    @ViewBuilder var back: () -> Back

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                back()
                Spacer(minLength: 16)
                SignalBrand()
            }
            .padding(.leading, SignalMetrics.barLead).padding(.trailing, SignalMetrics.barTrail)
            // the steps in the middle of the window, not of the room between Back and the name (the preview's
            // `.steps`, at 50% of the bar); they take no click, so Back and the brand under them keep theirs
            if let steps { SignalSteps(names: steps.names, current: steps.current).allowsHitTesting(false) }
        }
        .frame(height: SignalMetrics.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(SignalColors.line).frame(height: 1) }
    }
}

/// The product's mark and its name.
struct SignalBrand: View {
    var mark: CGFloat = SignalMetrics.brandMark
    var font: Font = SignalMetrics.brandFont

    var body: some View {
        HStack(spacing: 7) {
            FounderizerMark(size: mark)
            Text(verbatim: "Founderizer").font(font).tracking(-0.5).foregroundStyle(SignalColors.ink)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Founderizer"))
    }
}

/// **The wizard's steps on the bar, in one line**: a done step with a check before its name, the page's own step with a
/// filled dot and its name in the words' colour, the steps to come with an empty dot, a short line between each two.
/// No control: it says the step of the page that shows (`SetupProgress`'s rules).
struct SignalSteps: View {
    let names: [String]
    let current: Int
    @Environment(\.signalAccent) private var accent

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                HStack(spacing: 5) {
                    if index < current {
                        Image(systemName: "checkmark").font(IconMetrics.symbol(9, weight: .semibold))
                            .frame(width: 11, height: 11)
                    } else if index == current {
                        Circle().fill(accent)
                            .frame(width: SignalMetrics.stepDot, height: SignalMetrics.stepDot)
                    } else {
                        Circle().strokeBorder(SignalColors.line, lineWidth: 1)
                            .frame(width: SignalMetrics.stepDot, height: SignalMetrics.stepDot)
                    }
                    Text(name).fontWeight(index == current ? .semibold : .regular).lineLimit(1).fixedSize()
                }
                .foregroundStyle(index == current ? SignalColors.ink : SignalColors.faint)
                if index < names.count - 1 {
                    Rectangle().fill(SignalColors.line).frame(width: 12, height: 1)
                        .padding(.leading, 6).padding(.trailing, 8)
                }
            }
        }
        .font(SignalMetrics.stepFont)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(current < names.count
            ? String(l10n: "Step \(current + 1) of \(names.count): \(names[current]).")
            : String(l10n: "All \(names.count) steps are done."))
    }
}

// MARK: - A page with the manager over its form

/// **A page with the manager alone and large over a line, the page's title under it at the left, and what the page
/// asks at the right** (the owner, 29 November 2026: "Show Juno alone when choosing the manager's AI provider", and
/// "Keep the agents in place. Their eyes follow the cursor"). The manager is the one the owner names, by its name's
/// avatar, with its eyes after the pointer and its body in place.
struct SignalArtPage<Content: View>: View {
    /// The manager's name in the hub (`ManagerName.agentName`), which gives its avatar.
    let manager: String
    let title: String
    /// The machine works and he has nothing to do: the title moves.
    var waits = false
    var intro: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { room in
            let art = SignalMetrics.artHeight(room.size.height)
            let width = max(0, min(room.size.width, SignalMetrics.width) - 2 * SignalMetrics.side)
            VStack(spacing: 0) {
                SignalArt(manager: manager, height: art)
                Rectangle().fill(SignalColors.line).frame(width: width, height: 1)
                SignalColumns(width: width) {
                    // 3.5 points up: the preview's title has CSS lines of 1.04 of its size, whose half-leading
                    // takes its first line up, and SwiftUI's own line height does not (the design reader of 2
                    // December 2026: cap tops 416 against the still's 412.5); the line and the form stay
                    SignalHead(title: title, waits: waits, intro: intro).padding(.top, -SignalMetrics.headLift)
                } form: {
                    VStack(alignment: .leading, spacing: 0) { content() }
                }
                .padding(.top, SignalMetrics.formTop)
                Spacer(minLength: 0)
            }
            .frame(width: room.size.width, height: room.size.height)
        }
    }
}

/// The band of the manager: its avatar in the middle, its body on a soft shadow.
struct SignalArt: View {
    let manager: String
    let height: CGFloat

    var body: some View {
        let side = (height * SignalMetrics.artAvatar).rounded()
        ZStack(alignment: .top) {
            Color.clear
            ZStack {
                // The soft shadow under the body: the preview's ellipse of black 0.4 to nothing.
                Ellipse().fill(RadialGradient(colors: [Color.black.opacity(0.4), Color.black.opacity(0)],
                                              center: .center, startRadius: 0, endRadius: side * 0.45))
                    .frame(width: side * 0.9, height: max(10, side * 0.1))
                    .offset(x: 2, y: side * 0.45 + 2)
                AvatarView(name: manager, size: side, eyesFollowPointer: true)
                    .environment(\.glyphTeam, [manager])
            }
            .frame(width: side, height: side)
            .padding(.top, height * SignalMetrics.artMiddle - side / 2)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
    }
}

/// The two columns under the line, in its `width`: the title's (1.12) and the form's (1), 57 points apart.
struct SignalColumns<Head: View, Form: View>: View {
    let width: CGFloat
    @ViewBuilder var head: () -> Head
    @ViewBuilder var form: () -> Form

    var body: some View {
        let left = max(0, ((width - SignalMetrics.columnsGap) * SignalMetrics.titleShare).rounded())
        HStack(alignment: .top, spacing: SignalMetrics.columnsGap) {
            head().frame(width: left, alignment: .topLeading)
            form().frame(width: max(0, width - left - SignalMetrics.columnsGap), alignment: .topLeading)
        }
    }
}

/// A page's title, 48 points, moving words while the machine works, and its one line under it.
struct SignalHead: View {
    let title: String
    var waits = false
    var intro: String?

    var body: some View {
        VStack(alignment: .leading, spacing: SignalMetrics.introGap) {
            SignalTitle(title: title, moving: waits)
            if let intro {
                Text(intro).font(SignalMetrics.introFont).tracking(SignalMetrics.introTracking)
                    .foregroundStyle(SignalColors.muted).lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: SignalMetrics.introWidth, alignment: .leading)
            }
        }
        .multilineTextAlignment(.leading)
    }
}

/// The title of a page: still when he has something to do, moving words while the machine works (as `SetupTitle`).
struct SignalTitle: View {
    let title: String
    var moving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if moving && !reduceMotion {
                ShimmeringWords(text: title, font: .monospacedDigitSystemFont(ofSize: SignalMetrics.titleSize,
                                                                              weight: .semibold),
                                kern: SignalMetrics.titleTracking)
            } else {
                Text(title).font(SignalMetrics.titleFont).tracking(SignalMetrics.titleTracking)
                    .foregroundStyle(moving ? SignalColors.muted : SignalColors.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityAddTraits(.isHeader)
    }
}

/// **The main button of a Signal page**: white, 43 high, 9 round, its words and an arrow or a symbol after them.
struct SignalPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { SignalPrimaryButton(configuration: configuration) }
}

private struct SignalPrimaryButton: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SignalMetrics.buttonRadius, style: .continuous)
        configuration.label
            .font(SignalMetrics.buttonFont).foregroundStyle(SignalColors.actionInk)
            .padding(.horizontal, 20).frame(height: SignalMetrics.buttonHeight)
            .background(shape.fill(SignalColors.action).brightness(configuration.isPressed ? -0.12
                                                                   : hovered && isEnabled ? -0.04 : 0))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

/// The words of a main button and the symbol after them, 17 points apart.
struct SignalButtonLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 17) {
            Text(title)
            Image(systemName: symbol).font(IconMetrics.symbol(14, weight: .medium)).accessibilityHidden(true)
        }
    }
}

// MARK: - The first run's pages with the manager over their form

/// **"Name your manager"**: the manager, whose avatar follows the name as he types it, its title with one line under
/// it, and the field with Continue (`SignalNameForm`).
struct SignalNamePage: View {
    @Binding var name: String
    let go: () -> Void

    var body: some View {
        SignalArtPage(manager: ManagerName.agentName(name) ?? ManagerName.fallback,
                      title: String(l10n: "Name your manager"),
                      intro: String(l10n: "Your manager leads the team and is your main assistant.")) {
            SignalNameForm(name: $name, go: go)
        }
    }
}

/// **"<Name>'s AI provider"**: the manager alone (the owner, 29 November 2026: "Show Juno alone when choosing the
/// manager's AI provider"), the title and its line, and the two providers (`SignalProviderList`).
struct SignalProviderPage: View {
    /// The manager's name, as the owner typed it.
    let name: String
    let marked: String?
    let choose: (String) -> Void

    var body: some View {
        let shown = ManagerName.shown(name)
        SignalArtPage(manager: ManagerName.agentName(name) ?? ManagerName.fallback,
                      title: String(l10n: "\(shown)’s AI provider"),
                      intro: String(l10n: "Choose the account \(shown) will use.")) {
            SignalProviderList(marked: marked, choose: choose)
        }
    }
}

/// **"Connect your Mac"**: the manager, the title (moving while the page waits for Tailscale), the line of what
/// Tailscale does, and Connect Tailscale with the line under it; after the press "Open Tailscale again"; what failed
/// in orange.
struct SignalNetworkPage: View {
    let manager: String
    let title: String
    var waits = false
    var pressed = false
    var busy = false
    var failure: String?
    let connect: () -> Void

    var body: some View {
        SignalArtPage(manager: manager, title: title, waits: waits,
                      intro: String(l10n: "Tailscale gives this Mac a private connection to your server.")) {
            if !busy {
                if pressed {
                    SetupLink(String(l10n: "Open Tailscale again"), action: connect)
                } else {
                    Button(action: connect) {
                        SignalButtonLabel(title: String(l10n: "Connect Tailscale"), symbol: "arrow.up.right")
                    }
                    .buttonStyle(SignalPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("first-run-network-connect")
                    SignalNote(words: String(l10n: "Sign in to Tailscale to continue."))
                }
            }
            if let failure { SetupWarning(failure).padding(.top, 13) }
        }
    }
}

// MARK: - Name your manager

/// **"Name your manager" in the Signal look**: the label, the field with the avatar that a manager of that name gets,
/// and Continue, which shows only for a name that the hub's installer takes and keeps its room while it does not
/// (`NameManagerPage`'s rules). A name that the installer does not take gives the field its orange edge.
struct SignalNameForm: View {
    @Binding var name: String
    let go: () -> Void
    @FocusState private var focused: Bool
    /// The window that the form stands in: the cursor's step touches that window alone.
    @State private var place = WindowPlace()
    /// The window's field editor whose cursor this page coloured, and the colour that it had before.
    @State private var cursorWas: (editor: NSTextView, colour: NSColor)?

    private var agentName: String? { ManagerName.agentName(name) }

    var body: some View {
        let wrong = !name.isEmpty && agentName == nil
        VStack(alignment: .leading, spacing: 0) {
            Text("Manager name").font(SignalMetrics.labelFont).foregroundStyle(SignalColors.muted).padding(.bottom, 9)
            HStack(spacing: 12) {
                AgentGlyph(name: agentName ?? ManagerName.fallback, size: SignalMetrics.fieldMark, dot: false)
                    .environment(\.glyphTeam, [agentName ?? ManagerName.fallback])
                TextField(text: $name, prompt: Text(verbatim: "")) { Text("Name") }
                    .textFieldStyle(.plain).font(SignalMetrics.fieldFont).foregroundStyle(SignalColors.ink)
                    .focusEffectDisabled()
                    .fieldPlaceholder(String(l10n: "Name"), shows: name.isEmpty)
                    .focused($focused)
                    .onSubmit { if agentName != nil { go() } }
                    .accessibilityIdentifier("first-run-manager-name")
            }
            .padding(.horizontal, 15)
            .frame(height: SignalMetrics.fieldHeight)
            .background(SignalColors.fill, in: RoundedRectangle(cornerRadius: SignalMetrics.buttonRadius))
            .overlay {
                RoundedRectangle(cornerRadius: SignalMetrics.buttonRadius)
                    .strokeBorder(wrong ? Color.orange : focused ? SignalColors.field : SignalColors.line,
                                  lineWidth: 1.5)
            }
            // the soft ring around the field that has the cursor, outside its edge
            .overlay {
                if focused && !wrong {
                    RoundedRectangle(cornerRadius: SignalMetrics.buttonRadius + 3)
                        .strokeBorder(SignalColors.fieldRing, lineWidth: 3).padding(-3)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            // Continue keeps its room while it does not show, so that the page does not move while he types.
            Button { go() } label: { SignalButtonLabel(title: String(l10n: "Continue"), symbol: "arrow.right") }
                .buttonStyle(SignalPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                .opacity(agentName == nil ? 0 : 1).disabled(agentName == nil).accessibilityHidden(agentName == nil)
                .accessibilityIdentifier("first-run-manager-continue")
                .padding(.top, SignalMetrics.under)
        }
        .background(WindowPlace.Reader(place: place))
        // Not after a front from outside, until the owner's click (`AppFront`): the page then takes no key. **The
        // cursor stands after the name, which is not selected**, as the still shows it: AppKit selects all of a field's
        // words when it takes the keys, so the cursor goes after them once the field editor of this form's own window
        // holds the name, looked for every 20 ms for up to a second, and not after the page went (the code readers of
        // 2 December 2026: a fixed 60 ms was too short on a busy Mac, and every window's field was moved).
        .onDisappear {
            if let was = cursorWas { was.editor.insertionPointColor = was.colour }
            cursorWas = nil
        }
        .task {
            guard !AppFront.holdsKeys else { return }
            focused = true
            for _ in 0..<50 {
                if let editor = place.window?.firstResponder as? NSTextView, editor.isFieldEditor,
                   editor.string == name {
                    editor.setSelectedRange(NSRange(location: (name as NSString).length, length: 0))
                    // the stills' light cursor; the window's one field editor serves its other fields too, so the
                    // colour goes back when the page goes
                    if cursorWas == nil { cursorWas = (editor, editor.insertionPointColor) }
                    editor.insertionPointColor = NSColor(SignalColors.cursor)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                // a sleep that ended as the page went comes back with no error: no step after the page's end, which
                // would colour the window's field editor with nothing to give its colour back
                guard !Task.isCancelled else { return }
            }
        }
    }
}

/// **The window that a view stands in**, for a step that must touch that window alone: the reader, a view that takes
/// no click, notes its window when it comes into one and when it leaves it.
final class WindowPlace {
    weak var window: NSWindow?

    struct Reader: NSViewRepresentable {
        let place: WindowPlace

        func makeNSView(context: Context) -> ReaderView { ReaderView(place: place) }
        func updateNSView(_ view: ReaderView, context: Context) {}
    }

    final class ReaderView: NSView {
        let place: WindowPlace

        init(place: WindowPlace) {
            self.place = place
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            place.window = window
        }
    }
}

// MARK: - The manager's AI provider

/// **The two providers as one list**: each row its provider's own logo, its name and the account it uses, and a
/// chevron; the provider that the owner chose the last time on this Mac has the check mark in its place. A press on a
/// row is the way on, as the first run's cards of 16 November 2026 were (`ProviderCard`).
struct SignalProviderList: View {
    let marked: String?
    let choose: (String) -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    /// The account that each provider uses, in the preview's words.
    static func account(_ provider: String) -> String {
        provider == "codex" ? String(l10n: "Use your ChatGPT account") : String(l10n: "Use your Claude account")
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(FirstRunModel.aiChoices.enumerated()), id: \.offset) { index, provider in
                if index > 0 { Rectangle().fill(SignalColors.line).frame(height: 1) }
                Button { choose(provider) } label: { row(provider) }
                    .buttonStyle(SignalRowButtonStyle())
                    .accessibilityIdentifier("first-run-ai-\(provider)")
            }
        }
        .background(SignalColors.fill, in: RoundedRectangle(cornerRadius: SignalMetrics.listRadius))
        .clipShape(RoundedRectangle(cornerRadius: SignalMetrics.listRadius))
        .overlay(RoundedRectangle(cornerRadius: SignalMetrics.listRadius)
            .strokeBorder(SignalColors.line, lineWidth: FleetStyle.edgeWidth(contrast)))
    }

    private func row(_ provider: String) -> some View {
        HStack(spacing: 15) {
            ProviderIcon(runtime: provider, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(providerName(provider)).font(.system(size: 17, weight: .semibold)).tracking(-0.35)
                    .foregroundStyle(SignalColors.ink)
                Text(Self.account(provider)).font(.system(size: 13.5)).foregroundStyle(SignalColors.faint)
            }
            Spacer(minLength: 8)
            if provider == marked {
                Image(systemName: "checkmark").font(IconMetrics.symbol(12, weight: .semibold))
                    .foregroundStyle(SignalColors.faint).accessibilityLabel("Now")
            } else {
                Image(systemName: "chevron.right").font(IconMetrics.symbol(13, weight: .medium))
                    .foregroundStyle(SignalColors.faint).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 17)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A row of a list that is a press: a soft fill under the pointer and a stronger one while pressed.
struct SignalRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovered = false

        var body: some View {
            configuration.label
                .background(Color.white.opacity(configuration.isPressed ? 0.07 : hovered ? 0.04 : 0))
                .onHover { hovered = $0 }
        }
    }
}

// MARK: - Your team’s servers

/// **"Your team’s servers" in the Signal look**: at the left its title, its line, the three steps as one control of
/// three parts, the step's two sentences and Continue; at the right the servers of the step, one under the other, each
/// with what runs on it ("Your setup"). The steps, their words and what Continue does are the page's own
/// (`FleetServersPage`, `ServersStep`, `ServersSketch`).
struct SignalServersPage: View {
    /// The manager's name in the hub, for its avatar and its name on its server.
    let manager: String
    /// The manager's name as the owner typed it.
    let shown: String
    @Binding var step: ServersStep
    let go: () -> Void

    var body: some View {
        GeometryReader { room in
            HStack(spacing: 0) {
                form.frame(width: (room.size.width * 0.51).rounded(), alignment: .leading)
                SignalServersMap(manager: manager, shown: shown, step: step)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SignalColors.map)
                    .overlay(alignment: .leading) { Rectangle().fill(SignalColors.line).frame(width: 1) }
            }
        }
    }

    /// The left part, 51 per cent of the window's width (the preview's `.night-setup.server`): the title, the three steps, the
    /// step's two sentences and Continue.
    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            SignalHead(title: String(l10n: "Your team’s servers"),
                       intro: String(l10n: "Fewer servers cost less. More servers keep your agents apart."))
            VStack(alignment: .leading, spacing: 0) {
                SignalSegments(step: $step)
                Text(step.fact).font(.system(size: 16, weight: .medium)).foregroundStyle(SignalColors.ink)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 20)
                Text(step.risk).font(SignalMetrics.noteFont).foregroundStyle(SignalColors.muted).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 400, minHeight: 42, alignment: .topLeading).padding(.top, 8)
                Button { go() } label: { SignalButtonLabel(title: String(l10n: "Continue"), symbol: "arrow.right") }
                    .buttonStyle(SignalPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("first-run-servers-continue")
                    .padding(.top, SignalMetrics.under)
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.top, 27)
        }
        .padding(.horizontal, 53)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// **The three steps as one control of three parts** ("1 server", "2 servers", "1 per agent"): the chosen part lifted,
/// a press on a part chooses it, and the arrow keys move the choice.
struct SignalSegments: View {
    @Binding var step: ServersStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ServersStep.allCases, id: \.self) { each in
                let chosen = each == step
                Button { choose(each) } label: {
                    Text(ServersSketch.words(each)).font(.system(size: 13, weight: chosen ? .semibold : .regular))
                        .foregroundStyle(chosen ? SignalColors.ink : SignalColors.muted)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background {
                            if chosen {
                                RoundedRectangle(cornerRadius: 6).fill(SignalColors.fill)
                                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityIdentifier("first-run-servers-\(each.rawValue)")
            }
        }
        .padding(3)
        .background(SignalColors.soft, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(SignalColors.line, lineWidth: 1))
        .focusable()
        .onKeyPress(.leftArrow) { move(-1) }
        .onKeyPress(.rightArrow) { move(1) }
    }

    private func choose(_ next: ServersStep) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { step = next }
    }

    private func move(_ by: Int) -> KeyPress.Result {
        let all = ServersStep.allCases
        guard let at = all.firstIndex(of: step), all.indices.contains(at + by) else { return .ignored }
        choose(all[at + by])
        return .handled
    }
}

/// **"Your setup"**: the servers of a step, one under the other with a line between them, each with its number and
/// what runs on it: the hub and its keys, the manager by its name and avatar, and the agents to come.
struct SignalServersMap: View {
    let manager: String
    let shown: String
    let step: ServersStep

    var body: some View {
        let servers = ServersSketch.servers(step)
        VStack(alignment: .leading, spacing: 0) {
            Text("Your setup").font(.system(size: 16, weight: .semibold)).foregroundStyle(SignalColors.ink)
                .padding(.bottom, 17)
            ForEach(Array(servers.enumerated()), id: \.offset) { index, parts in
                if index > 0 {
                    Rectangle().fill(SignalColors.faint.opacity(0.7)).frame(width: 1.5, height: 33)
                        .padding(.leading, 35)
                }
                rack(number: index + 1, parts: parts)
            }
        }
        .frame(maxWidth: 400)
        .padding(.horizontal, 40)
        .environment(\.glyphTeam, [manager])
        .accessibilityElement(children: .combine)
    }

    private func rack(number: Int, parts: [ServersSketch.Part]) -> some View {
        let next = parts.filter { $0 == .next }.count
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Image(systemName: "server.rack").font(IconMetrics.symbol(14)).accessibilityHidden(true)
                Text(String(l10n: "Server \(number)")).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(SignalColors.rackHead)
            ForEach(Array(parts.filter { $0 != .next }.enumerated()), id: \.offset) { _, part in
                HStack(spacing: 10) {
                    if part == .hub {
                        FounderizerMark(size: 24)
                        Text("Hub and keys")
                    } else {
                        AgentGlyph(name: manager, size: 24, dot: false)
                        Text(verbatim: shown)
                    }
                }
                .font(.system(size: 17, weight: .medium)).foregroundStyle(SignalColors.rackRow)
            }
            if next > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "person.2").font(IconMetrics.symbol(14)).frame(width: 24)
                        .accessibilityHidden(true)
                    Text(next > 1 || step != .each ? String(l10n: "Future agents") : String(l10n: "Future agent"))
                }
                .font(.system(size: 14)).foregroundStyle(SignalColors.rackHead)
            }
        }
        .padding(.horizontal, 19).padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SignalColors.rack, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(SignalColors.rackEdge, lineWidth: 1))
    }
}

// MARK: - Connect Tailscale

/// A quiet line under a button: what comes after the press.
struct SignalNote: View {
    let words: String

    var body: some View {
        Text(words).font(SignalMetrics.noteFont).foregroundStyle(SignalColors.faint)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 13)
    }
}

// MARK: - The setup prompt

/// **The one write of the setup prompt to the general pasteboard**: its clear and its write together, in this one
/// small function, where the pasteboard's guard of the artifacts' work goes. A test gives a pasteboard of its own, so
/// that it never takes what the owner copied.
@MainActor enum SetupPromptCopy {
    static var board: NSPasteboard = .general

    static func write(_ prompt: String) {
        board.clearContents()
        board.setString(prompt, forType: .string)
    }
}

/// **The prompt for the owner's own agent, in its box, and its copy**: the sentence, and the address on a line of its
/// own (`AgentPrompt.lines`), in the app's own words, never a monospaced font; under it "Copy again" with "Copied to
/// clipboard" once the welcome page's press put it there, or "Copy" before.
struct SignalPromptForm: View {
    let copied: Bool
    let copy: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.signalAccent) private var accent

    var body: some View {
        let lines = AgentPrompt.lines(AgentPrompt.shown)
        let parts = lines.split(separator: "\n", maxSplits: 1).map(String.init)
        VStack(alignment: .leading, spacing: 0) {
            // The preview's `.quote`: 18 points round its words, which have lines of 1.53 of their size, with half
            // the leading over and under each line; SwiftUI's lines have none, so the box takes it in its own room
            // (the design reader of 2 December 2026: the box was 96.5 points high, the still's 108.5).
            VStack(alignment: .leading, spacing: 12.5) {
                Text(verbatim: parts.first ?? lines).font(.system(size: 16)).foregroundStyle(SignalColors.ink)
                    .lineSpacing(5)
                if parts.count > 1 {
                    Text(verbatim: parts[1]).font(.system(size: 14)).foregroundStyle(accent)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 19).padding(.top, 22.5).padding(.bottom, 20)
            .background(SignalColors.fill, in: RoundedRectangle(cornerRadius: SignalMetrics.boxRadius))
            .overlay(RoundedRectangle(cornerRadius: SignalMetrics.boxRadius)
                .strokeBorder(SignalColors.line, lineWidth: FleetStyle.edgeWidth(contrast)))
            .accessibilityIdentifier("first-run-prompt")
            HStack(spacing: 15) {
                Button { copy() } label: {
                    SignalButtonLabel(title: copied ? String(l10n: "Copy again") : String(l10n: "Copy"),
                                      symbol: "doc.on.doc")
                }
                .buttonStyle(SignalPrimaryButtonStyle())
                .accessibilityIdentifier("first-run-prompt-copy")
                if copied {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark").font(IconMetrics.symbol(12, weight: .medium))
                            .accessibilityHidden(true)
                        Text("Copied to clipboard")
                    }
                    .font(.system(size: 13)).foregroundStyle(SignalColors.faint)
                }
            }
            .padding(.top, 17)
        }
    }
}

// MARK: - Adding an agent

/// **"Adding <agent>" as a page of its own**: the bar with Back, and the product's mark and name, over its line, as on
/// the first run's pages, on the stills' ground, and the new agent with its name under it. **Back leaves the page while
/// the add goes on** (the owner's "Back, as designed" of 2 December 2026, to the still `signal-add.png`): it does what
/// the wizard's × did here (`leave`, `FleetStore.closeWizard`), and the add is never stopped from here. Esc is Back's,
/// and the wizard's × does not show on this page (`SetupCloseHides`). Add agent fills the window under the band of the
/// window's buttons (`FleetView.addingWizard`): the page reaches up into that band, so that its bar stands where the
/// first run's does.
struct SignalAddingPage: View {
    let agent: String
    let title: String
    let begins: Bool
    /// Back's press: the wizard closes, as its × did, and what runs goes on.
    let leave: () -> Void

    var body: some View {
        SignalPage(bar: true) {
            SetupBack(action: leave).keyboardShortcut(.cancelAction).accessibilityIdentifier("adding-back")
        } content: {
            SignalAdding(agent: agent, title: title, begins: begins).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.top, -FleetSpace.lights)
        .preference(key: SetupCloseHides.self, value: true)
    }
}

/// **"Adding <agent>" in the Signal look**: only the new agent, which makes itself in place in about 12 seconds (the
/// owner, 29 November 2026: "When adding an agent, show only that agent, working in place", and "Show the new agent
/// being created in place, like the current Mac animation, in about 12 seconds"), and its name under it at 40 points,
/// semibold with the preview's -1.6 between its letters (`.adding-view h1`), white, with a light that passes while it
/// works. The page goes on when the work of the add is done, also in the middle of the making, and never waits for
/// it: `onEnd` changes nothing.
struct SignalAdding: View {
    /// The new agent's name in the hub, which gives its avatar.
    let agent: String
    /// "Adding <name>".
    let title: String
    /// **His press on Add agent: a new making of the agent starts now**; false for the agent's own "Adding" page after
    /// it, whose making goes on from where Add agent's stood (`AvatarCreation`'s `startedAt`), so the new agent does not
    /// make itself a second time when the window changes page.
    let begins: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// When the making of each agent began on Add agent, in this run of the app.
    @MainActor static var began: [String: Date] = [:]

    var body: some View {
        VStack(spacing: 0) {
            AvatarCreation(name: agent, size: SignalMetrics.adding, startedAt: begins ? nil : Self.began[agent],
                           onEnd: {})
                .onAppear { if begins { Self.began[agent] = Date() } }
                .frame(width: SignalMetrics.adding, height: SignalMetrics.addingBand)
            Group {
                if reduceMotion {
                    Text(title).font(.system(size: SignalMetrics.addingTitle, weight: .semibold))
                        .tracking(SignalMetrics.titleTracking).foregroundStyle(SignalColors.ink)
                } else {
                    ShimmeringWords(text: title,
                                    font: .systemFont(ofSize: SignalMetrics.addingTitle, weight: .semibold),
                                    base: NSColor(SignalColors.addingWords), light: NSColor(SignalColors.addingLight),
                                    kern: SignalMetrics.titleTracking)
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityAddTraits(.isHeader)
        }
        .padding(.bottom, 58)
        .frame(maxWidth: .infinity)
    }
}
