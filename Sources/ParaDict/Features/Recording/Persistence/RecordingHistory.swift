import Foundation
import Observation
import os.log

enum RecordingSaveOutcome: Equatable, Sendable {
  case saved
  case exportFailed(String)
  case failed(String)
}

actor RecordingFileStore: Sendable {
  private let fileManager = FileManager.default
  private let logger = Logger(subsystem: Logger.subsystem, category: "RecordingStore")

  /// Persistence failure policy:
  /// - Missing recording directories on first launch are recoverable and recreated.
  /// - Corrupt per-recording metadata is logged and skipped so one bad item does not hide history.
  /// - Explicit saves/deletes throw so callers can downgrade or surface the operation failure.
  /// - Retention cleanup is best-effort: failures are logged but do not block recording flow.
  init() {
    do {
      try fileManager.createDirectory(
        at: Recording.baseDirectory,
        withIntermediateDirectories: true
      )
    } catch {
      logger.error("Failed to create recording directory: \(error.localizedDescription)")
    }
  }

  func saveCompletedRecording(_ recording: Recording) throws -> RecordingSaveOutcome {
    // History reads the complete transcript and segments from this atomic record.
    try saveMetadata(recording)
    do {
      try saveTranscriptionFiles(recording)
      return .saved
    } catch {
      logger.error("Could not export transcript files: \(error.localizedDescription)")
      return .exportFailed(error.localizedDescription)
    }
  }

  func saveFailedRecording(_ recording: Recording) throws {
    try saveMetadata(recording)
  }

  func delete(_ recording: Recording) throws {
    guard fileManager.fileExists(atPath: recording.storageDirectory.path) else { return }
    try fileManager.removeItem(at: recording.storageDirectory)
  }

  func loadAll() throws -> [Recording] {
    try ensureDirectoryExists()

    let baseDir = Recording.baseDirectory
    let contents: [String]
    do {
      contents = try fileManager.contentsOfDirectory(atPath: baseDir.path)
    } catch {
      logger.error("Failed to list recordings directory: \(error.localizedDescription)")
      throw error
    }

    var loaded: [Recording] = []
    for id in contents {
      let metadataURL = baseDir.appendingPathComponent(id).appendingPathComponent("metadata.json")
      do {
        let data = try Data(contentsOf: metadataURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let recording = try decoder.decode(Recording.self, from: data)
        loaded.append(recording)
      } catch {
        logger.warning(
          "Skipping unreadable recording metadata for \(id, privacy: .public): \(error.localizedDescription)"
        )
        continue
      }
    }

    return loaded.sorted { $0.createdAt > $1.createdAt }
  }

  func removeAudioFiles(at urls: [URL]) {
    for url in urls { removeAudioFile(at: url) }
  }

  private func removeAudioFile(at url: URL) {
    guard fileManager.fileExists(atPath: url.path) else { return }
    do {
      try fileManager.removeItem(at: url)
    } catch {
      logger.warning(
        "Failed to remove retained audio file at \(url.path, privacy: .public): \(error.localizedDescription)"
      )
    }
  }

  func discardCapture(at audioURL: URL) {
    let directory = audioURL.deletingLastPathComponent()
    guard fileManager.fileExists(atPath: directory.path) else { return }
    do {
      try fileManager.removeItem(at: directory)
    } catch {
      logger.warning(
        "Failed to discard capture at \(directory.path, privacy: .public): \(error.localizedDescription)"
      )
    }
  }

  private func ensureDirectoryExists() throws {
    do {
      try fileManager.createDirectory(
        at: Recording.baseDirectory,
        withIntermediateDirectories: true
      )
    } catch {
      logger.error("Failed to create recording directory: \(error.localizedDescription)")
      throw error
    }
  }

  private func saveTranscriptionFiles(_ recording: Recording) throws {
    let dir = recording.storageDirectory
    if let transcript = recording.transcription?.text {
      let transcriptURL = dir.appendingPathComponent("transcript.txt")
      try transcript.write(to: transcriptURL, atomically: true, encoding: .utf8)
    }
    if let segments = recording.transcription?.segments, !segments.isEmpty {
      try saveSegments(segments, totalDuration: recording.recording.duration, to: dir)
    }
  }

  private func saveMetadata(_ recording: Recording) throws {
    let dir = recording.storageDirectory
    try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

    let metadataURL = dir.appendingPathComponent("metadata.json")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = .prettyPrinted
    let data = try encoder.encode(recording)
    try data.write(to: metadataURL, options: .atomic)
  }

  private func saveSegments(
    _ segments: [TranscriptionSegment],
    totalDuration: TimeInterval,
    to dir: URL
  ) throws {
    let result = SegmentsResult(
      segments: segments,
      totalDuration: totalDuration,
      wordTimestampsEnabled: segments.contains { $0.words?.isEmpty == false }
    )
    let segmentsURL = dir.appendingPathComponent("segments.json")
    let encoder = JSONEncoder()
    encoder.outputFormatting = .prettyPrinted
    let data = try encoder.encode(result)
    try data.write(to: segmentsURL, options: .atomic)
  }
}

@Observable
@MainActor
final class RecordingHistory: Sendable {
  private(set) var recordings: [Recording] {
    didSet { statistics = RecordingStatistics(recordings: recordings) }
  }
  private(set) var statistics: RecordingStatistics

  private let fileStore: RecordingFileStore
  private let wavRetentionInterval: TimeInterval = 15 * 60  // 15 minutes
  @ObservationIgnored private var retentionTask: Task<Void, Never>?

  init(
    fileStore: RecordingFileStore = RecordingFileStore(),
    initialRecordings: [Recording] = []
  ) {
    self.fileStore = fileStore
    self.recordings = initialRecordings
    self.statistics = RecordingStatistics(recordings: initialRecordings)
  }

  deinit {
    retentionTask?.cancel()
  }

  // MARK: - CRUD

  func saveCompletedRecording(_ recording: Recording) async -> RecordingSaveOutcome {
    let outcome: RecordingSaveOutcome
    do {
      outcome = try await fileStore.saveCompletedRecording(recording)
    } catch {
      outcome = .failed(error.localizedDescription)
    }
    insertRecording(recording)
    return outcome
  }

  private func insertRecording(_ recording: Recording) {
    var updated = recordings.filter { $0.id != recording.id }
    let index = updated.firstIndex { $0.createdAt <= recording.createdAt } ?? updated.endIndex
    updated.insert(recording, at: index)
    recordings = updated
  }

  func saveFailedRecording(_ recording: Recording) async throws {
    try await fileStore.saveFailedRecording(recording)
    insertRecording(recording)
  }

  func delete(_ recording: Recording) async throws {
    try await fileStore.delete(recording)
    recordings.removeAll { $0.id == recording.id }
  }

  func discardCapture(at audioURL: URL) async {
    await fileStore.discardCapture(at: audioURL)
  }

  // MARK: - Loading

  func loadAll() async throws {
    recordings = try await fileStore.loadAll()
  }

  // MARK: - Query

  var recentRecordings: [Recording] {
    Array(recordings.prefix(3))
  }

  var recentHistoryItems: [Recording] {
    Array(recordings.lazy.filter { $0.transcription != nil }.prefix(3))
  }

  // MARK: - Retention

  func startRetention() {
    guard retentionTask == nil else { return }
    retentionTask = Task(priority: .background) { [weak self] in
      while !Task.isCancelled, self != nil {
        await self?.performRetention()
        do {
          try await Task.sleep(for: .seconds(60))
        } catch { return }
      }
    }
  }

  func performRetention() async {
    let cutoff = Date().addingTimeInterval(-wavRetentionInterval)
    let expired = recordings.filter { $0.createdAt < cutoff }.map(\.audioURL)
    await fileStore.removeAudioFiles(at: expired)
  }
}
