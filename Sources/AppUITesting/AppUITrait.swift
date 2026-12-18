//
//  AppUITrait.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

#if canImport(Testing)
import Foundation
import Testing

/// Marks Swift Testing tests as UI tests of the package's app:
///
///     @Test(.appUI) @MainActor func countStartsAtZero() {
///         let app = XCUIApplication()
///         app.launch()
///         #expect(app.staticTexts["countLabel"].waitForExistence(timeout: 10))
///     }
///
/// It can also be put on a suite, where it applies to every test inside.
///
/// It does for Swift Testing what `AppUITestCase` does for XCTest: started by Xcode's Test
/// button, the test body does not run in the unit-test process; the test is handed to the
/// helper on the Mac, runs for real in the UI-test runner app, and its issues are recorded
/// here. Each test function is one run in the runner, however many arguments it has.
public struct AppUITestTrait: TestTrait, SuiteTrait, TestScoping {
    public var isRecursive: Bool { true }

    public func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        switch UITestRelay.mode {
        case .hosted:
            try await function()
        case .notOnSimulator:
            try Test.cancel(Comment(rawValue: UITestRelay.notOnSimulatorMessage))
        case .noHelper:
            Issue.record(Comment(rawValue: UITestRelay.noHelperMessage))
        case .relayed(let requests):
            // The form `xcodebuild -only-testing:` takes: "Target/Suite/function()".
            let identifier = ([test.id.moduleName] + test.id.nameComponents).joined(separator: "/")
            let name = test.displayName.map { "\"\($0)\"" } ?? test.name
            let (outcome, first) = await SwiftTestingRelay.shared.outcome(of: identifier) {
                do {
                    let batch = try UITestRelay.sendRequest(tests: [identifier], requests: requests)
                    return await UITestRelay.outcome(batch: batch, patterns: UITestRelay.swiftTestingPatterns(name: name), requests: requests)
                } catch {
                    return .init(status: .unavailable("Could not hand the UI test to the helper on the Mac: \(error.localizedDescription)"))
                }
            }
            // A test with several arguments comes here once per argument; report once.
            guard first else { return }
            switch outcome.status {
            case .passed:
                break
            case .skipped(let reason):
                try Test.cancel(Comment(rawValue: reason))
            case .unavailable(let message):
                Issue.record(Comment(rawValue: message))
            case .failed:
                for failure in outcome.failures {
                    Issue.record(Comment(rawValue: failure.message), sourceLocation: location(of: failure, in: test))
                }
                if outcome.failures.isEmpty {
                    Issue.record(Comment(rawValue: "The UI test failed without a recorded issue (it may have crashed). Log: \(outcome.log.path)"))
                }
            }
        }
    }

    /// Swift Testing prints only a file's name. When that is the test's own file, the issue
    /// can be shown at its line; otherwise it is shown at the test.
    private func location(of failure: (file: String, line: Int, message: String), in test: Test) -> SourceLocation {
        var location = test.sourceLocation
        guard location.fileName == failure.file, failure.line > 0 else { return location }
        location.line = failure.line
        location.column = 1
        return location
    }
}

extension Trait where Self == AppUITestTrait {
    /// Runs the test as a UI test of the package's app. See ``AppUITestTrait``.
    public static var appUI: Self { Self() }
}

/// One run in the runner app per test function, shared by all of its arguments.
actor SwiftTestingRelay {
    static let shared = SwiftTestingRelay()
    private var runs: [String: Task<UITestRelay.Outcome, Never>] = [:]

    func outcome(
        of identifier: String,
        run: @escaping @Sendable () async -> UITestRelay.Outcome
    ) async -> (UITestRelay.Outcome, first: Bool) {
        if let existing = runs[identifier] { return (await existing.value, false) }
        let task = Task { await run() }
        runs[identifier] = task
        return (await task.value, true)
    }
}

extension UITestRelay {
    /// Swift Testing prints "✔ Test name() passed after 1.2 seconds." and, for each issue,
    /// "✘ Test name() recorded an issue at File.swift:12:5: <message>". A leading symbol is
    /// allowed for but not relied on.
    static func swiftTestingPatterns(name: String) -> Patterns {
        let test = #"^(?:\S+ )?Test "# + NSRegularExpression.escapedPattern(for: name)
        func regex(_ pattern: String) -> NSRegularExpression {
            // The pattern is built from an escaped name, so it is always valid.
            try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        }
        return Patterns(
            status: regex(test + #"(?: with \d+ test cases?)? (passed|failed|skipped)\b.*$\n"#),
            failure: regex(test + #" recorded an issue.*? at ([^\s:]+\.swift):(\d+):\d+: (.*)$"#),
            skipReason: regex(test + #"(?: with \d+ test cases?)? skipped(?:: )?"?(.*?)"?$"#)
        )
    }
}
#endif
