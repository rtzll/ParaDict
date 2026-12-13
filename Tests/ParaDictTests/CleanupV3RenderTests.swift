import Testing

@testable import ParaDict

struct CleanupV3RenderTests {
  @Test(arguments: [
    ("I mean, you should check that.", [0, 1], "You should check that."),
    ("“I mean,” “you should check that.”", [0, 1], "“You should check that.”"),
    ("It passed. I mean, we can ship.", [2, 3], "It passed. We can ship."),
    ("like look at the diff.", [0], "look at the diff."),
    ("Like useState is better.", [0], "useState is better."),
    ("Like git status should help.", [0], "git status should help."),
    ("Like cargo is getting expensive.", [0], "Cargo is getting expensive."),
  ])
  func restoresCapitalsOnlyAfterAnUppercaseSentenceOpener(
    input: String, deleted: [Int], expected: String
  ) {
    #expect(render(input, deleting: deleted) == expected)
  }

  @Test(arguments: [
    ("Maybe, we should go.", 1, "Maybe, we should go."),
    ("Maybe we should go.", 1, "Maybe we should go."),
    ("Done. we should go.", 1, "Done. We should go."),
    ("git status is clean.", 0, "git status is clean."),
  ])
  func allowsModelCapitalizationOnlyAtProseSentenceStarts(
    input: String, capIndex: Int, expected: String
  ) {
    #expect(render(input, forcingCapitalAt: capIndex) == expected)
  }

  private func render(_ input: String, deleting: [Int] = [], forcingCapitalAt: Int? = nil) -> String
  {
    let atoms = CleanupV3Atoms(input)
    let actions: [CleanupV3Action] = atoms.items.indices.map {
      deleting.contains($0) ? .deleteFiller : .keep
    }
    let logits = atoms.items.indices.map {
      CleanupV3Logits(casing: $0 == forcingCapitalAt ? [0, 10, 0, 0] : [10, 0, 0, 0])
    }
    let pair = CleanupV3PairReadout(
      weight: Array(repeating: Array(repeating: 0, count: 131), count: 9),
      bias: [10, 0, 0, 0, 0, 0, 0, 0, 0])
    return CleanupV3Decoder.render(
      atoms: atoms, logits: logits, actions: actions,
      spans: Array(repeating: 0, count: actions.count),
      pair: pair, decode: .init(useItn: false), asr: .parakeet)
  }
}
