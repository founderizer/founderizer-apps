#if os(macOS)
import Foundation
import Testing

/// **No released app speaks the old file invite** (a-join-wire.md v21, section 14): the mailbox's switch goes on only
/// while no released client knows design 4's file invite, because a link made by it has no 4-digit check. That invite
/// is the owner's route `POST /ui/people/<id>/links`, and a member app that reads the invite file's one line
/// (`fzinvite1.<S>.<hub key>.<expires>`, `teams_links.invite_line`) and derives its box and key from it (the labels
/// "invite box" and "invite key"). Piece 5a has none of them: `SharedLinks.adopt(_:now:)` is the only way into a link.
/// The believable bug: a builder adds the old file invite to a member app or to the owner's app before piece a7
/// removes it from the hub. So no code line under `app/Sources`, `app/ios` (but its tests) or `app/windows` (but its
/// tests) names that route in any form that builds it ("/links" after a people path, or "people" and "links" as two
/// parts of one path), and none names the invite line's head or its two labels (also as the end of a whole label in one
/// literal, `"fz-link/1 invite key"u8`). A comment may name them: a line comment, and each line of a block comment, but
/// no line of a multi-line string, which can start with `*` (Markdown, a shell `*)` case).
struct SharedLinksRuleTests {
    @Test func noAppSpeaksTheOldFileInvite() throws {
        let refused = try Regex(#"people/.{0,80}?/links(?![A-Za-z0-9_])|"people".*"links"|(?i:fzinvite)|invite (box|key)""#)
        // the rule's own cases: each form that a builder would write, and the route of today that it must pass
        for form in [#"write("ui/people/\(person)/links", fields: fields)"#, #"$"ui/people/{id}/links""#,
                     #".appendingPathComponent("people").appendingPathComponent(id).appendingPathComponent("links")"#,
                     #"guard line.hasPrefix("fzinvite1.") else {"#, #"let label = Data("invite box".utf8)"#,
                     #"static ReadOnlySpan<byte> Key => "fz-link/1 invite key"u8;"#] {
            #expect(form.contains(refused), "\(form)")
        }
        #expect(!#"write("ui/people/\(person)/handles", fields: fields)"#.contains(refused))
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        var read: [String: Int] = [:], found: [String] = []
        for (place, kinds) in [("Sources", [".swift"]), ("ios", [".swift"]), ("windows", [".cs", ".xaml", ".ps1"])] {
            let folder = app.appendingPathComponent(place)
            let names = (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter { name in
                let parts = name.split(separator: "/")
                return kinds.contains { name.hasSuffix($0) } && !parts.contains { $0 == "Tests" || $0.hasSuffix(".Tests") }
                    && !parts.contains("bin") && !parts.contains("obj")
            }
            for name in names.sorted() {
                read[place, default: 0] += 1
                let lines = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
                    .components(separatedBy: "\n")
                // the comments of each kind of file: "#" only in a PowerShell script, where a Swift file has `#if`; a
                // line that starts with "*" is a comment only inside a block comment
                let (comment, open, close) = name.hasSuffix(".ps1") ? ("#", "<#", "#>")
                    : name.hasSuffix(".xaml") ? ("<!--", "<!--", "-->") : ("//", "/*", "*/")
                var inBlock = false
                for (index, line) in lines.enumerated() {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    if inBlock {
                        inBlock = !code.contains(close)
                        continue
                    }
                    if code.hasPrefix(open) {
                        inBlock = !code.dropFirst(open.count).contains(close)
                        continue
                    }
                    if code.hasPrefix(comment) { continue }
                    if code.contains(refused) { found.append("\(place)/\(name):\(index + 1)") }
                }
            }
        }
        #expect((read["Sources"] ?? 0) > 400 && (read["ios"] ?? 0) > 20 && (read["windows"] ?? 0) > 200,
                "the sources of the Mac app, FleetCore, the iPhone app and the PC app were read: \(read)")
        #expect(found == [], "the old file invite: its route, its line or its labels")
    }
}
#endif
