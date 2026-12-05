import Foundation
import MLXLLM
import MLXLMCommon
import NaturalLanguage
import Observation
import os.log

struct S1MiniPrompt {
  struct AdditionalContext: Equatable, Sendable {
    let enableThinking: Bool
  }

  static let systemMessage =
    "You are a text normalizer for speech-to-text transcripts. The input begins "
    + "with a control line specifying the styling, structure, and context settings; "
    + "clean the transcript to match those settings and output only the cleaned text."

  static let controlLine =
    "[Styling: semi-formal] [Structure: prose] [Context: general]"

  static let additionalContext = AdditionalContext(enableThinking: false)

  static func userMessage(for transcript: String) -> String {
    "\(controlLine)\n\(transcript)"
  }
}

@MainActor
struct TranscriptChunker {
  let maximumTokens: Int

  func chunks(
    for text: String,
    tokenCount: (String) async -> Int
  ) async -> [String] {
    let sentences = sentences(in: text)
    guard !sentences.isEmpty else { return [] }

    var result: [String] = []
    var current = ""

    for sentence in sentences {
      guard !Task.isCancelled else { return [] }
      if await tokenCount(sentence) > maximumTokens {
        if !current.isEmpty {
          result.append(current)
          current = ""
        }
        result.append(contentsOf: await wordChunks(for: sentence, tokenCount: tokenCount))
        continue
      }

      if current.isEmpty {
        current = sentence
        continue
      }

      let candidate = "\(current) \(sentence)"
      if await tokenCount(candidate) <= maximumTokens {
        current = candidate
      } else {
        result.append(current)
        current = sentence
      }
    }

    if !current.isEmpty {
      result.append(current)
    }
    return result
  }

  private func sentences(in text: String) -> [String] {
    let tokenizer = NLTokenizer(unit: .sentence)
    tokenizer.string = text
    var result: [String] = []
    tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
      let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
      if !sentence.isEmpty {
        result.append(sentence)
      }
      return true
    }
    return result
  }

  private func wordChunks(
    for text: String,
    tokenCount: (String) async -> Int
  ) async -> [String] {
    let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    var result: [String] = []
    var current = ""

    for word in words {
      guard !Task.isCancelled else { return [] }
      let candidate = current.isEmpty ? word : "\(current) \(word)"
      let candidateFits: Bool
      if current.isEmpty {
        candidateFits = true
      } else {
        candidateFits = await tokenCount(candidate) <= maximumTokens
      }
      if candidateFits {
        current = candidate
      } else {
        result.append(current)
        current = word
      }
    }

    if !current.isEmpty {
      result.append(current)
    }
    return result
  }
}

private let cleanupLog = Logger(subsystem: Logger.subsystem, category: "S1MiniCleanup")

/// Cleans up raw Parakeet transcripts locally with Superwhisper's open-weights
/// S1-mini model (Qwen3-0.6B fine-tune, MLX 4-bit).
///
/// The model is downloaded and loaded lazily when cleanup is enabled and the
/// result is used only when the model is ready; any failure falls back to the
/// raw transcript.
@MainActor
@Observable
final class S1MiniCleanupService: TranscriptCleanupProviding, Sendable {
  let supportedLanguages: Set<String> = ["en"]
  typealias ModelLoader = @MainActor @Sendable () async throws -> ModelContainer

  enum ModelState: Equatable {
    case idle
    case preparing
    case ready
    case failed(String)
  }

  private static let modelID = "mlx-community/S1-mini-MLX-4bit"
  private static let modelRevision = "5cbd7aec3401144f88a331d385c40b65fd2548eb"
  private static let enabledKey = "TranscriptCleanupEnabled"
  private static let fastPasteKey = "TranscriptCleanupFastPaste"
  private static let fastPasteBudget: Duration = .milliseconds(200)
  private static let maximumInputTokens = 900
  private(set) var isEnabled: Bool
  private(set) var prefersFastPaste: Bool
  private(set) var state: ModelState = .idle

  @ObservationIgnored private var container: ModelContainer?
  @ObservationIgnored private var loadTask: Task<Void, Never>?
  @ObservationIgnored private var loadGeneration: UUID?
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let modelLoader: ModelLoader

  init(
    enabled: Bool? = nil,
    defaults: UserDefaults = .standard,
    modelLoader: @escaping ModelLoader = {
      try await loadModelContainer(
        configuration: ModelConfiguration(
          id: S1MiniCleanupService.modelID,
          revision: S1MiniCleanupService.modelRevision
        ))
    }
  ) {
    self.defaults = defaults
    self.modelLoader = modelLoader
    isEnabled = enabled ?? defaults.bool(forKey: Self.enabledKey)
    prefersFastPaste = defaults.bool(forKey: Self.fastPasteKey)
    if isEnabled {
      prepare()
    }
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
      container = nil
      state = .idle
    }
  }

  /// Loads the model in the background so the first dictation doesn't pay
  /// the download and load cost.
  func prepare() {
    guard isEnabled else { return }
    if case .ready = state { return }
    if loadTask != nil { return }

    let generation = UUID()
    loadGeneration = generation
    state = .preparing
    loadTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.loadGeneration == generation {
          self.loadTask = nil
        }
      }

      do {
        let container = try await self.modelLoader()
        guard
          !Task.isCancelled,
          self.loadGeneration == generation,
          self.isEnabled
        else { return }
        // Loading weights and running the first Metal inference have separate costs.
        _ = try? await Self.generate("Hello.", container: container, maximumTokens: 1)
        guard !Task.isCancelled, self.loadGeneration == generation, self.isEnabled else { return }
        self.container = container
        self.state = .ready
      } catch {
        guard
          !Task.isCancelled,
          self.loadGeneration == generation,
          self.isEnabled
        else { return }
        cleanupLog.error("Failed to load S1-mini by Superwhisper: \(error.localizedDescription)")
        self.state = .failed(error.localizedDescription)
      }
    }
  }

  func cleanup(_ text: String) async -> TranscriptCleanupResult {
    guard isEnabled, case .ready = state, let container else { return .unavailable }
    if prefersFastPaste {
      return await Self.cleanup(within: Self.fastPasteBudget) {
        await self.cleanup(text, container: container)
      }
    }
    return await cleanup(text, container: container)
  }

  /// The deadline can win while MLX is still finishing a cancelled GPU command.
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

  private func cleanup(_ text: String, container: ModelContainer) async -> TranscriptCleanupResult {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return .unavailable
    }

    let inputTokens = await container.encode(text).count
    guard !Task.isCancelled else { return .unavailable }
    if inputTokens <= Self.maximumInputTokens {
      return await respond(text, inputTokens: inputTokens, container: container)
    }

    let chunker = TranscriptChunker(maximumTokens: Self.maximumInputTokens)
    let chunks = await chunker.chunks(for: text) { chunk in
      await container.encode(chunk).count
    }
    guard !Task.isCancelled else { return .unavailable }

    let result = await Self.cleanChunks(chunks) { chunk in
      let inputTokens = await container.encode(chunk).count
      return await self.respond(chunk, inputTokens: inputTokens, container: container)
    }
    guard isEnabled else { return .unavailable }
    return result
  }

  static func cleanChunks(
    _ chunks: [String], respond: (String) async -> TranscriptCleanupResult
  ) async -> TranscriptCleanupResult {
    guard !chunks.isEmpty else { return .unavailable }
    var cleanedChunks: [String] = []
    for chunk in chunks {
      guard !Task.isCancelled else { return .unavailable }
      switch await respond(chunk) {
      case .cleaned(let cleaned) where cleaned.contains(where: { $0.isLetter || $0.isNumber }):
        cleanedChunks.append(cleaned)
      case .removedFiller:
        break
      case .unavailable, .cleaned:
        cleanedChunks.append(chunk)
      }
    }
    guard !Task.isCancelled else { return .unavailable }
    return cleanedChunks.isEmpty ? .removedFiller : .cleaned(cleanedChunks.joined(separator: " "))
  }

  static func interpret(_ cleaned: String, original: String) -> TranscriptCleanupResult {
    if cleaned.contains(where: { $0.isLetter || $0.isNumber }) { return .cleaned(cleaned) }
    let fillers: Set<Substring> = ["um", "uh", "erm", "er", "uhm"]
    let words = original.lowercased().split { !$0.isLetter && !$0.isNumber }
    guard cleaned.isEmpty, !words.isEmpty, words.allSatisfy(fillers.contains) else {
      return .unavailable
    }
    return .removedFiller
  }

  static func outputTokenBudget(forInputTokens inputTokens: Int) -> Int {
    max(64, Int(ceil(Double(inputTokens) * 1.3)) + 32)
  }

  private func respond(
    _ text: String,
    inputTokens: Int,
    container: ModelContainer
  ) async -> TranscriptCleanupResult {
    guard !Task.isCancelled, isEnabled else { return .unavailable }
    let outputTokens = Self.outputTokenBudget(forInputTokens: inputTokens)
    do {
      let cleaned = try await Self.generate(text, container: container, maximumTokens: outputTokens)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !Task.isCancelled, isEnabled else { return .unavailable }
      return Self.interpret(cleaned, original: text)
    } catch {
      if !Task.isCancelled {
        cleanupLog.error("S1-mini cleanup failed: \(error.localizedDescription)")
      }
      return .unavailable
    }
  }

  nonisolated private static func generate(
    _ text: String, container: ModelContainer, maximumTokens: Int
  ) async throws -> String {
    let session = ChatSession(
      container,
      instructions: S1MiniPrompt.systemMessage,
      generateParameters: GenerateParameters(maxTokens: maximumTokens, temperature: 0),
      additionalContext: [
        "enable_thinking": S1MiniPrompt.additionalContext.enableThinking
      ]
    )
    return try await session.respond(to: S1MiniPrompt.userMessage(for: text))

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

  init(state: S1MiniCleanupService.ModelState) {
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
    case .preparing: return "Downloading model…"
    case .ready: return "S1-mini by Superwhisper ready"
    case .failed: return "Failed to load"
    }
  }
}
