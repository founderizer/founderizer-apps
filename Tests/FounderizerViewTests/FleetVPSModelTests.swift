import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **Any VPS by its address** (`FleetVPSModel`, Add server's and the first run's VPS pages), with no server reached: an
/// address that `ssh` would read as one of its own options never gets as far as a process.
@Suite(.serialized, .timeLimit(.minutes(10))) struct FleetVPSModelTests {
    /// **An address that is no server's stops at once, and Try again goes back to the address** (`check`, which reads
    /// `InstallTarget.problem` before any check of the server). A bug here: the check goes on to the server's check
    /// with that target, and Try again checks the same address again and again, with no way back to its field.
    @Test func anAddressThatIsNoServersStopsAndTryAgainGoesBackToItsField() async throws {
        struct Seen: Sendable { let stopped: Bool; let noTarget: Bool; let back: Bool }
        let (seen, _) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            let vps = FleetVPSModel()
            vps.addressText = "-oProxyCommand=true"
            vps.check(job: .join)
            ViewHost.turn(10) { if case .stopped = vps.phase { return true } else { return false } }
            let words = String(l10n: "Enter the address or host name of the server, as you reach it over SSH.")
            let stopped = vps.phase == .stopped(words), noTarget = vps.target == nil
            vps.again(job: .join)
            return Seen(stopped: stopped, noTarget: noTarget, back: vps.phase == .address)
        }
        #expect(seen.stopped && seen.noTarget && seen.back)
    }
}
