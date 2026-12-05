import Foundation
import OSLog

private let cleanupLog = Logger(subsystem: Logger.subsystem, category: "CleanupTagger")

@MainActor
@Observable
final class CleanupTaggerService: TranscriptCleanupProviding {
  enum ModelState: Equatable {
    case idle
    case preparing
    case ready
    case failed(String)
  }

  typealias ModelLoader = @Sendable () async throws -> CleanupTaggerModel

  let supportedLanguages: Set<String> = ["en"]

  private static let enabledKey = "TranscriptCleanupEnabled"
  private static let fastPasteKey = "TranscriptCleanupFastPaste"
  private static let fastPasteBudget: Duration = .milliseconds(200)
  private(set) var isEnabled: Bool
  private(set) var prefersFastPaste: Bool
  private(set) var state: ModelState = .idle

  @ObservationIgnored private var model: CleanupTaggerModel?
  @ObservationIgnored private var loadTask: Task<Void, Never>?
  @ObservationIgnored private var loadGeneration: UUID?
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let modelLoader: ModelLoader

  init(
    enabled: Bool? = nil,
    defaults: UserDefaults = .standard,
    modelLoader: @escaping ModelLoader = { try await CleanupTaggerModelStore.shared.load() }
  ) {
    self.defaults = defaults
    self.modelLoader = modelLoader
    isEnabled = enabled ?? defaults.bool(forKey: Self.enabledKey)
    prefersFastPaste = defaults.bool(forKey: Self.fastPasteKey)
    prepare()
  }

  var menuPresentation: CleanupMenuPresentation {
    CleanupMenuPresentation(
      isEnabled: isEnabled,
      prefersFastPaste: prefersFastPaste,
      status: CleanupStatusPresentation(state: state)
    )
  }

  func setPrefersFastPaste(_ enabled: Bool) {
    prefersFastPaste = enabled
    defaults.set(enabled, forKey: Self.fastPasteKey)
  }

  func setEnabled(_ enabled: Bool) {
    isEnabled = enabled
    defaults.set(enabled, forKey: Self.enabledKey)

    if enabled {
      prepare()
    } else {
      loadGeneration = nil
      loadTask?.cancel()
      loadTask = nil
      model = nil
      state = .idle
    }
  }

  private func prepare() {
    guard isEnabled, model == nil, loadTask == nil else { return }
    let generation = UUID()
    loadGeneration = generation
    state = .preparing
    loadTask = Task { [weak self, modelLoader] in
      defer {
        if self?.loadGeneration == generation {
          self?.loadTask = nil
          self?.loadGeneration = nil
        }
      }

      do {
        let model = try await modelLoader()
        try Task.checkCancellation()
        _ = try await model.clean("Um, send the report on Friday.")
        guard !Task.isCancelled, let self, self.loadGeneration == generation else { return }
        self.model = model
        self.state = .ready
      } catch {
        guard !Task.isCancelled, let self, self.loadGeneration == generation else { return }
        cleanupLog.error("Could not prepare Cleanup Tagger: \(error.localizedDescription)")
        self.state = .failed(error.localizedDescription)
      }
    }
  }

  func cleanup(_ text: String) async -> TranscriptCleanupResult {
    guard let model else { return .unavailable }
    if prefersFastPaste {
      return await Self.cleanup(within: Self.fastPasteBudget) {
        await self.cleanup(text, using: model)
      }
    }
    return await cleanup(text, using: model)
  }

  private func cleanup(_ text: String, using model: CleanupTaggerModel) async
    -> TranscriptCleanupResult
  {
    guard !Task.isCancelled, self.model === model else { return .unavailable }
    do {
      let result = try await model.clean(text)
      guard !Task.isCancelled, self.model === model else { return .unavailable }
      return result
    } catch {
      if !Task.isCancelled {
        cleanupLog.error("Cleanup Tagger failed: \(error.localizedDescription)")
      }
      return .unavailable
    }
  }

  /// Core ML can finish an in-flight prediction after the paste deadline.
  static func cleanup(
    within budget: Duration,
    operation: @escaping @MainActor () async -> TranscriptCleanupResult
  ) async -> TranscriptCleanupResult {
    let deadline = ContinuousClock.now.advanced(by: budget)
    let (results, continuation) = AsyncStream.makeStream(
      of: TranscriptCleanupResult.self, bufferingPolicy: .bufferingOldest(1))
    let cleanupTask = Task {
      let result = await operation()
      continuation.yield(ContinuousClock.now < deadline ? result : .unavailable)
    }
    let deadlineTask = Task {
      do {
        try await ContinuousClock().sleep(until: deadline)
        continuation.yield(.unavailable)
      } catch {
        // Cleanup already returned or the caller was cancelled.
      }
    }
    defer {
      continuation.finish()
      cleanupTask.cancel()
      deadlineTask.cancel()
    }
    var iterator = results.makeAsyncIterator()
    return await iterator.next() ?? .unavailable
  }

}

struct CleanupMenuPresentation: Equatable, Sendable {
  let isEnabled: Bool
  let prefersFastPaste: Bool
  let status: CleanupStatusPresentation
}

struct CleanupStatusPresentation: Equatable, Sendable {
  enum Status: Equatable, Sendable {
    case off
    case preparing
    case ready
    case failed
  }

  let status: Status
  let failureMessage: String?

  init(state: CleanupTaggerService.ModelState) {
    switch state {
    case .idle:
      status = .off
      failureMessage = nil
    case .preparing:
      status = .preparing
      failureMessage = nil
    case .ready:
      status = .ready
      failureMessage = nil
    case .failed(let message):
      status = .failed
      failureMessage = message
    }
  }

  var description: String {
    switch status {
    case .off: return "Off"
    case .preparing: return "Preparing Cleanup Tagger…"
    case .ready: return "Cleanup Tagger ready"
    case .failed: return "Failed to load"
    }
  }
}
