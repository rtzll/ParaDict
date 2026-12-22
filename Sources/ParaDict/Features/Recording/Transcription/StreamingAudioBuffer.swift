import AVFAudio
import FluidAudio
import Foundation
import os

/// Keeps the sample-rate converter alive across chunks, using the same filter as file ASR.
private struct StreamingPCMConverter {
  private let converter: AVAudioConverter
  private let output: AVAudioPCMBuffer

  init?(inputRate: Double, outputRate: Double) {
    guard
      let inputFormat = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: 1),
      let outputFormat = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1),
      let converter = AVAudioConverter(from: inputFormat, to: outputFormat),
      let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 4096)
    else { return nil }
    converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
    // Match FluidAudio's default ASR resampler (.balanced: Mastering, medium quality).
    converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
    self.converter = converter
    self.output = output
  }

  func convert(_ chunk: Data, frameCount: Int) -> [Float]? {
    guard
      let input = AVAudioPCMBuffer(
        pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(frameCount)),
      let channels = input.floatChannelData
    else { return nil }
    input.frameLength = AVAudioFrameCount(frameCount)
    chunk.copyBytes(to: UnsafeMutableRawBufferPointer(start: channels[0], count: chunk.count))
    return convert(input)
  }

  func finish() -> [Float]? { convert(nil) }

  private func convert(_ input: AVAudioPCMBuffer?) -> [Float]? {
    // Older SDKs require a Sendable callback. The lock keeps the prepared buffer
    // alive for the synchronous conversion and hands it to the converter once.
    let inputState = OSAllocatedUnfairLock(uncheckedState: (buffer: input, didSupply: false))
    let provideInput: AVAudioConverterInputBlock = { @Sendable _, status in
      inputState.withLockUnchecked { state in
        guard let buffer = state.buffer else {
          status.pointee = .endOfStream
          return nil
        }
        guard !state.didSupply else {
          status.pointee = .noDataNow
          return nil
        }
        state.didSupply = true
        status.pointee = .haveData
        return buffer
      }
    }

    var samples: [Float] = []
    while true {
      var error: NSError?
      output.frameLength = 0
      let status = converter.convert(to: output, error: &error, withInputFrom: provideInput)
      guard status != .error, let channels = output.floatChannelData else { return nil }
      samples.append(
        contentsOf: UnsafeBufferPointer(start: channels[0], count: Int(output.frameLength)))
      if status == .inputRanDry || status == .endOfStream { return samples }
      guard output.frameLength > 0 else { return nil }
    }
  }
}

struct StreamingTranscriptionWindow: Equatable, Sendable {
  let samples: [Float]
  let timeOffset: Double

  static func make(
    audioBuffer: [Float],
    trimmedSampleCount: Int,
    bufferRelativeSeek: Int,
    inputSampleRate: Double,
    trailingSilenceSeconds: Double,
    maxSinglePassSeconds: Double = 15.0
  ) -> StreamingTranscriptionWindow? {
    guard bufferRelativeSeek < audioBuffer.count else { return nil }

    var samples = Array(audioBuffer[bufferRelativeSeek...])
    guard samples.count >= Int(inputSampleRate) else { return nil }

    let maxSinglePassSamples = Int(inputSampleRate * maxSinglePassSeconds)
    let trailingSilenceSamples = Int(inputSampleRate * trailingSilenceSeconds)
    if trailingSilenceSamples > 0, samples.count + trailingSilenceSamples <= maxSinglePassSamples {
      samples += [Float](repeating: 0, count: trailingSilenceSamples)
    }

    return StreamingTranscriptionWindow(
      samples: samples,
      timeOffset: Double(trimmedSampleCount + bufferRelativeSeek) / inputSampleRate
    )
  }
}

struct StreamingAudioBuffer {
  private var samples: [Float] = []
  private(set) var completeRecording: [Float]? = []
  // Keep the existing disk-backed route for recordings above FluidAudio's file threshold.
  private let completeRecordingLimit = ASRConfig.default.streamingThreshold
  private var converter: StreamingPCMConverter?
  private var conversionIsValid = true
  private var inputFrameCount = 0
  private(set) var trimmedSampleCount = 0
  private(set) var lastProcessedSampleCount = 0

  var absoluteSampleCount: Int { trimmedSampleCount + samples.count }

  mutating func reset(inputSampleRate: Double = 16_000, outputSampleRate: Double = 16_000) {
    self = StreamingAudioBuffer()
    if inputSampleRate != outputSampleRate {
      converter = StreamingPCMConverter(inputRate: inputSampleRate, outputRate: outputSampleRate)
      conversionIsValid = converter != nil
    }
  }

  mutating func append(chunk: Data) {
    guard conversionIsValid, chunk.count.isMultiple(of: MemoryLayout<Float>.stride) else {
      conversionIsValid = false
      return
    }
    let frames = chunk.count / MemoryLayout<Float>.stride
    guard frames > 0 else { return }
    inputFrameCount += frames
    if let converter {
      guard let converted = converter.convert(chunk, frameCount: frames) else {
        conversionIsValid = false
        return
      }
      append(samples: converted)
    } else {
      append(samples: chunk.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
    }
  }

  mutating func finishInput(expectedFrameCount: Int) -> Bool {
    guard conversionIsValid, inputFrameCount == expectedFrameCount, inputFrameCount > 0 else {
      return false
    }
    if let converter {
      guard let tail = converter.finish() else { return false }
      append(samples: tail)
    }
    return absoluteSampleCount > 0
  }

  private mutating func append(samples newSamples: [Float]) {
    samples.append(contentsOf: newSamples)
    if absoluteSampleCount <= completeRecordingLimit {
      completeRecording?.append(contentsOf: newSamples)
    } else {
      completeRecording = nil
    }
  }

  func hasEnoughAudioToProcess(inputSampleRate: Double, minNewAudioSeconds: Double) -> Bool {
    let minNewSamples = Int(inputSampleRate * minNewAudioSeconds)
    guard absoluteSampleCount - lastProcessedSampleCount >= minNewSamples else { return false }
    return absoluteSampleCount >= Int(inputSampleRate)
  }

  func sampleCount(startingAt time: Double, sampleRate: Double) -> Int {
    max(0, absoluteSampleCount - max(trimmedSampleCount, Int(time * sampleRate)))
  }

  func unpaddedTail(startingAt time: Double, sampleRate: Double) -> StreamingTranscriptionWindow? {
    let startSample = Int(time * sampleRate)
    guard startSample >= trimmedSampleCount, startSample < absoluteSampleCount else { return nil }
    return StreamingTranscriptionWindow(
      samples: Array(samples[(startSample - trimmedSampleCount)...]),
      timeOffset: Double(startSample) / sampleRate
    )
  }

  func transcriptionWindow(
    startingAt seekTime: Double,
    inputSampleRate: Double,
    trailingSilenceSeconds: Double
  ) -> StreamingTranscriptionWindow? {
    let seekSample = max(0, Int(seekTime * inputSampleRate))
    let bufferRelativeSeek = max(0, seekSample - trimmedSampleCount)
    return StreamingTranscriptionWindow.make(
      audioBuffer: samples,
      trimmedSampleCount: trimmedSampleCount,
      bufferRelativeSeek: bufferRelativeSeek,
      inputSampleRate: inputSampleRate,
      trailingSilenceSeconds: trailingSilenceSeconds
    )
  }

  mutating func markProcessed(upTo absoluteSampleCount: Int) {
    lastProcessedSampleCount = absoluteSampleCount
  }

  mutating func trim(beforeAbsoluteSample trimSample: Int) {
    let samplesToTrim = trimSample - trimmedSampleCount
    guard samplesToTrim > 0 else { return }

    let actualTrim = min(samplesToTrim, samples.count)
    samples.removeFirst(actualTrim)
    trimmedSampleCount += actualTrim
  }
}
