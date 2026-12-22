import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §14.4: the guardrail, the log line, the sheet text, and the closed `result=`
    /// vocabulary -- all pure. **No test here calls `enable`/`disable`/`start`/`stop`, and none
    /// spawns `launchctl`**; the four verbs' live behaviour is proved by `glowtop-probe job` against
    /// the throwaway agent (4.1), never by a unit test (2026-09-07's blind-click / live-write lesson,
    /// generalised).
    final class JobActionsTests {
        private func fixtureJob(
            label: String = "com.example.nightly-report",
            type: String = "Launch Agent",
            program: String = "/usr/bin/true",
            runAtLoad: Bool? = nil,
            keepAlive: String? = nil,
            path: String = NSHomeDirectory() + "/Library/LaunchAgents/com.example.nightly-report.plist"
        ) -> LaunchdJob {
            LaunchdJob(
                label: label, type: type, program: program, runAtLoad: runAtLoad,
                keepAlive: keepAlive, path: path, enabled: true, programArguments: [program]
            )
        }

        // MARK: - logLine, §14.4's three example lines, character for character

        @Test
        func testLogLineMatchesDisableExample() throws {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.formatOptions = [.withInternetDateTime]
            let ts = try #require(formatter.date(from: "2026-09-08T22:41:07Z"))
            #expect(JobActions.logLine(timestamp: ts, verb: .disable, label: "com.example.nightly-report", uid: 501, result: .disabled, pid: nil) == #"2026-09-08T22:41:07Z DISABLE label="com.example.nightly-report" domain=gui/501 result=disabled"#)
        }

        @Test
        func testLogLineMatchesStartExampleWithPid() throws {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.formatOptions = [.withInternetDateTime]
            let ts = try #require(formatter.date(from: "2026-09-08T22:42:19Z"))
            #expect(JobActions.logLine(timestamp: ts, verb: .start, label: "homebrew.mxcl.redis", uid: 501, result: .started, pid: 2581) == #"2026-09-08T22:42:19Z START label="homebrew.mxcl.redis" domain=gui/501 result=started pid=2581"#)
        }

        @Test
        func testLogLineMatchesStopBlockedGuardrailExample() throws {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.formatOptions = [.withInternetDateTime]
            let ts = try #require(formatter.date(from: "2026-09-08T22:43:02Z"))
            #expect(JobActions.logLine(timestamp: ts, verb: .stop, label: "com.apple.Siri.agent", uid: 501, result: .blockedGuardrail, pid: nil) == #"2026-09-08T22:43:02Z STOP label="com.apple.Siri.agent" domain=gui/501 result=blocked-guardrail"#)
        }

        @Test
        func testLogLinePidSuffixAppearsOnlyWhenObserved() throws {
            let line = JobActions.logLine(timestamp: Date(timeIntervalSince1970: 0), verb: .stop, label: "x", uid: 501, result: .stopped, pid: nil)
            #expect(!(line.contains("pid=")))
        }

        @Test
        func testLogLineEscapesQuoteInLabel() throws {
            let line = JobActions.logLine(
                timestamp: Date(timeIntervalSince1970: 0), verb: .enable, label: "com.x\"y", uid: 501, result: .enabled, pid: nil
            )
            #expect(line.contains(#"label="com.x'y""#), Comment(rawValue: line))
        }

        // MARK: - JobResult's closed vocabulary

        @Test
        func testJobResultRawValueCoversAllSevenCasesAndNothingElse() throws {
            #expect(JobResult.enabled.rawValue == "enabled")
            #expect(JobResult.disabled.rawValue == "disabled")
            #expect(JobResult.started.rawValue == "started")
            #expect(JobResult.stopped.rawValue == "stopped")
            #expect(JobResult.blockedGuardrail.rawValue == "blocked-guardrail")
            #expect(JobResult.failed(113).rawValue == "failed:113")
            #expect(JobResult.failedTimeout.rawValue == "failed:timeout")
        }

        // MARK: - The deny-list (D-12), fixture-proved

        @Test
        func testGuardrailBlocksApplePrefixedLabel() throws {
            let job = fixtureJob(label: "com.apple.phase14-fixture", type: "Launch Agent")
            #expect(JobActions.guardrail(job))
        }

        @Test
        func testGuardrailBlocksExactGlowTopLabel() throws {
            let job = fixtureJob(label: "com.glowtop.GlowTop", type: "Launch Agent")
            #expect(JobActions.guardrail(job))
        }

        @Test
        func testGuardrailBlocksProgramResolvingToOwnExecutable() throws {
            let job = fixtureJob(label: "com.example.helper", program: "/Applications/GlowTop.app/Contents/MacOS/GlowTopApp")
            #expect(JobActions.guardrail(job, ownExecutablePath: "/Applications/GlowTop.app/Contents/MacOS/GlowTopApp"))
        }

        @Test
        func testGuardrailBlocksUnparseableType() throws {
            let job = fixtureJob(label: "broken", type: "Unparseable", program: "")
            #expect(JobActions.guardrail(job))
        }

        /// The Keystone shape (Phase 0): an empty-dictionary plist decodes with no `Label` key (the
        /// reader falls back to the file stem) and no `Program`.
        @Test
        func testGuardrailBlocksTheNoLabelKeystoneShape() throws {
            let job = fixtureJob(
                label: "com.google.keystone.agent", type: "Launch Agent", program: "",
                path: "/Users/jappleseed/Library/LaunchAgents/com.google.keystone.agent.plist"
            )
            #expect(JobActions.guardrail(job))
        }

        /// The one label a session ever writes must stay actionable, or 4.1's acceptance sequence
        /// blocks itself.
        @Test
        func testGuardrailDoesNotBlockTheThrowawayTestLabel() throws {
            let job = fixtureJob(
                label: "com.glowtop.phase14-test", type: "Launch Agent", program: "/bin/sleep",
                path: "/Users/jappleseed/Library/LaunchAgents/com.glowtop.phase14-test.plist"
            )
            #expect(!(JobActions.guardrail(job)))
        }

        @Test
        func testGuardrailDoesNotBlockAnOrdinaryUserAgent() throws {
            let job = fixtureJob(label: "homebrew.mxcl.redis", type: "Launch Agent", program: "/opt/homebrew/opt/redis/bin/redis-server")
            #expect(!(JobActions.guardrail(job)))
        }

        // MARK: - actionability(of:) -- the domain rule, §14.4's tooltips verbatim

        @Test
        func testActionabilityReadOnlyForLaunchDaemonWithExactTooltip() throws {
            let job = fixtureJob(type: "Launch Daemon")
            guard case .readOnly(let tooltip) = JobActions.actionability(of: job) else {
                Issue.record(Comment(rawValue: "expected .readOnly")); return
            }
            #expect(tooltip == "Read-only — this job runs as root in the system domain, and GlowTop never asks for root.")
        }

        @Test
        func testActionabilityReadOnlyForLaunchAgentSystemWithExactTooltip() throws {
            let job = fixtureJob(type: "Launch Agent (system)")
            guard case .readOnly(let tooltip) = JobActions.actionability(of: job) else {
                Issue.record(Comment(rawValue: "expected .readOnly")); return
            }
            #expect(tooltip == "Read-only — installed for every user by a package; only jobs in your own ~/Library/LaunchAgents can be changed here.")
        }

        @Test
        func testActionabilityDeniedForAGuardrailMatch() throws {
            let job = fixtureJob(label: "com.apple.phase14-fixture", type: "Launch Agent")
            #expect(JobActions.actionability(of: job) == .denied)
        }

        @Test
        func testActionabilityActionableForAnOrdinaryUserAgent() throws {
            let job = fixtureJob(label: "homebrew.mxcl.redis", type: "Launch Agent")
            #expect(JobActions.actionability(of: job) == .actionable)
        }

        // MARK: - sheetText(for:verb:) -- the locked strings, computed here and nowhere else

        @Test
        func testSheetTextForEnableWithRunAtLoadTrueAddsTheStartsNowLine() throws {
            let job = fixtureJob(runAtLoad: true, path: NSHomeDirectory() + "/Library/LaunchAgents/com.example.nightly-report.plist")
            let text = JobActions.sheetText(for: job, verb: .enable)
            #expect(text.messageText == "Enable com.example.nightly-report?")
            #expect(text.informativeText.contains("Launch Agent · ~/Library/LaunchAgents/com.example.nightly-report.plist · runs at load: Yes"))
            #expect(text.informativeText.contains("It will run again at login."))
            #expect(text.informativeText.contains("Enabling starts it now."))
        }

        @Test
        func testSheetTextForEnableWithoutRunAtLoadOmitsTheStartsNowLine() throws {
            let job = fixtureJob(runAtLoad: false)
            let text = JobActions.sheetText(for: job, verb: .enable)
            #expect(text.informativeText.contains("runs at load: No"))
            #expect(!(text.informativeText.contains("Enabling starts it now.")))
        }

        @Test
        func testSheetTextForEnableRunAtLoadNilRendersAsEmDash() throws {
            let job = fixtureJob(runAtLoad: nil)
            let text = JobActions.sheetText(for: job, verb: .enable)
            #expect(text.informativeText.contains("runs at load: —"))
        }

        @Test
        func testSheetTextForDisableMatchesTheLockedSecondLine() throws {
            let job = fixtureJob()
            let text = JobActions.sheetText(for: job, verb: .disable)
            #expect(text.messageText == "Disable com.example.nightly-report?")
            let expectedSecondLine =
                "This runs launchctl disable and unloads the job now. It will not run again at login until it is enabled."
            #expect(text.informativeText.contains(expectedSecondLine))
        }

        @Test
        func testSheetTextForStartMatchesTheLockedSecondLine() throws {
            let job = fixtureJob()
            let text = JobActions.sheetText(for: job, verb: .start)
            #expect(text.messageText == "Start com.example.nightly-report?")
            let expectedSecondLine = "This runs launchctl kickstart and starts the job now."
            #expect(text.informativeText.contains(expectedSecondLine))
        }

        @Test
        func testSheetTextForStopWithoutKeepAliveOmitsTheRelaunchLine() throws {
            let job = fixtureJob(keepAlive: nil)
            let text = JobActions.sheetText(for: job, verb: .stop)
            #expect(text.messageText == "Stop com.example.nightly-report?")
            #expect(!(text.informativeText.contains("KeepAlive is set")))
        }

        @Test
        func testSheetTextForStopWithKeepAliveFalseOmitsTheRelaunchLine() throws {
            let job = fixtureJob(keepAlive: "false")
            let text = JobActions.sheetText(for: job, verb: .stop)
            #expect(!(text.informativeText.contains("KeepAlive is set")))
        }

        @Test
        func testSheetTextForStopWithKeepAliveTrueAddsTheRelaunchLine() throws {
            let job = fixtureJob(keepAlive: "true")
            let text = JobActions.sheetText(for: job, verb: .stop)
            let expectedRelaunchLine =
                "KeepAlive is set — launchd will relaunch it. To keep it stopped, disable it in Startup Apps."
            #expect(text.informativeText.contains(expectedRelaunchLine))
        }

        @Test
        func testSheetTextForStopWithKeepAliveDictionarySummaryAddsTheRelaunchLine() throws {
            let job = fixtureJob(keepAlive: "NetworkState, SuccessfulExit")
            let text = JobActions.sheetText(for: job, verb: .stop)
            #expect(text.informativeText.contains("KeepAlive is set"))
        }
    }
}
