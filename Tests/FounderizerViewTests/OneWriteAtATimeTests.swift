import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **The steps of the Access, Behaviour, reporting lines, MCP and GitHub pages, one write at a time.** Each of these
/// pages kept its steps in loose flags, and each test names the bug that such a flag let through. They read the value
/// that holds the steps, with no hub and no window.

/// Delete rule leaves the editor, and the editor's save on leaving (of a rule with a change) took the rule out of the
/// deletes, so the queue saved the rule that he had deleted (`RuleWriteQueue`, `TeamModel.save`).
@Test func aRuleThatHeDeletedIsNeverSavedInstead() throws {
    var queue = RuleWriteQueue<String>()
    let deleted = queue.enqueue("rule", .delete), savedOver = queue.enqueue("rule", .save)
    #expect(deleted)
    #expect(!savedOver, "the editor's save on leaving does not take the delete's place")
    let turn = try #require(queue.next)
    #expect(turn.intent == .delete)
    // The delete failed: Try again deletes again, and a later save of the rule takes its place.
    let failed = queue.finish(turn, retries: true)
    #expect(failed && queue.retriesDelete("rule") && !queue.contains("rule"))
    let savedAfter = queue.enqueue("rule", .save)
    #expect(savedAfter && !queue.retriesDelete("rule"))
    // A delete that comes while a save goes is the next request; the save's answer does not take it out.
    let save = try #require(queue.next)
    let deletedLater = queue.enqueue("rule", .delete), saveLeft = queue.finish(save, retries: false)
    #expect(deletedLater && !saveLeft)
    #expect(queue.next?.intent == .delete)
}

/// All agents wrote each agent with the card's own select: each write ended the page's one lock, so every control was
/// live again while the loop still wrote (`AccessWorkLock`). And the write of another hub's page held this one.
@Test func allAgentsHoldsThePageUntilItsLastAgent() throws {
    var lock = AccessWorkLock()
    let allValue = lock.claim(.all(item: "repo:acme/web"))
    let all = try #require(allValue)
    let other = lock.claim(.level(item: "repo:acme/web", agent: "atlas"))
    #expect(other == nil, "no other write while All agents goes")
    #expect(lock.shows(.all(item: "repo:acme/web")) && !lock.idle)
    // Another hub: the old write's end changes nothing of the new one's.
    lock.reset()
    let mineValue = lock.claim(.standing(resource: "tool:crm"))
    let mine = try #require(mineValue)
    lock.release(all)
    #expect(lock.shows(.standing(resource: "tool:crm")))
    lock.release(mine)
    #expect(lock.idle)
}

/// Add folder found its folder after he had closed the card, and its card opened again over the page; and what one
/// card asked (its Disconnect line, its Add folder field) stood in the next (`AccessCard`).
@Test func aFolderFoundAfterItsCardClosedOpensNoCard() throws {
    var card: AccessCard? = .resource(id: "drive:ops@example.com")
    card?.askDisconnect("drive:ops@example.com", true)
    card?.setFolderLink("https://drive.example.com/f/1", of: "drive:ops@example.com")
    #expect(card?.asksDisconnect("drive:ops@example.com") == true)
    #expect(card?.folderLink(of: "drive:ops@example.com") == "https://drive.example.com/f/1")
    // He opened another account's card meanwhile: the found folder does not take its place.
    card = .resource(id: "drive:sales@example.com")
    let foundOnOther = card?.found("drive:ops@example.com#1", folder: nil, from: "drive:ops@example.com")
    #expect(foundOnOther == false)
    #expect(card?.id == "drive:sales@example.com" && card?.folderLink(of: "drive:sales@example.com") == nil)
    #expect(card?.asksDisconnect("drive:sales@example.com") == false)
    // The card is still his: the folder's card takes its place.
    let foundOnItsOwn = card?.found("drive:sales@example.com#2", folder: nil, from: "drive:sales@example.com")
    #expect(foundOnItsOwn == true)
    #expect(card?.id == "drive:sales@example.com#2")
}

/// Add's busy line was nil between its steps, so a second Add, Cancel and Sign in again were live in the middle of
/// its saga; and a saga that another hub's page abandoned still wrote there (`MCPRunLine`).
@Test func anMCPAddIsOneRunFromItsFirstStepToItsLast() throws {
    var line = MCPRunLine()
    let addValue = line.begin("Saving…")
    let add = try #require(addValue)
    line.step(add, "Adding Acme CRM…")
    let second = line.begin("Starting the sign-in to Acme…")
    #expect(second == nil, "no second run between the saga's steps")
    #expect(line.words == "Adding Acme CRM…")
    line.waits(add, true)
    #expect(line.cancels)
    line.abandon()
    let nextValue = line.begin("Saving…")
    let next = try #require(nextValue)
    line.step(add, "Saving the connection…")
    let endedLater = line.end(add)
    #expect(!endedLater, "the abandoned saga ends no later run")
    #expect(line.live(next) && line.words == "Saving…" && !line.cancels)
}

/// Cancel closed the list while its Add went, and the Add's answer then closed or wrote into the list that he opened
/// next (`RepositoryPickerState`).
@Test func theRepositoryListStaysWhileItsAddGoes() throws {
    var state = RepositoryPickerState()
    let firstValue = state.show("atlas")
    let first = try #require(firstValue)
    state.edit { $0.picked = ["acme/web"] }
    let giveValue = state.beginGive(agent: "atlas")
    let give = try #require(giveValue)
    #expect(!state.cancels, "Cancel waits for the card's own Add")
    state.edit { $0.picked = [] }
    #expect(state.open?.picked == ["acme/web"], "its ticks stay while it goes")
    let again = state.show("atlas")
    #expect(again == nil, "the agent's + is its spinner")
    // Another agent's page closed the list, and he opened it there: the answer goes under atlas's rows.
    state.close()
    _ = state.show("nova")
    state.read("Founderizer cannot read GitHub now.", opening: first)
    #expect(state.open?.unread == nil, "a read of an earlier opening says nothing in this one")
    let outcome = state.gave(give, refused: "Refused.")
    #expect(outcome == .underRows)
    #expect(state.open?.said == nil)
    state.endGive(give)
    #expect(state.giving == nil && state.cancels)
}

/// Four ways started a read of the reporting lines, each a loop of its own, and the first that ended took `loading`
/// away while the others read; a save had no step, so Save stood while it went (`TeamEditorWork`).
@Test func aReportingLinesReadOrSaveIsEndedOnlyByItself() throws {
    var work = TeamEditorWork()
    let first = work.beginRead()
    let second = work.beginRead()
    work.end(first)
    #expect(work.busy, "the older read's end leaves the newer one")
    work.end(second)
    let saveValue = work.beginSave()
    let save = try #require(saveValue)
    let secondSave = work.beginSave()
    #expect(secondSave == nil, "no second save while one goes")
    let read = work.beginRead()
    work.end(read)
    #expect(work.saving, "the save's own read does not end the save")
    work.saved()
    work.end(save)
    #expect(!work.busy && work.adoptsNext)
}

/// The GitHub App flows were a table that only added: each listener, and the store that its answer held, stayed for the
/// life of the app, and a flow that a later press replaced could still take its place (`GitHubManifestFlows`).
@Test func aReplacedGitHubAppFlowChangesNothingOfTheNewOne() throws {
    final class Listener {}
    var flows = GitHubManifestFlows<Listener>()
    let old = Listener(), new = Listener(), late = Listener()
    let oldID = UUID(), newID = UUID()
    let none = flows.listen("acme", flow: oldID, listener: old)
    let replaced = flows.listen("acme", flow: newID, listener: new)
    #expect(none == nil)
    #expect(replaced === old, "a second press stops the first listener")
    let madeByOld = flows.made("acme", flow: oldID), madeByNew = flows.made("acme", flow: newID)
    #expect(!madeByOld, "GitHub's return to the replaced flow keeps no key")
    #expect(madeByNew && flows.keeps("acme"))
    let refused = flows.listen("acme", flow: UUID(), listener: late)
    #expect(refused === late, "no second App while the key goes to the door")
    flows.ended("acme", flow: oldID)
    #expect(flows.keeps("acme"))
    flows.ended("acme", flow: newID)
    #expect(flows.flows.isEmpty, "a flow that ended leaves the table")

    var write = GitHubAppWrite.idle
    let hub = URL(string: "http://127.0.0.1:1")!
    let saving = write.begin(.saving(hub: hub, database: "a"))
    let removing = write.begin(.removing(hub: hub, database: "a"))
    #expect(saving)
    #expect(!removing, "Remove waits while a save goes")
}
