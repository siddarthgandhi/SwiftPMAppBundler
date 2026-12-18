//
//  XcodeIntegration.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation
import PackagePlugin

/// Making Xcode's Run and Test buttons work from the plain package window.
///
/// Xcode builds a package's executable target for the simulator as a bare binary, which
/// cannot run as an app, and it runs every package test target as unit tests, which are not
/// allowed to drive an app. Neither can be changed from `Package.swift`. What a package can
/// carry is a scheme, so `swift package app xcode` writes one. It is named after the package,
/// because that is the name of the scheme Xcode would otherwise create by itself: taking the
/// name leaves exactly one scheme.
///
/// - Build: after each build, a script wraps the binary Xcode just built into `<App>.app`.
/// - Run: the scheme launches that bundle (not the bare binary), with the debugger.
/// - Test: every test target runs natively, so results appear in Xcode as usual. UI tests
///   use the `AppUITesting` library, which, instead of running them in the unit-test process,
///   hands them to a helper this scheme starts on the Mac. The helper hosts the test bundle
///   in Apple's XCTRunner, runs the tests with `xcodebuild test-without-building`, and the
///   tests report what happened there.
///
/// Nothing the plugin writes mentions where the package is. The scheme finds its script
/// through `WORKSPACE_PATH`, which Xcode sets for scheme actions; the script and the files it
/// needs sit in the package's `.swiftpm/AppBundler` folder; and the bundles are assembled in
/// a fixed temporary folder named after the app's bundle identifier. So the package can be
/// moved or renamed freely, and the scheme can be committed.
///
/// The script notices when `Package.swift` has changed since it was written (or when it is
/// missing, as in a fresh clone that only has the scheme) and runs this command again by
/// itself. Running it again keeps whatever else was changed in the scheme.
extension Job {
    /// The script the scheme calls and the files it needs, inside the package.
    var supportDirectory: URL { packageDirectory.appending(path: ".swiftpm/AppBundler") }
    /// Where the scheme's scripts keep the bundles they assemble. The scheme's Run action has
    /// to name the app bundle by a full path, so this is a fixed place that does not depend on
    /// the package's location or the user. Two checkouts of one app share it; each build
    /// replaces the bundle before it is used, so that only matters when both run at once.
    var xcodeDirectory: URL { URL(fileURLWithPath: "/tmp/AppBundler/\(settings.bundleIdentifier)") }
    /// Where UI tests started by Xcode leave requests for the helper, and find the answers.
    var requestsDirectory: URL { xcodeDirectory.appending(path: "Requests") }
    /// What marks a scheme action as written by this plugin.
    var scriptName: String { "xcode-actions.sh" }
    /// The scheme takes the name of the one Xcode would create for the app by itself, and so
    /// takes its place: a scheme file wins over an automatic scheme of the same name. For a
    /// package with one product Xcode makes a single scheme named after the package; with
    /// more it makes one per product (plus `<Package>-Package`), and the app's is the one
    /// that would otherwise launch the bare executable.
    var schemeName: String {
        guard context.package.products.count > 1 else { return context.package.displayName }
        let product = context.package.products(ofType: ExecutableProduct.self)
            .first { $0.mainTarget.name == settings.executable }
        return product?.name ?? settings.executable
    }
    var schemeURL: URL {
        packageDirectory.appending(path: ".swiftpm/xcode/xcshareddata/xcschemes/\(schemeName).xcscheme")
    }

    /// Identifies the `Package.swift` the generated files were made from.
    func manifestFingerprint() throws -> String {
        let output = try capture(URL(fileURLWithPath: "/usr/bin/shasum"), ["-a", "256", packageDirectory.appending(path: "Package.swift").path])
        return String(output.prefix { $0 != " " })
    }

    func setUpXcode(uiTestTargets: [String]) throws -> URL {
        try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true)

        // Everything the scripts need that comes from Package.swift is written out now.
        try writePlist(settings.infoPlist, to: supportDirectory.appending(path: "Info.plist"), format: .xml)
        let testRun = supportDirectory.appending(path: "UITests.xctestrun")
        if uiTestTargets.isEmpty {
            try? fm.removeItem(at: testRun)
        } else {
            try writePlist(testRunPlist(for: uiTestTargets), to: testRun, format: .xml)
        }
        // Written to a new file and moved into place, so a script that is running (it may be
        // the one that started this command) is not changed under its feet.
        let script = supportDirectory.appending(path: scriptName)
        try actionsScript(uiTestTargets: uiTestTargets).write(to: script, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        try fm.createDirectory(at: schemeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        for existing in try fm.contentsOfDirectory(at: schemeURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        where existing.pathExtension == "xcscheme" && existing.lastPathComponent != schemeURL.lastPathComponent {
            // A scheme this plugin wrote earlier under another name (the package's products
            // changed). It moves to the new name, so that edits made to it are kept.
            if (try? String(contentsOf: existing, encoding: .utf8))?.contains(scriptName) == true {
                if fm.fileExists(atPath: schemeURL.path) {
                    try fm.removeItem(at: existing)
                } else {
                    try fm.moveItem(at: existing, to: schemeURL)
                }
            }
        }

        let fresh = try XMLDocument(xmlString: schemeXML(uiTestTargets: uiTestTargets), options: [])
        var document = fresh
        if let text = try? String(contentsOf: schemeURL, encoding: .utf8) {
            if text.contains(scriptName), let existing = try? XMLDocument(xmlString: text, options: []) {
                // Ours already: bring our parts up to date and leave everything else alone.
                try update(existing, from: fresh)
                document = existing
            } else {
                // Someone else's scheme of the same name (usually Xcode's default): keep a copy.
                let backup = schemeURL.appendingPathExtension("backup")
                try? fm.removeItem(at: backup)
                try fm.moveItem(at: schemeURL, to: backup)
            }
        }
        let text = document.xmlString(options: [.nodePrettyPrint]) + "\n"
        // Left untouched when nothing changed, so Xcode does not reload it for no reason.
        if (try? String(contentsOf: schemeURL, encoding: .utf8)) != text {
            try text.write(to: schemeURL, atomically: true, encoding: .utf8)
        }
        return schemeURL
    }

    // MARK: The script the scheme calls

    func actionsScript(uiTestTargets: [String]) throws -> String {
        """
        #!/bin/sh
        # Generated by `swift package app xcode`. Called by the package's scheme in Xcode, which
        # passes the build settings of the app target in the environment. Do not edit: it is
        # rewritten whenever Package.swift changes.

        # The files written next to this script, the package, and where bundles are assembled.
        SUPPORT="$(cd "$(dirname "$0")" && pwd)"
        PACKAGE="$(cd "$SUPPORT/../.." && pwd)"
        HERE=\(shellQuoted(xcodeDirectory.path))
        REQUESTS=\(shellQuoted(requestsDirectory.path))
        APP_NAME=\(shellQuoted(settings.name))
        EXECUTABLE=\(shellQuoted(settings.executable))
        BUNDLE_ID=\(shellQuoted(settings.bundleIdentifier))
        UI_TEST_TARGETS=\(shellQuoted(uiTestTargets.joined(separator: " ")))
        FINGERPRINT=\(shellQuoted(try manifestFingerprint()))
        APP="$HERE/$APP_NAME.app"
        # The Xcode that is running this, also for the tools started from here.
        DEVELOPER="${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p)}"
        mkdir -p "$HERE"

        # A clean environment: Xcode's build settings would mislead a nested build or test run.
        clean() {
            /usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" DEVELOPER_DIR="$DEVELOPER" "$@"
        }

        # Package.swift changed since this script was written: write everything again, then
        # start over as the new script.
        if [ "$1" != serve ] && [ -z "$APP_BUNDLER_REFRESHED" ]; then
            CURRENT="$(/usr/bin/shasum -a 256 "$PACKAGE/Package.swift" | cut -d' ' -f1)"
            if [ "$CURRENT" != "$FINGERPRINT" ]; then
                (cd "$PACKAGE" && clean /usr/bin/xcrun swift package --disable-sandbox app xcode --no-open) > "$HERE/refresh.log" 2>&1
                APP_BUNDLER_REFRESHED=1 exec "$0" "$@"
            fi
        fi

        # Only simulator builds are handled.
        if [ "$PLATFORM_NAME" != "iphonesimulator" ]; then
            case "$1" in
                bundle)
                    # So that Run cannot start a build left over from a simulator.
                    rm -rf "$APP"
                    ;;
                check-destination)
                    if [ -n "$PLATFORM_NAME" ]; then
                        MESSAGE="This scheme builds $APP_NAME for the iOS simulator only. Choose a simulator as the run destination, then run again."
                        /usr/bin/osascript -e "display alert \\"$APP_NAME runs on an iOS simulator\\" message \\"$MESSAGE\\"" > /dev/null 2>&1 &
                        # A failing action also stops the launch.
                        echo "error: $MESSAGE" >&2
                        exit 1
                    fi
                    ;;
            esac
            exit 0
        fi

        # Each action keeps a log; the helper's output is redirected where it is started.
        case "$1" in
            serve) ;;
            *) exec > "$HERE/$1.log" 2>&1 ;;
        esac

        sign() {
            /usr/bin/codesign --force --sign - --timestamp=none "$1"
        }

        # Wrap the binary Xcode built into an app bundle.
        bundle_app() {
            rm -rf "$APP" &&
            mkdir -p "$APP" &&
            cp "$BUILT_PRODUCTS_DIR/$EXECUTABLE" "$APP/$EXECUTABLE" || return 1
            for bundle in "$BUILT_PRODUCTS_DIR"/*.bundle; do
                if [ -e "$bundle" ]; then cp -R "$bundle" "$APP/" || return 1; fi
            done
            cp "$SUPPORT/Info.plist" "$APP/Info.plist" &&
            sign "$APP"
        }

        # Host each UI-test bundle Xcode built in a copy of Apple's runner app.
        make_runners() {
            TEMPLATE="$DEVELOPER/Platforms/iPhoneSimulator.platform/Developer/Library/Xcode/Agents/XCTRunner.app"
            for TARGET in $UI_TEST_TARGETS; do
                RUNNER="$HERE/$TARGET-Runner.app"
                rm -rf "$RUNNER" &&
                cp -R "$TEMPLATE" "$RUNNER" &&
                mv "$RUNNER/XCTRunner" "$RUNNER/$TARGET-Runner" &&
                /usr/bin/plutil -replace CFBundleExecutable -string "$TARGET-Runner" "$RUNNER/Info.plist" &&
                /usr/bin/plutil -replace CFBundleName -string "$TARGET-Runner" "$RUNNER/Info.plist" &&
                /usr/bin/plutil -replace CFBundleIdentifier -string "$BUNDLE_ID.$TARGET.xctrunner" "$RUNNER/Info.plist" &&
                mkdir -p "$RUNNER/PlugIns" &&
                cp -R "$BUILT_PRODUCTS_DIR/$TARGET.xctest" "$RUNNER/PlugIns/" &&
                sign "$RUNNER/PlugIns/$TARGET.xctest" &&
                sign "$RUNNER" || return 1
            done
        }

        stop_helper() {
            rm -f "$REQUESTS/.running"
            if [ -f "$HERE/helper.pid" ]; then
                PID="$(cat "$HERE/helper.pid")"
                /usr/bin/pkill -P "$PID" 2>/dev/null
                kill "$PID" 2>/dev/null
                rm -f "$HERE/helper.pid"
            fi
        }

        # Start the helper that runs UI tests on behalf of the tests Xcode starts. It has to be
        # a separate process on the Mac: a test process inside the simulator cannot run xcodebuild.
        start_helper() {
            stop_helper
            [ -n "$UI_TEST_TARGETS" ] || exit 0
            rm -rf "$REQUESTS" "$HERE/Results"
            mkdir -p "$REQUESTS" "$HERE/Results"
            : > "$REQUESTS/.running"
            /usr/bin/nohup "$0" serve > "$HERE/helper.log" 2>&1 < /dev/null &
            echo $! > "$HERE/helper.pid"
        }

        # The helper. A request is a file: the simulator, where Xcode collects coverage data
        # (empty when coverage is off), then one test per line. All its tests run in one session;
        # the tests waiting in Xcode read their results from the log as it grows.
        serve() {
            PREPARED=no
            IDLE=0
            # Gives up after half an hour without requests, in case Xcode never says stop.
            while [ -e "$REQUESTS/.running" ] && [ "$IDLE" -lt 9000 ]; do
                FOUND=no
                for REQUEST in "$REQUESTS"/*.request; do
                    [ -e "$REQUEST" ] || continue
                    FOUND=yes
                    IDLE=0
                    ID="$(basename "$REQUEST" .request)"
                    UDID="$(sed -n 1p "$REQUEST")"
                    PROFILE="$(sed -n 2p "$REQUEST")"
                    sed -n '3,$p' "$REQUEST" > "$REQUESTS/$ID.tests"
                    rm -f "$REQUEST"
                    set --
                    while IFS= read -r TEST; do
                        if [ -n "$TEST" ]; then set -- "$@" "-only-testing:$TEST"; fi
                    done < "$REQUESTS/$ID.tests"
                    LOG="$REQUESTS/$ID.log"

                    if [ "$PREPARED" = no ]; then
                        if { bundle_app && make_runners; } > "$HERE/prepare.log" 2>&1; then PREPARED=yes; fi
                    fi
                    if [ "$PREPARED" = yes ]; then
                        # The test-run description names the bundles relative to its own folder.
                        TESTRUN="$HERE/UITests-$ID.xctestrun"
                        cp "$SUPPORT/UITests.xctestrun" "$TESTRUN"
                        if [ -n "$PROFILE" ]; then
                            # Coverage is on. Xcode merges every .profraw file in the folder its own
                            # test process writes to, so the app and the real test run write there
                            # too. "%c" keeps the file current without the process having to exit
                            # cleanly; "%p" is the process id.
                            COVERAGE="$(dirname "$PROFILE")"
                            INDEX=0
                            for TARGET in $UI_TEST_TARGETS; do
                                KEY="TestConfigurations.0.TestTargets.$INDEX"
                                /usr/bin/plutil -insert "$KEY.UITargetAppEnvironmentVariables" -dictionary "$TESTRUN"
                                /usr/bin/plutil -insert "$KEY.UITargetAppEnvironmentVariables.LLVM_PROFILE_FILE" -string "$COVERAGE/%c$ID-app-%p.profraw" "$TESTRUN"
                                /usr/bin/plutil -insert "$KEY.EnvironmentVariables.LLVM_PROFILE_FILE" -string "$COVERAGE/%c$ID-tests-%p.profraw" "$TESTRUN"
                                INDEX=$((INDEX + 1))
                            done
                        fi
                        clean /usr/bin/xcrun xcodebuild test-without-building \\
                            -xctestrun "$TESTRUN" \\
                            -destination "platform=iOS Simulator,id=$UDID" \\
                            "$@" \\
                            -resultBundlePath "$HERE/Results/$ID.xcresult" > "$LOG" 2>&1
                        CODE=$?
                        rm -f "$TESTRUN"
                        if [ "$CODE" -ne 0 ]; then
                            # What the run kept for its failed tests (screen recording, screenshots),
                            # for Xcode's report.
                            clean /usr/bin/xcrun xcresulttool export attachments \\
                                --path "$HERE/Results/$ID.xcresult" \\
                                --output-path "$REQUESTS/$ID.attachments" > /dev/null 2>&1
                        fi
                    else
                        cp "$HERE/prepare.log" "$LOG"
                        CODE=70
                    fi
                    echo "$(date '+%H:%M:%S') ran $# test(s) on $UDID: exit $CODE, coverage: ${PROFILE:-off}"

                    echo "$CODE" > "$REQUESTS/$ID.ending"
                    mv "$REQUESTS/$ID.ending" "$REQUESTS/$ID.done"
                done
                if [ "$FOUND" = no ]; then
                    sleep 0.2
                    IDLE=$((IDLE + 1))
                fi
            done
            rm -f "$REQUESTS/.running"
        }

        case "$1" in
            bundle) bundle_app ;;
            start-helper) start_helper ;;
            stop-helper) stop_helper ;;
            serve) serve ;;
        esac

        """
    }

    func shellQuoted(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: The scheme

    /// Brings the parts of an existing scheme that belong to this plugin up to date, taking
    /// them from a freshly generated one, and leaves the rest (launch arguments, environment
    /// variables, diagnostics, other actions) as it is.
    func update(_ existing: XMLDocument, from fresh: XMLDocument) throws {
        guard let old = existing.rootElement(), let new = fresh.rootElement() else {
            throw Failure("The scheme at \(schemeURL.path) could not be read")
        }
        func child(_ parent: XMLElement, _ name: String) -> XMLElement {
            if let found = parent.elements(forName: name).first { return found }
            let made = XMLElement(name: name)
            parent.addChild(made)
            return made
        }
        func copy(_ element: XMLElement) -> XMLElement { element.copy() as! XMLElement }
        func target(of entry: XMLElement) -> String? {
            entry.elements(forName: "BuildableReference").first?.attribute(forName: "BlueprintName")?.stringValue
        }
        // Replaces the script actions this plugin wrote; other actions stay.
        func replaceActions(_ container: String, in oldAction: XMLElement, from newAction: XMLElement) {
            let ours = newAction.elements(forName: container).first?.elements(forName: "ExecutionAction") ?? []
            if oldAction.elements(forName: container).isEmpty && ours.isEmpty { return }
            let list = child(oldAction, container)
            for action in list.elements(forName: "ExecutionAction") {
                let script = action.elements(forName: "ActionContent").first?.attribute(forName: "scriptText")?.stringValue ?? ""
                if script.contains(scriptName) { list.removeChild(at: action.index) }
            }
            for action in ours { list.addChild(copy(action)) }
        }
        // Adds entries for targets that are missing and drops entries for targets that are gone.
        func reconcile(_ list: String, entries: String, in oldAction: XMLElement, from newAction: XMLElement, known: Set<String>) {
            let container = child(oldAction, list)
            for entry in container.elements(forName: entries) {
                if let name = target(of: entry), !known.contains(name) { container.removeChild(at: entry.index) }
            }
            let present = Set(container.elements(forName: entries).compactMap(target(of:)))
            for entry in newAction.elements(forName: list).first?.elements(forName: entries) ?? [] {
                if let name = target(of: entry), !present.contains(name) { container.addChild(copy(entry)) }
            }
        }

        // Entries for targets that left the package, or that it uses only on some platforms,
        // are removed.
        let buildable = Set(context.package.targets.map(\.name)).subtracting(platformLimitedTargets)

        let oldBuild = child(old, "BuildAction"), newBuild = child(new, "BuildAction")
        replaceActions("PostActions", in: oldBuild, from: newBuild)
        reconcile("BuildActionEntries", entries: "BuildActionEntry", in: oldBuild, from: newBuild, known: buildable)

        let oldTest = child(old, "TestAction"), newTest = child(new, "TestAction")
        replaceActions("PreActions", in: oldTest, from: newTest)
        replaceActions("PostActions", in: oldTest, from: newTest)
        reconcile("Testables", entries: "TestableReference", in: oldTest, from: newTest, known: buildable.intersection(testTargets))
        let variables = child(oldTest, "EnvironmentVariables")
        let ourVariables = child(newTest, "EnvironmentVariables").elements(forName: "EnvironmentVariable")
        let ourKeys = Set(ourVariables.compactMap { $0.attribute(forName: "key")?.stringValue })
        for variable in variables.elements(forName: "EnvironmentVariable") {
            if let key = variable.attribute(forName: "key")?.stringValue, ourKeys.contains(key) {
                variables.removeChild(at: variable.index)
            }
        }
        for variable in ourVariables { variables.addChild(copy(variable)) }

        let oldLaunch = child(old, "LaunchAction"), newLaunch = child(new, "LaunchAction")
        replaceActions("PreActions", in: oldLaunch, from: newLaunch)
        // What Run launches is always the bundle the build script assembles.
        for name in ["PathRunnable", "BuildableProductRunnable", "MacroExpansion"] {
            for element in oldLaunch.elements(forName: name) { oldLaunch.removeChild(at: element.index) }
        }
        for runnable in newLaunch.elements(forName: "PathRunnable") { oldLaunch.addChild(copy(runnable)) }
    }

    func schemeXML(uiTestTargets: [String]) -> String {
        func xml(_ string: String) -> String {
            string
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        // Package targets are referenced by name, in the package itself ("container:").
        func reference(_ target: String) -> String {
            """
            <BuildableReference
                           BuildableIdentifier = "primary"
                           BlueprintIdentifier = "\(xml(target))"
                           BuildableName = "\(xml(target))"
                           BlueprintName = "\(xml(target))"
                           ReferencedContainer = "container:">
                        </BuildableReference>
            """
        }
        func action(title: String, argument: String) -> String {
            // Xcode gives scheme actions the path of the package's workspace, which is always
            // <package>/.swiftpm/xcode/package.xcworkspace. That locates the package and the
            // script. If the script is not there (a fresh clone that only has the scheme), this
            // plugin is run first to write it.
            // One line: line breaks inside an XML attribute do not survive being rewritten.
            let refresh = #"(cd "$P" && /usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" DEVELOPER_DIR="${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p)}" /usr/bin/xcrun swift package --disable-sandbox app xcode --no-open) > /dev/null 2>&1"#
            let command = #"P="${WORKSPACE_PATH%/.swiftpm/xcode/package.xcworkspace}"; S="$P/.swiftpm/AppBundler/"# + scriptName
                + #""; [ -x "$S" ] || "# + refresh + #"; "$S" "# + argument
            return """
            <ExecutionAction
                        ActionType = "Xcode.IDEStandardExecutionActionsCore.ExecutionActionType.ShellScriptAction">
                        <ActionContent
                           title = "\(xml(title))"
                           scriptText = "\(xml(command))">
                           <EnvironmentBuildable>
                              \(reference(settings.executable))
                           </EnvironmentBuildable>
                        </ActionContent>
                     </ExecutionAction>
            """
        }

        func buildEntry(_ target: String, testOnly: Bool) -> String {
            let always = testOnly ? "NO" : "YES"
            return """
                     <BuildActionEntry
                        buildForTesting = "YES"
                        buildForRunning = "\(always)"
                        buildForProfiling = "\(always)"
                        buildForArchiving = "\(always)"
                        buildForAnalyzing = "\(always)">
                        \(reference(target))
                     </BuildActionEntry>
            """
        }
        // The package's other targets are listed too: Xcode reports code coverage only for
        // targets the scheme names, and the code being tried out usually lives in them. Not
        // the ones the package uses only on some platforms: see `platformLimitedTargets`.
        let excluded = platformLimitedTargets
        let libraries = libraryTargets.filter { !excluded.contains($0) }
        let tests = testTargets.filter { !excluded.contains($0) }
        let otherEntries = (libraries.map { buildEntry($0, testOnly: false) }
            + tests.map { buildEntry($0, testOnly: true) }).joined(separator: "\n")

        let testables = tests.map { target in
            """
                     <TestableReference
                        skipped = "NO">
                        \(reference(target))
                     </TestableReference>
            """
        }.joined(separator: "\n")

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <Scheme
           LastUpgradeVersion = "2730"
           version = "1.7">
           <BuildAction
              parallelizeBuildables = "YES"
              buildImplicitDependencies = "YES">
              <PostActions>
                 \(action(title: "Bundle app", argument: "bundle"))
              </PostActions>
              <BuildActionEntries>
        \(buildEntry(settings.executable, testOnly: false))
        \(otherEntries)
              </BuildActionEntries>
           </BuildAction>
           <TestAction
              buildConfiguration = "Debug"
              selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
              selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
              shouldUseLaunchSchemeArgsEnv = "NO"
              codeCoverageEnabled = "YES">
              <PreActions>
                 \(action(title: "Start UI-test helper", argument: "start-helper"))
              </PreActions>
              <PostActions>
                 \(action(title: "Stop UI-test helper", argument: "stop-helper"))
              </PostActions>
              <Testables>
        \(testables)
              </Testables>
              <EnvironmentVariables>
                 <EnvironmentVariable
                    key = "APP_BUNDLER_UI_TEST_REQUESTS"
                    value = "\(xml(requestsDirectory.path))"
                    isEnabled = "YES">
                 </EnvironmentVariable>
              </EnvironmentVariables>
           </TestAction>
           <LaunchAction
              buildConfiguration = "Debug"
              selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
              selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
              launchStyle = "0"
              useCustomWorkingDirectory = "NO"
              ignoresPersistentStateOnLaunch = "NO"
              debugDocumentVersioning = "YES"
              debugServiceExtension = "internal"
              allowLocationSimulation = "YES">
              <PreActions>
                 \(action(title: "Check run destination", argument: "check-destination"))
              </PreActions>
              <PathRunnable
                 runnableDebuggingMode = "0"
                 FilePath = "\(xml(xcodeDirectory.appending(path: "\(settings.name).app").path))">
              </PathRunnable>
           </LaunchAction>
           <ProfileAction
              buildConfiguration = "Release"
              shouldUseLaunchSchemeArgsEnv = "YES"
              savedToolIdentifier = ""
              useCustomWorkingDirectory = "NO"
              debugDocumentVersioning = "YES">
           </ProfileAction>
           <AnalyzeAction
              buildConfiguration = "Debug">
           </AnalyzeAction>
           <ArchiveAction
              buildConfiguration = "Release"
              revealArchiveInOrganizer = "YES">
           </ArchiveAction>
        </Scheme>

        """
    }
}
