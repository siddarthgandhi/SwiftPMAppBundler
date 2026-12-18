//
//  DemoApp.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import DemoUI
import SwiftUI

/// A small app that shows the package's view, for trying it on a simulator and for UI tests.
@main
struct DemoApp: App {
    var body: some Scene {
        WindowGroup {
            CounterView()
        }
    }
}
