//
//  RelaySession.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation
import XCTest

/// Remembers which UI tests were selected for this run and hands them to the helper in batches.
final class RelaySession: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared = RelaySession()

    private let lock = NSLock()
    private var observing = false
    /// The selected UI tests that have not been handed over yet; nil until XCTest announces them.
    private var pending: [String]?
    /// The batch being run, and the tests in it that have not asked for their result yet.
    private var current: (id: String, waiting: Set<String>)?

    func startObserving() {
        lock.lock()
        defer { lock.unlock() }
        guard !observing else { return }
        observing = true
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    /// The first suite XCTest starts is the outermost one, holding exactly the selected tests.
    func testSuiteWillStart(_ testSuite: XCTestSuite) {
        select(Self.uiTests(in: testSuite))
    }

    /// Notes the UI tests of this run. Only the first call counts.
    func select(_ tests: [String]) {
        lock.lock()
        defer { lock.unlock() }
        guard pending == nil else { return }
        pending = tests
    }

    private static func uiTests(in test: XCTest) -> [String] {
        if let suite = test as? XCTestSuite { return suite.tests.flatMap(uiTests(in:)) }
        return (test as? AppUITestCase).map { [$0.relayIdentifier] } ?? []
    }

    func outcome(of identifier: String, matching patterns: UITestRelay.Patterns, requests: URL) -> UITestRelay.Outcome {
        let batch: String
        do {
            batch = try self.batch(containing: identifier, requests: requests)
        } catch {
            return .init(status: .unavailable("Could not hand the UI test to the helper on the Mac: \(error.localizedDescription)"))
        }
        return UITestRelay.waitForOutcome(batch: batch, patterns: patterns, requests: requests)
    }

    /// The batch whose run includes `identifier`, starting a new one when needed.
    func batch(containing identifier: String, requests: URL) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        if var batch = current, batch.waiting.contains(identifier) {
            batch.waiting.remove(identifier)
            current = batch
            return batch.id
        }
        // This test first, then every other selected UI test that is still to come.
        var tests = [identifier]
        for test in pending ?? [] where !tests.contains(test) { tests.append(test) }
        pending = []
        let id = try UITestRelay.sendRequest(tests: tests, requests: requests)
        current = (id, Set(tests.dropFirst()))
        return id
    }
}
