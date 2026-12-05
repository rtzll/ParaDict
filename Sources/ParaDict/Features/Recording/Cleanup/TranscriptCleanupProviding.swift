import Foundation

enum TranscriptCleanupResult: Equatable, Sendable {
  /// Cleanup completed successfully with usable text.
  case cleaned(String)

  /// A successful cleanup discarded a transcript containing only fillers.
  case removedFiller

  /// Cleanup was disabled, not ready, or failed. Callers should retain the
  /// original transcript.
  case unavailable
}

/// Post-processes a raw transcription before it is pasted or persisted.
@MainActor
protocol TranscriptCleanupProviding: Sendable {
  var supportedLanguages: Set<String> { get }
  func cleanup(_ text: String) async -> TranscriptCleanupResult
}
