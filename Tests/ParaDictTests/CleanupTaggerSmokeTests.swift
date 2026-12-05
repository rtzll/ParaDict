import Foundation
import Testing

@testable import ParaDict

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARADICT_CLEANUP_SMOKE_TEST"] == "1"))
struct CleanupTaggerSmokeTests {
  @Test func installsAndCleansWithThePinnedModel() async throws {
    let files = FileManager.default
    let cache = files.temporaryDirectory.appending(
      path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? files.removeItem(at: cache) }
    let store = CleanupTaggerModelStore(directory: cache)
    let archive = ProcessInfo.processInfo.environment["PARADICT_CLEANUP_MODEL_ARCHIVE"].map {
      URL(fileURLWithPath: $0)
    }
    let suiteName = "CleanupTaggerSmokeTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let service = CleanupTaggerService(enabled: true, defaults: defaults) {
      try await store.load(from: archive)
    }

    let deadline = ContinuousClock.now.advanced(by: .seconds(120))
    while service.state == .preparing, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    try #require(service.state == .ready)

    let input = "Um, let's meet on Monday, wait, no, Tuesday at ten."
    let expected = "Let's meet on Tuesday at ten."
    #expect(await service.cleanup(input) == .cleaned(expected))
    #expect(await service.cleanup("Um, uh.") == .removedFiller)
    #expect(await service.cleanup("???") == .unavailable)
    #expect(
      await service.cleanup("\(input)\n\nUm, uh.\n\(input)")
        == .cleaned(
          "\(expected)\n\n\n\(expected)"
        ))

    let longInput =
      String(repeating: "The build passes on CI. ", count: 100)
      + "Tell Ava the build is ready."
    let longResult = await service.cleanup(longInput)
    if case .cleaned(let output) = longResult {
      #expect(output.hasSuffix("Tell Ava the build is ready."))
      #expect(output.components(separatedBy: "The build passes on CI").count == 101)
    } else {
      Issue.record("Expected cleaned output across multiple input windows")
    }

    // Load the compiled cache without accessing the original archive.
    let cached = try await store.load(from: cache.appending(path: "missing.zip"))
    #expect(try await cached.clean(input) == .cleaned(expected))
  }
}
