#!/bin/bash
#
# selftest.sh
# SwiftPMAppBundler
#
# Created by Siddarth Gandhi.
#
# Runs the package's own tests, then takes Examples/Demo through everything the plugin does,
# and reports each check.
#
# The plugin leans on parts of Xcode that are not documented interfaces, so this is the thing
# to run after every Xcode update, and before a release. It takes several minutes, uses one
# iOS simulator, and leaves the Demo package as it found it.
#
#   ./selftest.sh                 uses a booted simulator, or the first available iPhone
#   SIMULATOR=<udid> ./selftest.sh
#
# Logs of every step are kept in the folder printed at the end.

set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
DEMO="$ROOT/Examples/Demo"
SCHEME="$DEMO/.swiftpm/xcode/xcshareddata/xcschemes/DemoApp.xcscheme"
TEST="$DEMO/Tests/DemoAppUITests/DemoAppUITests.swift"
OUT=/tmp/AppBundler/com.example.DemoApp
WORK="$(mktemp -d)"
PASSED=0
FAILED=0

pass() { echo "  ok    $1"; PASSED=$((PASSED + 1)); }
fail() { echo "  FAIL  $1"; [ -n "${2:-}" ] && echo "        $2"; FAILED=$((FAILED + 1)); }
# check <description> <command...>: passes when the command succeeds.
check() {
    local title="$1"; shift
    if "$@" > /dev/null 2>&1; then pass "$title"; else fail "$title"; fi
}

# The Demo files this script changes on purpose are put back, whatever happens.
cp "$DEMO/Package.swift" "$WORK/Package.swift.orig"
cp "$TEST" "$WORK/Test.swift.orig"
restore() {
    cp "$WORK/Package.swift.orig" "$DEMO/Package.swift"
    cp "$WORK/Test.swift.orig" "$TEST"
}
trap restore EXIT

SIM="${SIMULATOR:-$(xcrun simctl list devices booted | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}' | head -1)}"
[ -n "$SIM" ] || SIM="$(xcrun simctl list devices available | grep iPhone | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}' | head -1)"
if [ -z "$SIM" ]; then echo "No iOS simulator available."; exit 2; fi
echo "Xcode:     $(xcodebuild -version | tr '\n' ' ')"
echo "Simulator: $SIM"
echo "Logs:      $WORK"
echo

plugin() { (cd "$DEMO" && swift package --disable-sandbox app "$@"); }
xcode() { (cd "$DEMO" && xcodebuild -scheme DemoApp -derivedDataPath "$WORK/dd" "$@"); }
onsim() { xcode -destination "platform=iOS Simulator,id=$SIM" "$@"; }

echo "The package's own tests"
if (cd "$ROOT" && swift test) > "$WORK/swift-test.log" 2>&1; then pass "swift test passes"; else fail "swift test passes" "see $WORK/swift-test.log"; fi

echo "From the terminal"
check "doctor finds everything it needs" plugin doctor
plugin settings > "$WORK/settings.log" 2>&1
check "app settings are read from Package.swift" grep -q "com.example.DemoApp" "$WORK/settings.log"
plugin run --simulator "$SIM" > "$WORK/run.log" 2>&1
check "app builds, installs and launches" grep -q "Launched com.example.DemoApp" "$WORK/run.log"
if plugin ui-test --simulator "$SIM" --result-bundle-path "$WORK/cli.xcresult" > "$WORK/ui-test.log" 2>&1; then pass "UI tests pass"; else fail "UI tests pass" "see $WORK/ui-test.log"; fi
check "the result bundle goes where --result-bundle-path says" grep -q "Result bundle: $WORK/cli.xcresult" "$WORK/ui-test.log"
check "the result bundle is readable" xcrun xcresulttool get test-results summary --path "$WORK/cli.xcresult"

echo "Scheme"
plugin xcode --no-open > "$WORK/xcode.log" 2>&1
SCHEMES="$(cd "$DEMO" && xcodebuild -list 2>/dev/null | awk '/Schemes:/{f=1;next} f&&NF{printf "%s ", $1}')"
# Xcode makes these three by itself for a package with a library and an executable. The app's
# scheme must take the place of Xcode's DemoApp, not be a fourth.
if [ "$SCHEMES" = "Demo-Package DemoApp DemoUI " ] && [ -f "$SCHEME" ]; then pass "the app's scheme takes the place of Xcode's own"; else fail "the app's scheme takes the place of Xcode's own" "found: $SCHEMES"; fi
if grep -q -r -E "$ROOT|/Users/" "$SCHEME" "$DEMO/.swiftpm/AppBundler"; then fail "generated files do not name this machine's folders"; else pass "generated files do not name this machine's folders"; fi
cp "$SCHEME" "$WORK/scheme.orig"
plugin xcode --no-open > /dev/null 2>&1
check "writing the scheme again changes nothing" cmp -s "$SCHEME" "$WORK/scheme.orig"
# What someone would add in Xcode's scheme editor.
sed -i '' 's|</LaunchAction>|<CommandLineArguments><CommandLineArgument argument="-SelfTest YES" isEnabled="YES"></CommandLineArgument></CommandLineArguments></LaunchAction>|' "$SCHEME"
plugin xcode --no-open > /dev/null 2>&1
check "edits made to the scheme survive" grep -q "SelfTest YES" "$SCHEME"
cp "$WORK/scheme.orig" "$SCHEME"

echo "Xcode's Test action (through xcodebuild)"
onsim -resultBundlePath "$WORK/all.xcresult" test > "$WORK/test-all.log" 2>&1
if [ $? -eq 0 ]; then pass "all tests pass"; else fail "all tests pass" "see $WORK/test-all.log"; fi
check "XCTest UI tests are reported by Xcode's own run" grep -q "testIncrementButtonUpdatesCount\]' passed" "$WORK/test-all.log"
check "Swift Testing UI tests are reported by Xcode's own run" grep -q "Test incrementButtonIsShown() passed" "$WORK/test-all.log"
check "XCTest UI tests share one run in the runner app" grep -q -E "ran [2-9][0-9]* test\(s\)" "$OUT/helper.log"
xcrun xccov view --report "$WORK/all.xcresult" > "$WORK/coverage.txt" 2>&1
if grep -E "App/DemoApp.swift" "$WORK/coverage.txt" | grep -q -v " 0.00%"; then pass "the app's code is in the coverage report"; else fail "the app's code is in the coverage report" "see $WORK/coverage.txt"; fi
if grep -E "Sources/DemoUI/CounterView.swift" "$WORK/coverage.txt" | grep -q -v " 0.00%"; then pass "the package's own code is in the coverage report"; else fail "the package's own code is in the coverage report" "see $WORK/coverage.txt"; fi
check "the helper is stopped after the tests" test -z "$(pgrep -f 'xcode-actions.sh serve')"

sed -i '' 's/toRead: "Count: 2"/toRead: "Count: 3"/' "$TEST"
LINE="$(grep -n 'toRead: "Count: 3"' "$TEST" | cut -d: -f1)"
onsim -resultBundlePath "$WORK/failing.xcresult" -only-testing:DemoAppUITests/DemoAppUITests/testIncrementButtonUpdatesCount test > "$WORK/test-failing.log" 2>&1
STATUS=$?
plugin ui-test --simulator "$SIM" --result-bundle-path "$WORK/cli-failing.xcresult" > "$WORK/ui-test-failing.log" 2>&1
CLI_STATUS=$?
cp "$WORK/Test.swift.orig" "$TEST"
if [ $CLI_STATUS -ne 0 ] && grep -q "Result bundle: $WORK/cli-failing.xcresult" "$WORK/ui-test-failing.log"; then pass "a failing terminal run exits with an error and names its bundle"; else fail "a failing terminal run exits with an error and names its bundle" "see $WORK/ui-test-failing.log"; fi
xcrun xcresulttool export attachments --path "$WORK/cli-failing.xcresult" --output-path "$WORK/cli-attachments" > /dev/null 2>&1
check "the terminal run's bundle keeps the failure's screen recording" grep -q "Screen Recording" "$WORK/cli-attachments/manifest.json"
if [ $STATUS -ne 0 ] && grep -q "DemoAppUITests.swift:$LINE: error:" "$WORK/test-failing.log"; then pass "a failing UI test fails at its own line"; else fail "a failing UI test fails at its own line" "see $WORK/test-failing.log"; fi
xcrun xcresulttool export attachments --path "$WORK/failing.xcresult" --output-path "$WORK/attachments" > /dev/null 2>&1
check "the failure carries the screen recording" grep -q "Screen Recording" "$WORK/attachments/manifest.json"

xcode -destination "platform=macOS" test > "$WORK/test-mac.log" 2>&1
if [ $? -eq 0 ] && grep -q "testCountStartsAtZero\]' skipped" "$WORK/test-mac.log"; then pass "on a Mac destination UI tests are skipped, not failed"; else fail "on a Mac destination UI tests are skipped, not failed" "see $WORK/test-mac.log"; fi

echo "Keeping up with the package"
sed -i '' 's/bundleVersion: "1"/bundleVersion: "97"/' "$DEMO/Package.swift"
onsim build > "$WORK/build-changed.log" 2>&1
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$OUT/DemoApp.app/Info.plist" 2>/dev/null)"
cp "$WORK/Package.swift.orig" "$DEMO/Package.swift"
if [ "$VERSION" = "97" ]; then pass "a change in Package.swift reaches the next build"; else fail "a change in Package.swift reaches the next build" "bundle version is '$VERSION'"; fi
onsim build > "$WORK/build-restored.log" 2>&1

# A fresh clone that has the scheme but none of the generated files, in another folder.
# The folder is named differently from the repository on purpose.
CLONE="$WORK/checkout"
mkdir -p "$CLONE/Examples/Demo/.swiftpm/xcode/xcshareddata/xcschemes"
for ITEM in Package.swift Plugins Sources Tests; do ln -s "$ROOT/$ITEM" "$CLONE/$ITEM"; done
cp -R "$DEMO/Package.swift" "$DEMO/Sources" "$DEMO/App" "$DEMO/Tests" "$CLONE/Examples/Demo/"
cp "$SCHEME" "$CLONE/Examples/Demo/.swiftpm/xcode/xcshareddata/xcschemes/"
(cd "$CLONE/Examples/Demo" && xcodebuild -scheme DemoApp -derivedDataPath "$WORK/dd-clone" -destination "platform=iOS Simulator,id=$SIM" test) > "$WORK/test-clone.log" 2>&1
if [ $? -eq 0 ] && grep -q "testIncrementButtonUpdatesCount\]' passed" "$WORK/test-clone.log"; then pass "a copy with only the scheme, in another folder, tests without setup"; else fail "a copy with only the scheme, in another folder, tests without setup" "see $WORK/test-clone.log"; fi

echo "A package with only an app target, in Sources"
SOLO="$WORK/apponly/Solo"
SOLO_OUT=/tmp/AppBundler/com.example.selftest.Solo
mkdir -p "$SOLO/Sources/Solo"
for ITEM in Package.swift Plugins Sources Tests; do mkdir -p "$WORK/apponly/SwiftPMAppBundler" && ln -s "$ROOT/$ITEM" "$WORK/apponly/SwiftPMAppBundler/$ITEM"; done
cat > "$SOLO/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = []
#if APP_BUNDLER
products.append(.iOSApplication(name: "Solo", targets: ["Solo"], bundleIdentifier: "com.example.selftest.Solo",
    displayVersion: "1.0", bundleVersion: "1", supportedDeviceFamilies: [.phone],
    supportedInterfaceOrientations: [.portrait]))
#endif

let package = Package(
    name: "Solo",
    platforms: [.iOS(.v17)],
    products: products,
    dependencies: [.package(path: "../SwiftPMAppBundler")],
    targets: [.executableTarget(name: "Solo")]
)
EOF
cat > "$SOLO/Sources/Solo/SoloApp.swift" <<'EOF'
import SwiftUI

@main
struct SoloApp: App {
    var body: some Scene {
        WindowGroup { Text("Only an app") }
    }
}
EOF
(cd "$SOLO" && swift package --disable-sandbox app run --simulator "$SIM") > "$WORK/solo-run.log" 2>&1
check "it launches from the terminal" grep -q "Launched com.example.selftest.Solo" "$WORK/solo-run.log"
rm -rf "$SOLO_OUT"
(cd "$SOLO" && swift package --disable-sandbox app xcode --no-open &&
    xcodebuild -scheme Solo -derivedDataPath "$WORK/dd-solo" -destination "platform=iOS Simulator,id=$SIM" build) > "$WORK/solo-scheme.log" 2>&1
check "its scheme builds the app bundle" test -x "$SOLO_OUT/Solo.app/Solo"
SCHEMES="$(cd "$SOLO" && xcodebuild -list 2>/dev/null | awk '/Schemes:/{f=1;next} f&&NF{printf "%s ", $1}')"
if [ "$SCHEMES" = "Solo " ]; then pass "it has exactly one scheme"; else fail "it has exactly one scheme" "found: $SCHEMES"; fi
xcrun simctl uninstall "$SIM" com.example.selftest.Solo > /dev/null 2>&1
rm -rf "$SOLO_OUT"

echo
echo "$PASSED passed, $FAILED failed. Logs: $WORK"
[ "$FAILED" -eq 0 ]
