// swift-tools-version: 6.0
//
//  Package.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import PackageDescription

var products: [Product] = [
    .library(name: "DemoUI", targets: ["DemoUI"]),
]

// The app's settings. Only the `swift package app` plugin compiles this block (it defines
// APP_BUNDLER and supplies `.iOSApplication`); Xcode and plain SwiftPM skip it.
#if APP_BUNDLER
products.append(
    .iOSApplication(
        name: "DemoApp",
        targets: ["DemoApp"],
        bundleIdentifier: "com.example.DemoApp",
        displayVersion: "1.0",
        bundleVersion: "1",
        supportedDeviceFamilies: [.phone, .pad],
        supportedInterfaceOrientations: [.portrait, .landscapeLeft, .landscapeRight]
    )
)
#endif

let package = Package(
    name: "Demo",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: products,
    dependencies: [
        // Adds `swift package app build|run|ui-test|xcode|...`. In a package of your own
        // this is the repository's URL instead of a path; see the README.
        .package(name: "SwiftPMAppBundler", path: "../.."),
    ],
    targets: [
        // The package's own code.
        .target(name: "DemoUI"),
        // The app: an ordinary executable target with a SwiftUI @main, kept outside Sources.
        .executableTarget(name: "DemoApp", dependencies: ["DemoUI"], path: "App"),
        // UI tests: an ordinary test target whose name ends in "UITests".
        .testTarget(
            name: "DemoAppUITests",
            dependencies: [
                // The app under test. Also what puts its code into Xcode's code coverage.
                "DemoApp",
                .product(name: "AppUITesting", package: "SwiftPMAppBundler"),
            ]
        ),
    ]
)
