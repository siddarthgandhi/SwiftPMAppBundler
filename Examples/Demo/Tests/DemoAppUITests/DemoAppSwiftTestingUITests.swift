//
//  DemoAppSwiftTestingUITests.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import AppUITesting
import Testing
import XCTest

// The same kind of UI test, written with Swift Testing. `.appUI` is what `AppUITestCase` is
// for XCTest: it lets Xcode's Test button run the test in the UI-test runner app.
@Test(.appUI) @MainActor func incrementButtonIsShown() {
    let app = XCUIApplication()
    app.launch()
    #expect(app.buttons["incrementButton"].waitForExistence(timeout: 10))
}
