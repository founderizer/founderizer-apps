import Foundation

/// **The mark of an answered card, in the place of its check** (owner feature `need_marks`, owner API 1.280; the
/// owner, 21 November 2026, of three cards that he answered in the manager's chat: "shouldn't we show somehow that they
/// are being done? nothing moved on the left sidebar and the cards just remained with a check", and his "Yes, as
/// drawn" to its looks): the check while nothing runs that the hub knows, the turning green mark of work while a
/// record proves that work runs, the red mark of work that ended with no success, and **the orange mark of a task that
/// needs him**: his "Orange mark" of 21 November 2026, in the record of "Card reply status" ("The same orange mark as
/// the task's own row, which means 'needs you' everywhere in the app"), so where the task's row is orange the card is
/// orange, with the row's own symbol and words, and the two never disagree. A task whose row is muted (queued, parked)
/// is the check with its state word (the area Needs-you and the manager, 21 November 2026), and **his own pause is the
/// row's pause mark, gray** (his "Gray pause, as the row (Recommended)", 21 November 2026). It moves only on such a record,
/// and it ends when that record ends. Its words are behind the mark only: on hover, and for VoiceOver.
public enum AnsweredMark: Sendable, Equatable {
    /// Done, or nothing runs that the hub knows: the check, as before. For a task that waits, its state word.
    case done(words: String)
    /// Work runs now: the turning green mark (at rest, green, with Reduce Motion). For the task that his answer lets go
    /// on, its agent and its title too, which `words` joins ("<Role> · <title>"); nil for a team card's plan.
    case working(words: String, agent: String?, title: String?)
    /// The work ended with no success: the red mark.
    case failed(words: String)
    /// The task's row is orange: its own mark (`symbol`), orange, with the row's words.
    case attention(symbol: String, words: String)
    /// His own pause holds the task: the row's own mark (`symbol`), gray as the row draws it, with the row's words.
    case paused(symbol: String, words: String)

    /// `ui_features` of a hub that gives an item's `team_state`, `team_reason` and `task`.
    public static let feature = "need_marks"

    /// What the pointer and VoiceOver read for the mark.
    public var words: String {
        switch self {
        case .done(let words), .working(let words, _, _), .failed(let words), .attention(_, let words),
             .paused(_, let words): words
        }
    }
}

extension OwnerNeed {
    /// **The mark of this card once he answered it with an option** (`AnsweredMark`), from the reading that holds it,
    /// the Mac's or the iPhone's (`FleetSummary`):
    /// - a team card says where its plan stands: the hub makes it ("The hub makes the change"), made ("Changed"), or
    ///   not made (the hub's own sentences);
    /// - Give that he pressed is made with his answer ("Given");
    /// - the task that his answer lets go on (a question's, a door card's or a take-over's): work now by its own mark
    ///   turns (`FleetTask.mark`), a result that the Tasks board badges red is the red mark, a checked result is the
    ///   check ("Done"), a task whose row is orange (`FleetTask.tint`) is that orange mark with the row's words, and a
    ///   task whose row is muted, or whose result waits for its check, is the check with its state word;
    /// - else, and on a hub before the feature, and for a task that the reading does not hold: the check, and the
    ///   agent that raised it has his answer.
    /// A card that he answered in words keeps no mark, and the key card and the Run card keep their own: the card
    /// decides those, as it did for the check.
    ///
    /// `names` is the book of roles that the words name each agent by: the app gives its one book
    /// (`AgentNames.shared`). It has no default, so a call that forgets it does not build: a check gives a book of its
    /// own, because the stores of other checks fill the app's book while the checks run side by side (App shell, 29
    /// November 2026: "Fleet Manager has your answer" came out as "Manager has your answer" by timing).
    public func answeredMark(in state: (any FleetSummary)?, names: AgentNames) -> AnsweredMark {
        answeredMark(in: state, names: names) { id in state?.tasks.first { $0.id == id } }
    }

    /// The same, with its task found by `found` in place of a search of every task of the reading (the Mac's index of
    /// a reading's tasks, `FleetStore.answered(_:)`).
    public func answeredMark(in state: (any FleetSummary)?, names: AgentNames,
                             found taskOf: (Int) -> FleetTask?) -> AnsweredMark {
        let received = AnsweredMark.done(words: String(l10n: "\(names.label(by)) has your answer"))
        guard let state, state.ui_features?.contains(AnsweredMark.feature) == true else { return received }
        switch team_state {
        case "making": return .working(words: String(l10n: "The hub makes the change"), agent: nil, title: nil)
        case "not_made": return .failed(words: team_reason ?? "")
        case "made": return .done(words: String(l10n: "Changed"))
        default: break
        }
        if give != nil, chosen == 0 { return .done(words: String(l10n: "Given")) }
        guard let task, let found = taskOf(task) else { return received }
        let mark = found.mark(in: state)
        switch found.tint(in: state) {
        case .failed: return .failed(words: found.failedResult ?? mark.words)
        case .checked: return .done(words: String(l10n: "Done"))
        case .attention: return .attention(symbol: mark.symbol, words: mark.words)
        default: break
        }
        if mark.inWork {
            return .working(words: "\(names.label(found.owner)) · \(found.title)", agent: found.owner, title: found.title)
        }
        // his own pause, which the hub confirmed: the row's mark of it, gray. The hub writes a hold "requested", then
        // "stopped" once its stop is confirmed (or "not_confirmed", orange), then "released"; "paused" is only its word
        // in a message (App shell, 21 November 2026: the mark never showed on a real hub)
        if state.holds?.contains(where: { $0.task == found.id && $0.kind == "pause" && $0.state == "stopped" }) == true {
            return .paused(symbol: mark.symbol, words: mark.words)
        }
        return .done(words: mark.words)
    }
}

