import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **The explicit states of the Secrets pages and of the vault's models**, each as the code that a press or a task
/// meets: a work that waits for a model's turn, the import's Back while its file is read, the Secrets page's two
/// buttons that open a page, a key form's read of the vault's key under a save, and the rows of an import.
@MainActor struct SecretsStateMachineTests {
    /// **A cancelled wait for a model's turn leaves the line, and the next one goes on** (`ModelTurns`; the central
    /// vault's `rootRun` and the door's Save of a GitHub App's key wait there). Bug: a cancelled waiter that stays in
    /// the line takes the next wake, and every work after it waits for ever.
    @MainActor private final class Woke {
        var names: [String] = []
        var busy = true
        var stillHub = true
        var passedHub = true
        var taken = 0
    }

    @Test(.timeLimit(.minutes(10))) func aCancelledWaitLeavesTheLine() async {
        let turns = ModelTurns(), woke = Woke()
        let first = Task { await turns.wait(); woke.names.append("first") }
        let second = Task { await turns.wait(); woke.names.append("second") }
        while turns.waiters < 2 { await Task.yield() }
        first.cancel()
        await first.value
        #expect(turns.waiters == 1)
        turns.wakeNext()
        await second.value
        #expect(woke.names == ["first", "second"])
        #expect(turns.waiters == 0)

        // A waiter whose `still()` becomes false (hub switched) leaves within its check interval, and a woken waiter
        // whose `still()` is false passes the turn to the next waiter in line.
        let stale = Task { await turns.begin(whileBusy: { woke.busy }, still: { woke.stillHub }, checkEvery: .milliseconds(20)) { woke.taken += 1 } }
        while turns.waiters < 1 { await Task.yield() }
        woke.stillHub = false
        let staleResult = await stale.value
        #expect(staleResult == false && woke.taken == 0 && turns.waiters == 0)

        let skipped = Task { await turns.begin(whileBusy: { woke.busy }, still: { woke.passedHub }) { woke.taken += 1 } }
        let next = Task { await turns.begin(whileBusy: { woke.busy }, still: { true }) { woke.busy = true; woke.taken += 10 } }
        while turns.waiters < 2 { await Task.yield() }
        woke.passedHub = false
        woke.busy = false
        turns.wakeNext()
        let skippedResult = await skipped.value
        let nextResult = await next.value
        #expect(skippedResult == false && nextResult == true && woke.taken == 10 && turns.waiters == 0)
    }

    /// **Back while the export file is read ends that read, and its end changes no page** (`SecretImportFlow`). Bug:
    /// Back wiped the read rows while the read went on and put the page of choices over the page that Back showed.
    /// (A mutating call stands before its `#expect`, which takes none.)
    @Test func backEndsTheReadOfTheFile() throws {
        var flow = SecretImportFlow()
        let opened = flow.open()
        let started = flow.startRead()
        let run = try #require(started)
        #expect(opened && flow.busy && flow.showsBack)
        let left = flow.back()
        #expect(left == .export && flow.page == .source && !flow.busy)
        let ended = flow.endRead(run, at: .choose)
        #expect(!ended && flow.page == .source)
    }

    /// **Back while an import gets ready sends nothing, and once it is on its way Back does not stand.** Bug: an
    /// import whose page Back left went on to register rows of a file that the owner went back from.
    @Test func backBeforeTheImportSendsNothing() throws {
        var flow = SecretImportFlow()
        _ = flow.open()
        let read = flow.startRead()
        flow.endRead(try #require(read), at: .choose)
        let early = flow.startImport()
        let second = flow.startImport()
        let left = flow.back()
        #expect(early != nil && second == nil && left == .choose)       // one import at a time
        #expect(!flow.prepares(try #require(early)))
        flow.importBegins(try #require(early))
        flow.importEnds(try #require(early))
        #expect(flow.page == .export && !flow.busy)
        let again = flow.startRead()
        flow.endRead(try #require(again), at: .choose)
        let importing = flow.startImport()
        let run = try #require(importing)
        flow.importBegins(run)
        let backOnItsWay = flow.back()
        #expect(flow.page == .importing && !flow.showsBack && backOnItsWay == nil)
        flow.importEnds(run)
        #expect(flow.page == .done && !flow.busy)
    }

    /// **A row of an import is on its way, saved or refused, never two of them; a failed row keeps its sealed copy for
    /// Try again, and the end of the import keeps no sealed copy** (`SecretImportRows`). Bugs: Try again sealed a new
    /// copy under a new reference (a second secret), or a sealed value stayed after the import went.
    @Test func importRowsKeepOneState() {
        var rows = SecretImportRows()
        rows.seal(1, .init(reference: "bws://one", sealed: "sealed-one"))
        rows.refuse(1, "The hub did not answer.")
        rows.refuse(2, "In Founderizer already")
        rows.seal(3, .init(reference: "bws://three", sealed: "sealed-three"))
        rows.save(3, reference: "bws://three")
        #expect(rows.failed == [1: "The hub did not answer.", 2: "In Founderizer already"])
        #expect(rows.pending(1)?.reference == "bws://one" && rows.pending(3) == nil && rows.saved == [3: "bws://three"])
        rows.newTry()
        #expect(rows.failed.isEmpty && rows.pending(1)?.sealed == "sealed-one")
        rows.dropSealed()
        #expect(rows.pending(1) == nil && rows.saved == [3: "bws://three"])
    }

    /// **A press of Import while Add secret waits for the list's first reading opens nothing, and a wait that another
    /// hub ended opens nothing either** (`SecretsPagePlace`). Bug: the two presses set the form and the import at once.
    @Test func oneButtonOpensOnePage() {
        var place = SecretsPagePlace()
        let add = place.press(.add), other = place.press(.importing), wrong = place.opened(.importing)
        let opened = place.opened(.add)
        #expect(add && !other && !wrong && opened && place.adding && !place.importing)
        place.list()
        let importing = place.press(.importing)
        place.list()                                    // another hub, while the import waited for its reading
        let late = place.opened(.importing)
        #expect(importing && !late && place.shows == .list)
    }

    /// **The vault's key that a read brings lands on the form, but not under a save, and not from a read that a later
    /// one followed** (`SecretFormState`). Bugs: a read of the vault's key that ended during a save put the form back to
    /// "does not answer" under it; a read that a press interrupted left the form waiting for a key for ever.
    @Test func aReadOfTheVaultKeyNeverLandsUnderASave() throws {
        let draft = SecretFormDraft(access: [:], proposed: [], secretNote: "", clarifying: false, clarifyText: "")
        var form = SecretFormState(phase: .form, login: LoginSecret(), draft: draft)
        let first = form.startVaultRead(), twice = form.startVaultRead()
        #expect(first != nil && twice == nil)
        form.vaultRead(try #require(first), "age1example")
        #expect(form.central == "age1example" && form.run == .idle)
        let again = form.startVaultRead()
        let save = form.press(.saving(ring: false)), decline = form.press(.declining)
        #expect(again != nil && save && !decline)
        form.vaultRead(try #require(again), nil)
        #expect(form.phase == .form && form.central == "age1example")
        form.run = .idle
        let third = form.startVaultRead()
        let declines = form.press(.declining)
        form.vaultRead(try #require(third), nil)        // a decline needs no key: the form says the vault does not answer
        #expect(declines && form.phase == .noVault && form.run == .declining)
        form.run = .idle
        let late = form.startVaultRead()
        form.run = .idle
        let last = form.startVaultRead()
        form.vaultRead(try #require(last), "age1example")
        form.vaultRead(try #require(late), nil)
        #expect(form.phase == .form && form.central == "age1example")
    }
}
