import FluidAudio
import Foundation
import Testing

@testable import ParaDict

struct StreamingAudioBufferTests {
  @Test(arguments: [16_000.0, 44_100.0, 48_000.0])
  func completeMemoryAudioMatchesFileResampling(rate: Double) throws {
    let input = (0..<Int(rate)).map { frame in
      Float(sin(2 * Double.pi * 440 * Double(frame) / rate))
    }
    var buffer = StreamingAudioBuffer()
    buffer.reset(inputSampleRate: rate, outputSampleRate: 16_000)
    for offset in stride(from: 0, to: input.count, by: 743) {
      buffer.append(chunk: data(Array(input[offset..<min(offset + 743, input.count)])))
      buffer.trim(beforeAbsoluteSample: max(0, buffer.absoluteSampleCount - 5_000))
    }

    let complete = buffer.finishInput(expectedFrameCount: input.count)
    #expect(complete)
    let samples = try #require(buffer.completeRecording)
    let reference = try AudioConverter().resample(input, from: rate)
    #expect(samples.count == reference.count)
    let maximumError = zip(samples, reference).map { abs($0 - $1) }.max() ?? 0
    #expect(maximumError < 0.0001)
  }

  @Test func incompleteMemoryAudioFallsBackToFile() {
    var buffer = StreamingAudioBuffer()
    buffer.append(chunk: data([0.1, 0.2, 0.3]))
    let complete = buffer.finishInput(expectedFrameCount: 6)
    #expect(!complete)
  }

  @Test func longerAudioDoesNotKeepASecondCompleteCopyInMemory() {
    let frames = ASRConfig.default.streamingThreshold + 1
    var buffer = StreamingAudioBuffer()
    buffer.append(chunk: Data(count: frames * MemoryLayout<Float>.stride))
    let complete = buffer.finishInput(expectedFrameCount: frames)
    #expect(complete)
    #expect(buffer.completeRecording == nil)
    #expect(buffer.absoluteSampleCount == frames)
  }

  @Test func appendsChunksAndBuildsWindowFromSeekTime() throws {
    var buffer = StreamingAudioBuffer()
    buffer.append(chunk: data((0..<20).map(Float.init)))

    #expect(buffer.absoluteSampleCount == 20)
    #expect(buffer.hasEnoughAudioToProcess(inputSampleRate: 10, minNewAudioSeconds: 0.5))

    let window = try #require(
      buffer.transcriptionWindow(
        startingAt: 0.5,
        inputSampleRate: 10,
        trailingSilenceSeconds: 0
      ))

    #expect(window.samples.first == 5)
    #expect(window.samples.last == 19)
    #expect(window.timeOffset == 0.5)
  }

  @Test func processedSamplesGateFuturePassesUntilEnoughNewAudioArrives() {
    var buffer = StreamingAudioBuffer()
    buffer.append(chunk: data((0..<20).map(Float.init)))
    buffer.markProcessed(upTo: buffer.absoluteSampleCount)

    #expect(!buffer.hasEnoughAudioToProcess(inputSampleRate: 10, minNewAudioSeconds: 0.5))

    buffer.append(chunk: data((20..<24).map(Float.init)))
    #expect(!buffer.hasEnoughAudioToProcess(inputSampleRate: 10, minNewAudioSeconds: 0.5))

    buffer.append(chunk: data([24]))
    #expect(buffer.hasEnoughAudioToProcess(inputSampleRate: 10, minNewAudioSeconds: 0.5))
  }

  @Test func trimmingPreservesAbsoluteTimelineForFutureWindows() throws {
    var buffer = StreamingAudioBuffer()
    buffer.append(chunk: data((0..<20).map(Float.init)))

    buffer.trim(beforeAbsoluteSample: 8)

    #expect(buffer.trimmedSampleCount == 8)
    #expect(buffer.absoluteSampleCount == 20)

    let window = try #require(
      buffer.transcriptionWindow(
        startingAt: 0.8,
        inputSampleRate: 10,
        trailingSilenceSeconds: 0
      ))

    #expect(window.samples.first == 8)
    #expect(window.timeOffset == 0.8)
  }

  private func data(_ samples: [Float]) -> Data {
    samples.withUnsafeBufferPointer { Data(buffer: $0) }
  }
}
