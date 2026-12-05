// Adapted from anomalyco/hex v3.6.1 (MIT). See THIRD_PARTY_NOTICES.md.

import Foundation

/// Permanent pure safety invariants (`src/dictation/cleanup/v2/safety.rs`).
enum CleanupV3Safety {
  private static let fullwidthPunct: Set<Unicode.Scalar> = [
    "。", "、", "，", "！", "？", "：", "；",
  ]
  private static let codeSurfaceMarks: Set<Unicode.Scalar> = [
    "@", "/", "\\", "_", "`", "-",
  ]
  private static let negations: Set<String> = [
    "no", "not", "never", "none", "nothing", "nobody", "cannot", "neither", "nor", "without",
  ]
  private static let quotativeLeft: Set<String> = [
    "am", "is", "are", "was", "were", "be", "been",
    "i'm", "he's", "she's", "it's", "we're", "they're", "you're",
    "say", "says", "said", "go", "goes", "went",
  ]
  private static let quotativeRight: Set<String> = [
    "i", "we", "you", "he", "she", "they", "it",
    "let's", "wait", "stop", "hey", "wow", "oh", "what", "why", "how",
  ]

  private static func isNumericScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .decimalNumber, .letterNumber, .otherNumber:
      true
    default:
      false
    }
  }

  static func surfaceLocked(_ word: String) -> Bool {
    let scalars = Array(word.unicodeScalars)
    if scalars.contains(where: CleanupV3Atoms.cjk)
      || scalars.contains(where: { fullwidthPunct.contains($0) })
      || scalars.contains(where: { codeSurfaceMarks.contains($0) })
      || word.hasPrefix("--")
    {
      return true
    }
    let hasNumeric = scalars.contains(where: isNumericScalar)
    if hasNumeric {
      let normalized = CleanupV3ITN.norm(word)
      let allAsciiDigits = normalized.unicodeScalars.allSatisfy {
        $0.value >= 0x30 && $0.value <= 0x39
      }
      if !allAsciiDigits {
        return true
      }
    }
    if zip(scalars, scalars.dropFirst()).contains(where: {
      $0.properties.isLowercase && $1.properties.isUppercase
    }) {
      return true
    }
    if word.contains(".") {
      let alnumParts = word.split(separator: ".", omittingEmptySubsequences: false).filter { part in
        part.unicodeScalars.contains {
          $0.properties.isAlphabetic || isNumericScalar($0)
        }
      }
      if alnumParts.count > 1 {
        return true
      }
    }
    return false
  }

  static func caseLocked(_ word: String) -> Bool {
    surfaceLocked(word)
      || word.unicodeScalars.contains(where: isNumericScalar)
  }

  private static func isProtected(_ word: String) -> Bool {
    let bare = CleanupV3ITN.norm(word).replacingOccurrences(of: "\u{2019}", with: "'")
    return caseLocked(word)
      || word.unicodeScalars.contains(where: CleanupV3Atoms.cjk)
      || word.contains("-")
      || negations.contains(bare)
      || bare.hasSuffix("n't")
  }

  private static func isQuotative(_ words: [String], at index: Int) -> Bool {
    guard index > 0, index + 1 < words.count, CleanupV3ITN.norm(words[index]) == "like" else {
      return false
    }
    let left = CleanupV3ITN.norm(words[index - 1]).replacingOccurrences(of: "\u{2019}", with: "'")
    let right = CleanupV3ITN.norm(words[index + 1]).replacingOccurrences(of: "\u{2019}", with: "'")
    guard quotativeLeft.contains(left) else { return false }
    let nextWord = words[index + 1]
    if let first = nextWord.unicodeScalars.first,
      first == "\"" || first == "\u{201c}" || first == "\u{2018}"
    {
      return true
    }
    return quotativeRight.contains(right)
  }

  static func enforce(
    words: [String],
    actions: inout [CleanupV3Action],
    paired: [Bool]
  ) {
    var start = 0
    while start < actions.count {
      guard actions[start].isDelete else {
        start += 1
        continue
      }
      var end = start
      while end < actions.count && actions[end].isDelete {
        end += 1
      }

      var repeatEnd: Int?
      for split in stride(from: end, through: start + 1, by: -1) {
        let n = split - start
        guard end + n <= words.count,
          actions[split..<end].allSatisfy({ $0 == .deleteFiller }),
          actions[end..<(end + n)].allSatisfy({ !$0.isDelete })
        else {
          continue
        }
        let exactMatch = zip(words[start..<split], words[end..<(end + n)]).allSatisfy {
          left, right in
          let nl = CleanupV3ITN.norm(left)
          return !nl.isEmpty && nl == CleanupV3ITN.norm(right)
        }
        guard exactMatch else { continue }
        let firstNorm = CleanupV3ITN.norm(words[start])
        if n == 1 && (firstNorm == "no" || firstNorm == "not" || firstNorm == "never") {
          continue
        }
        repeatEnd = split
        break
      }

      let veto = (start..<end).contains { i in
        if isQuotative(words, at: i) && actions[i] == .deleteFiller {
          return true
        }
        let inRepeat = repeatEnd.map { i < $0 } ?? false
        return !paired[i] && !inRepeat && isProtected(words[i])
      }
      if veto {
        for index in start..<end {
          actions[index] = .keep
        }
      }
      start = end
    }

    if !actions.isEmpty && actions.allSatisfy(\.isDelete) {
      for index in actions.indices {
        actions[index] = .keep
      }
    }
  }
}
