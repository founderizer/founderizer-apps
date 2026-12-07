import AppKit
import FleetCore
import SwiftUI

/// **Where he stands on each card with steps** (owner feature `need_steps`, owner API 1.404; the owner's "B: steps" and
/// his "Yes, build it" of 28 November 2026 to the pictures of the other places; design section 5): the indexes of the
/// options that he pressed, one for each question that went on, so the question at hand is the one after them. In memory
/// only, as a card's unsent message under it (`NeedAnswerBox.clarifyDrafts`), and one for each card in every place that
/// draws it: Needs you, the agent's chat and the card's own window show the same question.
///
/// **By the hub, its database (`db`, which a restore changes) and the card's id, never by anything that his writes
/// change** (App shell's read of 28 November 2026): his answer to another card or a saved key must not take him back
/// to the first question. A card never changes in place (`replaces` makes a new id), so the presses of a card go when
/// it closes or leaves, and a list that its questions do not take is none.
@MainActor @Observable final class CardQuestions {
    static let shared = CardQuestions()

    /// The indexes that he pressed on each card, by `key`.
    private(set) var pressed: [String: [Int]] = [:]
    /// **His words in Your answer at a later question of each card**, by `key`, in memory only. The field at the first
    /// question is the store's kept draft (`FleetStore.answers`), which a press that goes on empties; a later
    /// question's words are never kept on the disk, so after a restart the card begins at its first question with no
    /// words of a later one (the PC's readers, 28 November 2026). A press that goes on or goes back empties them in the
    /// same change as the press (`set`): his words at one question never stand at another.
    private(set) var words: [String: String] = [:]

    /// The card's key: the hub, its database and the card's id; nil while the store has no reading.
    static func key(_ need: Int, in store: FleetStore) -> String? {
        guard let database = store.state?.db else { return nil }
        return "\(store.hub.absoluteString) \(database) \(need)"
    }

    /// **The questions of `need` and where he stands**, or nil for a card that asks none (`OwnerNeed.questions`) or that
    /// is not open.
    func at(_ need: OwnerNeed, in store: FleetStore) -> QuestionsAt? {
        guard need.isOpen, let questions = need.questions, let key = Self.key(need.id, in: store) else { return nil }
        let kept = pressed[key] ?? []
        return QuestionsAt(questions: questions, pressed: need.pressedSoFar(kept) ? kept : [])
    }

    /// He stands after `now` on `need`: a press that went on, or a press of a done mark that went back. The presses of
    /// the cards of this hub and database that closed or left go with it.
    func set(_ now: [Int], on need: OwnerNeed, in store: FleetStore) {
        guard let key = Self.key(need.id, in: store), let database = store.state?.db else { return }
        let here = "\(store.hub.absoluteString) \(database) "
        let open = Set(store.openNeeds.map { here + String($0.id) })
        pressed = pressed.filter { !$0.key.hasPrefix(here) || open.contains($0.key) }
        words = words.filter { !$0.key.hasPrefix(here) || open.contains($0.key) }
        pressed[key] = now.isEmpty ? nil : now
        words[key] = nil
    }

    /// His words at the later question at hand of `need` (`words`), or "".
    func words(of need: OwnerNeed, in store: FleetStore) -> String {
        Self.key(need.id, in: store).flatMap { words[$0] } ?? ""
    }

    /// He writes at the later question at hand of `need`.
    func setWords(_ now: String, of need: OwnerNeed, in store: FleetStore) {
        guard let key = Self.key(need.id, in: store) else { return }
        words[key] = now.isEmpty ? nil : now
    }

    /// Clears all in-memory step-2+ answer words for `store`'s hub (CLI-03: HTTP 422 secret scrubbing).
    func clearWords(in store: FleetStore) {
        let prefix = "\(store.hub.absoluteString) "
        words = words.filter { !$0.key.hasPrefix(prefix) }
    }
}

/// The questions of one card with steps, and the indexes that he pressed (`CardQuestions`).
struct QuestionsAt: Equatable {
    let questions: [NeedQuestion]
    let pressed: [Int]
    /// The question at hand: the one after those that he pressed.
    var index: Int { pressed.count }
    var current: NeedQuestion { questions[index] }
    /// At the first question, which has the card's title, its words, Details and Needs clarification.
    var first: Bool { index == 0 }
    /// What the title says at a later question: its question; nil at the first, whose question is the card's title.
    var later: String? { first ? nil : current.question ?? current.label }
}

/// **The marks of a card with steps, over its title** (the owner's "B: steps" of 28 November 2026 to picture B, and
/// his "Yes, build it" of the same day to the pictures of the chat's card and of the card's own window): a dot and a
/// word for each question, the label that the agent gave it. The mark at hand has the words' colour and a clearer edge;
/// a done mark's dot is green, and its press goes back to its question (`back`), which drops the answers after it; a
/// later mark is not enabled. On Needs you the marks stand in the middle under the line of who asks, at the step's 13
/// points; in a chat and in the card's own window at the leading edge, at the card's 12.
///
/// VoiceOver: each mark is a button with its word, before the title; a done mark's value is "Done", the mark at hand is
/// selected, and a later one is not enabled. No count is said.
struct QuestionMarks: View {
    let need: Int
    let at: QuestionsAt
    /// On Needs you (`NeedStep`): the step's size. Else the card's.
    var onStep = false
    /// A press of a done mark: the question to go back to.
    let back: (Int) -> Void

    /// The picture's measures: a dot of 8 with a 1.5 ring, 6 between the dot and the word and between two marks, and
    /// the capsule's room around them, 10 by 3 on Needs you and 9 by 2 on a card.
    private static let dot: CGFloat = 8, ring: CGFloat = 1.5, gap: CGFloat = 6

    var body: some View {
        // in the middle on Needs you, at the leading edge on a card; a mark that does not fit starts a row under it
        MarkRows(spacing: Self.gap, centred: onStep) {
            ForEach(Array(at.questions.enumerated()), id: \.offset) { index, question in
                mark(index, label: question.label)
            }
        }
    }

    private func mark(_ index: Int, label: String) -> some View {
        let done = index < at.index, here = index == at.index
        return Button { if done { back(index) } } label: {
            HStack(spacing: Self.gap) {
                ZStack {
                    if done {
                        Circle().fill(Color.green)
                    } else {
                        Circle().strokeBorder(.foreground, lineWidth: Self.ring)
                    }
                }
                .frame(width: Self.dot, height: Self.dot)
                Text(verbatim: label).lineLimit(1)
            }
            .font(onStep ? FormMetrics.text : FormMetrics.detail)
            .padding(.horizontal, onStep ? 10 : 9).padding(.vertical, onStep ? 3 : 2)
            .foregroundStyle(here ? FleetStyle.text : FleetStyle.muted)
            .overlay(Capsule().strokeBorder(FleetStyle.hairline(here ? 0.4 : 0.13), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(MarkPress())
        .disabled(index > at.index)
        // the hand only where a press goes back
        .pointerStyle(done ? .link : nil)
        .accessibilityValue(done ? "Done" : "")
        .accessibilityAddTraits(here ? .isSelected : [])
        .accessibilityIdentifier("need-question-\(need)-\(index)")
    }

    /// A mark's press: dimmer while it is pressed, and a later mark at 0.55, as the picture draws them.
    private struct MarkPress: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }

        private struct Look: View {
            let configuration: ButtonStyleConfiguration
            @Environment(\.isEnabled) private var isEnabled
            var body: some View {
                configuration.label.opacity(!isEnabled ? 0.55 : configuration.isPressed ? 0.7 : 1)
            }
        }
    }
}

/// The marks in rows: as many on a row as its width takes, in its middle or from its leading edge, as wide as the widest
/// row, so the marks take no more room than they need.
private struct MarkRows: Layout {
    let spacing: CGFloat
    let centred: Bool

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[(index: Int, size: CGSize)]] {
        var rows: [[(index: Int, size: CGSize)]] = [[]], used: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].isEmpty, used + spacing + size.width > width { rows.append([]); used = 0 }
            used += (rows[rows.count - 1].isEmpty ? 0 : spacing) + size.width
            rows[rows.count - 1].append((index, size))
        }
        return rows
    }

    private func width(of row: [(index: Int, size: CGSize)]) -> CGFloat {
        max(row.reduce(-spacing) { $0 + spacing + $1.size.width }, 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        let high = rows.reduce(-spacing) { $0 + spacing + ($1.map(\.size.height).max() ?? 0) }
        return CGSize(width: rows.map(width(of:)).max() ?? 0, height: max(high, 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            let high = row.map(\.size.height).max() ?? 0
            var x = centred ? bounds.midX - width(of: row) / 2 : bounds.minX
            for item in row {
                subviews[item.index].place(at: CGPoint(x: x, y: y + (high - item.size.height) / 2), proposal: .unspecified)
                x += item.size.width + spacing
            }
            y += high + spacing
        }
    }
}
