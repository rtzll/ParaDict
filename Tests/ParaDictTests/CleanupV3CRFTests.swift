import Testing

@testable import ParaDict

struct CleanupV3CRFTests {
  @Test func gatesFormattingSpansIndependentlyByPosterior() {
    var codeStart = [Float](repeating: -20, count: 11)
    codeStart[0] = 1
    codeStart[7] = 0.8
    var codeEnd = [Float](repeating: -20, count: 11)
    codeEnd[0] = 0.8
    codeEnd[8] = 1.1

    let crf = CleanupV3CRF.spanCRF()
    let uncertainCode = [codeStart, codeEnd]
    #expect(crf.viterbi(uncertainCode) == [7, 8])
    #expect(crf.gatedBIO(uncertainCode, floor: 0.5) == [0, 0])
    #expect(crf.gatedBIO(uncertainCode, floor: 0.35) == [7, 8])

    var numberStart = [Float](repeating: -20, count: 11)
    numberStart[1] = 8
    var numberEnd = [Float](repeating: -20, count: 11)
    numberEnd[2] = 8
    #expect(crf.gatedBIO([numberStart, numberEnd] + uncertainCode, floor: 0.5) == [1, 2, 0, 0])
  }
}
