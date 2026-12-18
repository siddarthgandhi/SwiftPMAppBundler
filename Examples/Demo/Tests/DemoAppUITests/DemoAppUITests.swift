//
//  DemoAppUITests.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import AppUITesting
import XCTest

final class DemoAppUITests: AppUITestCase {
    @MainActor
    func testCountStartsAtZero() {
        let app = XCUIApplication()
        app.launch()

        let label = app.staticTexts["countLabel"]
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        XCTAssertEqual(label.label, "Count: 0")
    }

    @MainActor
    func testIncrementButtonUpdatesCount() {
        let app = XCUIApplication()
        app.launch()

        let label = app.staticTexts["countLabel"]
        let button = app.buttons["incrementButton"]
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        XCTAssertEqual(label.label, "Count: 0")

        // Wait for each tap to land before sending the next one.
        button.tap()
        expect(label, toRead: "Count: 1")
        button.tap()
        expect(label, toRead: "Count: 2")
    }

    @MainActor
    private func expect(_ element: XCUIElement, toRead text: String, file: StaticString = #filePath, line: UInt = #line) {
        let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", text), object: element)
        let result = XCTWaiter().wait(for: [matches], timeout: 5)
        XCTAssertEqual(result, .completed, "Expected \"\(text)\", found \"\(element.label)\"", file: file, line: line)
    }
}
