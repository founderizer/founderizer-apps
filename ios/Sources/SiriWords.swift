import FleetCore
import Foundation

/// One line of Siri's card for "What needs me" (element 9, as drawn): the item's title, and under it its agent and how
/// it is answered ("Manager · say “Move it” or “Wait”", "Studio · on your iPhone").
struct SiriLine: Equatable, Sendable {
    let title: String
    let small: String
}

/// **What Siri says** (element 9; the owner's yes of 25 November 2026, and D7: short spoken replies). Every line that
/// names an agent takes the book of names (`AgentNames`), so that a check gives its own. The talk's own lines are
/// used where the words are the same (`TalkWords`).
enum SiriWords {

    // MARK: The phone's lines

    static var noHub: String { String(l10n: "Open Founderizer to add this phone first.") }
    static var noKey: String { String(l10n: "This phone could not read its key. Open Founderizer.") }
    /// A write that got no answer: it may have arrived, so it is not sent again by itself.
    static var lost: String { String(l10n: "Your hub did not answer. Open Founderizer to see whether it went.") }
    static var whichAgent: String { String(l10n: "Which agent?") }
    static var whatToSay: String { String(l10n: "What do you want to say?") }
    static var whatWork: String { String(l10n: "What is the work?") }
    static var noAgent: String { String(l10n: "There is no agent of that name.") }
    static var noReply: String { String(l10n: "There is no new reply.") }
    static var noVoice: String { String(l10n: "None of them takes a spoken answer. They wait for you in Needs you.") }
    static var nothing: String { sentence(String(l10n: "Nothing needs you")) }
    static var notSent: String { sentence(TalkWords.notSent) }
    /// The last words of "What needs me" when an item takes a spoken answer: where the answer goes.
    static var toAnswer: String { String(l10n: "To answer one, say “Answer Founderizer”.") }
    static var onPhone: String { String(l10n: "on your iPhone") }
    /// A card that was answered, or went away, while Siri asked (`SiriHub.answer`).
    static var answered: String { String(l10n: "Already answered.") }
    /// The hub, or the card, is not the one that Siri read back any more: nothing goes.
    static var changed: String { String(l10n: "Not sent: it changed on the hub while Siri asked.") }
    /// "Talk to Founderizer" while something stands over the app's pages (`SiriApp.openTalk`).
    static var closeFirst: String { String(l10n: "Close what is open in Founderizer, then ask again.") }

    // MARK: What needs me

    static func count(_ count: Int) -> String {
        count == 1 ? String(l10n: "1 thing needs you.") : String(l10n: "\(count) things need you.")
    }

    /// **"What needs me"**, counted as the Needs you tab counts (`MobileStore.needsYouCount`): the open items and the
    /// tasks that only he can move. Each card with its agent: one that takes a spoken answer with its options, and every
    /// other one with "on your iPhone" (the never-list, a card whose `voice` is not true); each task with what waits, in
    /// the talk's words. `spoken`: all of it, for a voice with no screen; `shown`: what Siri says and shows beside the
    /// card's lines (element 9, as drawn): the count, and the next step when an item takes a spoken answer, because
    /// "say “Move it”" does nothing once the phrase has ended.
    static func needs(_ needs: [OwnerNeed], tasks: [MobileStore.OwnerTask] = [],
                      names: AgentNames = .shared) -> (spoken: String, shown: String, lines: [SiriLine]) {
        guard !needs.isEmpty || !tasks.isEmpty else { return (nothing, nothing, []) }
        let all = count(needs.count + tasks.count)
        var spoken = [all], lines: [SiriLine] = []
        for need in needs {
            let agent = names.label(need.by)
            let voice = VoiceNote.answersByVoice(need)
            let hint = voice ? (need.choices.isEmpty ? nil : say(need.choices)) : onPhone
            lines.append(SiriLine(title: need.shownTitle, small: [agent, hint].compactMap { $0 }.joined(separator: " · ")))
            spoken.append(sentence(String(l10n: "From \(agent): \(need.shownTitle)")))
            if let hint { spoken.append(sentence(hint.capitalizedFirst)) }
        }
        for task in tasks {
            lines.append(SiriLine(title: task.title,
                                  small: [task.owner.map(names.label), task.words].compactMap { $0 }.joined(separator: " · ")))
            spoken.append(sentence("\(task.title): \(task.words)"))
        }
        guard needs.contains(where: VoiceNote.answersByVoice) else { return (spoken.joined(separator: " "), all, lines) }
        spoken.append(toAnswer)
        return (spoken.joined(separator: " "), all + " " + toAnswer, lines)
    }

    /// "say “Move it” or “Wait”": a card's options, each in quotes, in the language of the app.
    static func say(_ options: [String]) -> String {
        let quoted = options.map { String(l10n: "“\($0)”") }
        let list = quoted.formatted(.list(type: .or).locale(Locale(identifier: TalkWords.appLanguage)))
        return String(l10n: "say \(list)")
    }

    // MARK: Answer, message, new work

    /// What Siri asks for an answer to a card: its title, also when it is the only one that takes a spoken answer, and
    /// its options when it has some.
    static func yourAnswer(_ need: OwnerNeed) -> String {
        let ask = String(l10n: "Your answer to “\(need.shownTitle)”?")
        return need.choices.isEmpty ? ask : ask + " " + sentence(say(need.choices).capitalizedFirst)
    }

    /// **The read-back of an answer names its card**: the agent, the card's title and his answer, so that he hears which
    /// card it goes to.
    static func answer(_ words: String, on need: OwnerNeed, names: AgentNames = .shared) -> String {
        String(l10n: "Answer \(names.label(need.by))'s question “\(need.shownTitle)” with “\(words)”?")
    }

    /// The read-back of a message, before the yes. New work is read back in the talk's own words (`TalkWords.work`).
    static func message(_ words: String, to agent: String, names: AgentNames = .shared) -> String {
        String(l10n: "Send to \(names.label(agent)): “\(words)”?")
    }

    /// What Siri says of a write: "Sent.", the key's line, the refusal, or that the hub did not answer.
    static func said(_ sent: TalkSent) -> String {
        switch sent {
        case .sent: TalkWords.sent
        case .key: TalkWords.key
        case .refused(let line): sentence(line)
        case .lost: lost
        }
    }

    // MARK: What is running, and the replies

    /// "What is running": each task that its agent works on now, by its agent and its title, as the talk says it.
    static func running(_ tasks: [TalkTask], names: AgentNames = .shared) -> String {
        sentence(TalkWords.running(tasks.filter(\.works), names: names))
    }

    /// **The replies that he has not read, newest first**: each one by its agent, as it reads aloud (`TalkWords.aloud`),
    /// cut at a sentence as the talk cuts a reply (`TalkWords.short`), so that all of them together are about as long
    /// as one reply of the talk (D7); then "More is in the chat." where a reply was cut, or more replies wait (`more`).
    /// `spoken`: the replies of which it says words; one with nothing to read aloud (code, a table, links) is not one.
    static func replies(_ replies: [SiriReply], more: Bool,
                        names: AgentNames = .shared) -> (words: String, spoken: [SiriReply]) {
        guard !replies.isEmpty else { return (noReply, []) }
        var cut = more
        var lines: [String] = [], spoken: [SiriReply] = []
        for reply in replies {
            let (words, shortened) = TalkWords.short(TalkWords.aloud(reply.text), most: TalkWords.most / replies.count)
            // (a reply that its chat did not give is the reading's preview, which the hub cuts)
            cut = cut || shortened || words.isEmpty || !reply.whole
            guard !words.isEmpty else { continue }
            lines.append(sentence("\(names.label(reply.agent)): \(words)"))
            spoken.append(reply)
        }
        if cut { lines.append(TalkWords.more) }
        return (lines.joined(separator: " "), spoken)
    }

    /// The words with a mark at their end, so that the voice pauses there.
    static func sentence(_ words: String) -> String {
        let line = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = line.last else { return line }
        return ".!?…:".contains(last) ? line : line + "."
    }
}
