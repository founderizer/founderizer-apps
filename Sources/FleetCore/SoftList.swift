import Foundation
import os

/// **A list of the hub's rows that reads each row on its own** (`@SoftList`): a row that does not decode is left out of
/// the reading, with one log line, and the rest of the reading stays. Before it, one Needs-you item with one field of a
/// wrong type made the whole reading throw (`HubState.decode`, and the phone's `MobileSnapshot.decode`), and the Mac app
/// and the iPhone app showed no state at all. The key itself stays strict: a list that is not there, or that is not a
/// list, throws as before. The guards of the reading still check the rows that it keeps (two rows with one id too).
///
/// The risk: an item that is left out is a question that the owner does not see, and no page shows a sign of it. The log
/// line (subsystem `com.founderizer.app`, category `hub-rows`) is the trace: the list, the row's place, its id when the id
/// decodes and the field that did not decode, never the row's words. The item stays in the hub, and the next read after
/// the hub is fixed shows it. So put it only on a list where a row that is missing is less bad than no state at all.
///
/// A second effect: an item that the reading does not show is no longer proof that the item is answered or gone. So the
/// wrapper counts the rows that it left out (`$needs`, its projected value), and while a reading left one out, no place
/// takes an item that it does not show as gone (`HubState.leavesNeedsOut`, `MobileSnapshot.leavesNeedsOut`): the phone
/// keeps an answer that waits for its receipt in the Outbox with "Not sent" and Try again (`confirmAnswer`), and a
/// refused one with its line; the drafts of an answer and of a message under a card stay, so does a key request's form
/// in the detail card, a take-over's way in stays open, a voice note's words go into the card's draft, and the Mac keeps
/// the item's notification. Each of them only for an item that the reading shows in no list: one that it shows answered
/// is known, and goes as before. What still ends: a press (an option, or his words) that waits for the store or for
/// its 5 seconds with Undo while its item is left out goes nowhere, as for an item that closed, because a send needs the
/// item that he pressed on, and a quit (`AnswerHolds.settle`) and the phone's leave (`lockKeyAtTheLeave`) wait for such a
/// press; his words stay in their box. So does the answer of a Run (`FleetStore.answer(_:ran:)`): the command ran on the
/// Mac, but its status and output go to no item that the reading does not show, the agent waits, and the card shows Run
/// again when it reads again. A card's own window closes (`NeedWindowEnd`), and a key typed into its form goes with it.
@propertyWrapper
public struct SoftList<Element: Decodable & Sendable>: Decodable, Sendable {
    public var wrappedValue: [Element]
    /// The rows that the decode left out: 0 for a list that read whole, and for one that an init made.
    public private(set) var leftOut = 0
    public var projectedValue: Int { leftOut }

    public init(wrappedValue: [Element]) { self.wrappedValue = wrappedValue }

    public init(from decoder: any Decoder) throws {
        let list = decoder.codingPath.last?.stringValue ?? "a list"
        var rows = try decoder.unkeyedContainer()
        var read: [Element] = []
        var leftOut = 0
        while !rows.isAtEnd {
            let place = rows.currentIndex
            // A null row is left out too. The init of `SoftRow` does not throw, so each other row moves the index on.
            let row: SoftRow<Element>? = try rows.decodeNil() ? nil : rows.decode(SoftRow<Element>.self)
            if let value = row?.value {
                read.append(value)
            } else {
                leftOut += 1
                let id = row?.id.map { "id \($0)" } ?? "no id that decodes"
                let field = row?.field.map { "its field \($0)" } ?? "the row"
                softListLog.error("Left out row \(place, privacy: .public) of \(list, privacy: .public) (\(id, privacy: .public)): \(field, privacy: .public) does not decode. The hub keeps the row.")
            }
        }
        wrappedValue = read
        self.leftOut = leftOut
    }
}

/// **A `SoftList` for an optional list** (`@SoftListIfPresent`): a key that is not there, or null, reads as nil, as
/// `decodeIfPresent` reads an optional list.
@propertyWrapper
public struct SoftListIfPresent<Element: Decodable & Sendable>: Decodable, Sendable {
    public var wrappedValue: [Element]?
    /// The rows that the decode left out, as in `SoftList`.
    public private(set) var leftOut = 0
    public var projectedValue: Int { leftOut }

    public init(wrappedValue: [Element]?) { self.wrappedValue = wrappedValue }

    public init(from decoder: any Decoder) throws {
        let list = try SoftList<Element>(from: decoder)
        wrappedValue = list.wrappedValue
        leftOut = list.leftOut
    }
}

extension KeyedDecodingContainer {
    /// A synthesized decode reads a wrapped property with `decode`, which needs the key. This one reads a key that is not
    /// there as nil, so a hub before the list still reads.
    public func decode<Element: Decodable & Sendable>(_ type: SoftListIfPresent<Element>.Type,
                                                       forKey key: Key) throws -> SoftListIfPresent<Element> {
        try decodeIfPresent(type, forKey: key) ?? SoftListIfPresent(wrappedValue: nil)
    }
}

private let softListLog = Logger(subsystem: "com.founderizer.app", category: "hub-rows")

/// One row of a `SoftList`: the row, or nil with its id and the row's field where the decode stopped.
private struct SoftRow<Element: Decodable>: Decodable {
    let value: Element?
    let id: Int?
    let field: String?

    private enum IDKey: String, CodingKey { case id }

    init(from decoder: any Decoder) {
        do {
            // Through the decoder's own container, so that JSONDecoder keeps its own reading of a date, a URL or data.
            value = try decoder.singleValueContainer().decode(Element.self)
            id = nil
            field = nil
        } catch {
            value = nil
            id = try? decoder.container(keyedBy: IDKey.self).decode(Int.self, forKey: .id)
            field = Self.field(of: error, below: decoder.codingPath.count)
        }
    }

    /// The key of the row itself on the path of the error (a name of the hub's fields, never a value), or nil.
    private static func field(of error: any Error, below depth: Int) -> String? {
        let path: [any CodingKey]
        switch error {
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context),
             DecodingError.dataCorrupted(let context):
            path = context.codingPath
        case DecodingError.keyNotFound(let key, let context):
            path = context.codingPath + [key]
        default:
            return nil
        }
        guard path.count > depth, path[depth].intValue == nil else { return nil }
        return path[depth].stringValue
    }
}
