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
    /bin/cp -R -c build/{{app_name}}.app "{{install_path}}"
    # Sign embedded frameworks
    for fw in "{{install_path}}"/Contents/Frameworks/*.framework; do
        [ -d "$fw" ] && codesign --force --sign "{{dev_signing_id}}" "$fw"
    done
    codesign --force --sign "{{dev_signing_id}}" \
        --entitlements build/ParaDict.entitlements \
        "{{install_path}}"
    codesign --verify --deep --strict "{{install_path}}"
    rm -rf build/{{app_name}}.app
    open "{{install_path}}"

# Open the installed app without rebuilding
[group('dev')]
run:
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

# Run tests alongside just dev using a separate build directory
[group('build')]
test-isolated:
    swift test --disable-sandbox --scratch-path .build/isolated-tests

# Run an opt-in smoke test against the pinned Cleanup Tagger model
[group('build')]
cleanup-smoke-test:
    PARADICT_CLEANUP_SMOKE_TEST=1 swift test --disable-sandbox --filter CleanupTaggerSmokeTests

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
