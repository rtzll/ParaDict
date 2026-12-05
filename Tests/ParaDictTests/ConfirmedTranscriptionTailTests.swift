import Foundation
import Testing

@testable import ParaDict

struct ConfirmedTranscriptionTailTests {
  private let prefix = [
    word("Earlier", at: 1), word("sentence.", at: 2),
    word("This", at: 9), word("is", at: 9.5), word("the", at: 10), word("boundary.", at: 10.5),
  ]

  @Test func joinsVerifiedOverlapWithoutRepeatingWords() {
    let tail = ConfirmedTranscriptionTail(
      confirmedWords: prefix, window: .init(samples: [], timeOffset: 8.6))
    let decoded = [
      Self.word("this", at: 9.1), Self.word("is", at: 9.5),
      Self.word("the", at: 10), Self.word("boundary.", at: 10.6), Self.word("Continue.", at: 11),
    ]
    #expect(tail.joining(decoded)?.map(\.text) == prefix.map(\.text) + ["Continue."])
  }

  @Test func rejectsDifferentWordsOrTheSameWordsAtADifferentTime() {
    let tail = ConfirmedTranscriptionTail(
      confirmedWords: prefix, window: .init(samples: [], timeOffset: 8.6))
    var changed = Array(prefix.suffix(4))
    changed[3] = Self.word("border.", at: 10.5)
    #expect(tail.joining(changed) == nil)
    #expect(tail.joining(prefix.suffix(4).map { Self.word($0.text, at: $0.startTime + 1) }) == nil)
  }

  @Test func avoidsExtraDecodeWhenThereIsTooMuchUnconfirmedAudio() {
    var buffer = StreamingAudioBuffer()
    buffer.append(chunk: Data(count: 150 * MemoryLayout<Float>.stride))
    let tail = ConfirmedTranscriptionTail.make(
      confirmedWords: prefix, buffer: buffer, sampleRate: 10)
    #expect(tail?.window.timeOffset == 8.6)
    #expect(tail?.window.samples.count == 64)

    buffer.append(chunk: Data(count: 250 * MemoryLayout<Float>.stride))
    #expect(
      ConfirmedTranscriptionTail.make(confirmedWords: prefix, buffer: buffer, sampleRate: 10) == nil
    )
  }

  private static func word(_ text: String, at time: Double) -> StreamingWord {
    StreamingWord(text: text, startTime: time, endTime: time + 0.2, confidence: 1)
  }
}
