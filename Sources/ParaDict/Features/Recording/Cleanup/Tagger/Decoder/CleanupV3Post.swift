// Adapted from anomalyco/hex v3.6.1 (MIT). See THIRD_PARTY_NOTICES.md.

import Foundation

/// Schema-3 post-tagger consistency passes (`src/dictation/cleanup/v2/post.rs` + `post/dev_itn.rs`).
enum CleanupV3Post {
  private static let emailHandleRegex = try! NSRegularExpression(
    pattern: "\\b([A-Za-z]+)\\.([A-Za-z]{4,})@([A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?)"
  )
  private static let mixedDotEmailRegex = try! NSRegularExpression(
    pattern:
      "([A-Za-z][A-Za-z0-9_-]*(?:\\.[A-Za-z][A-Za-z0-9_-]*)+)[ \\t]+[Aa][Tt][ \\t]+([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:(?:\\.|[ \\t]+[Dd][Oo][Tt][ \\t]+)[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+)"
  )
  private static let spokenDotRegex = try! NSRegularExpression(
    pattern: "[ \\t]+[Dd][Oo][Tt][ \\t]+"
  )

  static let emailTLDs: Set<String> = [
    "com", "org", "net", "io", "dev", "ai", "co", "app", "edu", "gov", "ly", "gg", "xyz", "me",
    "uk", "ca", "de", "fr", "jp", "us", "au", "eu", "nl", "ch", "se", "nz", "in", "br", "es",
    "it", "info", "biz",
  ]

  private static let localBlockedSuffixes: Set<String> = [
    "rs", "ts", "tsx", "js", "jsx", "py", "go", "sh", "zsh", "so", "md", "mdx", "json",
    "jsonl", "ndjson", "toml", "yaml", "yml", "txt", "html", "css", "scss", "sql", "swift",
    "kt", "java", "rb", "php", "cpp", "hpp", "c", "h", "wgsl", "onnx", "gguf", "plist",
    "xcprivacy", "proto", "graphql", "tf", "nix", "lua", "zig", "csv", "xml", "pdf", "png",
    "jpg", "jpeg", "svg", "gif", "mp3", "mp4", "wav", "zip", "tar", "gz", "dmg", "pkg", "app",
    "exe", "dll", "log", "env", "lock", "bak", "tmp", "cfg", "ini", "conf", "com", "org",
    "net", "io", "dev", "ai", "edu", "gov", "xyz", "gg",
  ]

  private static let openQuotesBrackets: Set<Character> = [
    "(", "[", "{", "\"", "'", "\u{201c}", "\u{2018}",
  ]
  private static let closePunct: Set<Character> = [
    ",", ".", "?", "!", ";", ":", ")", "]", "}", "\"", "'", "\u{201d}", "\u{2019}",
  ]

  // MARK: Mixed-dot & Surname Email Normalization

  static func normalizeMixedDotEmails(_ text: String) -> String {
    guard text.contains(".") else { return text }
    let nsText = text as NSString
    let matches = mixedDotEmailRegex.matches(
      in: text,
      options: [],
      range: NSRange(location: 0, length: nsText.length)
    )
    guard !matches.isEmpty else { return text }

    var out = ""
    var cursor = text.startIndex
    var changed = false

    for match in matches {
      guard let fullRange = Range(match.range, in: text),
        let localRange = Range(match.range(at: 1), in: text),
        let domainRange = Range(match.range(at: 2), in: text)
      else {
        continue
      }
      if fullRange.lowerBound > text.startIndex {
        let prev = text[text.index(before: fullRange.lowerBound)]
        if !prev.isWhitespace && !openQuotesBrackets.contains(prev) { continue }
      }
      if fullRange.upperBound < text.endIndex {
        let next = text[fullRange.upperBound]
        if !next.isWhitespace && !closePunct.contains(next) { continue }
      }

      let localLower = String(text[localRange]).lowercased()
      let segments = localLower.split(separator: ".", omittingEmptySubsequences: false)
      guard segments.contains(where: { $0.count >= 2 }) else { continue }
      if let suffix = segments.last, localBlockedSuffixes.contains(String(suffix)) {
        continue
      }

      let rawDomain = String(text[domainRange])
      let nsDomain = rawDomain as NSString
      let domainLower = spokenDotRegex.stringByReplacingMatches(
        in: rawDomain,
        options: [],
        range: NSRange(location: 0, length: nsDomain.length),
        withTemplate: "."
      ).lowercased()
      guard let dotIndex = domainLower.lastIndex(of: ".") else { continue }
      let tld = String(domainLower[domainLower.index(after: dotIndex)...])
      guard emailTLDs.contains(tld) else { continue }

      out.append(contentsOf: text[cursor..<fullRange.lowerBound])
      out.append(localLower)
      out.append("@")
      out.append(domainLower)
      cursor = fullRange.upperBound
      changed = true
    }

    guard changed else { return text }
    out.append(contentsOf: text[cursor...])
    return out
  }

  static func alignEmailHandles(_ text: String) -> String {
    guard text.contains("@") else { return text }
    let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
    var spokenNames: [(first: String, last: String)] = []
    if tokens.count >= 2 {
      for index in 0..<(tokens.count - 1) {
        let firstRaw = String(tokens[index].drop(while: { openQuotesBrackets.contains($0) }))
        guard isTitleName(firstRaw, minChars: 3) else { continue }
        var secondTrimmed = tokens[index + 1]
        while let ch = secondTrimmed.last, closePunct.contains(ch) {
          secondTrimmed.removeLast()
        }
        let secondRaw: String
        if secondTrimmed.hasSuffix("'s") || secondTrimmed.hasSuffix("\u{2019}s") {
          secondRaw = String(secondTrimmed.dropLast(2))
        } else {
          secondRaw = secondTrimmed
        }
        guard isTitleName(secondRaw, minChars: 4) else { continue }
        let pair = (firstRaw.lowercased(), secondRaw.lowercased())
        if !spokenNames.contains(where: { $0.first == pair.0 && $0.last == pair.1 }) {
          spokenNames.append(pair)
        }
      }
    }
    guard !spokenNames.isEmpty else { return text }

    let nsText = text as NSString
    let matches = emailHandleRegex.matches(
      in: text,
      options: [],
      range: NSRange(location: 0, length: nsText.length)
    )
    guard !matches.isEmpty else { return text }

    var out = ""
    var cursor = text.startIndex
    for match in matches {
      guard let fullRange = Range(match.range, in: text),
        let firstRange = Range(match.range(at: 1), in: text),
        let lastRange = Range(match.range(at: 2), in: text),
        let domainRange = Range(match.range(at: 3), in: text)
      else {
        continue
      }
      out.append(contentsOf: text[cursor..<fullRange.lowerBound])
      let rawFirst = String(text[firstRange])
      let rawLast = String(text[lastRange])
      let domain = String(text[domainRange])
      let firstLower = rawFirst.lowercased()
      let lastLower = rawLast.lowercased()

      if spokenNames.contains(where: { $0.first == firstLower && $0.last == lastLower }) {
        out.append(contentsOf: text[fullRange])
      } else {
        var candidate: String?
        var ambiguous = false
        for entry in spokenNames where entry.first == firstLower {
          if editDistance(lastLower, entry.last) == 1 {
            if let existing = candidate, existing != entry.last {
              ambiguous = true
              break
            }
            candidate = entry.last
          }
        }
        if let targetLast = candidate, !ambiguous {
          let alignedLast = matchCase(rawLast, lowerValue: targetLast)
          out.append("\(rawFirst).\(alignedLast)@\(domain)")
        } else {
          out.append(contentsOf: text[fullRange])
        }
      }
      cursor = fullRange.upperBound
    }
    out.append(contentsOf: text[cursor...])
    return out
  }

  private static func isTitleName(_ word: String, minChars: Int) -> Bool {
    guard let first = word.first, first.isLetter, first.isUppercase else { return false }
    var count = 1
    for ch in word.dropFirst() {
      guard ch.isLetter && ch.isLowercase else { return false }
      count += 1
    }
    return count >= minChars
  }

  private static func editDistance(_ left: String, _ right: String) -> Int {
    let r = Array(right)
    var prev = Array(0...r.count)
    var curr = [Int](repeating: 0, count: r.count + 1)
    for (i, lc) in left.enumerated() {
      curr[0] = i + 1
      for (j, rc) in r.enumerated() {
        let cost = lc == rc ? 0 : 1
        curr[j + 1] = min(prev[j + 1] + 1, min(curr[j] + 1, prev[j] + cost))
      }
      swap(&prev, &curr)
    }
    return prev[r.count]
  }

  private static func matchCase(_ template: String, lowerValue: String) -> String {
    if !template.isEmpty && template.allSatisfy(\.isUppercase) {
      return lowerValue.uppercased()
    }
    if let first = template.first, first.isUppercase, template.dropFirst().allSatisfy(\.isLowercase)
    {
      if let lFirst = lowerValue.first {
        return String(lFirst).uppercased() + lowerValue.dropFirst()
      }
    }
    return lowerValue
  }

  static func finish(_ text: String) -> String {
    CleanupV3DeveloperITN.normalizeDeveloperTokens(alignEmailHandles(normalizeMixedDotEmails(text)))
  }
}
