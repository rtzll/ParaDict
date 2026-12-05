import Foundation
import Testing

@testable import ParaDict

@MainActor
struct RecordingHistoryTests {
  @Test func statisticsAreDerivedFromCompletedRecordings() {
    let history = RecordingHistory(
      initialRecordings: [
        makeRecording(id: "completed", duration: 120, text: "one two three"),
        makeRecording(id: "failed", duration: 20, text: nil, status: .failed),
        makeRecording(id: "too-short", duration: 0.5, text: "ignored"),
      ])

    #expect(history.statistics.totalRecordings == 1)
    #expect(history.statistics.totalDuration == 120)
    #expect(history.statistics.totalWords == 3)
    #expect(history.statistics.averageWPM == 1)
  }

  @Test func retentionPreservesLifetimeStatistics() async {
    let recordings = (0..<51).map {
      makeRecording(id: "recording-\($0)", duration: 60, text: "kept")
    }
    let history = RecordingHistory(initialRecordings: recordings)

    await history.performRetention()

    #expect(history.recordings.count == 51)
    #expect(history.statistics.totalRecordings == 51)
  }

  @Test func exportFailureStillLeavesACompleteHistoryRecord() async throws {
    let recording = makeRecording(id: UUID().uuidString, duration: 12, text: "Still available")
    defer { try? FileManager.default.removeItem(at: recording.storageDirectory) }
    let blockedExport = recording.storageDirectory.appendingPathComponent("transcript.txt")
    try FileManager.default.createDirectory(at: blockedExport, withIntermediateDirectories: true)
    let history = RecordingHistory()

    let outcome = await history.saveCompletedRecording(recording)
    guard case .exportFailed = outcome else {
      Issue.record("Expected the blocked transcript export to fail")
      return
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let metadataURL = recording.storageDirectory.appendingPathComponent("metadata.json")
    let reloaded = try decoder.decode(Recording.self, from: Data(contentsOf: metadataURL))
    #expect(reloaded.status == .completed)
    #expect(reloaded.transcription?.text == "Still available")
  }

  private func makeRecording(
    id: String,
    duration: TimeInterval,
    text: String?,
    status: RecordingStatus = .completed
  ) -> Recording {
    Recording(
      id: id,
      createdAt: Date(timeIntervalSince1970: 0),
      recording: RecordingInfo(
        duration: duration,
        sampleRate: 16_000,
        channels: 1,
        fileSize: 0,
        inputDevice: "Test"
      ),
      transcription: text.map {
        RecordingTranscription(
          text: $0,
          segments: [],
          language: "en",
          model: "test",
          transcriptionDuration: 0
        )
      },
      configuration: RecordingConfiguration(voiceModel: "test", language: "en"),
      status: status
    )
  }
}
