import Foundation
import Testing

/// **No view suite has a time limit under 10 minutes** (`ViewHost.onMainLoop`). Swift Testing counts a suite's limit
/// for each test from its start, so it counts the test's wait for its turn behind the bodies of the other suites too.
/// The bug that this catches: a suite that copies a limit of 1 minute fails on a busy Mac with a correct build
/// (AnsweredOncePerReadingTests, "Time limit was exceeded: 60.000 seconds", in a run of the view group of 28 November
/// 2026; it passed in 51.4 s in another). The test reads each Swift file of the view tests' folder, and names each one
/// whose limit is under 10 minutes, or written in a way that it cannot read.
struct ViewSuiteLimitTests {
    @Test func eachViewSuiteHasATimeLimitOfAtLeastTenMinutes() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Tests/FounderizerViewTests")
        let limit = try NSRegularExpression(pattern: #"\.timeLimit\(\s*\.minutes\(\s*(\d+)\s*\)\s*\)"#)
        let own = URL(fileURLWithPath: #filePath).lastPathComponent      // this file names the form in its own code
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != own }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var short: [String] = []
        var read = 0
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let found = limit.matches(in: text, range: NSRange(text.startIndex..., in: text))
            read += found.count
            for match in found {
                let minutes = Int(text[Range(match.range(at: 1), in: text)!]) ?? 0
                if minutes < 10 { short.append("\(file.lastPathComponent): \(minutes) min") }
            }
            // a limit in another form (a variable, a duration of its own) is one that this test cannot read
            let all = text.components(separatedBy: ".timeLimit(").count - 1
            if all != found.count { short.append("\(file.lastPathComponent): a limit that this test cannot read") }
        }
        #expect(files.count > 40 && read > 40, "the folder was not read: \(files.count) files, \(read) limits")
        #expect(short.isEmpty, "view suites with a time limit under 10 minutes: \(short.joined(separator: "; "))")
    }
}
