app_name := "ParaDict"
bundle_id := "com.paradict.app"
dev_signing_id := env("DEV_CODESIGN_IDENTITY", "local-dev")
install_path := "/Applications/ParaDict.app"

default:
    @just --list --unsorted

# Stream time in milliseconds from the stop shortcut through paste dispatch
[group('dev')]
latency:
    log stream --style compact --level debug --predicate 'subsystem == "{{bundle_id}}" AND category == "DictationLatency"'

# Kill existing, build, sign, install to /Applications, and launch
[group('dev')]
dev: kill package
    #!/usr/bin/env bash
    set -euo pipefail
    rm -rf "{{install_path}}"
    cp -R build/{{app_name}}.app "{{install_path}}"
    # Sign embedded frameworks
    for fw in "{{install_path}}"/Contents/Frameworks/*.framework; do
        [ -d "$fw" ] && codesign --force --sign "{{dev_signing_id}}" "$fw"
    done
    # Metal libraries in Contents/MacOS are nested code and must be signed first.
    codesign --force --sign "{{dev_signing_id}}" \
        "{{install_path}}/Contents/MacOS/mlx.metallib"
    codesign --force --sign "{{dev_signing_id}}" \
        --entitlements build/ParaDict.entitlements \
        "{{install_path}}"
    codesign --verify --deep --strict "{{install_path}}"
    rm -rf build/{{app_name}}.app
    open "{{install_path}}"

# Debug build
[group('build')]
build:
    swift build --disable-sandbox --product ParaDict

# Update SwiftPM dependencies and verify the app still builds, tests, and packages
[group('build')]
update:
    swift package update --disable-sandbox
    just verify

# Build, test, and package the app
[group('build')]
verify: build test package

# Create .app bundle (debug)
[group('build')]
package:
    bash Scripts/build-app.sh debug

# Format Swift sources in place
[group('build')]
format:
    swift-format format --in-place --parallel --recursive Package.swift Sources Tests

# Lint Swift sources without modifying them
[group('build')]
lint:
    swift-format lint --strict --parallel --recursive Package.swift Sources Tests

# Run the test suite
[group('build')]
test:
    swift test --disable-sandbox

# Run an opt-in smoke test against the real local S1-mini model
[group('build')]
s1-smoke-test:
    #!/usr/bin/env bash
    set -euo pipefail
    swift build --build-tests --disable-sandbox
    bash Scripts/build-metallib.sh
    bin_path=$(swift build --show-bin-path)
    cp .build/metallib/mlx.metallib "$bin_path/ParaDictPackageTests.xctest/Contents/MacOS/"
    PARADICT_S1_SMOKE_TEST=1 swift test --disable-sandbox --skip-build --filter S1MiniCleanupSmokeTests

# Remove build artifacts
[group('build')]
clean:
    rm -rf .build build *.zip

# Kill running instance
[group('dev')]
kill:
    -pkill -f "{{app_name}}" 2>/dev/null || true

# Reset TCC permissions (use when permissions get stuck)
[group('dev')]
reset-tcc:
    sudo tccutil reset ListenEvent {{bundle_id}}
    sudo tccutil reset Accessibility {{bundle_id}}
    sudo tccutil reset Microphone {{bundle_id}}
    @echo "TCC permissions reset. Re-run 'just dev' and grant permissions when prompted."

# Reset app UserDefaults
[group('dev')]
reset-settings:
    -killall "{{app_name}}" 2>/dev/null || true
    defaults delete {{bundle_id}} 2>/dev/null || true
    @echo "Settings reset. Restart the app to use defaults."
