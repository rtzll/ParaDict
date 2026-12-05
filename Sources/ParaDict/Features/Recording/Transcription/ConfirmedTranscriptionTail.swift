import Foundation

struct StreamingCaptureAudio: Sendable {
  let completeSamples: [Float]?
  let tail: ConfirmedTranscriptionTail?
}

struct ConfirmedTranscriptionTail: Sendable {
  private static let overlapWordCount = 4
  private static let contextSeconds = 0.4
  private static let timingTolerance = 0.3
  private static let minimumSecondsSaved = 8.0

  let confirmedWords: [StreamingWord]
  let window: StreamingTranscriptionWindow

  static func overlapStart(for words: [StreamingWord]) -> Double? {
    guard words.count >= overlapWordCount else { return nil }
    let start = words[words.count - overlapWordCount].startTime
    guard start.isFinite else { return nil }
    return max(0, start - contextSeconds)
  }

  static func make(
    confirmedWords: [StreamingWord], buffer: StreamingAudioBuffer, sampleRate: Double
  ) -> Self? {
    guard
      let start = overlapStart(for: confirmedWords), start >= minimumSecondsSaved,
      // Bound the extra work if the overlap check rejects the candidate.
      Double(buffer.sampleCount(startingAt: start, sampleRate: sampleRate)) / sampleRate <= start,
      let window = buffer.unpaddedTail(startingAt: start, sampleRate: sampleRate)
    else { return nil }
    return Self(confirmedWords: confirmedWords, window: window)
  }

  func joining(_ recognizedWords: [StreamingWord]) -> [StreamingWord]? {
    let overlap = confirmedWords.suffix(Self.overlapWordCount)
    guard overlap.count == Self.overlapWordCount, recognizedWords.count >= overlap.count else {
      return nil
    }
    let lastPossibleStart = recognizedWords.count - overlap.count
    var matchEnd: Int?
    for start in 0...lastPossibleStart {
      let end = start + overlap.count
      let candidate = recognizedWords[start..<end]
      let matches = zip(overlap, candidate).allSatisfy { confirmed, recognized in
        !confirmed.normalizedText.isEmpty && confirmed.normalizedText == recognized.normalizedText
          && abs(confirmed.startTime - recognized.startTime) <= Self.timingTolerance
          && abs(confirmed.endTime - recognized.endTime) <= Self.timingTolerance
      }
      if matches {
        guard matchEnd == nil else { return nil }
        matchEnd = end
      }
    }
    guard let matchEnd else { return nil }
    let suffix = recognizedWords[matchEnd...]
    if let nextStart = suffix.first?.startTime, let confirmedEnd = overlap.last?.endTime,
      nextStart < confirmedEnd - Self.timingTolerance
    {
      return nil
    }
    return confirmedWords + suffix
  }
}
