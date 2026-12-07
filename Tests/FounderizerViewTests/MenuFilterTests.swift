import FleetCore
import Testing
@testable import Founderizer

/// **A menu's filter finds an agent's row by its role** (the readers of F16's piece 4, 22 November 2026): an agent's row
/// shows its name since the owner's answers of that day, and a list of more than eight rows has "Type to filter". The
/// bug that this catches: typing a role ("support") gives "No matches", because the role is no word of the row, where
/// Search finds the same agent by it. The test reads a book of its own, not `AgentNames.shared`, which other tests read.
/// **The rows that show are worked out once for each filter** (`FleetMenuModel.shown`, which each move of the pointer
/// reads): a filter that keeps the rows of the filter before, or a highlight on a row that the filter hid, is the bug.
@MainActor @Test func aMenuFilterFindsAnAgentsRowByItsRole() {
    let names = AgentNames()
    names.read([("nova", "Customer Support"), ("atlas", "Marketing")])
    let items = ["nova", "atlas"].map { FleetMenuItem(title: names.label($0), mark: .agent($0, nil)) }
        + [FleetMenuItem(title: "Support tickets", mark: .symbol("doc"))]
    let menu = FleetMenuModel(items: items, filters: true, highlighted: nil, maxHeight: 300, names: names)
    #expect(menu.shown == [0, 1, 2] && menu.marks && !menu.checks)
    menu.query = "support"
    #expect(menu.shown == [0, 2])
    menu.query = "Atlas"
    #expect(menu.shown == [1] && menu.highlighted == 1)
    menu.query = "devops"
    #expect(menu.shown.isEmpty && menu.highlighted == nil)
    menu.query = ""
    #expect(menu.shown == [0, 1, 2])
    // a list of several ticks keeps the check column, and a tick shows at once
    let ticks = FleetMenuModel(items: [FleetMenuItem(title: "One"), FleetMenuItem(title: "Two")], filters: false,
                               highlighted: nil, maxHeight: 300, ticks: FleetMenu.Ticks(ticked: [1]), names: names)
    #expect(ticks.checks && !ticks.marks && ticks.checked(1) && !ticks.checked(0))
    ticks.ticked.insert(0)
    #expect(ticks.checked(0))
}
