import Foundation
import os

/// **The only place where the apps' defaults come from** (the tests of the Mac app's views, 21 November 2026, with the
/// yes of the areas App shell and look and Release, ship and tests): the build's preferences domain, and a test's
/// own defaults (`TestDefaults`, a folder of its own) in a test of the app's views, which sets them once, before
/// anything reads them (`use`). No path of the app switches them while it runs: a second set, or a set after a read,
/// stops the process. Every read and write of the app's settings goes through `store`, an `@AppStorage` with
/// `store: AppDefaults.store` too; the start's own arguments (`UserDefaults.argumentDomain`) are read where they are.
/// FleetCore's functions that keep a value take it as their default (`in defaults: UserDefaults = AppDefaults.store`).
/// A rule test (`AppDefaultsRuleTests`) keeps any other read of the standard defaults out of the Mac app's sources and
/// FleetCore's.
public enum AppDefaults {
    private static let state = OSAllocatedUnfairLock<(chosen: UserDefaults?, read: Bool)>(uncheckedState: (nil, false))

    /// Use the build's domain unless the test supplied its own defaults.
    public static var store: UserDefaults {
        state.withLockUnchecked { state in
            state.read = true
            if let chosen = state.chosen { return chosen }
            #if os(macOS)
            // An unbundled executable has no production bundle identifier, even after an explicit live opt-in.
            if !AppFolders.Build.inTestRun && Bundle.main.bundleIdentifier != AppFolders.build.defaultsDomain {
                guard let defaults = UserDefaults(suiteName: AppFolders.build.defaultsDomain) else {
                    preconditionFailure("Cannot open the Founderizer preferences")
                }
                state.chosen = defaults
                return defaults
            }
            #endif
            return .standard
        }
    }

    /// A test's defaults, set once before anything reads the app's: a second set, or a set after a read, is a
    /// programmer error, so that no code path can switch the app's defaults while it runs.
    public static func use(_ defaults: UserDefaults) {
        state.withLockUnchecked { state in
            precondition(state.chosen == nil && !state.read,
                         "AppDefaults.use: the app's defaults are chosen once, before anything reads them")
            state.chosen = defaults
        }
    }
}
