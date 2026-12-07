import AppKit
import CoreText
import FleetCore
import FleetMark
import SwiftUI

/// **The first page of the first run, in the look "Signal"** (the owner's "yes great! we need to implement this" of 29
/// November 2026, to `founderizer-plans/macos-onboarding-designs-2026-11-29/signal-motion/`, and his words of that day:
/// "Arrange many agents in a regular grid on the welcome screen. Give each its own personality.", "Keep the agents in
/// place. Their eyes follow the cursor and their expressions change naturally.", "Use stronger colors like the provided
/// avatar reference.", and "Show 'Copy a setup prompt' as a setup option alongside 'Set it up yourself'"). Before it,
/// the page of 14 November 2026: a team on an arc whose one sequence played once.
///
/// Forty avatars in four rows of ten, each its own shape and eyes, their bodies in place, their eyes after the pointer,
/// each with its own blinks and habits (`AvatarGrid`). Under them a line, the title at the left, and at the right one
/// sentence and the two ways, two cards of one size and one weight: "Set it up yourself", to the first run's next page,
/// and "Copy a setup prompt", which copies the prompt for the owner's own agent and shows it (`PastePage`). The second
/// way names the programs that this Mac has (`AgentPrograms`) and shows no program's logo; with neither program on this
/// Mac it is not there, and its place stays empty. Under Reduce Motion the avatars blink and nothing else moves.
///
/// **The page fits its window with no scroll**: the grid is the preview's in a window of 1,184 × 740, a little larger
/// in a larger one, and smaller in a narrower or a lower one.
struct WelcomePage: View {
    let programs: Set<AgentPrograms.Program>
    let setUp: () -> Void
    let letAgent: () -> Void

    /// **The grid's colours: the eight bold colours of the approved preview, by the preview's place of each avatar**
    /// (`bold`). The owner, 29 November 2026: "no of course we need to use the bold colors I approved everywhere! we
    /// could even have more colors", so an agent's own avatar takes its bold colour from the renderer too.
    static let palette = AvatarPalette.decorative(bold)

    /// The preview's eight colours (`round11.js`, `PAL`), sampled from the owner's reference.
    private static let pigments: [String: Color] = [
        "orange": hex(0xF9670F), "green": hex(0x14C371), "violet": hex(0x905AFB), "blue": hex(0x1A84FC),
        "pink": hex(0xFB3499), "teal": hex(0x14B8A3), "amber": hex(0xFFB83F), "coral": hex(0xFF6B59),
    ]
    /// The colour of each place of the grid, row by row, as the preview has them (`round11.js`, `rows`).
    static let bold: [Color] = [
        "orange", "blue", "violet", "green", "amber", "pink", "teal", "orange", "blue", "violet",
        "violet", "green", "pink", "blue", "coral", "teal", "violet", "amber", "green", "pink",
        "teal", "orange", "blue", "amber", "violet", "green", "pink", "blue", "coral", "teal",
        "pink", "violet", "green", "orange", "teal", "blue", "amber", "green", "violet", "orange",
    ].map { pigments[$0] ?? .white }

    /// **Forty avatars that are nobody's, in four rows of ten**: the avatars of the set that the preview puts in each
    /// place (`round11.js`, `rows`), each a number (`AvatarGrid` takes a number as that avatar of the set).
    static let seeds = [
        15, 9, 1, 23, 13, 20, 3, 7, 18, 24,
        16, 21, 29, 4, 10, 25, 12, 31, 5, 19,
        28, 14, 6, 32, 22, 0, 34, 11, 36, 26,
        37, 2, 27, 35, 33, 38, 8, 39, 17, 30,
    ].map(String.init)
    static let columns = 10

    /// The preview's measures: avatars of 80 in a band of 397, 13 to the line, 37 to the words, the title at 67.
    private static let avatar: CGFloat = 80, band: CGFloat = 397, side: CGFloat = 48, gap: CGFloat = 54
    private static let titleSize: CGFloat = 67
    /// The top row of the brand and the window's buttons: the grid starts under it, 55 points down in the preview.
    private static let topRow: CGFloat = 54
    /// The share of the room over the page that stands above the grid: the preview's window of 740 leaves 142 points
    /// over the page's 598, and puts 55 of them above the grid (`.night-cover-art`, top 55), so its line is at 465.
    private static let above: CGFloat = 55 / 142

    var body: some View {
        GeometryReader { room in
            let width = max(0, min(room.size.width, SignalMetrics.width) - 2 * Self.side)
            let scale = Self.scale(room.size)
            let block = Self.band * scale + 13 + 1 + 37 + 150
            ZStack(alignment: .topLeading) {
                // The top row: the product's mark and name after the window's buttons, on one line with them.
                SignalBrand(mark: 23, font: .system(size: 18, weight: .semibold))
                    .frame(height: Self.topRow).padding(.leading, 104)
                    .windowButtonsCentred(onBarOfHeight: Self.topRow, leading: SignalMetrics.buttonsLeading)
                VStack(spacing: 0) {
                    AvatarGrid(seeds: Self.seeds, columns: Self.columns, size: Self.avatar * scale,
                               palette: Self.palette)
                        .frame(height: Self.band * scale)
                    Rectangle().fill(SignalColors.cover).frame(width: width, height: 1).padding(.top, 13)
                    HStack(alignment: .top, spacing: Self.gap) {
                        // 7.5 points up: the preview's `line-height: 1.02` takes the title's first line up by its
                        // negative half-leading, and SwiftUI's exact line height does not (the design reader of 2
                        // December 2026: cap tops 522.5 against the still's 515); the line and the aside stay
                        title.frame(width: max(0, (width - Self.gap) * 1.18 / 2.18).rounded(), alignment: .topLeading)
                            .padding(.top, -7.5)
                        aside.frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .frame(width: width)
                    .padding(.top, 37)
                }
                .frame(width: room.size.width)
                .padding(.top, max(Self.topRow, (room.size.height - block) * Self.above))
            }
        }
    }

    /// One scale for the grid: 1 in the preview's window, up to 1.15 in a larger one, and less where the window is
    /// narrower than the grid or too low for the page with no scroll.
    static func scale(_ room: CGSize) -> CGFloat {
        // the grid's ten places and nine gaps of 0.364 of a place (`AvatarGrid`)
        let wide = (min(room.width, SignalMetrics.width * 1.15) - 2 * 61) / (avatar * (10 + 9 * 0.364))
        let high = (room.height - topRow - 1 - 201 - 40) / band
        return max(0.45, min(1.15, wide, high))
    }

    /// **The title, at 67 points, in two lines as the preview breaks them**: the words of the page's title that
    /// `setup_state` gives and that the owner's own agent names (`OwnerGuide`), with the preview's full stop, in a
    /// width that ends its first line after "team", and the preview's 68 points from line to line.
    private var title: some View {
        Text(verbatim: String(l10n: "Your own team of AI agents") + ".")
            .font(.system(size: Self.titleSize, weight: .semibold)).tracking(-2.25)
            .modifier(LinePitch(size: Self.titleSize, weight: .semibold, pitch: Self.titleSize * 1.02))
            .foregroundStyle(SignalColors.ink).minimumScaleFactor(0.6)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: Self.titleWidth, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    /// The width of the title's lines: "Your own team" fits and "Your own team of" does not (measured in the page's
    /// picture of 29 November 2026: 475 points).
    private static let titleWidth: CGFloat = 450

    /// **The preview's pitch from line to line** (`.night-title`, `line-height: 1.02`), where the font's own lines
    /// stand about 80 points apart at 67 (the readers' measure of 2 December 2026: 78 in the page's picture, 68 in the
    /// still). macOS 26 sets the pitch itself; an older macOS takes it as a share of the font's own line height.
    private struct LinePitch: ViewModifier {
        let size: CGFloat, weight: NSFont.Weight, pitch: CGFloat

        @ViewBuilder func body(content: Content) -> some View {
            if #available(macOS 26.0, *) {
                content.lineHeight(.exact(points: pitch))
            } else {
                let font = NSFont.systemFont(ofSize: size, weight: weight)
                content.environment(\._lineHeightMultiple, pitch / (font.ascender - font.descender + font.leading))
            }
        }
    }

    /// The sentence and the two ways, at one size and one weight.
    private var aside: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Start with a manager. Add agents to draft emails and prepare quotes.")
                .font(.system(size: 18)).tracking(-0.33).foregroundStyle(SignalColors.aside).lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420, alignment: .leading)
            HStack(alignment: .top, spacing: 10) {
                WelcomeWay(title: String(l10n: "Set it up yourself"), line: String(l10n: "Step by step in this app"),
                           symbol: "arrow.right", choose: setUp)
                    .accessibilityIdentifier("first-run-welcome-self")
                if let names = AgentPrograms.names(programs) {
                    WelcomeWay(title: String(l10n: "Copy a setup prompt"), line: String(l10n: "For \(names)"),
                               symbol: "doc.on.doc", choose: letAgent)
                        .accessibilityIdentifier("first-run-welcome-agent")
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
            // The row is as high as its taller card, and both cards take that height. 21 points under the sentence, as
            // the preview's `.setup-choices`, and 6 more for the half-leading of the sentence's CSS lines of 26.6
            // points, which SwiftUI's lines do not have (the design reader of 2 December 2026: card titles 590.5
            // against the still's 596.5).
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 21 + 6)
        }
    }

    private static func hex(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }
}

/// **One way of the welcome page, as a card**: its name and its symbol on the first line, its line under them.
private struct WelcomeWay: View {
    let title: String
    let line: String
    let symbol: String
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(title).font(.system(size: 16, weight: .semibold)).tracking(-0.25)
                        .foregroundStyle(SignalColors.ink)
                    Spacer(minLength: 0)
                    Image(systemName: symbol).font(IconMetrics.symbol(13, weight: .medium))
                        .foregroundStyle(SignalColors.ink).accessibilityHidden(true)
                }
                Text(line).font(.system(size: 13.5)).foregroundStyle(SignalColors.cardLine)
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 75, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(WelcomeWayStyle())
        .frame(maxWidth: .infinity)
    }
}

/// The card of a way: a fill a little over the canvas and a clear edge, lighter under the pointer, darker pressed.
private struct WelcomeWayStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Card(configuration: configuration) }

    private struct Card: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: SignalMetrics.boxRadius)
            configuration.label
                .background(shape.fill(configuration.isPressed ? SignalColors.cardPressed
                                       : hovered ? SignalColors.cardHover : SignalColors.card))
                .overlay(shape.strokeBorder(hovered ? SignalColors.cardHoverEdge : SignalColors.cardEdge, lineWidth: 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                .onHover { hovered = $0 }
        }
    }
}

/// **The page after the press on the second way**: the manager over the line, the title "Your setup prompt" with the
/// line "Paste it into Claude Code or Codex." (the programs on this Mac), and the prompt in its box with its copy
/// (`SignalPromptForm`). What is copied is the prompt on one line (`AgentPrompt.shown`), by the one write of the prompt
/// (`SetupPromptCopy`).
struct PastePage: View {
    let programs: Set<AgentPrograms.Program>
    /// The manager's name in the hub, for its avatar.
    let manager: String
    let copied: Bool
    let copy: () -> Void

    var body: some View {
        SignalArtPage(manager: manager, title: AgentPrograms.pasteTitle, intro: AgentPrograms.pasteLine(programs)) {
            SignalPromptForm(copied: copied, copy: copy)
        }
    }
}
