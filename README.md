# SwiftPM App Bundler

Run and UI-test the code of a Swift package as an iOS app, straight from the package: no
`.xcodeproj`, no `.swiftpm` playground folder. It is meant for quick prototyping, such as
building UI in a package and wanting to see it on a simulator without creating and
maintaining an Xcode project just to host it.

The package stays an ordinary package with a visible `Package.swift`. Its `Sources` remain
the package's own code; the app is a small extra target in its own folder, and Xcode's Run
and Test buttons work in the package window.

Swift Package Manager has no app or UI-test target types. This project fills the gap with a
command plugin and a small test-support library:

- **`swift package app`** turns an executable target into an iOS simulator app and runs it,
  and runs test targets as real UI tests.
- **`swift package app xcode`** writes one Xcode scheme into the package, after which
  **Run** launches the app with the debugger and **Test** (⌘U) runs unit and UI tests, with
  results, failure locations, screen recordings and code coverage in Xcode's own UI.

> **Status: experimental.** It works by building on parts of Xcode that are not documented
> interfaces, so an Xcode update can break it. It is tested with Xcode 27.3 and covers the
> iOS simulator only. See [Limitations](#limitations) before relying on it.

## Requirements

- macOS with a full Xcode installed and selected (`xcode-select -p`); tested with Xcode 27.3
- An iOS simulator runtime
- A package with `swift-tools-version` 6.0 or later

## Add an app to a package

Keep the package's code where it is and put the app in a folder of its own:

```
MyFeature/
├── Package.swift
├── Sources/MyFeature/      the package's own code (views, models, ...)
├── App/                    a small app that shows it
└── Tests/
```

`Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = [
    .library(name: "MyFeature", targets: ["MyFeature"]),
]

// The app's settings. Only the `swift package app` plugin compiles this block (it defines
// APP_BUNDLER and supplies `.iOSApplication`); Xcode and plain SwiftPM skip it.
#if APP_BUNDLER
products.append(
    .iOSApplication(
        name: "MyFeatureApp",
        targets: ["MyFeatureApp"],
        bundleIdentifier: "com.example.MyFeatureApp",
        displayVersion: "1.0",
        bundleVersion: "1",
        supportedDeviceFamilies: [.phone, .pad],
        supportedInterfaceOrientations: [.portrait, .landscapeLeft, .landscapeRight]
    )
)
#endif

let package = Package(
    name: "MyFeature",
    platforms: [.iOS(.v17)],
    products: products,
    dependencies: [
        .package(url: "https://github.com/siddarthgandhi/SwiftPMAppBundler.git", from: "0.1.2"),
    ],
    targets: [
        // The package's own code.
        .target(name: "MyFeature"),
        // The app: an ordinary executable target, kept outside Sources.
        .executableTarget(name: "MyFeatureApp", dependencies: ["MyFeature"], path: "App"),
    ]
)
```

`App/MyFeatureApp.swift` is a normal SwiftUI entry point that shows something from the package:

```swift
import MyFeature
import SwiftUI

@main
struct MyFeatureApp: App {
    var body: some Scene {
        WindowGroup { MyFeatureView() }
    }
}
```

The folder is your choice. The plugin only needs an executable target named in
`.iOSApplication(targets:)`, wherever its files are. If the app is the whole point of the
package, leave out `path:` and the library, and put the app in `Sources/<Target>` like any
other target:

```swift
targets: [
    .executableTarget(name: "MyApp"),   // files in Sources/MyApp
]
```

That is all an app needs. From a terminal, with a simulator booted:

```bash
swift package --disable-sandbox app run
```

## Use it in Xcode

Run this once in the package folder:

```bash
swift package --disable-sandbox app xcode
```

It writes one scheme and opens the package in Xcode. Choose that scheme and an iOS simulator,
then use Run and Test as in an app project.

- The scheme takes the place of the one Xcode would create for the app by itself, so it adds
  nothing to the scheme menu. In a package with a library and an app it is named after the
  app target, next to Xcode's own schemes for the library and the whole package. In a
  package with only an app it is named after the package and is the only scheme.
- The scheme lists the package's other targets too, so code coverage covers them. Targets
  the package uses only on some platforms (every dependency on them has a
  `.when(platforms:)` condition that leaves out iOS or macOS) are left out, so that choosing
  a simulator or a Mac never builds them where they don't compile.
- Run and UI tests work from this scheme. Xcode's other schemes still build and run unit
  tests; a UI test started from one of them fails with a message that says which command to
  run.
- Nothing it writes names your machine's folders. Commit
  `.swiftpm/xcode/xcshareddata/xcschemes/<name>.xcscheme` and a fresh clone runs and tests
  in Xcode with no setup command.
- When `Package.swift` changes, the next build in Xcode brings the generated files up to
  date by itself. Changes you make in Xcode's scheme editor (launch arguments, environment
  variables, your own script actions) are kept.

## Add UI tests

Add a test target whose name ends in `UITests`. It depends on the app target and on the
`AppUITesting` library:

```swift
.testTarget(
    name: "MyFeatureUITests",
    dependencies: [
        "MyFeatureApp",   // the app under test; also what puts its code into code coverage
        .product(name: "AppUITesting", package: "SwiftPMAppBundler"),
    ]
),
```

With XCTest, subclass `AppUITestCase` instead of `XCTestCase`:

```swift
import AppUITesting
import XCTest

final class MyFeatureUITests: AppUITestCase {
    @MainActor
    func testShowsWelcome() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["welcome"].waitForExistence(timeout: 10))
    }
}
```

With Swift Testing, add the `.appUI` trait to a test or a suite:

```swift
import AppUITesting
import Testing
import XCTest

@Test(.appUI) @MainActor func showsWelcome() {
    let app = XCUIApplication()
    app.launch()
    #expect(app.staticTexts["welcome"].waitForExistence(timeout: 10))
}
```

Run them with ⌘U in Xcode, or from a terminal:

```bash
swift package --disable-sandbox app ui-test
```

The command exits with an error when a test fails, and leaves an `.xcresult` bundle with the
failed tests' screenshots, attachments and screen recordings, ready for a CI job to upload. It
prints the bundle's path at the end. Pass `--result-bundle-path` to choose where it goes:

```bash
swift package --disable-sandbox app ui-test --result-bundle-path build/UITests.xcresult
```

Code coverage is switched on in the scheme. After ⌘U, open the Report navigator, select the
test run, then Coverage. The package's own targets each have a row; the app's source files
are listed under the UI-test target's row.

## Commands

All are run as `swift package --disable-sandbox app <command>`.

| Command | What it does |
| --- | --- |
| `build` | Builds the app for the iOS simulator |
| `run` | Builds, installs and launches the app on a simulator |
| `ui-test` | Builds the app and the UI-test targets, then runs them on a simulator |
| `xcode` | Writes the scheme and opens the package in Xcode (`--no-open` to only write) |
| `settings` | Prints the app settings read from `Package.swift` |
| `doctor` | Checks that Xcode and the package have everything the plugin needs |

Options: `--simulator <udid>` (default: the booted one), `--ui-tests <target>` to name UI-test
targets that do not end in `UITests` (repeatable), `--release`, and for `ui-test`,
`--result-bundle-path <path>`. That path is read relative to the package, gets `.xcresult`
added if its name lacks it, and is replaced on each run. By default the bundle is written to
`.build/plugins/AppBundler/outputs/UITests.xcresult`.

`--disable-sandbox` is needed because the plugin runs a nested `swift build`, talks to the
simulator and writes the scheme into the package.

## How it works

- **App settings.** `.iOSApplication` comes from a manifest module that ships inside Xcode,
  and Xcode only accepts it in `*.swiftpm` playground folders. Keeping it inside
  `#if APP_BUNDLER` hides it from Xcode and SwiftPM; the plugin compiles and runs the
  manifest with that flag set and reads the result, so variables and helper functions in
  `Package.swift` work.
- **App bundle.** The plugin (or, in Xcode, a post-build script in the scheme) wraps the
  built executable in a `.app` folder with a generated `Info.plist` and signs it ad hoc.
- **Run in Xcode.** The scheme's Run action launches that bundle instead of the bare
  executable.
- **UI tests.** Xcode runs every package test target as unit tests, which are not allowed to
  drive an app. Real UI tests have to run inside Apple's `XCTRunner` app. So when Xcode
  starts a UI test, `AppUITestCase` / `.appUI` does not run its body there: it hands the
  test to a helper the scheme starts on the Mac. The helper hosts the test bundle in a copy
  of `XCTRunner`, runs the selected tests with `xcodebuild test-without-building`, and the
  tests in Xcode report what happened there. From the terminal the plugin runs the same
  hosted bundle directly.
- **Coverage.** The app and the hosted test run write their coverage data into the folder
  Xcode collects from, and Xcode merges it into its own report.

## Limitations

- **iOS simulator only.** No real devices, no code signing with a team, no archives, no
  TestFlight or App Store builds. Choosing a Mac or a device as destination shows a message
  on Run, and UI tests are skipped there.
- **Only some app settings are used:** `name`, `targets`, `bundleIdentifier`,
  `displayVersion`, `bundleVersion`, `supportedDeviceFamilies`,
  `supportedInterfaceOrientations`, and the minimum iOS version from `platforms`. App icon,
  accent colour, capabilities (permission strings) and additional `Info.plist` content are
  not applied yet.
- **Only the executable and SwiftPM resource bundles are packaged.** Dynamic frameworks,
  entitlements, app extensions and watch apps are not supported yet.
- **One app per package.**
- **UI test bodies cannot be debugged with breakpoints from Xcode**, because they run in the
  helper's process. Breakpoints in the app during Run work normally.
- **A failing UI test reports when the whole UI-test run has ended**, because its screen
  recording is collected then.
- **Swift Testing UI tests** each get their own run in the runner app (XCTest UI tests share
  one), and their attachments are not passed on to Xcode's report.
- **Two checkouts of the same app on one Mac** share a temporary build folder
  (`/tmp/AppBundler/<bundle identifier>`), so do not run both at the same moment.
- **Undocumented Xcode behaviour.** The manifest module, the runner app, the scheme format
  and the way Xcode merges coverage data can all change. Run `swift package app doctor` and
  the self-test after updating Xcode.

## Example

[Examples/Demo](Examples/Demo) is a package laid out as above: a library in `Sources`, an app
in `App`, and UI tests written with both XCTest and Swift Testing. Open its `Package.swift`
in Xcode, choose an iOS simulator, and use Run and Test.

## Tests

```bash
swift test
```

runs the package's own tests in under a minute, without a simulator:

- `Tests/AppUITestingTests` checks the library: reading results from the runner's log,
  grouping tests into one run, and passing on a failed test's attachments.
- `Tests/AppBundlerPluginTests` runs the real `swift package app` command on a small package
  it creates, and checks the settings it reads and the scheme, files and script it writes.

```bash
./selftest.sh
```

runs those, then takes the example through everything described above on a simulator
(terminal commands, the scheme, tests, failures, coverage, a moved copy, a package with only
an app) and prints one line per check. It takes several minutes. Run it after updating Xcode
and before a release.

## Author

Siddarth Gandhi

## License

MIT. See [LICENSE](LICENSE).
