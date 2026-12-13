import Testing

@testable import ParaDict

struct CleanupV3SafetyTests {
  @Test(arguments: ["stop.", "stop?", "stop!", "stop.\u{201d}"])
  func restoresDeletionThroughSentenceBoundary(terminal: String) {
    let words = ["We", "should", terminal, "um,", "then", "continue."]
    var actions: [CleanupV3Action] = [.keep, .keep, .deleteRestart, .deleteFiller, .keep, .keep]
    CleanupV3Safety.enforce(
      words: words, actions: &actions, paired: Array(repeating: false, count: 6))
    #expect(actions == [.keep, .keep, .keep, .deleteFiller, .keep, .keep])
  }

  @Test func allowsAnExactRepeatAcrossASentenceBoundary() {
    var actions: [CleanupV3Action] = [.keep, .deleteRestart, .keep, .keep]
    CleanupV3Safety.enforce(
      words: ["Please", "wait.", "Wait.", "Thanks."], actions: &actions,
      paired: Array(repeating: false, count: 4))
    #expect(actions == [.keep, .deleteRestart, .keep, .keep])
  }

  @Test(arguments: ["without", "don’t", "30", "useState", "--force"])
  func pairedCorrectionCannotDropProtectedContentWithoutAReplacement(word: String) {
    var actions: [CleanupV3Action] = [.keep, .deleteCorrection, .deleteCorrection, .keep]
    CleanupV3Safety.enforce(
      words: ["Send", word, "changes", "today."], actions: &actions,
      paired: [false, true, true, false])
    #expect(actions == [.keep, .keep, .keep, .keep])
  }

  @Test(arguments: [("Tuesday,", "Wednesday."), ("15,", "fifty.")])
  func allowsExplicitPairedCorrections(before: String, after: String) {
    let correction = CleanupV3Action.deleteCorrection
    var actions: [CleanupV3Action] = [.keep, correction, correction, correction, .keep]
    CleanupV3Safety.enforce(
      words: ["Schedule", before, "no", "wait,", after], actions: &actions,
      paired: [false, true, true, true, false])
    #expect(actions == [.keep, correction, correction, correction, .keep])
  }
}
