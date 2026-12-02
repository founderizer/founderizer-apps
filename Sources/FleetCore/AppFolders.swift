import FleetClientPaths
import Foundation
import os

public enum AppFolders {
    public typealias Build = FleetClientBuild
    public static let build = Build.current

    /// Application Support/Founderizer, or Application Support/Founderizer-Dev for an isolated Mac build.
    public static var app: URL { build.appDirectory(in: support) }

    private static let state = OSAllocatedUnfairLock<(chosen: URL?, read: Bool)>(uncheckedState: (nil, false))

    /// Application Support, or a test's folder (`use`).
    public static var support: URL {
        state.withLockUnchecked { state in
            state.read = true
            return state.chosen ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        }
    }

    /// A test's folder in place of Application Support, set once before anything reads it.
    public static func use(support folder: URL) {
        state.withLockUnchecked { state in
            precondition(state.chosen == nil && !state.read,
                         "AppFolders.use(support:): the folder is chosen once, before anything reads it")
            state.chosen = folder
        }
    }
}
