// Adapted from anomalyco/hex v3.6.1 (MIT). See THIRD_PARTY_NOTICES.md.

import CoreML
import Foundation

/// Runs the tagger and its decoder serially, off the main actor.
actor CleanupTaggerModel {
  private enum EngineError: LocalizedError {
    case badOutputShape(String)
    case missingAtomScores

    var errorDescription: String? {
      switch self {
      case .badOutputShape(let name): "Unexpected shape for cleanup output \(name)"
      case .missingAtomScores: "Missing cleanup scores"
      }
    }
  }

  private static let fillers: Set<Substring> = ["um", "uh", "erm", "er", "uhm"]
  private let model: MLModel
  private let tokenizer: BpeTokenizer
  private let config: CleanupV3Config

  init(directory: URL, compiledModel: URL) throws {
    config = try CleanupV3Config.parse(
      Data(contentsOf: directory.appendingPathComponent("runtime.json")))
    tokenizer = try BpeTokenizer.fromJSON(
      Data(contentsOf: directory.appendingPathComponent("tokenizer.json")))
    if config.prefixTokens {
      for token in CleanupV3Config.requiredPrefixTokens {
        _ = try tokenizer.prefixID(token)
      }
    }

    let configuration = MLModelConfiguration()
    // The pinned INT8 model matches the reference output on CPU.
    configuration.computeUnits = .cpuOnly
    model = try MLModel(contentsOf: compiledModel, configuration: configuration)
  }

  func clean(_ text: String) throws -> TranscriptCleanupResult {
    var output = ""
    var removedFiller = false
    var remainder = text[...]
    while !remainder.isEmpty {
      try Task.checkCancellation()
      let newline = remainder.firstIndex(where: \.isNewline)
      let end = newline ?? remainder.endIndex
      let line = remainder[..<end]
      let words = line.lowercased().split { !$0.isLetter && !$0.isNumber }
      if words.isEmpty {
        output.append(contentsOf: line)
      } else if words.allSatisfy(Self.fillers.contains) {
        removedFiller = true
      } else {
        output.append(try cleanLine(String(line)))
      }
      guard let newline else { break }
      output.append(remainder[newline])
      remainder = remainder[remainder.index(after: newline)...]
    }

    try Task.checkCancellation()
    if output.contains(where: { $0.isLetter || $0.isNumber }) {
      return .cleaned(output)
    }
    return removedFiller && output.allSatisfy(\.isWhitespace) ? .removedFiller : .unavailable
  }

  private func cleanLine(_ line: String) throws -> String {
    let atoms = CleanupV3Atoms(line)
    let logits = try Self.scoreWords(atoms.modelWords(), tokenizer: tokenizer, config: config) {
      try Self.runCoreML(model: model, inputIDs: $0)
    }
    let (rendered, _, _) = try CleanupV3Decoder.decode(
      atoms: atoms,
      logits: logits,
      config: config,
      asr: .parakeet,
      protectedTerms: CleanupV3ProtectedTerms([])
    )
    let result = CleanupV3Post.finish(rendered)
    return result.contains(where: { $0.isLetter || $0.isNumber }) ? result : line
  }

  /// Overlapping whole-word BPE window scoring with central-emission stitching (`v3/runtime.rs::score`).
  private static func scoreWords(
    _ words: [String],
    tokenizer: BpeTokenizer,
    config: CleanupV3Config,
    runWindow: ([Int32]) throws -> [[Float]]
  ) throws -> [CleanupV3Logits] {
    guard !words.isEmpty else { return [] }
    let prefix: [Int32]
    if config.prefixTokens {
      prefix = [
        try tokenizer.prefixID("<asr:parakeet>"),
        try tokenizer.prefixID("<style:prose>"),
      ]
    } else {
      prefix = []
    }
    let maxTokens = min(512, config.maxSeqLen)
    var logits = [CleanupV3Logits](repeating: CleanupV3Logits(), count: words.count)
    var margins = [Int](repeating: 0, count: words.count)

    for window in tokenizer.overlapping(
      words: words, maxTokens: maxTokens, prefix: prefix, overlap: 16)
    {
      try Task.checkCancellation()
      let heads = try runWindow(window.inputIDs)
      try Task.checkCancellation()
      let tokenLogits = try CleanupV3Logits.fromHeads(heads, count: window.inputIDs.count)
      let windowCount = window.firstTokenPositions.count
      for (local, at) in window.firstTokenPositions.enumerated() {
        let wordIndex = window.wordRange.lowerBound + local
        let margin = min(local, windowCount - 1 - local) + 1
        if margin > margins[wordIndex] {
          logits[wordIndex] = tokenLogits[at]
          margins[wordIndex] = margin
        }
      }
    }

    if margins.contains(0) {
      throw EngineError.missingAtomScores
    }
    return logits
  }

  private static func runCoreML(model: MLModel, inputIDs: [Int32]) throws -> [[Float]] {
    let count = inputIDs.count

    let ids = try MLMultiArray(shape: [1, NSNumber(value: count)], dataType: .int32)
    let mask = try MLMultiArray(shape: [1, NSNumber(value: count)], dataType: .int32)
    ids.withUnsafeMutableBufferPointer(ofType: Int32.self) { buffer, strides in
      let step = strides[1]
      for position in 0..<count {
        buffer[position * step] = inputIDs[position]
      }
    }
    mask.withUnsafeMutableBufferPointer(ofType: Int32.self) { buffer, strides in
      let step = strides[1]
      for position in 0..<count {
        buffer[position * step] = 1
      }
    }

    let input = try MLDictionaryFeatureProvider(dictionary: [
      "input_ids": MLFeatureValue(multiArray: ids),
      "attention_mask": MLFeatureValue(multiArray: mask),
    ])
    let output = try model.prediction(from: input)

    return try zip(CleanupV3Config.outputs, CleanupV3Config.widths).map { name, width in
      try readHeadFlat(output, name: name, length: count, classes: width)
    }
  }

  private static func readHeadFlat(
    _ output: MLFeatureProvider,
    name: String,
    length: Int,
    classes: Int
  ) throws -> [Float] {
    guard let scores = output.featureValue(for: name)?.multiArrayValue,
      scores.shape.count == 3,
      scores.shape[0].intValue == 1,
      scores.shape[1].intValue == length,
      scores.shape[2].intValue == classes
    else {
      throw EngineError.badOutputShape(name)
    }
    let rowStride = scores.strides[1].intValue
    let classStride = scores.strides[2].intValue
    var flat = [Float](repeating: 0, count: length * classes)
    if scores.dataType == .float32 {
      scores.withUnsafeBufferPointer(ofType: Float.self) { buffer in
        for row in 0..<length {
          let dstBase = row * classes
          let srcBase = row * rowStride
          for col in 0..<classes {
            flat[dstBase + col] = buffer[srcBase + col * classStride]
          }
        }
      }
    } else {
      for row in 0..<length {
        let dstBase = row * classes
        for col in 0..<classes {
          flat[dstBase + col] = scores[[0, NSNumber(value: row), NSNumber(value: col)]].floatValue
        }
      }
    }
    return flat
  }
}
