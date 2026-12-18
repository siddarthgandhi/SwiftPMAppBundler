//
//  Doctor.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation
import PackagePlugin

/// `swift package app doctor`: checks everything this plugin relies on, one line per check.
///
/// Much of what the plugin does rests on parts of Xcode that are not documented interfaces
/// (the manifest library with app products, the UI-test runner app, the scheme format). This
/// is the quick way to see whether the selected Xcode still has them, and whether the package
/// is set up the way the plugin expects.
struct Doctor {
    let context: PluginContext

    func run() throws {
        let fm = FileManager.default
        var failures = 0
        func check(_ title: String, _ body: () throws -> String) {
            do {
                print("✓ \(title): \(try body())")
            } catch {
                failures += 1
                print("✗ \(title): \(error)")
            }
        }
        func note(_ text: String) { print("  ! \(text)") }

        var developer = URL(fileURLWithPath: "/")
        check("Xcode") {
            developer = URL(fileURLWithPath: try capture(xcrun, ["xcode-select", "-p"]))
            let version = try capture(xcrun, ["xcodebuild", "-version"]).split(separator: "\n").joined(separator: ", ")
            return "\(version) at \(developer.deletingLastPathComponent().deletingLastPathComponent().path)"
        }
        check("App products for Package.swift") {
            let module = developer.deletingLastPathComponent()
                .appending(path: "SharedFrameworks/SwiftPM.framework/Versions/A/SharedSupport/ManifestAPI/AppleProductTypes.swiftmodule")
            guard fm.fileExists(atPath: module.path) else { throw Failure("not found at \(module.path)") }
            return "AppleProductTypes found"
        }
        check("UI-test runner app") {
            let runner = developer.appending(path: "Platforms/iPhoneSimulator.platform/Developer/Library/Xcode/Agents/XCTRunner.app")
            guard fm.fileExists(atPath: runner.path) else { throw Failure("not found at \(runner.path). Is the iOS platform installed?") }
            return "XCTRunner.app found"
        }
        check("iOS simulators") {
            let json = try capture(xcrun, ["simctl", "list", "devices", "available", "-j"])
            let devices = (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["devices"] as? [String: [[String: Any]]] ?? [:]
            let count = devices.filter { $0.key.contains("iOS") }.values.joined().count
            guard count > 0 else { throw Failure("none available. Install an iOS simulator in Xcode's Settings > Components.") }
            return "\(count) available"
        }

        var job: Job?
        check("App in Package.swift") {
            let made = try Job(context: context, release: false)
            job = made
            return "\(made.settings.name) (\(made.settings.bundleIdentifier)), from target \(made.settings.executable), iOS \(made.settings.minimumOS)+"
        }
        guard let job else {
            throw Failure("\(failures) check(s) failed.")
        }

        check("UI-test targets") {
            let names = try job.uiTestTargets(requested: [], required: false)
            guard !names.isEmpty else { return "none (name a test target '<Something>UITests' to add some)" }
            return names.joined(separator: ", ")
        }
        for target in context.package.targets.compactMap({ $0 as? SwiftSourceModuleTarget })
        where target.kind == .test && target.name.hasSuffix("UITests") {
            var products: Set<String> = [], targets: Set<String> = []
            for dependency in target.dependencies {
                switch dependency {
                case .product(let product): products.insert(product.name)
                case .target(let target): targets.insert(target.name)
                @unknown default: break
                }
            }
            if !products.contains("AppUITesting") {
                note("\(target.name) does not depend on the AppUITesting library. Its tests will run from the terminal but fail under Xcode's Test button.")
            }
            if !targets.contains(job.settings.executable) {
                note("\(target.name) does not depend on \(job.settings.executable). Xcode will leave the app's code out of code coverage.")
            }
        }

        check("Xcode scheme") {
            let scheme = job.schemeURL
            guard let text = try? String(contentsOf: scheme, encoding: .utf8), text.contains(job.scriptName) else {
                return "not written yet. Run `swift package --disable-sandbox app xcode`."
            }
            let script = (try? String(contentsOf: job.supportDirectory.appending(path: job.scriptName), encoding: .utf8)) ?? ""
            if script.contains(try job.manifestFingerprint()) {
                return "\(scheme.lastPathComponent), up to date"
            }
            return "\(scheme.lastPathComponent), older than Package.swift; it refreshes itself on the next build in Xcode"
        }

        if failures > 0 { throw Failure("\(failures) check(s) failed.") }
    }
}
