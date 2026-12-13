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

  private static func normalized(_ word: String) -> String {
    CleanupV3ITN.norm(word).replacingOccurrences(of: "\u{2019}", with: "'")
  }

  private static func isNegation(_ normalized: String) -> Bool {
    negations.contains(normalized) || normalized.hasSuffix("n't")
  }

  private static func isProtected(_ word: String) -> Bool {
    caseLocked(word) || isNegation(normalized(word))
  }

  private static let closingWrappers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "}", "»"]
  private static let sentenceTerminals: Set<Character> = [".", "?", "!", "。", "？", "！"]
  private static let repairCues: Set<String> = [
    "wait", "sorry", "mean", "meant", "instead", "rather",
  ]
  private static let questionWords: Set<String> = ["what", "why", "how", "where", "who", "when"]

  private static func endsSentence(_ word: String) -> Bool {
    word.last(where: { !closingWrappers.contains($0) }).map(sentenceTerminals.contains) ?? false
  }

  // A paired tag is not permission to remove protected content by itself.
  private static func hasCompatibleReplacement(
    for word: String, in words: [String], deleting range: Range<Int>
  ) -> Bool {
    guard range.upperBound < words.count else { return false }
    let right = words[range.upperBound]
    let bare = normalized(word)
    let rightBare = normalized(right)
    if isNegation(bare), !isNegation(rightBare) {
      let explicitNoCue =
        bare == "no" && !questionWords.contains(rightBare)
        && words[range].contains { repairCues.contains(normalized($0)) }
      if !explicitNoCue { return false }
    }
    if word.unicodeScalars.contains(where: isNumericScalar),
      !right.unicodeScalars.contains(where: isNumericScalar), CleanupV3ITN.number([right]) == nil
    {
      return false
    }
    if word.unicodeScalars.contains(where: CleanupV3Atoms.cjk),
      !right.unicodeScalars.contains(where: CleanupV3Atoms.cjk)
    {
      return false
    }
    return !surfaceLocked(word) || surfaceLocked(right)
  }

  private static func repeats(
    _ range: Range<Int>, at next: Int, words: [String], actions: [CleanupV3Action]
  ) -> Bool {
    let end = next + range.count
    guard end <= words.count, actions[next..<end].allSatisfy({ !$0.isDelete }) else {
      return false
    }
    let first = normalized(words[range.lowerBound])
    guard range.count != 1 || !["no", "not", "never"].contains(first) else { return false }
    return zip(words[range], words[next..<end]).allSatisfy { left, right in
      let bare = normalized(left)
      return !bare.isEmpty && bare == normalized(right)
    }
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

      if start > 0, !endsSentence(words[start - 1]),
        let terminal = (start..<end).first(where: { endsSentence(words[$0]) })
      {
        let completed = start..<(terminal + 1)
        // Keep the completed sentence, but reconsider any trailing filler separately.
        let onlyFillers = actions[completed].allSatisfy { $0 == .deleteFiller }
        let exactRepeat =
          repeats(completed, at: end, words: words, actions: actions)
          && (completed.count > 1 || endsSentence(words[end]))
        if !onlyFillers && !exactRepeat {
          for index in completed { actions[index] = .keep }
          start = completed.upperBound
          continue
        }
      }

      let repeatEnd = stride(from: end, through: start + 1, by: -1).first { split in
        actions[split..<end].allSatisfy { $0 == .deleteFiller }
          && repeats(start..<split, at: end, words: words, actions: actions)
      }
      let completePair = start == 0 || !paired[start - 1] || actions[start - 1].isDelete
      let range = start..<end
      let clauseFinalActually =
        range.count > 1 && normalized(words[end - 1]) == "actually"
        && (end == words.count || endsSentence(words[end - 1]))
        && actions[range].contains(.deleteCorrection)
      let veto =
        clauseFinalActually
        || range.contains { i in
          if isQuotative(words, at: i) && actions[i] == .deleteFiller {
            return true
          }
          let inRepeat = repeatEnd.map { i < $0 } ?? false
          if inRepeat || !isProtected(words[i]) { return false }
          return
            !(completePair && paired[i]
            && hasCompatibleReplacement(for: words[i], in: words, deleting: range))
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
