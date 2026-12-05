import Foundation
import Testing

@testable import ParaDict

@MainActor
struct CleanupTaggerServiceTests {
  @Test func fastPasteAcceptsDeliberateFillerRemoval() async {
    let result = await CleanupTaggerService.cleanup(within: .seconds(2)) { .removedFiller }
    #expect(result == .removedFiller)
  }

  @Test func fastPasteDeadlineDoesNotWaitForCleanupThatIgnoresCancellation() async {
    let result = await CleanupTaggerService.cleanup(within: .milliseconds(10)) {
      await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
          continuation.resume(returning: .cleaned("late"))
        }
      }
    }
    #expect(result == .unavailable)
  }

  @Test func persistedEnabledSettingStartsModelPreparationOnInitialization() async throws {
    let suiteName = "CleanupTaggerServiceTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(true, forKey: "TranscriptCleanupEnabled")

    let service = CleanupTaggerService(
      defaults: defaults,
      modelLoader: {
        try await Task.sleep(for: .seconds(60))
        throw CancellationError()
      }
    )

    #expect(service.isEnabled)
    #expect(service.state == .preparing)

    service.setEnabled(false)
    #expect(service.state == .idle)
  }

  @Test func modelLoadFailureIsExposedWithoutCrashing() async throws {
    let service = CleanupTaggerService(
      enabled: true,
      modelLoader: {
        throw TestLoadError.failed
      }
    )

    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while service.state == .preparing, ContinuousClock.now < deadline {
      await Task.yield()
    }

    #expect(service.state == .failed("test load failed"))
  }

  private enum TestLoadError: LocalizedError {
    case failed

    var errorDescription: String? { "test load failed" }
  }
}
