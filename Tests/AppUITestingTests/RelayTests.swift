//
//  RelayTests.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation
import Testing
@testable import AppUITesting

/// A folder standing in for the one the helper on the Mac and the tests in Xcode share.
struct Requests {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("AppUITestingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func write(_ name: String, _ text: String = "") throws {
        try Data(text.utf8).write(to: directory.appendingPathComponent(name))
    }

    func helperIsRunning() throws { try write(".running") }
    func log(_ text: String, batch: String = "B") throws { try write("\(batch).log", text) }
    func finish(exitCode: Int, batch: String = "B") throws { try write("\(batch).done", "\(exitCode)\n") }

    func poll(_ patterns: UITestRelay.Patterns, batch: String = "B") -> UITestRelay.Outcome? {
        UITestRelay.poll(batch: batch, patterns: patterns, requests: directory)
    }
}

extension UITestRelay.Outcome.Status {
    var word: String {
        switch self {
        case .passed: "passed"
        case .failed: "failed"
        case .skipped(let reason): "skipped: \(reason)"
        case .unavailable: "unavailable"
        }
    }
}

@Suite("Reading XCTest results from the runner's log")
struct XCTestLogTests {
    let patterns = UITestRelay.xcTestPatterns(className: "CounterTests", method: "testIncrement")

    @Test func passedTestIsReportedAsSoonAsItsLineAppears() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("""
            Test Case '-[DemoUITests.CounterTests testIncrement]' started.
            Test Case '-[DemoUITests.CounterTests testIncrement]' passed (8.114 seconds).

            """)
        #expect(requests.poll(patterns)?.status.word == "passed")
    }

    @Test func nothingIsReportedWhileTheTestIsStillRunning() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("Test Case '-[DemoUITests.CounterTests testIncrement]' started.\n")
        #expect(requests.poll(patterns) == nil)
    }

    @Test func halfWrittenResultLineIsNotReadYet() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("Test Case '-[DemoUITests.CounterTests testIncrement]' passed (8.1")
        #expect(requests.poll(patterns) == nil)
    }

    @Test func classNameWithoutModuleIsRecognised() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("Test Case '-[CounterTests testIncrement]' passed (1.000 seconds).\n")
        #expect(requests.poll(patterns)?.status.word == "passed")
    }

    @Test func otherTestsWithSimilarNamesAreNotMistakenForThisOne() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("""
            Test Case '-[DemoUITests.CounterTests testIncrementTwice]' passed (1.000 seconds).
            Test Case '-[DemoUITests.OtherCounterTests testIncrement]' failed (1.000 seconds).
            Test Case '-[DemoUITests.MoreCounterTests testIncrement]' passed (1.000 seconds).

            """)
        #expect(requests.poll(patterns) == nil)
    }

    @Test func failedTestWaitsForTheRunToEndSoAttachmentsExist() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        let log = """
            /Users/me/Demo/Tests/DemoUITests/CounterTests.swift:19: error: -[DemoUITests.CounterTests testIncrement] : XCTAssertEqual failed: ("1") is not equal to ("2") - Expected "Count: 2"
            /Users/me/Demo/Tests/DemoUITests/CounterTests.swift:19: error: -[DemoUITests.CounterTests testIncrement] : XCTAssertEqual failed: ("1") is not equal to ("2") - Expected "Count: 2"
            /Users/me/Demo/Tests/DemoUITests/OtherTests.swift:7: error: -[DemoUITests.OtherTests testElse] : XCTAssertTrue failed
            Test Case '-[DemoUITests.CounterTests testIncrement]' failed (30.139 seconds).

            """
        try requests.log(log)
        #expect(requests.poll(patterns) == nil)

        try requests.finish(exitCode: 65)
        let outcome = try #require(requests.poll(patterns))
        #expect(outcome.status.word == "failed")
        // The same line printed twice counts once, and another test's failure is not taken.
        #expect(outcome.failures.count == 1)
        #expect(outcome.failures.first?.file == "/Users/me/Demo/Tests/DemoUITests/CounterTests.swift")
        #expect(outcome.failures.first?.line == 19)
        #expect(outcome.failures.first?.message == #"XCTAssertEqual failed: ("1") is not equal to ("2") - Expected "Count: 2""#)
        #expect(outcome.attachmentsDirectory?.lastPathComponent == "B.attachments")
    }

    @Test func skippedTestCarriesItsReason() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("""
            /Users/me/Demo/Tests/DemoUITests/CounterTests.swift:16: -[DemoUITests.CounterTests testIncrement] : Test skipped - not today
            Test Case '-[DemoUITests.CounterTests testIncrement]' skipped (0.067 seconds).

            """)
        #expect(requests.poll(patterns)?.status.word == "skipped: not today")
    }

    @Test func runThatEndsWithoutTheTestIsAnError() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("Testing failed:\n\tThe runner app crashed\n")
        try requests.finish(exitCode: 70)
        let outcome = try #require(requests.poll(patterns))
        guard case .unavailable(let message) = outcome.status else {
            Issue.record("expected the test to be reported as having no result, got \(outcome.status.word)")
            return
        }
        #expect(message.contains("exit code 70"))
        #expect(message.contains("B.log"))
    }

    @Test func missingHelperIsAnErrorInsteadOfAnEndlessWait() throws {
        let requests = try Requests()
        #expect(requests.poll(patterns)?.status.word == "unavailable")
    }
}

@Suite("Reading Swift Testing results from the runner's log")
struct SwiftTestingLogTests {
    @Test func passedTest() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("""
            ◇ Test incrementButtonIsShown() started.
            ✔ Test incrementButtonIsShown() passed after 9.022 seconds.

            """)
        #expect(requests.poll(UITestRelay.swiftTestingPatterns(name: "incrementButtonIsShown()"))?.status.word == "passed")
    }

    @Test func failedTestCarriesItsIssues() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("""
            ✘ Test incrementButtonIsShown() recorded an issue at DemoSwiftTestingUITests.swift:10:5: Expectation failed: app.buttons["noSuchButton"].waitForExistence(timeout: 2)
            ↳ app.buttons["noSuchButton"].waitForExistence(timeout: 2) → false
            ✘ Test incrementButtonIsShown() failed after 6.010 seconds with 1 issue.

            """)
        try requests.finish(exitCode: 65)
        let outcome = try #require(requests.poll(UITestRelay.swiftTestingPatterns(name: "incrementButtonIsShown()")))
        #expect(outcome.status.word == "failed")
        #expect(outcome.failures.count == 1)
        #expect(outcome.failures.first?.file == "DemoSwiftTestingUITests.swift")
        #expect(outcome.failures.first?.line == 10)
        #expect(outcome.failures.first?.message == #"Expectation failed: app.buttons["noSuchButton"].waitForExistence(timeout: 2)"#)
    }

    @Test func testWithArgumentsIsReportedOnce() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("✔ Test tapping(times:) with 3 test cases passed after 12.5 seconds.\n")
        #expect(requests.poll(UITestRelay.swiftTestingPatterns(name: "tapping(times:)"))?.status.word == "passed")
    }

    @Test func displayNameIsMatchedInQuotes() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("✔ Test \"Counter starts at zero\" passed after 3.0 seconds.\n")
        #expect(requests.poll(UITestRelay.swiftTestingPatterns(name: "\"Counter starts at zero\""))?.status.word == "passed")
    }

    @Test func outputWithoutLeadingSymbolIsRead() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("Test incrementButtonIsShown() passed after 9.022 seconds.\n")
        #expect(requests.poll(UITestRelay.swiftTestingPatterns(name: "incrementButtonIsShown()"))?.status.word == "passed")
    }

    @Test func longerNameIsNotMistakenForThisOne() throws {
        let requests = try Requests()
        try requests.helperIsRunning()
        try requests.log("✔ Test incrementButtonIsShown()Later passed after 1.0 seconds.\n✔ Test run with 1 test in 0 suites passed after 1.0 seconds.\n")
        #expect(requests.poll(UITestRelay.swiftTestingPatterns(name: "incrementButtonIsShown()")) == nil)
    }
}

@Suite("Handing tests to the helper")
struct RequestTests {
    func requestFiles(in requests: Requests) throws -> [[String]] {
        try FileManager.default.contentsOfDirectory(at: requests.directory, includingPropertiesForKeys: [.creationDateKey])
            .filter { $0.pathExtension == "request" }
            .map { try String(contentsOf: $0, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
    }

    @Test func requestListsSimulatorCoverageFileAndTests() throws {
        let requests = try Requests()
        let id = try UITestRelay.sendRequest(tests: ["T/C/testA", "T/C/testB"], requests: requests.directory)
        let lines = try String(contentsOf: requests.directory.appendingPathComponent("\(id).request"), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Line 1: the simulator. Line 2: where coverage data goes. Neither is set in a unit test.
        #expect(lines.count == 5)
        #expect(Array(lines[2...3]) == ["T/C/testA", "T/C/testB"])
        #expect(lines[4].isEmpty)
    }

    @Test func allSelectedTestsGoInOneBatchStartingWithTheOneAsking() throws {
        let requests = try Requests()
        let session = RelaySession()
        session.select(["T/C/testA", "T/C/testB", "T/C/testC"])

        let first = try session.batch(containing: "T/C/testB", requests: requests.directory)
        let files = try requestFiles(in: requests)
        #expect(files.count == 1)
        #expect(Array(files[0][2...4]) == ["T/C/testB", "T/C/testA", "T/C/testC"])

        // The others find their results in the same batch, without another request.
        #expect(try session.batch(containing: "T/C/testA", requests: requests.directory) == first)
        #expect(try session.batch(containing: "T/C/testC", requests: requests.directory) == first)
        #expect(try requestFiles(in: requests).count == 1)
    }

    @Test func testRunASecondTimeGetsARunOfItsOwn() throws {
        let requests = try Requests()
        let session = RelaySession()
        session.select(["T/C/testA", "T/C/testB"])
        let first = try session.batch(containing: "T/C/testA", requests: requests.directory)
        let again = try session.batch(containing: "T/C/testA", requests: requests.directory)
        #expect(again != first)
        let files = try requestFiles(in: requests)
        #expect(files.count == 2)
        #expect(files.contains { Array($0[2...]) == ["T/C/testA", ""] })
    }

    @Test func testThatWasNotAnnouncedStillRuns() throws {
        let requests = try Requests()
        let session = RelaySession()
        _ = try session.batch(containing: "T/C/testA", requests: requests.directory)
        let files = try requestFiles(in: requests)
        #expect(files.count == 1)
        #expect(Array(files[0][2...]) == ["T/C/testA", ""])
    }
}

@Suite("Attachments of a failed test")
struct AttachmentTests {
    @Test func recordingsArePassedOnAndStepRecordsAreNot() throws {
        let requests = try Requests()
        let directory = requests.directory.appendingPathComponent("B.attachments")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest: [[String: Any]] = [
            [
                "testIdentifier": "CounterTests/testIncrement()",
                "attachments": [
                    ["exportedFileName": "1.mp4", "suggestedHumanReadableName": "Screen Recording 2026-12-18 at 10.15.38 AM.mp4"],
                    ["exportedFileName": "2", "suggestedHumanReadableName": "UI Snapshot 2026-12-18 at 10.15.51 AM"],
                    ["exportedFileName": "3.txt", "suggestedHumanReadableName": "Debug description for `\"countLabel\" StaticText`"],
                    ["exportedFileName": "4", "suggestedHumanReadableName": "Synthesized Event 2026-12-18 at 10.15.46 AM"],
                    ["exportedFileName": "5.png", "suggestedHumanReadableName": "My own screenshot"],
                ],
            ],
            [
                "testIdentifier": "CounterTests/testOther()",
                "attachments": [["exportedFileName": "6.mp4", "suggestedHumanReadableName": "Screen Recording of another test.mp4"]],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: directory.appendingPathComponent("manifest.json"))

        var outcome = UITestRelay.Outcome(status: .failed)
        outcome.attachmentsDirectory = directory
        let files = outcome.attachments(className: "CounterTests", method: "testIncrement")
        #expect(files.map(\.url.lastPathComponent) == ["1.mp4", "5.png"])
        #expect(files.map(\.name) == ["Screen Recording 2026-12-18 at 10.15.38 AM.mp4", "My own screenshot"])
    }

    @Test func missingExportMeansNoAttachments() {
        var outcome = UITestRelay.Outcome(status: .failed)
        outcome.attachmentsDirectory = URL(fileURLWithPath: "/nonexistent/B.attachments")
        #expect(outcome.attachments(className: "CounterTests", method: "testIncrement").isEmpty)
    }
}
