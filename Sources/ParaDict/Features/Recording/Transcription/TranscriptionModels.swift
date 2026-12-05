import Foundation
import NaturalLanguage

enum TranscriptLanguage {
  static func detect(in text: String) -> String? {
    guard let language = confidentLanguage(in: text) else { return nil }
    let sentences = NLTokenizer(unit: .sentence)
    sentences.string = text
    var consistent = true
    sentences.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
      let sentence = String(text[range])
      if hasEnoughText(sentence), confidentLanguage(in: sentence) != language {
        consistent = false
      }
      return consistent
    }
    return consistent ? language.rawValue : nil
  }

  private static func confidentLanguage(in text: String) -> NLLanguage? {
    guard hasEnoughText(text) else { return nil }
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
    guard let best = hypotheses.max(by: { $0.value < $1.value }),
      best.key != .undetermined, best.value >= 0.85
    else { return nil }
    return best.key
  }

  private static func hasEnoughText(_ text: String) -> Bool {
    text.lazy.filter(\.isLetter).prefix(12).count == 12
  }
}

struct WordTiming: Codable, Equatable, Hashable, Sendable {
  let word: String
  let start: TimeInterval
  let end: TimeInterval
  let probability: Float
}

struct TranscriptionSegment: Codable, Equatable, Hashable, Identifiable, Sendable {
  var id: String { "\(start)-\(end)" }

  let start: TimeInterval
  let end: TimeInterval
  let text: String
  let words: [WordTiming]?
}

struct TranscriptionResult: Sendable {
  let text: String
  /// Original ASR text when `text` has been post-processed.
  let rawText: String?
  let segments: [TranscriptionSegment]
  let language: String?
  let duration: TimeInterval
  let model: String

  init(
    text: String,
    rawText: String? = nil,
    segments: [TranscriptionSegment],
    language: String?,
    duration: TimeInterval,
    model: String
  ) {
    self.text = text
    self.rawText = rawText
    self.segments = segments
    self.language = language
    self.duration = duration
    self.model = model
  }
}

struct SegmentsResult: Codable, Equatable, Sendable {
  let segments: [TranscriptionSegment]
  let totalDuration: TimeInterval
  let wordTimestampsEnabled: Bool
}
