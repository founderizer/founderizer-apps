import FleetCore
import Foundation

/// **The owner's signature of each grant** (owner feature `signed_grants`, DevOps plan V4). The central vault seals a
/// secret for a server only when the owner signed a grant of it to an agent there, or signed it into the grantable
/// pool, and only to a server whose key the owner pinned. The server of a grant is the one that the hub names for the
/// agent at the moment of the Give: a hub that is broken into can name another machine there, and the vault then seals
/// the secret to it only while the owner pinned its key, also with a pin that he signs later (the vault manager's
/// choice C50). This Mac holds the owner key, so each control that gives a secret or takes it back also signs that
/// change and sends it through the hub, which passes it on as it is (`POST /ui/vault/grant`).
///
/// **The clock.** A give, a `pool` and a replace sign nothing while this Mac's clock and the hub's are more than an
/// hour apart (`VaultPlan.clockProblem`, as for a pin): their time comes from `GrantClock`, which follows the last
/// time that this Mac signed, and the central vault keeps a statement only when it is newer than its record and not
/// from more than a day ahead. A take-back and an `unpool` do not wait for it: their hub step came first, and an end
/// only narrows. The check passes while the store has no clock of the hub. The link tools sign through `send`, whose
/// desks are the lane "Agent install"'s, and they do not check the clock yet.
///
/// The order keeps the vault the narrower of the two: a grant is signed before the hub's grant, and its end after
/// it, so the vault seals no secret that `team.json` does not give while each end reaches the vault. An end that the
/// vault refuses (from a clock 23 hours or more behind, from owner API 1.217 more than a day ahead, or older than a
/// record that the vault holds from ahead), or that is not sent, leaves the vault's grant until a later end reaches
/// it. A hub that does not offer `signed_grants` takes nothing here, and its controls work as before.
@MainActor
enum GrantSigning {
    static let feature = "signed_grants"

    /// A stop, in the owner's words, shown where the control shows its other problems.
    struct Stop: LocalizedError {
        let errorDescription: String?
        init(_ says: String) { errorDescription = says }
    }

    static func offered(_ store: FleetStore) -> Bool { store.state?.ui_features?.contains(feature) == true }

    /// **A stop while this Mac's clock and the hub's are more than an hour apart**, in the pin's own words
    /// (`VaultPlan.clockProblem`, against the hub's clock of the store's last state read): a statement's time follows
    /// this Mac's clock, so with a clock that is wrong it would be refused by the vault, or end a record too early.
    static func checkClock(_ store: FleetStore) throws {
        if let problem = VaultPlan.clockProblem(hubTime: store.state?.time, readAt: store.lastSuccess?.timeIntervalSince1970) {
            throw Stop(problem)
        }
    }

    /// The signed statement of one agent's grant of one secret: `grant` with the agent's machine for a use or a read,
    /// `ungrant` for nil. The machine is the one the hub's team names for the agent now, so a hub that is broken into
    /// can name another machine, which gets the secret only while the owner pinned its key (`OwnerStatement.grant`).
    /// A give waits for the clock (`checkClock`); a take-back does not: its hub step came first, and an end only
    /// narrows, so a stop here would leave the vault's grant that the list no longer has.
    ///
    /// `typed`: the statement of a give that is no plain `grant`, from the machine, the fleet and the time
    /// (`ModelAccountGrant.statement`: a `model_grant` where the hub names a model account's key). Nothing falls back to
    /// a plain `grant`: when it throws, nothing is signed or sent.
    static func grant(_ level: SecretGrant?, login: String, agent: String, store: FleetStore, hub: URL, database: String,
                      typed: ((_ machine: String, _ fleet: String, _ at: Int) throws -> String)? = nil) async throws {
        guard offered(store) else { return }
        if level != nil { try checkClock(store) }
        let (fleet, key) = try await owner(hub: hub, database: database)
        var machine: String?
        if level != nil {
            // The door is no agent of the team: its grant names its own pinned key, and never a machine the hub names.
            if agent == DoorAccess.holder {
                machine = DoorAccess.holder
            } else {
                let team = try await HubClient().team(hub: hub, database: database)
                guard let placed = team.members.first(where: { $0.agent == agent })?.placement?.machine, CentralVault.isMachine(placed) else {
                    throw Stop(String(l10n: "The hub names no server for \(agent.agentLabel), so Founderizer signed nothing."))
                }
                machine = placed
            }
        }
        let made = try signed(grantOn: machine, login: login, agent: agent, fleet: fleet, key: key, typed: typed)
        _ = try await VaultClient().grant(hub: hub, database: database, client: store.installation, statement: made.statement,
                                          signature: made.signature)
    }

    /// **The statement of one agent's grant of one secret, and its signature, with the key that the caller gives**:
    /// `typed`'s statement for a machine when the caller gives one, else `grant` for a machine and `ungrant` for nil
    /// (`statement`), at this Mac's next time for the fleet (`GrantClock.next`). It reads no key and sends nothing:
    /// `grant` above gives it the key of its one read (`owner`), and `send` below the key that it read itself.
    private static func signed(grantOn machine: String?, login: String, agent: String, fleet: String, key: any OwnerKey,
                               typed: ((String, String, Int) throws -> String)? = nil) throws -> (statement: String, signature: String) {
        // The login and the agent as the hub takes them, before the clock and the key (Door's `$` triage, 3 Dec 2026)
        guard SecretCommand.isGrant(login: login, agent: agent) else { throw HubError.invalidResponse }
        let at = GrantClock.next(fleet: fleet)
        let made = try typed.flatMap { make in try machine.map { try make($0, fleet, at) } }
        let statement = made ?? Self.statement(grantOn: machine, login: login, agent: agent, site: nil, fleet: fleet, at: at)
        return (statement, try key.sign(statement))
    }

    /// **The text of one agent's grant of one secret** (pure, so a test reads it): `model_grant` for a machine with a
    /// `site`, `grant` for a machine with none, and `ungrant` for no machine.
    nonisolated static func statement(grantOn machine: String?, login: String, agent: String, site: String?, fleet: String,
                                      at: Int) -> String {
        switch (machine, site) {
        case (let machine?, let site?):
            OwnerStatement.modelGrant(fleet: fleet, login: login, agent: agent, machine: machine, site: site, at: at)
        case (let machine?, nil):
            OwnerStatement.grant(fleet: fleet, login: login, agent: agent, machine: machine, at: at)
        case (nil, _):
            OwnerStatement.ungrant(fleet: fleet, login: login, agent: agent, at: at)
        }
    }

    /// **The error of `send` that says "not signed, and nothing was sent"**: the owner key of this Mac could not
    /// be read, it made no signature, or the login or the agent is not one that the hub takes (`SecretCommand.isGrant`:
    /// each desk checks that first, so it does not come there). It has no words: no view gets it, only the link tools
    /// `grant_secret`, `share_secret` and `answer_secret_request` (`LinkTools.grantDesk`, `LinkTools.shareDesk`,
    /// `LinkTools.answerDesk`), which have their own.
    struct NotSigned: Error {}

    typealias Signed = (statement: String, signature: String)
    typealias Sign = @MainActor (String, (any OwnerKey) throws -> Signed) throws -> Signed

    static func withOwnerKey(fleet: String, make: (any OwnerKey) throws -> Signed) throws -> Signed {
        guard let key = OwnerKeychain.key(fleet: fleet) else { throw NotSigned() }
        return try make(key)
    }

    /// **One statement of one agent's grant of one secret, made, signed with the owner key of this Mac and sent**,
    /// for the link tool `grant_secret` (`LinkTools.grantDesk`): `grant` for the machine that the caller gives,
    /// `ungrant` for nil, under the fleet id that the caller gives. It does not look at the store's features and
    /// it does not read the team: the tool must know that a statement was signed and sent, for the machine of its
    /// own one read.
    ///
    /// **Two ends, which the tool must tell apart.** `NotSigned`: the key could not be read (this Mac holds none,
    /// the Mac is locked, or macOS did not let the app read it), the key made no signature, or the login or the agent
    /// is not one that the hub takes (`SecretCommand.isGrant`, which the desk checks first); all come before anything
    /// is sent. Every other error is the send's own (`VaultClient.grant`), after which the outcome can
    /// be unknown.
    static func send(grantOn machine: String?, login: String, agent: String, fleet: String, client: String, hub: URL,
                     database: String, sign: Sign = withOwnerKey) async throws {
        let made: (statement: String, signature: String)
        do {
            made = try sign(fleet) { key in
                try signed(grantOn: machine, login: login, agent: agent, fleet: fleet, key: key)
            }
        } catch {
            throw NotSigned()
        }
        _ = try await VaultClient().grant(hub: hub, database: database, client: client, statement: made.statement,
                                          signature: made.signature)
    }

    /// **One statement of one secret's place in the grantable pool, made, signed with the owner key of this Mac and
    /// sent**, for the link tool `share_secret` (`LinkTools.shareDesk`): `pool` while the fleet manager may give it,
    /// `unpool` when only the owner gives it, under the fleet id that the caller gives. It does not look at the
    /// store's features: the tool must know that a statement was signed and sent.
    ///
    /// **Two ends, which the tool must tell apart**, as for `send(grantOn:...)`: `NotSigned` (the key could not be
    /// read, or it made no signature), before anything is sent; and every other error, the send's own
    /// (`VaultClient.grant`), after which the outcome can be unknown.
    static func send(pool inPool: Bool, login: String, fleet: String, client: String, hub: URL,
                     database: String, sign: Sign = withOwnerKey) async throws {
        let made: (statement: String, signature: String)
        do {
            made = try sign(fleet) { key in
                try signed(pool: inPool, login: login, fleet: fleet, key: key)
            }
        } catch {
            throw NotSigned()
        }
        _ = try await VaultClient().grant(hub: hub, database: database, client: client, statement: made.statement,
                                          signature: made.signature)
    }

    /// **The key that the first option of a card gives** (card-give-owner-key-design.md): the card's `give` names one
    /// `secret:<reference>`, at use or read, for one agent. Nil for another option, a card that gives another thing,
    /// or a level that this app does not know.
    nonisolated static func cardKey(_ need: OwnerNeed, choice: Int) -> (login: String, level: SecretGrant, agent: String)? {
        guard choice == 0, let give = need.give, let level = SecretGrant(rawValue: give.level),
              let thing = give.resources?.first, thing.hasPrefix("secret:") else { return nil }
        return (String(thing.dropFirst("secret:".count)), level, give.agent)
    }

    /// **The owner's press of Give on a card for a key that stays theirs** (a key that moves money, or their "Only
    /// you"): the grant is signed for the central vault before the press goes, as the Secrets page signs before its hub
    /// step (`grant`: the owner key under the hood, and the clock check), and the hub gives the key only while the vault
    /// holds that grant for the agent's server. Nil when the press goes: it gives no key, or the grant is signed. Else
    /// the line that the card shows where a press that the hub refused stands, in the Secrets page's words, and no
    /// press is sent.
    static func cardGive(_ need: OwnerNeed, choice: Int, store: FleetStore, hub: URL, database: String) async -> String? {
        guard let key = cardKey(need, choice: choice) else { return nil }
        do {
            try await grant(key.level, login: key.login, agent: key.agent, store: store, hub: hub, database: database)
            return nil
        } catch {
            let said = (error as? LocalizedError)?.errorDescription ?? String(l10n: "The hub did not answer.")
            return String(l10n: "Founderizer could not change this for \(key.agent.agentLabel). \(said)")
        }
    }

    /// The signed statement of one secret's place in the grantable pool: `pool` while the fleet manager may give it,
    /// `unpool` when only the owner gives it. A `pool` waits for the clock; an `unpool` does not, as a take-back.
    static func pool(_ inPool: Bool, login: String, store: FleetStore, hub: URL, database: String) async throws {
        guard offered(store) else { return }
        if inPool { try checkClock(store) }
        let (fleet, key) = try await owner(hub: hub, database: database)
        let made = try signed(pool: inPool, login: login, fleet: fleet, key: key)
        _ = try await VaultClient().grant(hub: hub, database: database, client: store.installation,
                                          statement: made.statement, signature: made.signature)
    }

    /// Authorize the default for just the values this action put into the vault. Its status can still
    /// predate the intake, so read the current catalog standing. The vault also checks the actual value
    /// and preserves every signed unpool when it receives a default pool statement. An action that gives
    /// the door a value calls this only after the door's grant (`DoorKeys.put`), or not at all
    /// (`SecretEntryView.proceed`): the standing and the vault keep it out of the pool only from then on.
    static func afterIntake(_ logins: Set<String>, store: FleetStore, hub: URL, database: String) async {
        guard !logins.isEmpty, store.hub == hub, store.state?.db == database,
              store.state?.ui_features?.contains("pool_default") == true,
              let resources = try? await ResourcesClient().read(hub: hub, database: database) else { return }
        let due = resources.resources.filter {
            $0.kind == "secret" && $0.standing != .ownerOnly && logins.contains($0.what)
        }.map { VaultPoolDue(login: $0.what, in: true) }
        _ = await pools(due, store: store, hub: hub, database: database)
    }

    /// The vault must receive an owner's signed unpool for each catalog entry that the owner removed.
    static func afterRemoval(_ logins: [String], store: FleetStore, hub: URL, database: String) async {
        guard store.state?.ui_features?.contains("pool_default") == true else { return }
        let due = logins.map { VaultPoolDue(login: $0, in: false) }
        _ = await pools(due, store: store, hub: hub, database: database)
    }

    /// **The pool statements that the hub's default owes the central vault, signed and sent under the hood** (owner
    /// feature `pool_default`, owner API 1.328: GET /ui/vault's `standing.due`). The hub lets the fleet manager give each
    /// secret that the fleet holds, and the vault seals a secret to a server only with the owner's signed grant or pool
    /// statement of it, so this Mac signs each owed one with the owner key, which asks the owner nothing (it has no
    /// access control). One read of the key and every signature off the main actor, so a chip or a token daemon that
    /// does not answer stops no window; an `unpool` first, and a `default_pool` only while the clocks agree
    /// (`checkClock`). A `default_pool` never ends the owner's own `unpool` (`OwnerStatement.defaultPool`).
    /// The number sent: a stop ends the batch, and the next round reads the hub's list again.
    static func pools(_ due: [VaultPoolDue], store: FleetStore, hub: URL, database: String) async -> Int {
        guard store.hub == hub, store.state?.db == database, offered(store), !due.isEmpty else { return 0 }
        let clockGood = (try? checkClock(store)) != nil
        // Revocations (unpool, in == false) always precede default_pool grants before any cap (CLI-04 / parity with C#).
        let ordered = due.filter { !$0.in } + due.filter { $0.in }
        let owed = ordered.filter { !$0.in || clockGood }
        guard !owed.isEmpty, let reading = try? await VaultClient().reading(hub: hub, database: database),
              let fleet = reading.fleetID, reading.trusted(pin: CentralVaultPins.recipient(hub: hub, fleet: fleet)) != nil,
              store.hub == hub, store.state?.db == database else { return 0 }
        let made = await Task.detached { () -> [(statement: String, signature: String)] in
            guard let key = OwnerKeychain.key(fleet: fleet) else { return [] }
            var made: [(statement: String, signature: String)] = []
            for one in owed {
                guard let pair = try? signed(pool: one.in, login: one.login, fleet: fleet, key: key, byDefault: true)
                else { break }
                made.append(pair)
            }
            return made
        }.value
        var sent = 0
        for one in made {
            do {
                _ = try await VaultClient().grant(hub: hub, database: database, client: store.installation,
                                                  statement: one.statement, signature: one.signature)
                sent += 1
            } catch HubError.refusal(let refusal) where refusal.status == 401 || refusal.status == 403 || (refusal.status == 409 && refusal.means(.hubChanged)) {
                break           // auth/generation refusal: stop this round
            } catch HubError.refusal(let refusal) where (400..<500).contains(refusal.status) {
                continue        // the vault refused this one (no value yet, money, their unpool): the next one goes on
            } catch {
                break           // the hub or the network: the next round tries again
            }
        }
        return sent
    }

    /// **The statement of one secret's place in the grantable pool, and its signature, with the key that the caller
    /// gives**: `pool` or `unpool`, at this Mac's next time for the fleet (`GrantClock.next`). It reads no key and
    /// sends nothing: `pool` above gives it the key of its one read (`owner`), `pools` the key of its own one read, and
    /// `send(pool:...)` the key that it read itself.
    nonisolated private static func signed(pool inPool: Bool, login: String, fleet: String, key: any OwnerKey,
                                           byDefault: Bool = false) throws -> (statement: String, signature: String) {
        let at = GrantClock.next(fleet: fleet)
        let statement = !inPool ? OwnerStatement.unpool(fleet: fleet, login: login, at: at)
            : byDefault ? OwnerStatement.defaultPool(fleet: fleet, login: login, at: at)
            : OwnerStatement.pool(fleet: fleet, login: login, at: at)
        return (statement, try key.sign(statement))
    }

    /// The owner's signed replace of one secret's value (owner feature `secret_replace`): the statement about this
    /// very sealed copy and its signature, for the intake that carries the copy. The central vault puts a new value
    /// under a reference that it holds only with them, so a Mac that cannot sign sends no replace.
    static func replace(login: String, sealed: String, store: FleetStore, hub: URL,
                        database: String) async throws -> (statement: String, signature: String) {
        try checkClock(store)
        let (fleet, key) = try await owner(hub: hub, database: database)
        let statement = OwnerStatement.replace(fleet: fleet, login: login, sha256: OwnerStatement.checksum(sealed),
                                               at: GrantClock.next(fleet: fleet))
        return (statement, try key.sign(statement))
    }

    /// This fleet's id, as the hub names it, and the owner key this Mac holds for it.
    private static func owner(hub: URL, database: String) async throws -> (String, any OwnerKey) {
        guard let fleet = try await VaultClient().reading(hub: hub, database: database)?.fleetID else {
            throw Stop(String(l10n: "The hub did not say which fleet this is, so Founderizer signed nothing."))
        }
        guard let key = OwnerKeychain.key(fleet: fleet) else {
            throw Stop(String(l10n: "This Mac holds no owner key for this fleet, so it cannot sign the change."))
        }
        return (fleet, key)
    }
}

/// **The read grant of an agent on a key** (the AI providers build, spec 3.1 step 4): the owner's signed grant first,
/// then the hub's, as `GrantSigning` says, so that the vault never seals a key that team.json does not give. A
/// signature that fails stops it, and the hub's grant is not written (review M4). The add calls it after the agent
/// exists, and the agent's setup page calls it again under the hood when its check found no key.
///
/// **The key's reference comes from the hub there** (the typed model-key grant, 1 December 2026), and the owner sees
/// no key name before the press. So the grant of a provider's key is a `model_grant` with the provider's site from
/// this app's own table (`ModelProvider.keySite`), which the central vault keeps only for a model key saved for that
/// site. No plain `grant` takes its place: a vault from before `model_grant` refuses it, nothing is signed in its place,
/// and the agent's check says, in its words of before, that the vault gave no key, until Try again after the vault's
/// update. The owner's own model server has no provider site: its key gets a plain `grant` only where the form made
/// that key in the same flow (`madeByTheForm`, Add agent), and none where the hub names it (`namedByTheHub`, Try again)
/// while the hub offers signed grants. A hub without `signed_grants` signs nothing here (`GrantSigning.grant` returns
/// first), so its own read grant is written as before, and the vault still seals nothing without the owner's signature.
@MainActor
enum ModelAccountGrant {
    /// Where the key's reference comes from: the key page of the same flow, which made it (Add agent), or the hub's
    /// account (the agent's setup page, Try again).
    enum KeySource: Sendable { case madeByTheForm, namedByTheHub }

    /// No grant: the owner's model server's key, which the hub named. It has no words: its callers show none.
    struct NotSigned: Error {}

    /// **The statement that a give of this account's key signs** (pure, so a test reads it): a `model_grant` with the
    /// provider's own site; for the owner's model server, which has none, a plain `grant` only for a key that the form
    /// made, else `NotSigned`.
    nonisolated static func statement(_ secret: String, provider: ModelProvider, key: KeySource, agent: String,
                                      machine: String, fleet: String, at: Int) throws -> String {
        let site = provider.keySite.isEmpty ? nil : provider.keySite
        guard site != nil || key == .madeByTheForm else { throw NotSigned() }
        return GrantSigning.statement(grantOn: machine, login: secret, agent: agent, site: site, fleet: fleet, at: at)
    }

    static func give(_ secret: String, provider: ModelProvider, key: KeySource, to agent: String, store: FleetStore,
                     hub: URL, database: String) async throws {
        try await GrantSigning.grant(.read, login: secret, agent: agent, store: store, hub: hub, database: database) {
            machine, fleet, at in
            try Self.statement(secret, provider: provider, key: key, agent: agent, machine: machine, fleet: fleet, at: at)
        }
        _ = try await SecretsClient().grant(hub: hub, database: database, client: store.installation, login: secret,
                                           agent: agent, grant: .read)
    }
}
