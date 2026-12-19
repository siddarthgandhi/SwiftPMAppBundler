//
//  AppBundler.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation
import PackagePlugin

/// `swift package app <build|run|ui-test|settings|xcode|doctor>`
///
/// Turns an ordinary executable target of an ordinary Swift package into an iOS simulator
/// app, and ordinary test targets into UI tests hosted in Apple's XCTRunner.
///
/// - From the terminal, `build`, `run` and `ui-test` do the work directly.
/// - `xcode` adds one scheme to the package so that Xcode's Run and Test buttons do the
///   same from the plain package window (see `XcodeIntegration.swift`).
///
/// All app settings come from an `.iOSApplication(...)` product in `Package.swift`, placed
/// inside `#if APP_BUNDLER` so that only this plugin sees it (see `AppSettings.load`).
@main
struct AppBundler: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        var extractor = ArgumentExtractor(arguments)
        let simulator = extractor.extractOption(named: "simulator").last
        let uiTestTargets = extractor.extractOption(named: "ui-tests")
        let release = extractor.extractFlag(named: "release") > 0
        let noOpen = extractor.extractFlag(named: "no-open") > 0
        let resultBundlePath = extractor.extractOption(named: "result-bundle-path").last
        let verb = extractor.remainingArguments.first ?? "help"

        guard ["build", "run", "ui-test", "settings", "xcode", "doctor"].contains(verb) else {
            print("""
            Usage: swift package --disable-sandbox app <build|run|ui-test|settings|xcode|doctor> [options]
              build      Build the app for the iOS simulator
              run        Build, install and launch the app on a simulator
              ui-test    Build the app and its UI-test targets, then run them on a simulator
              settings   Print the app settings read from Package.swift
              xcode      Add the app scheme to the package and open it in Xcode
              doctor     Check that Xcode and the package have everything this plugin needs

              --simulator <udid>   Simulator to use (default: the booted one)
              --ui-tests <target>  UI-test target to use; repeatable
                                   (default: every test target whose name ends in "UITests")
              --release            Build in release configuration
              --no-open            With xcode: write the scheme without opening Xcode
              --result-bundle-path <path>
                                   With ui-test: where to write the .xcresult bundle, relative
                                   to the package (default: .build/plugins/AppBundler/outputs/
                                   UITests.xcresult). Replaced on each run.
            """)
            return
        }

        if verb == "doctor" {
            return try Doctor(context: context).run()
        }

        let job = try Job(context: context, release: release)
        switch verb {
        case "settings":
            print(job.settings.summary)
        case "xcode":
            let scheme = try job.setUpXcode(uiTestTargets: try job.uiTestTargets(requested: uiTestTargets, required: false))
            print("Wrote scheme \(scheme.lastPathComponent). In Xcode, choose an iOS simulator, then Run or Test.")
            if !noOpen {
                try run(URL(fileURLWithPath: "/usr/bin/open"), ["-a", "Xcode", job.packageDirectory.path])
            }
        case "build":
            let app = try job.buildApp(includingTests: false)
            print("App bundle: \(app.path)")
        case "run":
            let app = try job.buildApp(includingTests: false)
            let udid = try job.resolveSimulator(simulator)
            // `simctl install` needs a running device; this boots it if it is shut down.
            try run(xcrun, ["simctl", "bootstatus", udid, "-b"])
            try run(xcrun, ["simctl", "install", udid, app.path])
            try run(xcrun, ["simctl", "launch", udid, job.settings.bundleIdentifier])
            print("Launched \(job.settings.bundleIdentifier) on \(udid)")
        default:
            let targets = try job.uiTestTargets(requested: uiTestTargets, required: true)
            // Checked before building, so a bad path fails at once.
            let results = try job.resultBundleURL(requested: resultBundlePath)
            try job.buildApp(includingTests: true)
            let udid = try job.resolveSimulator(simulator)
            try job.runUITests(targets, simulator: udid, results: results)
        }
    }
}
