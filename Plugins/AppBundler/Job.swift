//
//  Job.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation
import PackagePlugin

struct Job {
    let context: PluginContext
    let settings: AppSettings
    let release: Bool
    let fm = FileManager.default

    var packageDirectory: URL { context.package.directoryURL }
    var workDirectory: URL { context.pluginWorkDirectoryURL }
    /// A private scratch path: the outer `swift package` holds the lock on `.build`.
    var scratchDirectory: URL { workDirectory.appending(path: "ios-build") }
    /// Finished bundles and the `.xctestrun` file land here (this is `__TESTROOT__`).
    var outputDirectory: URL { workDirectory.appending(path: "Products") }

    init(context: PluginContext, release: Bool) throws {
        self.context = context
        self.release = release
        self.settings = try AppSettings.load(context: context)

        // Validate against the package graph SwiftPM hands the plugin.
        let executables = context.package.products(ofType: ExecutableProduct.self).map(\.name)
        guard executables.contains(settings.executable) else {
            throw Failure("The app product '\(settings.name)' is built from target '\(settings.executable)', but the package's executables are: \(executables)")
        }
    }

    /// Every test target of the package.
    var testTargets: [String] {
        context.package.targets
            .compactMap { $0 as? SwiftSourceModuleTarget }
            .filter { $0.kind == .test }
            .map(\.name)
    }

    /// The package's ordinary source targets other than the app and the tests.
    var libraryTargets: [String] {
        context.package.targets
            .compactMap { $0 as? SwiftSourceModuleTarget }
            .filter { $0.kind == .generic }
            .map(\.name)
    }

    /// Targets the package uses only on some platforms: every dependency on them, from
    /// outside the tests, has a platform condition that leaves out iOS or macOS. Plus test
    /// targets that need one of them. Xcode builds every target a scheme lists for the chosen
    /// destination, where these may not compile, so the scheme leaves them out. (They are
    /// still built where the package uses them, as dependencies of the app.)
    var platformLimitedTargets: Set<String> {
        let tests = Set(testTargets)
        var incoming: [String: [(from: String, dependency: AppSettings.Dependency)]] = [:]
        for (from, dependencies) in settings.dependencies where !tests.contains(from) {
            for dependency in dependencies {
                incoming[dependency.target, default: []].append((from, dependency))
            }
        }
        // A target is limited when everything that uses it everywhere is limited too.
        var limited: Set<String> = []
        var changed = true
        while changed {
            changed = false
            for (target, edges) in incoming where !limited.contains(target) && target != settings.executable {
                if edges.allSatisfy({ limited.contains($0.from) || !$0.dependency.appliesOnIOSAndMac }) {
                    limited.insert(target)
                    changed = true
                }
            }
        }
        for test in tests where (settings.dependencies[test] ?? []).contains(where: { $0.appliesOnIOSAndMac && limited.contains($0.target) }) {
            limited.insert(test)
        }
        return limited
    }

    /// The test targets to treat as UI tests: the ones asked for, or by naming convention.
    func uiTestTargets(requested: [String], required: Bool) throws -> [String] {
        if !requested.isEmpty {
            for name in requested where !testTargets.contains(name) {
                throw Failure("'\(name)' is not a test target of this package. Test targets: \(testTargets)")
            }
            return requested
        }
        let conventional = testTargets.filter { $0.hasSuffix("UITests") }
        if required && conventional.isEmpty {
            throw Failure("No UI-test targets found. Name a test target '<Something>UITests', or pass --ui-tests <target>. Test targets: \(testTargets)")
        }
        return conventional
    }

    // MARK: Build

    var hostArchitecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    var swiftBuildArguments: [String] {
        [
            "build",
            "--package-path", packageDirectory.path,
            "--scratch-path", scratchDirectory.path,
            "--triple", "\(hostArchitecture)-apple-ios\(settings.minimumOS)-simulator",
            "-c", release ? "release" : "debug",
        ]
    }

    var swift: URL {
        get throws { try context.tool(named: "swift").url }
    }

    /// Where the nested build puts its products.
    func binDirectory() throws -> URL {
        URL(fileURLWithPath: try capture(try swift, swiftBuildArguments + ["--show-bin-path"]))
    }

    /// Cross-compiles with a nested `swift build`: the plugin API's own `packageManager.build`
    /// can only build for the host platform.
    @discardableResult
    func buildApp(includingTests: Bool) throws -> URL {
        let subset = includingTests ? ["--build-tests"] : ["--product", settings.executable]
        try run(try swift, swiftBuildArguments + subset)
        let binDirectory = try binDirectory()

        let app = outputDirectory.appending(path: "\(settings.name).app")
        try? fm.removeItem(at: app)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.copyItem(
            at: binDirectory.appending(path: settings.executable),
            to: app.appending(path: settings.executable)
        )

        // SwiftPM resource bundles: `Bundle.module` looks beside the main executable.
        for item in try fm.contentsOfDirectory(at: binDirectory, includingPropertiesForKeys: nil)
        where item.pathExtension == "bundle" {
            try fm.copyItem(at: item, to: app.appending(path: item.lastPathComponent))
        }

        try writePlist(settings.infoPlist, to: app.appending(path: "Info.plist"))
        try Data("APPL????".utf8).write(to: app.appending(path: "PkgInfo"))

        try adHocSign(app)
        return app
    }

    // MARK: UI tests

    func runnerName(for target: String) -> String { "\(target)-Runner" }
    func runnerIdentifier(for target: String) -> String { "\(settings.bundleIdentifier).\(target).xctrunner" }

    /// The `.xctestrun` description of a UI-test run (see `man xcodebuild.xctestrun`). The app
    /// and each `<Target>-Runner.app` are expected beside the file, which is `__TESTROOT__`.
    func testRunPlist(for targets: [String]) -> [String: Any] {
        let developer = "__PLATFORMS__/iPhoneSimulator.platform/Developer"
        let app = "\(settings.name).app"
        let testTargets: [[String: Any]] = targets.map { target in
            let runner = "\(runnerName(for: target)).app"
            return [
                "BlueprintName": target,
                "ProductModuleName": target,
                "IsUITestBundle": true,
                "IsXCTRunnerHostedTestBundle": true,
                "TestHostPath": "__TESTROOT__/\(runner)",
                "TestHostBundleIdentifier": runnerIdentifier(for: target),
                "TestBundlePath": "__TESTHOST__/PlugIns/\(target).xctest",
                "UITargetAppPath": "__TESTROOT__/\(app)",
                "DependentProductPaths": [
                    "__TESTROOT__/\(app)",
                    "__TESTROOT__/\(runner)",
                    "__TESTROOT__/\(runner)/PlugIns/\(target).xctest",
                ],
                // Tells `AppUITestCase` that this is the real run, inside the runner app.
                "EnvironmentVariables": ["APP_BUNDLER_UI_TEST_HOSTED": "1"],
                "TestingEnvironmentVariables": [
                    "DYLD_FRAMEWORK_PATH": "__TESTROOT__:\(developer)/Library/Frameworks",
                    "DYLD_LIBRARY_PATH": "__TESTROOT__:\(developer)/usr/lib",
                ],
                "SystemAttachmentLifetime": "deleteOnSuccess",
                "UserAttachmentLifetime": "deleteOnSuccess",
            ]
        }
        return [
            "TestPlan": ["Name": "AppBundler", "IsDefault": true],
            "TestConfigurations": [["Name": "Default", "TestTargets": testTargets]],
            "__xctestrun_metadata__": ["FormatVersion": 2],
        ]
    }

    /// Where `ui-test` writes its result bundle: the requested path, read relative to the
    /// package, or the plugin's work folder. The name always ends in `.xcresult`, so a run only
    /// ever replaces a result bundle, never a folder or file the user meant to keep.
    func resultBundleURL(requested: String?) throws -> URL {
        guard let requested, !requested.isEmpty else {
            return workDirectory.appending(path: "UITests.xcresult")
        }
        var url = URL(fileURLWithPath: requested, relativeTo: packageDirectory).standardizedFileURL
        if url.pathExtension != "xcresult" {
            url = url.appendingPathExtension("xcresult")
        }
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            throw Failure("\(url.path) is a file, not a result bundle. Choose another --result-bundle-path.")
        }
        return url
    }

    /// Runs the given UI-test targets against the app `buildApp(includingTests: true)` built,
    /// writing the result bundle to `results` (see `resultBundleURL(requested:)`).
    func runUITests(_ targets: [String], simulator udid: String, results: URL) throws {
        let binDirectory = try binDirectory()
        let platform = URL(fileURLWithPath: try capture(xcrun, ["--sdk", "iphonesimulator", "--show-sdk-platform-path"]))
        let template = platform.appending(path: "Developer/Library/Xcode/Agents/XCTRunner.app")

        for target in targets {
            let builtBundle = binDirectory.appending(path: "\(target).xctest")
            guard fm.fileExists(atPath: builtBundle.path) else {
                throw Failure("Expected \(builtBundle.path) after building tests")
            }

            // Host the test bundle in a copy of Apple's XCTRunner.app, as Xcode does for a
            // UI-testing bundle target.
            let name = runnerName(for: target)
            let runner = outputDirectory.appending(path: "\(name).app")
            try? fm.removeItem(at: runner)
            try fm.copyItem(at: template, to: runner)
            try fm.moveItem(at: runner.appending(path: "XCTRunner"), to: runner.appending(path: name))

            let runnerInfoURL = runner.appending(path: "Info.plist")
            var runnerInfo = try readPlist(runnerInfoURL)
            runnerInfo["CFBundleExecutable"] = name
            runnerInfo["CFBundleName"] = name
            runnerInfo["CFBundleIdentifier"] = runnerIdentifier(for: target)
            try writePlist(runnerInfo, to: runnerInfoURL)

            let plugIns = runner.appending(path: "PlugIns")
            try fm.createDirectory(at: plugIns, withIntermediateDirectories: true)
            let hostedBundle = plugIns.appending(path: "\(target).xctest")
            try fm.copyItem(at: builtBundle, to: hostedBundle)
            try adHocSign(hostedBundle)
            try adHocSign(runner)
        }

        let testRunURL = outputDirectory.appending(path: "UITests.xctestrun")
        try writePlist(testRunPlist(for: targets), to: testRunURL, format: .xml)
        print("Wrote \(testRunURL.path)")

        // Hand it to xcodebuild, the only supported launcher for UI tests.
        // xcodebuild refuses to write over an existing bundle.
        try? fm.removeItem(at: results)
        try fm.createDirectory(at: results.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Name the bundle whether the tests pass or fail, so CI can upload it. On a failure the
        // path goes in the error itself: SwiftPM prints the error while it is still passing on
        // the plugin's output, and a separate line could end up cut in two.
        do {
            try run(xcrun, [
                "xcodebuild", "test-without-building",
                "-xctestrun", testRunURL.path,
                "-destination", "platform=iOS Simulator,id=\(udid)",
                "-resultBundlePath", results.path,
            ])
        } catch {
            guard fm.fileExists(atPath: results.path) else { throw error }
            throw Failure("\(error)\nResult bundle: \(results.path)")
        }
        print("Result bundle: \(results.path)")
    }

    // MARK: Simulator

    func resolveSimulator(_ requested: String?) throws -> String {
        if let requested, requested != "booted" { return requested }
        let json = try capture(xcrun, ["simctl", "list", "devices", "booted", "-j"])
        struct Listing: Decodable {
            struct Device: Decodable { var udid: String; var state: String }
            var devices: [String: [Device]]
        }
        let listing = try JSONDecoder().decode(Listing.self, from: Data(json.utf8))
        guard let booted = listing.devices.values.joined().first(where: { $0.state == "Booted" }) else {
            throw Failure("No booted simulator. Boot one, or pass --simulator <udid>.")
        }
        return booted.udid
    }

    // MARK: Helpers

    func adHocSign(_ bundle: URL) throws {
        try run(xcrun, ["codesign", "--force", "--sign", "-", "--timestamp=none", bundle.path])
    }

    func readPlist(_ url: URL) throws -> [String: Any] {
        let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        guard let dictionary = object as? [String: Any] else { throw Failure("\(url.path) is not a dictionary") }
        return dictionary
    }

    func writePlist(_ plist: [String: Any], to url: URL, format: PropertyListSerialization.PropertyListFormat = .binary) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0).write(to: url)
    }
}
