import Foundation
import Testing
@testable import FleetCore

/// The pages of one sitting at a new Mac, and what the installer reads from that Mac's own commands.
struct MacSittingTests {
    @Test func thePagesComeInTheOrderTheOwnerApproved() {
        var order: [MacSittingPage] = [.link]
        while let next = order.last?.next(fileVault: false) { order.append(next) }
        #expect(order == [.link, .setup, .automaticLogin, .lockScreen, .claude, .appleEvents, .chatGPT, .computerUse, .finish])
    }

    @Test func aSittingHasOnlyWhatTheChoiceNeeds() {
        let tail: (MacSittingPlan) -> [MacSittingPage] = { Array($0.pages(fileVault: false).dropFirst(4)) }
        #expect(tail(.init(claude: true, chatGPT: false)) == [.claude, .appleEvents, .finish])
        #expect(tail(.init(claude: false, chatGPT: true)) == [.chatGPT, .computerUse, .appleEvents, .finish])
        #expect(tail(.both) == [.claude, .appleEvents, .chatGPT, .computerUse, .finish])
        #expect(MacSittingPage.lockScreen.next(fileVault: false, plan: .init(claude: false, chatGPT: true)) == .chatGPT)
        #expect(MacSittingPage.chatGPT.previous(fileVault: false, plan: .init(claude: false, chatGPT: true)) == .lockScreen)
        #expect(MacSittingPage.claude.next(fileVault: false, plan: .init(claude: true, chatGPT: false)) == .appleEvents)
    }

    @Test func aPageOutsideThePlanHasNoWayOn() {
        #expect(MacSittingPage.checking.next(fileVault: false) == nil)
        #expect(MacSittingPage.nothingMissing.previous(fileVault: false) == nil)
        #expect(MacSittingPage.finish.next(fileVault: false) == nil)
    }

    @Test func whatTheHubSaysIsReadWhole() {
        let line = "{\"agents\": [\"juno\"], \"browser\": true, \"chatgpt\": false, \"own_copy\": false, \"state\": \"done\", "
            + "\"screen_task\": false, \"locked\": false, \"status\": 200}\n"
        guard case .needs(let needs) = MacNeeds.read(line) else { Issue.record("not read"); return }
        #expect(needs.plan == MacSittingPlan(claude: true, chatGPT: false))
        #expect(!needs.inSitting)
        #expect(MacNeeds.read("{\"error\": \"no\", \"status\": 403}") == .left)
        #expect(MacNeeds.read("{\"status\": 404}") == .older)
        #expect(MacNeeds.read("server.py: error: argument cmd: invalid choice: 'needs'") == .older)
        #expect(MacNeeds.read("{\"status\": 500}") == .unread)
        #expect(MacNeeds.read("{\"status\": 200}") == .unread)         // an answer with nothing in it says nothing
        #expect(MacNeeds.read("") == .unread)
        #expect(MacNeeds.read("This machine has not joined your fleet.") == .unread)
    }

    @Test func aMacWithFileVaultOnHasNoAutomaticLoginPage() {
        #expect(MacSittingPage.setup.next(fileVault: true) == .lockScreen)
        #expect(MacSittingPage.setup.next(fileVault: false) == .automaticLogin)
    }

    @Test func onlyThePagesMacOSHidesHaveANextButton() {
        #expect(MacSittingPage.allCases.filter(\.hasNext) == [.lockScreen, .computerUse])
    }

    @Test func aPageThatOpensSettingsHasItsAddress() {
        for page in MacSittingPage.allCases {
            #expect((page.settings != nil) == (page.action == "Open Settings"), "\(page)")
        }
    }

    @Test func backEndsAtTheFirstPageAfterTheJoin() {
        #expect(MacSittingPage.claude.previous(fileVault: false) == .lockScreen)
        #expect(MacSittingPage.lockScreen.previous(fileVault: false) == .automaticLogin)
        #expect(MacSittingPage.automaticLogin.previous(fileVault: false) == nil)
        #expect(MacSittingPage.lockScreen.previous(fileVault: true) == nil)
        #expect(MacSittingPage.setup.previous(fileVault: false) == nil)
        #expect(MacSittingPage.link.previous(fileVault: false) == nil)
    }

    @Test func eachPageBackGoesToIsThePageBeforeIt() {
        for page in MacSittingPage.allCases {
            if let before = page.previous(fileVault: false) { #expect(before.next(fileVault: false) == page, "\(page)") }
        }
    }

    @Test func thePagesAboutAnAppShowItsLogo() {
        #expect(MacSittingPage.claude.logo == .claude)
        #expect(MacSittingPage.appleEvents.logo == .chrome)
        #expect(MacSittingPage.chatGPT.logo == .chatGPT)
        #expect(MacSittingPage.computerUse.logo == .chatGPT)
        #expect(MacSittingPage.allCases.filter { $0.logo == .systemSettings } == [.automaticLogin, .lockScreen])
        #expect(MacSittingPage.allCases.filter { $0.logo == nil } == [.link, .setup, .finish, .checking, .nothingMissing])
    }

    @Test func theRecordOfAPageHoldsThePageAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sitting.json")
        #expect(MacSittingRecord.read(file) == nil)
        try MacSittingRecord(page: .claude).write(file)
        #expect(MacSittingRecord.read(file) == MacSittingRecord(page: .claude))
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self) == "{\"page\":\"claude\"}")
        try MacSittingRecord(page: .setup, run: "ab12").write(file)
        #expect(MacSittingRecord.read(file)?.run == "ab12")
        try MacSittingRecord(page: .setup, run: "ab12", build: "520").write(file)
        #expect(MacSittingRecord.read(file) == MacSittingRecord(page: .setup, run: "ab12", build: "520"))
        // A record of a build from before the field: its run, with no build.
        try Data(#"{"page":"setup","run":"D956"}"#.utf8).write(to: file)
        #expect(MacSittingRecord.read(file) == MacSittingRecord(page: .setup, run: "D956"))
    }

    /// **A later opening comes back to a kept root step that runs, that ended well, or that failed in this same build;
    /// a failed run of another build is no sitting to come back to.** The bug that this catches: on 29 November 2026
    /// the installer 0.1.519, which fixed the Chrome step of macOS 27.2, read the run that 0.1.518 had started and that
    /// had failed there, showed its stop again, and never ran its own root step. So did every Mac that met that stop.
    @Test func aFailedRootStepOfAnotherBuildIsNoSittingToComeBackTo() {
        let old = MacSittingRecord(page: .setup, run: "D956")                      // a record from before the build
        let made = MacSittingRecord(page: .setup, run: "D956", build: "519")
        #expect(made.resumes(runs: true, status: nil, build: "520"))                // it still runs
        #expect(old.resumes(runs: true, status: nil, build: "520"))
        #expect(made.resumes(runs: false, status: 0, build: "520"))                 // it ended well: the pages go on
        #expect(old.resumes(runs: false, status: 0, build: "520"))
        #expect(made.resumes(runs: false, status: 1, build: "519"))                 // its stop is still the true one
        #expect(!made.resumes(runs: false, status: 1, build: "520"))                // a later build starts again
        #expect(!old.resumes(runs: false, status: 1, build: "520"))
        #expect(!made.resumes(runs: false, status: nil, build: "519"))              // no end and no process
        #expect(!MacSittingRecord(page: .setup).resumes(runs: true, status: 0, build: "520"))      // no run kept
        let other = MacSittingRecord(page: .claude, run: "D956", build: "520")     // another page keeps no run to watch
        #expect(!other.resumes(runs: true, status: 0, build: "520"))
    }

    /// **Only a read that says FileVault is Off lets Finish restart this Mac and the sitting show the page for automatic
    /// login.** The bug that this catches: an empty answer of `fdesetup status` (a read that LocalShell's wait cut off,
    /// or a command that failed, which the installer gives as nil) read as FileVault off, so Finish restarted a Mac with
    /// FileVault on, which then stood at the unlock screen, off the network, until a person typed the password.
    @Test func aFileVaultThatIsNotKnownTakesThePathOfFileVaultOn() {
        #expect(MacSittingRead.fileVault("FileVault is On.\n") == .on)
        #expect(MacSittingRead.fileVault("FileVault is Off.\n") == .off)
        #expect(!MacSittingRead.fileVault("FileVault is Off.\n").takesOnPath)
        for said: String? in [nil, "", " \n", "FileVault is Off, but will be enabled after the next restart.\n"] {
            let reading = MacSittingRead.fileVault(said)
            #expect(reading == .notKnown && reading.takesOnPath, "\(String(describing: said))")
            // The path of FileVault on: no page for automatic login, and the last page says nothing of a restart.
            #expect(!MacSittingPlan.both.pages(fileVault: reading.takesOnPath).contains(.automaticLogin))
            #expect(MacSittingPage.finish.line(fileVault: reading.takesOnPath) == nil)
        }
    }

    @Test func eachCommandIsReadAsItAnswers() {
        #expect(MacSittingRead.automaticLogin("sam\n", user: "sam"))
        #expect(!MacSittingRead.automaticLogin("somebody\n", user: "sam"))
        #expect(!MacSittingRead.automaticLogin("", user: "sam"))
        #expect(MacSittingRead.claudeSignedIn("{\"loggedIn\": true}"))
        #expect(!MacSittingRead.claudeSignedIn("{\"loggedIn\": false}"))
        #expect(!MacSittingRead.claudeSignedIn("not json"))
        #expect(MacSittingRead.chatGPTSignedIn("Logged in using ChatGPT\n"))
        #expect(!MacSittingRead.chatGPTSignedIn("Not logged in\n"))
    }

    /// The page Allow JavaScript from Apple Events reads the vault's own check of each Chrome window (owner API
    /// 1.271), and no more the profiles' files, which macOS 27 can hide (20 November 2026). Each word of the vault is a
    /// step of the person, macOS's refusal, or a word that no step answers; an answer with no word is an older vault's.
    @Test func theVaultsWordsAreReadAsTheVaultSaysThem() {
        let answer = { (cause: String) in "{\"ok\": \(cause == "ok"), \"v\": 2, \"cause\": \"\(cause)\"}\n" }
        #expect(MacVaultChrome.read(answer("ok")) == .ok)
        for cause in ["javascript_off", "no_window", "not_asked"] {
            #expect(MacVaultChrome.read(answer(cause)) == .waiting(cause), "\(cause)")
        }
        #expect(MacVaultChrome.read(answer("refused")) == .refused)
        #expect(MacVaultChrome.read(answer("not_running")) == .unclear("not_running", number: nil))
        #expect(MacVaultChrome.read("{\"ok\": false, \"v\": 2, \"cause\": \"error\", \"number\": -1712}")
                == .unclear("error", number: -1712))
        #expect(MacVaultChrome.read("{\"ok\": true, \"v\": 2}") == .ok)                  // a vault before 1.271
        #expect(MacVaultChrome.read("{\"ok\": false, \"v\": 2, \"error\": \"The vault request is not supported.\"}")
                == .older)
        #expect(MacVaultChrome.read("usage: server.py\nserver.py: error: unrecognized arguments: --quiet\n") == .older)
        #expect(MacVaultChrome.read("a line of the shell\n" + answer("javascript_off")) == .waiting("javascript_off"))
        #expect(MacVaultChrome.read("Traceback (most recent call last):\nFileNotFoundError: [Errno 2]\n") == .silent)
        #expect(MacVaultChrome.refused.stop.contains("System Settings, Privacy & Security, Automation"))
        #expect(MacVaultChrome.unclear("error", number: 12).stop.hasPrefix("Chrome did not take the vault's script (error 12)."))
        let line = MacSittingPage.appleEvents.line ?? ""
        #expect(line.contains("Once in each open Chrome profile") && line.contains("own mouse") && line.contains("Screen Sharing"))
    }

    /// The page goes on only at `ok`, waits through a step of the person, stops at once at macOS's refusal, and stops
    /// after 15 checks in a row with no word that a step answers. Its first check asks macOS with a person there, and
    /// the checks after it are quiet, so that a check every two seconds keeps the vault's one queue free (the reviews
    /// of 20 November 2026); a check is not quiet again while none got as far as macOS's question, after `not_asked`,
    /// or after an answer of an older vault or `server.py`, which waits about three minutes before it stops.
    @Test func theAppleEventsPageGoesOnOnlyWhereTheVaultsScriptRan() {
        var watch = MacAppleEventsWatch()
        #expect(watch.loud)
        #expect(watch.take(.waiting("javascript_off")) == .wait)
        #expect(!watch.loud)
        for _ in 1..<MacAppleEventsWatch.most { #expect(watch.take(.silent) == .wait) }
        #expect(watch.take(.waiting("no_window")) == .wait)          // a step of the person begins the count again
        for _ in 1..<MacAppleEventsWatch.most { #expect(watch.take(.unclear("error", number: -1712)) == .wait) }
        #expect(watch.take(.unclear("error", number: -1712)) == .stop("Chrome did not take the vault's script (error "
                                                                        + "-1712). Quit Chrome and open it again."))
        #expect(watch.take(.ok) == .next)

        var refused = MacAppleEventsWatch()
        #expect(refused.take(.refused) == .stop(MacVaultChrome.refused.stop))

        var starting = MacAppleEventsWatch()        // no check got as far as macOS's question yet
        for read in [MacVaultChrome.unclear("not_running", number: nil), .unclear("launching", number: nil), .silent] {
            #expect(starting.take(read) == .wait)
            #expect(starting.loud, "\(read)")
        }
        #expect(starting.take(.waiting("javascript_off")) == .wait)
        #expect(!starting.loud)
        #expect(starting.take(.waiting("not_asked")) == .wait)   // a quiet check: macOS has not asked, so ask again
        #expect(starting.loud)

        var older = MacAppleEventsWatch()           // an older vault: each check as the page made it before
        for _ in 1..<MacAppleEventsWatch.olderMost {
            #expect(older.take(.older) == .wait)
            #expect(older.loud)
        }
        #expect(older.take(.older) == .stop(MacVaultChrome.older.stop))
        #expect(older.take(.ok) == .next)
        // Answers with no word and unclear ones in turn stop the page too. Bug: each kind started the other's count
        // again, and the page waited for ever.
        var mixed = MacAppleEventsWatch()
        var checks = 0
        while case .wait = mixed.take(checks.isMultiple(of: 2) ? .older : .silent), checks < 1000 { checks += 1 }
        #expect(checks < 2 * MacAppleEventsWatch.most)
    }

    /// A later opening leads the page for a Mac with a vault unless the vault's own quiet word is `ok`.
    @Test func aLaterOpeningLeadsTheAppleEventsPageUnlessTheVaultSaysOK() {
        let desktop = { (word: String) in MacDesktop.read("{\"extension\": true, \"vault_chrome\": \"\(word)\"}") }
        #expect(!MacDesktop.appleEventsMissing(vault: true, desktop("ok")))
        #expect(MacDesktop.appleEventsMissing(vault: true, desktop("javascript_off")))
        #expect(MacDesktop.appleEventsMissing(vault: true, MacDesktop.read("{\"extension\": true}")))
        #expect(MacDesktop.appleEventsMissing(vault: true, nil))
        #expect(!MacDesktop.appleEventsMissing(vault: false, desktop("javascript_off")))
    }

    /// `server.py desktop` on a Mac whose Chrome folder macOS 27 hides: `extension` is null whatever Chrome has, so
    /// Claude Code's sign-in must start all the same (it never did), and the orange line names the account that the
    /// extension needs (owner API 1.238), as on any Mac whose reading has one. A reading of an older `server.py`, or
    /// one with an account of another shape, still reads.
    @Test func theClaudePageReadsAHiddenExtensionAndNamesTheAccount() {
        let line = { (more: String) in
            "{\"locked\": false, \"setup\": false, \"chrome\": true, \"extension\": null, \(more), \"chatgpt\": false, "
                + "\"chatgpt_app\": true}\n"
        }
        let signedOut = MacDesktop.read(line("\"browser\": null, \"claude_account\": null, \"bridge\": null, \"hidden\": true, "
            + "\"vault_chrome\": \"javascript_off\""))
        #expect(signedOut?.extensionReady == true)
        #expect(signedOut?.vault_chrome == "javascript_off")     // a later opening leads the Apple Events page
        let hidden = MacDesktop.read(line("\"browser\": false, \"claude_account\": {\"email\": \"ana@example.com\", "
            + "\"org\": \"Example Org\"}, \"bridge\": true, \"hidden\": true"))
        #expect(hidden?.browser == false)
        #expect(MacDesktop.noAnswer(hidden) == "This Mac's Chrome did not open the test page. Check that Claude's "
            + "extension is logged in here as ana@example.com, organization Example Org. If Chrome has no Claude "
            + "extension, add it from the Chrome Web Store first.")
        let inc = MacDesktop.read("{\"extension\": true, \"browser\": false, \"claude_account\": "
            + "{\"email\": \"ana@example.com\", \"org\": \"Example Inc.\"}}")
        #expect(MacDesktop.noAnswer(inc).hasSuffix("logged in here as ana@example.com, organization Example Inc."))
        let on = MacDesktop.read("{\"extension\": true, \"browser\": false, \"hidden\": false, \"claude_account\": "
            + "{\"email\": \"ana@example.com\", \"org\": null}}")
        #expect(on?.extensionReady == true)
        #expect(MacDesktop.noAnswer(on) == "This Mac's Chrome did not open the test page. Check that Claude's extension "
            + "is logged in here as ana@example.com.")
        let none = MacDesktop.read(line("\"browser\": null, \"claude_account\": null, \"bridge\": null, \"hidden\": false"))
        #expect(none?.extensionReady == false)
        let older = MacDesktop.read("{\"extension\": true, \"browser\": false}")
        #expect(older?.extensionReady == true && older?.vault_chrome == nil)
        #expect(MacDesktop.noAnswer(older) == "This Mac's Chrome did not open the test page. Check that Claude's "
            + "extension is logged in here, with the account made for this Mac.")
        #expect(MacDesktop.noAnswer(nil) == MacDesktop.noAnswer(older))
        let odd = MacDesktop.read("{\"extension\": false, \"browser\": null, \"claude_account\": \"ana@example.com\", "
            + "\"vault_chrome\": 12}")
        #expect(odd?.extension == false && odd?.claude_account == nil && odd?.vault_chrome == nil)
        #expect(MacDesktop.read("Traceback (most recent call last):") == nil)
    }

    @Test func theRootStepsEndIsReadForThisRunAlone() {
        #expect(MacSittingRead.status("ab12 0\n".trimmingCharacters(in: .newlines), run: "ab12") == 0)
        #expect(MacSittingRead.status("ab12 1", run: "ab12") == 1)
        #expect(MacSittingRead.status("cd34 0", run: "ab12") == nil)
        #expect(MacSittingRead.status("0", run: "ab12") == nil)
    }

    /// The setup page's bar has one segment for each part of the root step, in the order that the step runs them.
    @Test func theBarHasOneSegmentForEachPartInTheStepsOrder() throws {
        let script = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Installer/setup.sh"), encoding: .utf8)
        let lines = script.components(separatedBy: "\n")
        let quoted = { (line: String) in line.split(separator: "\"", omittingEmptySubsequences: false).dropFirst().first.map(String.init) }
        let body = { (part: String) -> [String] in      // the lines of the part's function
            guard let start = lines.firstIndex(where: { $0.hasPrefix(part + "() {") }) else { return [] }
            return Array(lines[start...].prefix { $0 != "}" })
        }
        var words: [String] = []
        for line in lines.drop(while: { !$0.hasPrefix("exec >>") }).dropFirst() {
            let call = String(line.split(separator: " ").first ?? "")
            let said = call == "app" || call == "word" ? quoted(line) : body(call).first { $0.contains("word \"") }.flatMap(quoted)
            if let said, !said.isEmpty, said != words.last { words.append(said) }
        }
        #expect(words == MacSetupParts.words)
    }

    /// **The root daemon that restarts this Mac is armed last, and in a first sitting alone** (`setup.sh`
    /// `restart_once`): any user of the Mac can write the file that starts it, so a run that stopped before the join
    /// and the settings ended, and a later opening, must leave none armed. Such a run takes away one that an earlier
    /// run left, and only a mark of the Mac user's own restarts it.
    @Test func theRestartIsArmedLastAndInAFirstSittingAlone() throws {
        let script = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Installer/setup.sh"), encoding: .utf8)
        let lines = script.components(separatedBy: "\n")
        let calls = lines.drop(while: { !$0.hasPrefix("exec >>") }).dropFirst().compactMap { $0.split(separator: " ").first.map(String.init) }
        #expect(Array(calls.suffix(5)) == ["join", "chrome_extension_for_all", "settings", "restart_once", "word"])
        #expect(!calls.contains("restart_daemon") && calls.filter { $0 == "restart_once" }.count == 1)
        let start = try #require(lines.firstIndex { $0.hasPrefix("restart_once() {") })
        let body = lines[start...].prefix { $0 != "}" }
        #expect(body.contains { $0.contains("[ -f \"$work/first-sitting\" ]") && $0.contains("FileVault is On") })
        #expect(body.contains { $0.contains("launchctl bootout system/com.founderizer.restart-once") })
        #expect(body.contains { $0.contains("rm -f \"$RESTART_DAEMON\" \"$RESTART_MARK\"") })
        // its one call is the one in restart_once
        #expect(script.components(separatedBy: "restart_daemon").count == 3)
        #expect(script.contains("[ \"\\$(stat -f %Su $RESTART_MARK)\" = '$user' ] || { rm -f $RESTART_MARK; exit 0; }"))
    }

    @Test func theBarFillsUpToThePartThatRuns() {
        #expect(MacSetupParts.ended(at: nil) == nil)
        #expect(MacSetupParts.ended(at: "Developer tools") == 0)
        #expect(MacSetupParts.ended(at: "Your fleet") == 6)        // a run after a stop goes past the parts it has
        #expect(MacSetupParts.ended(at: "") == MacSetupParts.words.count)
        #expect(MacSetupParts.ended(at: "A word of no part") == nil)
    }

    @Test func aMacWithFileVaultOnIsNotToldItRestarts() {
        #expect(MacSittingPage.finish.line(fileVault: false)?.contains("restarts by itself") == true)
        #expect(MacSittingPage.finish.line(fileVault: true) == nil)
    }

    /// A login goes in the vault, and the agent asks for one when its work needs it: no page sends a person to a website.
    @Test func noPageAsksForAWebsiteSignIn() {
        for page in MacSittingPage.allCases {
            #expect(page.line?.localizedCaseInsensitiveContains("website") != true, "\(page)")
        }
    }

    @Test func aStopSaysTheLastStopLineOfTheLog() {
        #expect(MacSittingRead.stopped("one\nFounderizer setup stopped: Homebrew did not install.\n") == "Homebrew did not install.")
        #expect(MacSittingRead.stopped("Founderizer join stopped: The hub said no.\nthe join ended with a failure\n"
                                       + "Founderizer setup stopped: This Mac did not join your fleet.\n") == "The hub said no.")
        #expect(MacSittingRead.stopped("nothing here\n") == "The setup stopped.")
        #expect(MacSittingRead.stopped("Founderizer setup stopped: This Mac did not join your fleet.\n")
                == "This Mac did not join your fleet.")
        // A try that failed and a later stop: the later stop is what stands now.
        #expect(MacSittingRead.stopped("Founderizer join stopped: No hub.\nFounderizer setup stopped: Remote Login did not turn on.\n")
                == "Remote Login did not turn on.")
    }
}
