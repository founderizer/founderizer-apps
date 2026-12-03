import Foundation

/// **One file that the owner picked for one composer**, on the Mac and on the iPhone (R25: each store kept its own
/// copy). Its own number is the number of its upload, so a repeat is one file on the hub and never a second one. The
/// stores keep these in their settings between launches, and the bytes beside their Outbox until the hub holds them.
public struct StagedFile: Codable, Identifiable, Equatable, Sendable {
    public let requestID: UUID
    public let name: String
    public let mime: String
    public let size: Int
    /// What the hub called it, once the upload worked. Until then the bytes wait on this device.
    public var attachmentID: Int?
    /// Why the last upload did not work, in the hub's words.
    public var failure: String?
    /// When the hub took its upload, by the hub's own clock (`MessageAttachment.created`); nil for a file that is
    /// not on the hub, or one that an older version of the app kept (`freshFiles`).
    public var hubCreated: Double?
    /// The Mac: another read on upload can find a replaced or restored file under this request id. Never kept.
    public var previewRead: UUID?
    /// **A skill that he gives the agent** (the Mac; owner feature `message_skills`; `SkillPackage`): its name, which the
    /// chip shows with the bolt in place of the ZIP's name. nil for every other file, and for one that a version before
    /// it kept.
    public var skill: String?
    /// **The hub and the database where he picked it** (the Mac's `filesFleet`; the readers of 26 November 2026): a box
    /// keeps its files when he connects to another hub, and a file goes up, and goes with a message, only on its own.
    /// nil for a file that a version before it kept, until the first reading gives it the fleet of then.
    public var fleet: String?
    /// The number of its next upload, when it is not `requestID`: an upload for its age takes a new one, because the
    /// hub answers an upload number that it knows with the row of before, and sweeps that row at its hour.
    public var uploadID: UUID?

    enum CodingKeys: String, CodingKey {
        case requestID, name, mime, size, attachmentID, failure, hubCreated, skill, fleet, uploadID
    }

    public init(requestID: UUID, name: String, mime: String, size: Int, attachmentID: Int? = nil,
                failure: String? = nil, hubCreated: Double? = nil, previewRead: UUID? = nil, skill: String? = nil,
                fleet: String? = nil, uploadID: UUID? = nil) {
        self.requestID = requestID
        self.name = name
        self.mime = mime
        self.size = size
        self.attachmentID = attachmentID
        self.failure = failure
        self.hubCreated = hubCreated
        self.previewRead = previewRead
        self.skill = skill
        self.fleet = fleet
        self.uploadID = uploadID
    }

    public var id: UUID { requestID }
    public var isOnHub: Bool { attachmentID != nil }

    /// **How long an upload stays the file that its number names**: the hub lets a file that no message carries go an
    /// hour after its upload (`hub.py` `ATTACH_WAIT`), and a later upload can then get the same number. So a file that
    /// went up longer ago than this goes up again before it is sent (`freshFiles`), with a margin for the sweep's ten
    /// minutes and the send itself.
    public static let uploadStaysFor: Double = 45 * 60

    /// The composer of an agent's chat, whose files wait under this key.
    public static func composer(agent: String) -> String { "agent:\(agent)" }
    /// The composer of a request's answer.
    public static func composer(need: Int) -> String { "need:\(need)" }
}
