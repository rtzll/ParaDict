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

    history.startRetention()
    await history.awaitScheduledRetentionForTesting()

    #expect(history.recordings.count == 51)
    #expect(history.statistics.totalRecordings == 51)
  }

  @Test func audioExpiresWithoutAnotherRecordingOrHistoryAction() async throws {
    let recording = makeRecording(
      id: UUID().uuidString, duration: 12, text: "Retained transcript", createdAt: Date())
    defer { try? FileManager.default.removeItem(at: recording.storageDirectory) }
    try FileManager.default.createDirectory(
      at: recording.storageDirectory, withIntermediateDirectories: true)
    try Data([1]).write(to: recording.audioURL)
    let history = RecordingHistory(initialRecordings: [recording], wavRetentionInterval: 0.05)

    history.startRetention()
    await history.awaitScheduledRetentionForTesting()

    #expect(!recording.hasAudioFile)
    #expect(history.recordings.first?.transcription?.text == "Retained transcript")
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

  @Test func deletingARecordingRemovesItsFilesAndUpdatesStatistics() async throws {
    let recording = makeRecording(id: UUID().uuidString, duration: 12, text: "Delete this")
    defer { try? FileManager.default.removeItem(at: recording.storageDirectory) }
    let history = RecordingHistory()
    let outcome = await history.saveCompletedRecording(recording)
    #expect(outcome == .saved)
    #expect(history.statistics.totalWords == 2)

    try await history.delete(recording)

    #expect(!FileManager.default.fileExists(atPath: recording.storageDirectory.path))
    #expect(history.recordings.isEmpty)
    #expect(history.latestTranscript == nil)
    #expect(history.statistics.totalWords == 0)
  }

  @Test(arguments: [(nil, nil), ("", nil), ("Send it.", nil), ("Um, send it.", "Um, send it.")])
  func onlyOffersDistinctRawTranscripts(rawText: String?, expected: String?) throws {
    let recording = makeRecording(
      id: "transcript", duration: 12, text: "Send it.", rawText: rawText)
    let reloaded = try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(recording))
    #expect(reloaded.transcription?.text == "Send it.")
    #expect(reloaded.transcription?.rawAlternative == expected)
  }

  private func makeRecording(
    id: String,
    duration: TimeInterval,
    text: String?,
    rawText: String? = nil,
    status: RecordingStatus = .completed,
    createdAt: Date = Date(timeIntervalSince1970: 0)
  ) -> Recording {
    Recording(
      id: id,
      createdAt: createdAt,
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
          rawText: rawText,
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
