import Foundation

/// One submission of a new login, as the writer keeps it in its journal. A record has no secret: the value is only in
/// the create call. `title` is the item's name; `login` is `bws://<uuid>` when the item is known. `hub` and `db` are
/// the hub address and the database generation of the submission: the login is registered there and nowhere else.
/// `binding` and `mark` are only in a record of a worker's save (`create`): the hash of what the hub confirmed for the
/// job, and the note of the item, by which the vault finds it again.
public struct VaultWriteRecord: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case creating, created, registered, unknown, failed, discarded }
    public let request_id: String
    public let title: String
    public let hub: String
    public let db: String
    public var state: State
    public var login: String?
    public let started_at: Double
    public var updated_at: Double
    public let binding: String?
    public let mark: String?
    /// A create call was sent, or can have been sent, and no answer proves its outcome.
    public var isOpen: Bool { state == .creating || state == .unknown }

    /// **The record's state with its reference, as one closed value**: a reference belongs only to an item that was
    /// made (and stays with one that the owner discarded after it was made). The journal keeps `state` and `login` as
    /// two fields, so a record whose state needs a reference that it does not have reads as nil here: no step uses it
    /// as a made login.
    public enum Outcome: Equatable, Sendable {
        case creating, unknown, failed
        case created(login: String)
        case registered(login: String)
        case discarded(login: String?)
    }

    public var outcome: Outcome? {
        switch (state, login) {
        case (.creating, nil): return .creating
        case (.unknown, nil): return .unknown
        case (.failed, nil): return .failed
        case (.created, let login?): return .created(login: login)
        case (.registered, let login?): return .registered(login: login)
        case (.discarded, let login): return .discarded(login: login)
        default: return nil
        }
    }

    /// The one change of a record's state: its reference comes with it, and so does the time of the change.
    public mutating func settle(_ outcome: Outcome, at time: Double) {
        switch outcome {
        case .creating: state = .creating; login = nil
        case .unknown: state = .unknown; login = nil
        case .failed: state = .failed; login = nil
        case .created(let made): state = .created; login = made
        case .registered(let made): state = .registered; login = made
        case .discarded(let made): state = .discarded; login = made
        }
        updated_at = time
    }

    public init(request_id: String, title: String, hub: String, db: String, state: State, login: String?, started_at: Double,
                updated_at: Double, binding: String? = nil, mark: String? = nil) {
        self.request_id = request_id; self.title = title; self.hub = hub; self.db = db
        self.state = state; self.login = login; self.started_at = started_at; self.updated_at = updated_at
        self.binding = binding; self.mark = mark
    }
}

/// One salted fingerprint of a login's value. It is not the value.
public struct VaultFingerprint: Codable, Equatable, Sendable {
    public let kind: String
    public let hash: String
    public let len: Int
    public init(kind: String, hash: String, len: Int) { self.kind = kind; self.hash = hash; self.len = len }
}
