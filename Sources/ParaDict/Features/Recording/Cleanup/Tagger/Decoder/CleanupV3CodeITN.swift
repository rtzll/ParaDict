// Adapted from anomalyco/hex #3701 and #3819 (MIT). See THIRD_PARTY_NOTICES.md.

import Foundation

/// The CODE tag alone is not evidence that ordinary words should be joined.
enum CleanupV3CodeITN {
  private enum Piece: Equatable {
    case word(String)
    case symbol(String)

    var isSymbol: Bool {
      if case .symbol = self { return true }
      return false
    }

    var text: String {
      switch self {
      case .word(let text), .symbol(let text): text
      }
    }
  }

  private static let symbols = [
    "dot": ".", "slash": "/", "backslash": "\\", "colon": ":", "dash": "-",
    "hyphen": "-", "minus": "-", "underscore": "_", "plus": "+", "hash": "#",
    "equals": "=", "ampersand": "&", "tilde": "~",
  ]
  private static let symbolMetaNouns: Set<String> = [
    "button", "buttons", "character", "characters", "command", "commands", "icon", "icons",
    "key", "keys", "mark", "marks", "operator", "operators", "product", "products", "separator",
    "separators", "shortcut", "shortcuts", "sign", "signs", "symbol", "symbols", "token", "tokens",
  ]
  private static let slashModifiers: Set<String> = [
    "a", "an", "bare", "double", "extra", "leading", "literal", "missing", "single", "stray",
    "the", "this", "that", "trailing", "unexpected", "weird",
  ]
  private static let hiddenNames: Set<String> = [
    "config", "env", "git", "gitattributes", "gitignore", "github", "npmrc", "ssh", "zshrc",
  ]
  private static let proseWords: Set<String> = [
    "a", "an", "and", "are", "at", "can", "could", "did", "do", "does", "for", "he", "her",
    "i", "in", "is", "it", "my", "not", "of", "or", "our", "she", "should", "the", "their",
    "them", "they", "this", "to", "was", "we", "were", "what", "will", "with", "you", "your",
  ]
  private static let hooks: Set<String> = [
    "callback", "context", "effect", "id", "memo", "reducer", "ref", "state", "transition",
  ]
  private static let accessors: Set<String> = [
    "attribute", "interval", "item", "property", "state", "timeout",
  ]
  private static let queries: Set<String> = [
    "delete", "fetch", "filter", "find", "get", "group", "load", "lookup", "query", "remove",
    "select", "sort",
  ]
  private static let events: Set<String> = [
    "blur", "change", "click", "close", "focus", "input", "keydown", "keypress", "keyup",
    "mousedown", "mousemove", "mouseup", "press", "submit",
  ]

  static func format(_ tokens: [String]) -> String? {
    let words = tokens.compactMap { raw -> (raw: String, lower: String)? in
      let lower = CleanupV3ITN.norm(raw)
      return lower.isEmpty ? nil : (raw, lower)
    }
    let normalized = words.map(\.lower)
    let pieces = symbolPieces(normalized)
    if pieces.contains(where: \.isSymbol) {
      return joinSymbols(pieces)
    }

    let prefixCount =
      switch normalized.prefix(3) {
      case let prefix where prefix.starts(with: ["lower", "camel", "case"]): 3
      case let prefix where prefix.starts(with: ["camel", "case"]): 2
      case let prefix where prefix.first == "camelcase": 1
      default: 0
      }
    let identifier = words.dropFirst(prefixCount)
    let names = Array(normalized.dropFirst(prefixCount))
    guard (2...6).contains(names.count), names.allSatisfy(isIdentifier) else { return nil }
    let hasInternalCase = identifier.contains { internalCaseCore($0.raw, lower: $0.lower) != nil }
    if prefixCount == 0 {
      guard Set(names).count == names.count, proseWords.isDisjoint(with: names),
        hasInternalCase || isStructuredIdentifier(names)
      else { return nil }
    }
    return identifier.enumerated().map { index, word in
      let core = internalCaseCore(word.raw, lower: word.lower) ?? word.lower
      return (index == 0 ? core.prefix(1).lowercased() : core.prefix(1).uppercased())
        + core.dropFirst()
    }.joined()
  }

  private static func symbolPieces(_ words: [String]) -> [Piece] {
    var result: [Piece] = []
    var index = 0
    while index < words.count {
      let word = words[index]
      let next = index + 1 < words.count ? words[index + 1] : nil
      if word == "forward" && next == "slash" {
        result.append(.symbol("/"))
        index += 2
      } else if word == "colon" && next == "colon" {
        result.append(.symbol("::"))
        index += 2
      } else {
        if index == 0 && word == "at" && words.contains("slash") {
          result.append(.symbol("@"))
        } else if let symbol = symbols[word] {
          result.append(.symbol(symbol))
        } else {
          result.append(.word(word))
        }
        index += 1
      }
    }
    return result
  }

  private static func joinSymbols(_ pieces: [Piece]) -> String? {
    guard pieces.count >= 2, case .word = pieces.last else { return nil }
    for (left, right) in zip(pieces, pieces.dropFirst()) {
      if case .word(let a) = left, case .word(let b) = right,
        !(a.count == 1 && (b.count == 1 || b.utf8.allSatisfy { (48...57).contains($0) }))
      {
        return nil
      }
      if case .symbol(let symbol) = left, case .word(let noun) = right,
        symbol != "_", symbol != "::", symbolMetaNouns.contains(noun)
      {
        return nil
      }
    }
    if pieces.count == 2, pieces.first == .symbol("."), !hiddenNames.contains(pieces[1].text) {
      return nil
    }
    if pieces.count == 3, case .word(let left) = pieces[0], pieces[1] == .symbol("/"),
      slashModifiers.contains(left)
    {
      return nil
    }
    return pieces.map(\.text).joined()
  }

  private static func isIdentifier(_ word: String) -> Bool {
    guard let first = word.utf8.first, (97...122).contains(first) else { return false }
    return word.utf8.dropFirst().allSatisfy { (97...122).contains($0) || (48...57).contains($0) }
  }

  private static func internalCaseCore(_ raw: String, lower: String) -> String? {
    let core = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'()[]{}“”‘’`,.?!;:"))
    guard core.lowercased() == lower,
      zip(core, core.dropFirst()).contains(where: { $0.isLowercase && $1.isUppercase })
    else { return nil }
    return core
  }

  private static func isStructuredIdentifier(_ words: [String]) -> Bool {
    if words.count == 2, ["get", "set"].contains(words[0]) {
      return accessors.contains(words[1])
    }
    switch words[0] {
    case "use":
      return (words.count == 2 && hooks.contains(words[1]))
        || (words.count == 3
          && (words[1...] == ["layout", "effect"]
            || (["local", "session"].contains(words[1]) && words[2] == "storage")))
    case "on", "handle":
      return words.count == 2 && events.contains(words[1])
    default:
      return queries.contains(words[0]) && words.count >= 4
        && words[2..<(words.count - 1)].contains("by")
    }
  }
}
