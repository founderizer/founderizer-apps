import SwiftUI
import Testing
@testable import Founderizer

/// **A click on the clock of a request opens its Later menu on the "Needs you" page** (the owner's "Yes, build Later",
/// 2 December 2026; `NeedLaterButton.opens`). The page holds one open menu at a time, which its key `L` also sets. The
/// bug it catches: a setter that only closes, so the clock's click on that page opened nothing and only `L` worked
/// (review of 3 December 2026).
@MainActor @Test func aClickOnTheClockOpensItsMenuAndClosesOnlyItsOwn() {
    var menuFor: Int?
    let at = Binding(get: { menuFor }, set: { menuFor = $0 })
    let first = NeedLaterButton.opens(at, need: 7)
    let second = NeedLaterButton.opens(at, need: 9)
    first.wrappedValue = true
    #expect(menuFor == 7 && first.wrappedValue && !second.wrappedValue)
    // the popover of the other request closes, as it does when a menu opens elsewhere: the open one stays open
    second.wrappedValue = false
    #expect(menuFor == 7)
    first.wrappedValue = false
    #expect(menuFor == nil)
}
