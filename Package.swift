// swift-tools-version: 6.0
//
//  Package.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import PackageDescription

let package = Package(
    name: "SwiftPMAppBundler",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        // `swift package app build|run|ui-test|settings|xcode|doctor`
        .plugin(name: "AppBundler", targets: ["AppBundler"]),
        // `AppUITestCase` and the `.appUI` trait, for a package's UI tests.
        .library(name: "AppUITesting", targets: ["AppUITesting"]),
    ],
    targets: [
        .plugin(
            name: "AppBundler",
            capability: .command(
                intent: .custom(verb: "app", description: "Build, run and UI-test an iOS app defined by this package"),
                permissions: []
            )
        ),
        .target(name: "AppUITesting"),
        // Fast tests of the library's own logic.
        .testTarget(name: "AppUITestingTests", dependencies: ["AppUITesting"]),
        // Runs the plugin on a small generated package and checks what it writes. Needs Xcode,
        // not a simulator.
        .testTarget(name: "AppBundlerPluginTests"),
    ]
)
