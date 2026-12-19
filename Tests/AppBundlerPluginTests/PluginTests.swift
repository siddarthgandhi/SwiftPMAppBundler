//
//  PluginTests.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation
import Testing

// A plugin cannot be imported into a test, so these tests run the real command on a small
// package made for the purpose and check what it prints and writes. They need Xcode, but no
// simulator: nothing here builds or launches an app. `selftest.sh` covers that part.

/// The repository: this file is Tests/AppBundlerPluginTests/PluginTests.swift.
let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// What the package's `Package.swift` says, varied per test.
struct Manifest {
    var bundleVersion = #""1""#
    var declaresApp = true
    var hasUITests = true
    var uiTestsUseLibrary = true
    var hasUnitTests = true
    var hasLibraryProduct = true
    /// Adds MacOnly and PhoneOnly, which Kit uses only on macOS and only on iOS, and tests of
    /// MacOnly.
    var hasPlatformTargets = false

    func text(bundleIdentifier: String) -> String {
        let app = declaresApp ? """
            #if APP_BUNDLER
            products.append(.iOSApplication(
                name: "FixtureApp",
                targets: ["FixtureApp"],
                bundleIdentifier: "\(bundleIdentifier)",
                displayVersion: "1.0",
                bundleVersion: \(bundleVersion),
                supportedDeviceFamilies: [.phone],
                supportedInterfaceOrientations: [.portrait]
            ))
            #endif
            """ : ""
        let library = uiTestsUseLibrary ? #", .product(name: "AppUITesting", package: "SwiftPMAppBundler")"# : ""
        let uiTests = hasUITests ? #".testTarget(name: "FixtureUITests", dependencies: ["FixtureApp"\#(library)]),"# : ""
        let unitTests = hasUnitTests ? #".testTarget(name: "KitTests", dependencies: ["Kit"]),"# : ""
        let kit = hasPlatformTargets
            ? #"""
              .target(name: "Kit", dependencies: [
                          .target(name: "MacOnly", condition: .when(platforms: [.macOS])),
                          .target(name: "PhoneOnly", condition: .when(platforms: [.iOS])),
                      ]),
                      .target(name: "MacOnly"),
                      .target(name: "PhoneOnly"),
                      .testTarget(name: "MacOnlyTests", dependencies: ["MacOnly"]),
              """#
            : #".target(name: "Kit"),"#
        return """
            // swift-tools-version: 6.0
            import PackageDescription

            var products: [Product] = [\(hasLibraryProduct ? #".library(name: "Kit", targets: ["Kit"])"# : "")]
            \(app)

            let package = Package(
                name: "Fixture",
                platforms: [.iOS(.v17)],
                products: products,
                dependencies: [.package(name: "SwiftPMAppBundler", path: "\(repository.path)")],
                targets: [
                    \(kit)
                    .executableTarget(name: "FixtureApp", dependencies: ["Kit"], path: "App"),
                    \(uiTests)
                    \(unitTests)
                ]
            )

            """
    }
}

/// The package the plugin is run on. It is made once and shared, because the first run in a
/// new package has to compile the plugin.
final class Fixture: Sendable {
    static let shared = Result { try Fixture() }

    let directory: URL
    let bundleIdentifier: String
    /// Where the scheme's scripts assemble bundles for this app.
    var output: URL { URL(fileURLWithPath: "/tmp/AppBundler/\(bundleIdentifier)") }
    var schemes: URL { directory.appendingPathComponent(".swiftpm/xcode/xcshareddata/xcschemes") }
    /// Named after the app, because the package also has a library product.
    var scheme: URL { schemes.appendingPathComponent("FixtureApp.xcscheme") }
    var support: URL { directory.appendingPathComponent(".swiftpm/AppBundler") }
    var script: URL { support.appendingPathComponent("xcode-actions.sh") }

    private init() throws {
        let id = UUID().uuidString.prefix(8).lowercased()
        bundleIdentifier = "com.example.plugintests.\(id)"
        // Resolved, because the plugin sees the folder by its real path.
        directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("AppBundlerPluginTests-\(id)/Fixture")
        let files = [
            "Sources/Kit/Kit.swift": "public let kit = 1\n",
            "App/FixtureApp.swift": "import SwiftUI\n@main struct FixtureApp: App { var body: some Scene { WindowGroup { Text(\"Fixture\") } } }\n",
            "Tests/FixtureUITests/FixtureUITests.swift": "import XCTest\nfinal class FixtureUITests: XCTestCase {}\n",
            "Tests/KitTests/KitTests.swift": "import XCTest\nfinal class KitTests: XCTestCase {}\n",
            "Sources/MacOnly/MacOnly.swift": "import AppKit\npublic let macOnly = 1\n",
            "Sources/PhoneOnly/PhoneOnly.swift": "import UIKit\npublic let phoneOnly = 1\n",
            "Tests/MacOnlyTests/MacOnlyTests.swift": "import XCTest\nfinal class MacOnlyTests: XCTestCase {}\n",
        ]
        for (path, text) in files {
            let file = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }

    /// Back to a package nothing has been generated for, with the given manifest.
    func reset(_ manifest: Manifest = Manifest()) throws {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(".swiftpm"))
        try? FileManager.default.removeItem(at: output)
        try write(manifest)
    }

    func write(_ manifest: Manifest) throws {
        try Data(manifest.text(bundleIdentifier: bundleIdentifier).utf8)
            .write(to: directory.appendingPathComponent("Package.swift"))
    }

    /// Runs `swift package --disable-sandbox app <arguments>` in the package.
    @discardableResult
    func plugin(_ arguments: String...) throws -> (status: Int32, output: String) {
        try run("/usr/bin/xcrun", ["swift", "package", "--package-path", directory.path, "--disable-sandbox", "app"] + arguments)
    }

    /// Runs a tool with a clean environment, the way the scheme's scripts are isolated too.
    @discardableResult
    func run(_ tool: String, _ arguments: [String], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            .merging(environment) { _, new in new }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    // MARK: Reading what was written

    func schemeDocument() throws -> XMLElement {
        try #require(try XMLDocument(contentsOf: scheme, options: []).rootElement())
    }

    func plist(_ url: URL) throws -> [String: Any] {
        try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
    }

    /// The names of the targets listed under, for example, BuildAction/BuildActionEntries.
    func targets(in scheme: XMLElement, _ action: String, _ list: String) throws -> Set<String> {
        Set(try scheme.nodes(forXPath: "\(action)/\(list)/*/BuildableReference/@BlueprintName").compactMap(\.stringValue))
    }

    /// The scripts this plugin put into one of the scheme's action lists.
    func ownScripts(in scheme: XMLElement, _ path: String) throws -> [String] {
        try scheme.nodes(forXPath: "\(path)/ExecutionAction/ActionContent/@scriptText")
            .compactMap(\.stringValue)
            .filter { $0.contains("xcode-actions.sh") }
    }
}

@Suite("The `swift package app` plugin", .serialized)
struct PluginTests {
    let fixture: Fixture

    init() throws {
        fixture = try Fixture.shared.get()
    }

    // MARK: Settings

    @Test func settingsAreReadByEvaluatingThePackageManifest() throws {
        // A computed value: a text search of Package.swift would not find "42".
        try fixture.reset(Manifest(bundleVersion: "String(40 + 2)"))
        let (status, output) = try fixture.plugin("settings")
        #expect(status == 0, "\(output)")
        #expect(output.contains("name:               FixtureApp"))
        #expect(output.contains("executable target:  FixtureApp"))
        #expect(output.contains("bundle identifier:  \(fixture.bundleIdentifier)"))
        #expect(output.contains("version (build):    1.0 (42)"))
        #expect(output.contains("minimum iOS:        17.0"))
        #expect(output.contains("device families:    [1]"))
    }

    @Test func packageWithoutAnAppProductGetsAnExplanation() throws {
        try fixture.reset(Manifest(declaresApp: false))
        let (status, output) = try fixture.plugin("settings")
        #expect(status != 0)
        #expect(output.contains("declares no app product"))
        #expect(output.contains("#if APP_BUNDLER"))
    }

    // MARK: UI tests from the terminal

    @Test func resultBundlePathThatIsAFileIsRefusedBeforeBuilding() throws {
        try fixture.reset()
        let file = fixture.directory.appendingPathComponent("report.xcresult")
        try Data("keep me".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let (status, output) = try fixture.plugin("ui-test", "--result-bundle-path", "report.xcresult")
        #expect(status != 0)
        #expect(output.contains("report.xcresult is a file, not a result bundle"), "\(output)")
        #expect(!output.contains("Building for"), "the app should not have been built")
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep me")
    }

    // MARK: The scheme

    @Test func schemeCoversBuildRunAndTest() throws {
        try fixture.reset()
        let (status, output) = try fixture.plugin("xcode", "--no-open")
        #expect(status == 0, "\(output)")

        let scheme = try fixture.schemeDocument()
        // Every target, so that Xcode reports coverage for the package's own code too.
        #expect(try fixture.targets(in: scheme, "BuildAction", "BuildActionEntries") == ["FixtureApp", "Kit", "FixtureUITests", "KitTests"])
        #expect(try fixture.targets(in: scheme, "TestAction", "Testables") == ["FixtureUITests", "KitTests"])
        #expect(try fixture.ownScripts(in: scheme, "BuildAction/PostActions").count == 1)
        #expect(try fixture.ownScripts(in: scheme, "TestAction/PreActions").count == 1)
        #expect(try fixture.ownScripts(in: scheme, "TestAction/PostActions").count == 1)
        #expect(try fixture.ownScripts(in: scheme, "LaunchAction/PreActions").count == 1)

        // Run launches the assembled bundle, not the bare executable.
        let runnable = try scheme.nodes(forXPath: "LaunchAction/PathRunnable/@FilePath").compactMap(\.stringValue)
        #expect(runnable == ["\(fixture.output.path)/FixtureApp.app"])
        #expect(try scheme.nodes(forXPath: "LaunchAction/BuildableProductRunnable").isEmpty)

        let variables = try scheme.nodes(forXPath: "TestAction/EnvironmentVariables/EnvironmentVariable[@key='APP_BUNDLER_UI_TEST_REQUESTS']/@value").compactMap(\.stringValue)
        #expect(variables == ["\(fixture.output.path)/Requests"])
        #expect(try scheme.nodes(forXPath: "TestAction/@codeCoverageEnabled").first?.stringValue == "YES")
    }

    @Test func schemeIsNamedAfterTheOneXcodeWouldMakeForTheApp() throws {
        // One product: Xcode's only scheme is named after the package.
        try fixture.reset(Manifest(hasLibraryProduct: false))
        try fixture.plugin("xcode", "--no-open")
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.schemes.path) == ["Fixture.xcscheme"])

        // Several products: Xcode makes one per product, and the app's is the one to replace.
        // The scheme moves to the new name, with what was added to it.
        let old = fixture.schemes.appendingPathComponent("Fixture.xcscheme")
        try String(contentsOf: old, encoding: .utf8)
            .replacingOccurrences(of: "</LaunchAction>", with: #"<CommandLineArguments><CommandLineArgument argument="-Mine YES" isEnabled="YES"></CommandLineArgument></CommandLineArguments></LaunchAction>"#)
            .write(to: old, atomically: true, encoding: .utf8)
        try fixture.write(Manifest())
        let (status, output) = try fixture.plugin("xcode", "--no-open")
        #expect(status == 0, "\(output)")
        #expect(output.contains("Wrote scheme FixtureApp.xcscheme"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.schemes.path) == ["FixtureApp.xcscheme"])
        #expect(try String(contentsOf: fixture.scheme, encoding: .utf8).contains("-Mine YES"))
    }

    @Test func targetsThePackageUsesOnlyOnSomePlatformsAreLeftOut() throws {
        // Xcode would build MacOnly and its tests for the simulator, where AppKit is missing,
        // and PhoneOnly for a Mac destination, where UIKit is.
        try fixture.reset(Manifest(hasPlatformTargets: true))
        let (status, output) = try fixture.plugin("xcode", "--no-open")
        #expect(status == 0, "\(output)")
        let scheme = try fixture.schemeDocument()
        #expect(try fixture.targets(in: scheme, "BuildAction", "BuildActionEntries") == ["FixtureApp", "Kit", "FixtureUITests", "KitTests"])
        #expect(try fixture.targets(in: scheme, "TestAction", "Testables") == ["FixtureUITests", "KitTests"])

        // An entry for it left in the scheme, by hand or by an older version, is removed too.
        var text = try String(contentsOf: fixture.scheme, encoding: .utf8)
        text = text.replacingOccurrences(
            of: "<BuildActionEntries>",
            with: #"<BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="MacOnly" BuildableName="MacOnly" BlueprintName="MacOnly" ReferencedContainer="container:"></BuildableReference></BuildActionEntry>"#
        )
        try text.write(to: fixture.scheme, atomically: true, encoding: .utf8)
        try fixture.plugin("xcode", "--no-open")
        #expect(try !fixture.targets(in: fixture.schemeDocument(), "BuildAction", "BuildActionEntries").contains("MacOnly"))
    }

    @Test func generatedFilesDoNotNameTheFolderOrTheUser() throws {
        try fixture.reset()
        try fixture.plugin("xcode", "--no-open")
        let written = try [fixture.scheme] + FileManager.default.contentsOfDirectory(at: fixture.support, includingPropertiesForKeys: nil)
        #expect(written.count == 4)
        for file in written {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains(fixture.directory.path), "\(file.lastPathComponent) names the package's folder")
            #expect(!text.contains(NSHomeDirectory()), "\(file.lastPathComponent) names the home folder")
        }
    }

    @Test func supportFilesDescribeTheAppAndItsUITests() throws {
        try fixture.reset()
        try fixture.plugin("xcode", "--no-open")

        let info = try fixture.plist(fixture.support.appendingPathComponent("Info.plist"))
        #expect(info["CFBundleIdentifier"] as? String == fixture.bundleIdentifier)
        #expect(info["CFBundleExecutable"] as? String == "FixtureApp")
        #expect(info["CFBundleShortVersionString"] as? String == "1.0")
        #expect(info["MinimumOSVersion"] as? String == "17.0")
        #expect(info["UIDeviceFamily"] as? [Int] == [1])

        let testRun = try fixture.plist(fixture.support.appendingPathComponent("UITests.xctestrun"))
        let configurations = try #require(testRun["TestConfigurations"] as? [[String: Any]])
        let targets = try #require(configurations.first?["TestTargets"] as? [[String: Any]])
        // The unit-test target is not a UI test and is left to Xcode.
        #expect(targets.map { $0["BlueprintName"] as? String } == ["FixtureUITests"])
        #expect(targets.first?["IsUITestBundle"] as? Bool == true)
        #expect(targets.first?["UITargetAppPath"] as? String == "__TESTROOT__/FixtureApp.app")
        #expect(targets.first?["TestHostPath"] as? String == "__TESTROOT__/FixtureUITests-Runner.app")

        #expect(FileManager.default.isExecutableFile(atPath: fixture.script.path))
        #expect(try fixture.run("/bin/sh", ["-n", fixture.script.path]).status == 0)
    }

    @Test func writingTheSchemeAgainChangesNothing() throws {
        try fixture.reset()
        try fixture.plugin("xcode", "--no-open")
        let first = try Data(contentsOf: fixture.scheme)
        try fixture.plugin("xcode", "--no-open")
        #expect(try Data(contentsOf: fixture.scheme) == first)
    }

    @Test func editsMadeInXcodeSurviveWritingAgain() throws {
        try fixture.reset()
        try fixture.plugin("xcode", "--no-open")

        // What Xcode's scheme editor would add: a launch argument and a script of one's own.
        var text = try String(contentsOf: fixture.scheme, encoding: .utf8)
        text = text.replacingOccurrences(
            of: "</LaunchAction>",
            with: #"<CommandLineArguments><CommandLineArgument argument="-Mine YES" isEnabled="YES"></CommandLineArgument></CommandLineArguments></LaunchAction>"#
        )
        text = text.replacingOccurrences(
            of: "<BuildActionEntries>",
            with: #"<PreActions><ExecutionAction ActionType="Xcode.IDEStandardExecutionActionsCore.ExecutionActionType.ShellScriptAction"><ActionContent title="Mine" scriptText="echo mine"></ActionContent></ExecutionAction></PreActions><BuildActionEntries>"#
        )
        try text.write(to: fixture.scheme, atomically: true, encoding: .utf8)

        try fixture.plugin("xcode", "--no-open")
        let scheme = try fixture.schemeDocument()
        #expect(try scheme.nodes(forXPath: "LaunchAction/CommandLineArguments/CommandLineArgument/@argument").first?.stringValue == "-Mine YES")
        #expect(try scheme.nodes(forXPath: "BuildAction/PreActions/ExecutionAction/ActionContent/@scriptText").first?.stringValue == "echo mine")
        // And the plugin's own parts are replaced, not added a second time.
        #expect(try fixture.ownScripts(in: scheme, "BuildAction/PostActions").count == 1)
        #expect(try fixture.ownScripts(in: scheme, "TestAction/PreActions").count == 1)
        #expect(try scheme.nodes(forXPath: "LaunchAction/PathRunnable").count == 1)
    }

    @Test func targetRemovedFromThePackageLeavesTheScheme() throws {
        try fixture.reset()
        try fixture.plugin("xcode", "--no-open")
        try fixture.write(Manifest(hasUnitTests: false))
        try fixture.plugin("xcode", "--no-open")
        let scheme = try fixture.schemeDocument()
        #expect(try fixture.targets(in: scheme, "TestAction", "Testables") == ["FixtureUITests"])
        #expect(try fixture.targets(in: scheme, "BuildAction", "BuildActionEntries") == ["FixtureApp", "Kit", "FixtureUITests"])
    }

    @Test func xcodesOwnSchemeOfTheSameNameIsKeptAsABackup() throws {
        try fixture.reset()
        try FileManager.default.createDirectory(at: fixture.scheme.deletingLastPathComponent(), withIntermediateDirectories: true)
        let theirs = #"<?xml version="1.0" encoding="UTF-8"?><Scheme version="1.7"><BuildAction></BuildAction></Scheme>"#
        try theirs.write(to: fixture.scheme, atomically: true, encoding: .utf8)

        try fixture.plugin("xcode", "--no-open")
        #expect(try String(contentsOf: fixture.scheme.appendingPathExtension("backup"), encoding: .utf8) == theirs)
        #expect(try fixture.ownScripts(in: fixture.schemeDocument(), "BuildAction/PostActions").count == 1)
    }

    @Test func packageWithOnlyAnAppGetsNoUITestFiles() throws {
        try fixture.reset(Manifest(hasUITests: false, hasUnitTests: false))
        let (status, output) = try fixture.plugin("xcode", "--no-open")
        #expect(status == 0, "\(output)")
        #expect(!FileManager.default.fileExists(atPath: fixture.support.appendingPathComponent("UITests.xctestrun").path))
        #expect(try String(contentsOf: fixture.script, encoding: .utf8).contains("UI_TEST_TARGETS=''"))
        #expect(try fixture.targets(in: fixture.schemeDocument(), "TestAction", "Testables").isEmpty)
    }

    // MARK: Doctor

    @Test func doctorPassesOnAPackageSetUpAsDocumented() throws {
        try fixture.reset()
        let (status, output) = try fixture.plugin("doctor")
        #expect(status == 0, "\(output)")
        #expect(output.contains("✓ App in Package.swift: FixtureApp (\(fixture.bundleIdentifier))"))
        #expect(output.contains("✓ UI-test targets: FixtureUITests"))
        #expect(!output.contains("  ! "))
    }

    @Test func doctorPointsOutAUITestTargetWithoutTheLibrary() throws {
        try fixture.reset(Manifest(uiTestsUseLibrary: false))
        let (status, output) = try fixture.plugin("doctor")
        #expect(status == 0, "\(output)")
        #expect(output.contains("! FixtureUITests does not depend on the AppUITesting library"))
    }

    // MARK: The script the scheme calls

    /// What Xcode passes to a scheme action after building for a simulator: here, a folder
    /// with a stand-in for the built executable.
    func simulatorBuild() throws -> [String: String] {
        let products = fixture.directory.deletingLastPathComponent().appendingPathComponent("Products-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: products.appendingPathComponent("FixtureApp"))
        return [
            "PLATFORM_NAME": "iphonesimulator",
            "BUILT_PRODUCTS_DIR": products.path,
            "WORKSPACE_PATH": fixture.directory.appendingPathComponent(".swiftpm/xcode/package.xcworkspace").path,
        ]
    }

    var builtApp: URL { fixture.output.appendingPathComponent("FixtureApp.app") }

    @Test func buildActionWrapsTheExecutableInAnAppBundle() throws {
        try fixture.reset()
        try fixture.plugin("xcode", "--no-open")
        let (status, output) = try fixture.run(fixture.script.path, ["bundle"], environment: try simulatorBuild())
        #expect(status == 0, "\(output)")
        #expect(FileManager.default.isExecutableFile(atPath: builtApp.appendingPathComponent("FixtureApp").path))
        #expect(try fixture.plist(builtApp.appendingPathComponent("Info.plist"))["CFBundleIdentifier"] as? String == fixture.bundleIdentifier)
        #expect(try fixture.run("/usr/bin/codesign", ["--verify", builtApp.path]).status == 0)
    }

    @Test func buildForAnotherPlatformRemovesTheSimulatorBundle() throws {
        try fixture.reset()
        try fixture.plugin("xcode", "--no-open")
        var environment = try simulatorBuild()
        try fixture.run(fixture.script.path, ["bundle"], environment: environment)
        #expect(FileManager.default.fileExists(atPath: builtApp.path))

        // Otherwise Run on a Mac destination would start the stale simulator build.
        environment["PLATFORM_NAME"] = "macosx"
        #expect(try fixture.run(fixture.script.path, ["bundle"], environment: environment).status == 0)
        #expect(!FileManager.default.fileExists(atPath: builtApp.path))
    }

    @Test func changedManifestReachesTheNextBuildWithoutRunningThePlugin() throws {
        try fixture.reset()
        try fixture.plugin("xcode", "--no-open")
        try fixture.write(Manifest(bundleVersion: #""7""#))

        let (status, output) = try fixture.run(fixture.script.path, ["bundle"], environment: try simulatorBuild())
        #expect(status == 0, "\(output)")
        #expect(try fixture.plist(builtApp.appendingPathComponent("Info.plist"))["CFBundleVersion"] as? String == "7")
    }

    @Test func schemeActionRecreatesMissingSupportFiles() throws {
        // A fresh clone that has the committed scheme and nothing else.
        try fixture.reset()
        try fixture.plugin("xcode", "--no-open")
        let action = try #require(try fixture.ownScripts(in: fixture.schemeDocument(), "BuildAction/PostActions").first)
        try FileManager.default.removeItem(at: fixture.support)

        let (status, output) = try fixture.run("/bin/sh", ["-c", action], environment: try simulatorBuild())
        #expect(status == 0, "\(output)")
        #expect(FileManager.default.isExecutableFile(atPath: fixture.script.path))
        #expect(FileManager.default.fileExists(atPath: builtApp.appendingPathComponent("Info.plist").path))
    }
}
