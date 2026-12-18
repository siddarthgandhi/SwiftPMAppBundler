//
//  AppUITestCase.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation
import XCTest

/// Base class for UI tests that live in a Swift package.
///
/// Write tests exactly as in an Xcode UI-testing target (`XCUIApplication().launch()` and so
/// on), but subclass `AppUITestCase` instead of `XCTestCase`.
///
/// Why it exists: Xcode runs every package test target as unit tests, and a unit-test process
/// is not allowed to drive an app. So when a test of this class is started by Xcode's Test
/// button, it does not run its body there. It hands the test to a helper on the Mac (started
/// by the scheme that `swift package app xcode` writes), which runs it for real, hosted in
/// Apple's UI-test runner app, and the test reports that outcome as its own. Xcode's test
/// navigator, the diamonds in the editor, failure annotations and attachments then behave as
/// usual.
///
/// All UI tests selected for a run are handed over together and run in one session; each
/// test reports as soon as its own result is known.
///
/// When the test is already running inside the runner app (the real run, also what
/// `swift package app ui-test` does), it simply runs.
open class AppUITestCase: XCTestCase {
    /// XCTest asks every test class for its tests while it puts a run together, which is early
    /// enough to start watching for the list of tests that were selected.
    open override class var defaultTestSuite: XCTestSuite {
        if case .relayed = UITestRelay.mode { RelaySession.shared.startObserving() }
        return super.defaultTestSuite
    }

    open override func invokeTest() {
        switch UITestRelay.mode {
        case .hosted:
            super.invokeTest()
        case .notOnSimulator:
            skip(UITestRelay.notOnSimulatorMessage)
        case .noHelper:
            record(XCTIssue(type: .system, compactDescription: UITestRelay.noHelperMessage))
        case .relayed(let requests):
            report(RelaySession.shared.outcome(
                of: relayIdentifier,
                matching: UITestRelay.xcTestPatterns(className: relayClassName, method: relayMethodName),
                requests: requests
            ))
        }
    }

    /// `name` is "-[Class method]" or "-[Module.Class method]".
    var relayMethodName: String { name.dropLast().split(separator: " ").last.map(String.init) ?? name }
    var relayClassName: String { String(describing: type(of: self)) }
    /// The form `xcodebuild -only-testing:` takes: "Target/Class/method".
    var relayIdentifier: String {
        let target = Bundle(for: type(of: self)).bundleURL.deletingPathExtension().lastPathComponent
        return "\(target)/\(relayClassName)/\(relayMethodName)"
    }

    /// Marks this test as skipped without running it. XCTest only offers skipping from inside
    /// a test body, so this uses the method behind that; if a future XCTest drops it, the
    /// test is left as passed and the reason is printed instead.
    private func skip(_ reason: String) {
        let recordSkip = NSSelectorFromString("recordSkipWithDescription:sourceCodeContext:")
        if let testRun, testRun.responds(to: recordSkip) {
            _ = testRun.perform(recordSkip, with: reason, with: XCTSourceCodeContext())
        } else {
            print("Skipped \(name): \(reason)")
        }
    }

    private func report(_ outcome: UITestRelay.Outcome) {
        switch outcome.status {
        case .passed:
            break
        case .skipped(let reason):
            skip(reason)
        case .failed:
            for failure in outcome.failures {
                let location = XCTSourceCodeLocation(filePath: failure.file, lineNumber: failure.line)
                record(XCTIssue(
                    type: .assertionFailure,
                    compactDescription: failure.message,
                    sourceCodeContext: XCTSourceCodeContext(location: location)
                ))
            }
            if outcome.failures.isEmpty {
                record(XCTIssue(type: .system, compactDescription: "The UI test failed without a recorded assertion (it may have crashed). Log: \(outcome.log.path)"))
            }
            // Screenshots and other attachments the real run kept for this failure.
            for file in outcome.attachments(className: relayClassName, method: relayMethodName) {
                let attachment = XCTAttachment(contentsOfFile: file.url)
                attachment.name = file.name
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        case .unavailable(let message):
            record(XCTIssue(type: .system, compactDescription: message))
        }
    }
}
