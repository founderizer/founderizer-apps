#if os(macOS)
import Foundation
import Testing

/// **How the Mac app's install model begins an install** (`MachineInstallModel` in the app, which no test target
/// imports, so its source is read, as `InstallCauseTests` reads it).
struct InstallStartTests {
    /// **Each start of an install begins with no wait for the network of the install before it.** A Mac's link did
    /// not: after a join that stopped at the wait for the network, the link was drawn as the network's question
    /// while it ran and after its good end, and a link that was refused at once said that wait beside its own stop.
    /// The stop, its cause and that wait are one value of the install's one phase (`InstallStopped` in `InstallPhase`),
    /// which each start sets to running through the one start (`beginRun`): a stored copy of any of them, or a start
    /// that goes around `beginRun`, fails here.
    @Test func eachStartOfAnInstallClearsTheWaitForTheNetwork() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let model = try String(contentsOf: app.appendingPathComponent("Sources/Founderizer/MachineInstallView.swift"), encoding: .utf8)
        let lines = model.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        // The stop's facts are views of the model's phase, never stored beside it.
        let owner = try #require(lines.firstIndex(of: "final class MachineInstallModel {"))
        for name in ["running", "failure", "failureDetail", "needsNetworkKey", "networkFailure", "stop", "cause"] {
            #expect(!lines[owner...].contains { line in
                ["private(set) var \(name):", "private(set) var \(name) =", "var \(name) =", "var \(name):"]
                    .contains { line.hasPrefix($0) } && !line.contains("phase.")
            }, "\(name)")
        }
        #expect(lines.contains("var needsNetworkKey: Bool { phase.whyStopped?.needsNetworkKey ?? false }"))
        // The hub's install, a server's join and a Mac's link begin through the one start, which sets the phase.
        #expect(lines.filter { $0.contains("beginRun(.") }.count == 3)
        let begin = try #require(lines.firstIndex { $0.hasPrefix("private func beginRun(") })
        #expect(lines[begin...].prefix { $0 != "}" }.contains("phase.begin()"))
        // A link that cannot start: both refusals through the one function, whose stop has no cause and no wait.
        let refusal = try #require(lines.firstIndex(of: "private func cannotLink(_ words: String?) {"))
        let body = lines[refusal...].prefix { $0 != "}" }
        #expect(body.contains("phase.stop(InstallStopped(failure: words ?? \"\", stop: .cannotStart))"))
        #expect(lines.filter { $0.hasPrefix("cannotLink(") }.count == 2)
        #expect(lines.filter { $0.contains("stop: .cannotStart") }.count == 1)
    }
}
#endif
