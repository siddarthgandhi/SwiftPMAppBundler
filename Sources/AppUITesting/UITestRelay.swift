//
//  UITestRelay.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation

/// What the XCTest base class and the Swift Testing trait share.
enum UITestRelay {
    /// Set by the scheme's Test action: the folder the helper on the Mac watches.
    static let requestsVariable = "APP_BUNDLER_UI_TEST_REQUESTS"
    /// Set in the `.xctestrun` file of the real run.
    static let hostedVariable = "APP_BUNDLER_UI_TEST_HOSTED"

    static let notOnSimulatorMessage = "UI tests of a package's app run on an iOS simulator. Choose a simulator as the destination."
    static let noHelperMessage = """
        This UI test was started as a unit test, which cannot drive an app. In Xcode, run \
        `swift package --disable-sandbox app xcode` once and test with the scheme it names, \
        not one of Xcode's own. From a terminal, use `swift package --disable-sandbox app ui-test`.
        """

    enum Mode {
        /// Inside the runner app: run the test for real.
        case hosted
        /// Started by Xcode as a unit test, with the helper available.
        case relayed(requests: URL)
        case notOnSimulator
        case noHelper
    }

    static var mode: Mode {
        let environment = ProcessInfo.processInfo.environment
        if environment[hostedVariable] != nil || Bundle.main.bundleIdentifier?.hasSuffix(".xctrunner") == true {
            return .hosted
        }
        #if targetEnvironment(simulator)
        if let requests = environment[requestsVariable] {
            return .relayed(requests: URL(fileURLWithPath: requests))
        }
        return .noHelper
        #else
        return .notOnSimulator
        #endif
    }

    // MARK: Talking to the helper

    /// The simulator shares the Mac's file system, so a request and its answer are files. A
    /// request is: the simulator, where Xcode collects coverage data (empty when coverage is
    /// off), then one test per line in the form `xcodebuild -only-testing:` takes.
    static func sendRequest(tests: [String], requests: URL) throws -> String {
        let environment = ProcessInfo.processInfo.environment
        let id = UUID().uuidString
        let lines = [environment["SIMULATOR_UDID"] ?? "", environment["LLVM_PROFILE_FILE"] ?? ""] + tests
        try Data((lines.joined(separator: "\n") + "\n").utf8)
            .write(to: requests.appendingPathComponent("\(id).request"), options: .atomic)
        return id
    }

    struct Outcome: Sendable {
        enum Status: Sendable {
            case passed
            case failed
            case skipped(String)
            /// The test never got a result: the reason, for the user.
            case unavailable(String)
        }
        var status: Status
        var failures: [(file: String, line: Int, message: String)] = []
        var log = URL(fileURLWithPath: "/dev/null")
        var attachmentsDirectory: URL?

        /// Files the real run kept for a failed test, read from the manifest that
        /// `xcresulttool export attachments` writes.
        func attachments(className: String, method: String) -> [(url: URL, name: String)] {
            guard let directory = attachmentsDirectory,
                  let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
                  let manifest = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
            var files: [(URL, String)] = []
            for entry in manifest {
                // "Class/method()" for XCTest.
                guard let test = entry["testIdentifier"] as? String, test.hasPrefix("\(className)/\(method)") else { continue }
                for attachment in entry["attachments"] as? [[String: Any]] ?? [] {
                    guard let file = attachment["exportedFileName"] as? String else { continue }
                    let name = attachment["suggestedHumanReadableName"] as? String ?? file
                    // The run keeps many small records of its own steps; pass on the screen
                    // recording, screenshots and whatever the test attached itself.
                    let noise = ["Debug description", "UI Snapshot", "Synthesized Event"]
                    if noise.contains(where: name.hasPrefix) { continue }
                    files.append((directory.appendingPathComponent(file), name))
                }
            }
            return files
        }
    }

    /// How to find one test's result in the log of an `xcodebuild` test run.
    struct Patterns {
        /// One capture group: "passed", "failed" or "skipped".
        var status: NSRegularExpression
        /// Three capture groups: file, line, message.
        var failure: NSRegularExpression
        /// One capture group: the reason a test was skipped.
        var skipReason: NSRegularExpression?
    }

    /// XCTest prints "Test Case '-[Module.Class method]' passed (1.2 seconds)." and, for each
    /// failed assertion, "<file>:<line>: error: -[Module.Class method] : <message>".
    static func xcTestPatterns(className: String, method: String) -> Patterns {
        let test = #"-\[(?:[^\s\]]+\.)?"# + NSRegularExpression.escapedPattern(for: className)
            + " " + NSRegularExpression.escapedPattern(for: method) + #"\]"#
        func regex(_ pattern: String) -> NSRegularExpression {
            // The pattern is built from escaped names, so it is always valid.
            try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        }
        return Patterns(
            status: regex("^Test Case '\(test)' (passed|failed|skipped) \\(.*$\\n"),
            failure: regex("^(/.+?):(\\d+): error: \(test) : (.*)$"),
            skipReason: regex("^/.+?:\\d+: \(test) : Test skipped(?: - )?(.*)$")
        )
    }

    /// Waits until the batch's log shows this test's result, or the batch ends without one.
    static func waitForOutcome(batch: String, patterns: Patterns, requests: URL) -> Outcome {
        while true {
            if let outcome = poll(batch: batch, patterns: patterns, requests: requests) { return outcome }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// The same, without blocking a thread, for Swift Testing.
    static func outcome(batch: String, patterns: Patterns, requests: URL) async -> Outcome {
        while true {
            if let outcome = poll(batch: batch, patterns: patterns, requests: requests) { return outcome }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// One look at the batch: the test's outcome, or nil while there is nothing to report yet.
    static func poll(batch: String, patterns: Patterns, requests: URL) -> Outcome? {
        let fm = FileManager.default
        let log = requests.appendingPathComponent("\(batch).log")
        let done = requests.appendingPathComponent("\(batch).done")
        let running = requests.appendingPathComponent(".running")

        func find() -> Outcome? {
            guard let data = try? Data(contentsOf: log) else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            let whole = NSRange(text.startIndex..., in: text)
            func group(_ match: NSTextCheckingResult, _ index: Int) -> String {
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
            guard let match = patterns.status.firstMatch(in: text, range: whole) else { return nil }
            var outcome = Outcome(status: .passed, log: log)
            switch group(match, 1) {
            case "failed":
                outcome.status = .failed
                for failure in patterns.failure.matches(in: text, range: whole) {
                    let entry = (file: group(failure, 1), line: Int(group(failure, 2)) ?? 0, message: group(failure, 3))
                    // The log can carry a line twice (standard output and standard error).
                    if !outcome.failures.contains(where: { $0 == entry }) { outcome.failures.append(entry) }
                }
            case "skipped":
                let reason = patterns.skipReason?.firstMatch(in: text, range: whole).map { group($0, 1) } ?? ""
                outcome.status = .skipped(reason.isEmpty ? "Skipped in the UI-test run" : reason)
            default:
                break
            }
            return outcome
        }

        // Checked before reading the log, so that a log read after the end is the whole log.
        let finished = fm.fileExists(atPath: done.path)
        let helperRunning = fm.fileExists(atPath: running.path)
        if var outcome = find() {
            if case .failed = outcome.status {
                // Attachments are exported once the whole run has ended.
                if !finished && helperRunning { return nil }
                outcome.attachmentsDirectory = requests.appendingPathComponent("\(batch).attachments")
            }
            return outcome
        }
        if finished {
            let code = (try? String(contentsOf: done, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
            return Outcome(status: .unavailable("The UI-test run ended without a result for this test (xcodebuild exit code \(code)). Log: \(log.path)"), log: log)
        }
        if !helperRunning {
            return Outcome(status: .unavailable("The UI-test helper on the Mac is not running. Run the tests again; if this repeats, run `swift package --disable-sandbox app xcode`."), log: log)
        }
        return nil
    }
}
