//
//  AppSettings.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation
import PackagePlugin

struct AppSettings {
    /// The `.iOSApplication(name:)`: names the bundle and is shown under the icon.
    var name: String
    /// The executable target behind the product; also the name of the built binary.
    var executable: String
    var bundleIdentifier: String
    var displayVersion: String
    var bundleVersion: String
    var minimumOS: String
    var deviceFamilies: [Int]
    var orientations: [String]
    /// Each target's dependencies on other targets of the package, with the platforms a
    /// condition limits them to (nil: all platforms). The plugin API does not show conditions.
    var dependencies: [String: [Dependency]] = [:]

    struct Dependency {
        var target: String
        var platforms: [String]?

        /// Whether it applies to both destinations the scheme is used with: an iOS simulator,
        /// and a Mac (where UI tests are skipped).
        var appliesOnIOSAndMac: Bool {
            guard let platforms else { return true }
            return platforms.contains("ios") && platforms.contains("macos")
        }
    }

    var summary: String {
        """
        name:               \(name)
        executable target:  \(executable)
        bundle identifier:  \(bundleIdentifier)
        version (build):    \(displayVersion) (\(bundleVersion))
        minimum iOS:        \(minimumOS)
        device families:    \(deviceFamilies)
        orientations:       \(orientations.joined(separator: ", "))
        """
    }

    /// The simulator app's Info.plist.
    var infoPlist: [String: Any] {
        [
            "CFBundleExecutable": executable,
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleName": name,
            "CFBundleDisplayName": name,
            "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleShortVersionString": displayVersion,
            "CFBundleVersion": bundleVersion,
            "CFBundleSupportedPlatforms": ["iPhoneSimulator"],
            "DTPlatformName": "iphonesimulator",
            "MinimumOSVersion": minimumOS,
            "LSRequiresIPhoneOS": true,
            "UIDeviceFamily": deviceFamilies,
            "UILaunchScreen": [String: Any](),
            "UISupportedInterfaceOrientations": orientations,
        ]
    }

    /// Evaluates `Package.swift` with the app product switched on.
    ///
    /// `.iOSApplication` comes from `AppleProductTypes`, a manifest module that ships only
    /// inside Xcode, and Xcode itself rejects app products in an ordinary package folder. So
    /// the package declares its app inside `#if APP_BUNDLER`, which nothing but this plugin
    /// defines: Xcode and plain SwiftPM skip the block entirely.
    ///
    /// Here the manifest is compiled against Xcode's manifest library with `APP_BUNDLER`
    /// defined and `AppleProductTypes` imported implicitly, then run; like every manifest, it
    /// prints the package description as JSON. This is a real evaluation, not a text search,
    /// so variables, helper functions and conditionals in `Package.swift` all work.
    /// Reads `targets[].dependencies` of the evaluated manifest. A dependency is recorded as
    /// `{"target": {"name": ..., "condition": {"platforms": [{"name": "ios"}, ...]}}}`, the
    /// same under `"byName"`, or under `"product"`; only the first two can name a target of
    /// this package. (`swift package dump-package` prints another, array-based form.)
    static func targetDependencies(in package: [String: Any]) -> [String: [Dependency]] {
        let targets = package["targets"] as? [[String: Any]] ?? []
        let names = Set(targets.compactMap { $0["name"] as? String })
        var result: [String: [Dependency]] = [:]
        for target in targets {
            guard let name = target["name"] as? String else { continue }
            result[name] = (target["dependencies"] as? [[String: Any]] ?? []).compactMap { entry in
                guard let fields = (entry["target"] ?? entry["byName"]) as? [String: Any],
                      let dependency = fields["name"] as? String, names.contains(dependency) else { return nil }
                let platforms = ((fields["condition"] as? [String: Any])?["platforms"] as? [[String: Any]])?
                    .compactMap { $0["name"] as? String }
                return Dependency(target: dependency, platforms: platforms)
            }
        }
        return result
    }

    static func load(context: PluginContext) throws -> AppSettings {
        let fm = FileManager.default
        let packageDirectory = context.package.directoryURL
        let developer = URL(fileURLWithPath: try capture(xcrun, ["xcode-select", "-p"]))
        let manifestAPI = developer
            .deletingLastPathComponent()
            .appending(path: "SharedFrameworks/SwiftPM.framework/Versions/A/SharedSupport/ManifestAPI")
        guard fm.fileExists(atPath: manifestAPI.appending(path: "AppleProductTypes.swiftmodule").path) else {
            throw Failure("Xcode's AppleProductTypes module was not found under \(manifestAPI.path). A full Xcode install must be selected (xcode-select).")
        }

        let tools = context.package.toolsVersion
        let work = context.pluginWorkDirectoryURL.appending(path: "manifest")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let binary = work.appending(path: "manifest")
        try run(xcrun, [
            "swiftc",
            "-I", manifestAPI.path, "-L", manifestAPI.path,
            "-lPackageDescription", "-lAppleProductTypes",
            "-Xlinker", "-rpath", "-Xlinker", manifestAPI.path,
            "-sdk", try capture(xcrun, ["--sdk", "macosx", "--show-sdk-path"]),
            "-swift-version", tools.major >= 6 ? "6" : "5",
            "-package-description-version", "\(tools.major).\(tools.minor).\(tools.patch)",
            "-D", "APP_BUNDLER",
            "-Xfrontend", "-import-module", "-Xfrontend", "AppleProductTypes",
            // Outside the package: a module cache stops working if its folder is moved.
            "-module-cache-path", fm.temporaryDirectory.appending(path: "AppBundlerPlugin-ModuleCache").path,
            packageDirectory.appending(path: "Package.swift").path,
            "-o", binary.path,
        ])
        // A compiled manifest is told where its package is with -context, and writes its JSON
        // to the file descriptor named by -fileno.
        let contextJSON = String(
            decoding: try JSONSerialization.data(withJSONObject: ["packageDirectory": packageDirectory.path]),
            as: UTF8.self
        )
        let json = try capture(binary, ["-fileno", "1", "-context", contextJSON], directory: packageDirectory)

        guard let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let package = root["package"] as? [String: Any] else {
            throw Failure("Could not read the evaluated Package.swift")
        }
        let products = package["products"] as? [[String: Any]] ?? []
        let dependencies = targetDependencies(in: package)

        // An app product is the one carrying an `iOSAppInfo` setting.
        for product in products {
            var settings: [String: Any] = [:]
            for entry in product["settings"] as? [[String: Any]] ?? [] {
                for (key, value) in entry { settings[key] = (value as? [String: Any])?["_0"] }
            }
            guard let appInfo = settings["iOSAppInfo"] as? [String: Any] else { continue }
            guard let name = product["name"] as? String,
                  let executable = (product["targets"] as? [String])?.first else { continue }
            guard let bundleIdentifier = settings["bundleIdentifier"] as? String else {
                throw Failure("The .iOSApplication product '\(name)' needs a bundleIdentifier")
            }

            let platforms = package["platforms"] as? [[String: Any]] ?? []
            let iOS = platforms.first { ($0["platform"] as? [String: Any])?["name"] as? String == "ios" }

            let familyCodes = ["phone": 1, "pad": 2]
            let families = (appInfo["supportedDeviceFamilies"] as? [String] ?? []).compactMap { familyCodes[$0] }

            let orientationNames = [
                "portrait": "UIInterfaceOrientationPortrait",
                "portraitUpsideDown": "UIInterfaceOrientationPortraitUpsideDown",
                "landscapeLeft": "UIInterfaceOrientationLandscapeLeft",
                "landscapeRight": "UIInterfaceOrientationLandscapeRight",
            ]
            // Each orientation is a single-key dictionary; per-device conditions are ignored.
            let orientations = (appInfo["supportedInterfaceOrientations"] as? [[String: Any]] ?? [])
                .compactMap { $0.keys.first.flatMap { orientationNames[$0] } }

            return AppSettings(
                name: name,
                executable: executable,
                bundleIdentifier: bundleIdentifier,
                displayVersion: settings["displayVersion"] as? String ?? "1.0",
                bundleVersion: settings["bundleVersion"] as? String ?? "1",
                // Without `platforms: [.iOS(...)]` there is nothing to read; assume iOS 17.
                minimumOS: iOS?["version"] as? String ?? "17.0",
                deviceFamilies: families.isEmpty ? [1, 2] : families,
                orientations: orientations.isEmpty ? ["UIInterfaceOrientationPortrait"] : orientations,
                dependencies: dependencies
            )
        }
        throw Failure("""
            Package.swift declares no app product. Add one, for example:

              var products: [Product] = []
              #if APP_BUNDLER
              products.append(.iOSApplication(name: "MyApp", targets: ["MyApp"], bundleIdentifier: "com.example.MyApp", ...))
              #endif

            and pass `products: products` to Package(...).
            """)
    }
}
