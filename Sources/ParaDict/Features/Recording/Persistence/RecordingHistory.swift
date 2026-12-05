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
        guard recording.id == id else {
          logger.warning("Skipping history metadata whose ID does not match its directory")
          continue
        }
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

  func removeAudioFiles(at urls: [URL]) -> [URL] {
    urls.filter { !removeAudioFile(at: $0) }
  }

  private func removeAudioFile(at url: URL) -> Bool {
    guard fileManager.fileExists(atPath: url.path) else { return true }
    do {
      try fileManager.removeItem(at: url)
      return true
    } catch {
      logger.warning(
        "Failed to remove retained audio file at \(url.path, privacy: .public): \(error.localizedDescription)"
      )
      return false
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
  static let audioRetentionMinutes = 15
  private(set) var recordings: [Recording] {
    didSet { statistics = RecordingStatistics(recordings: recordings) }
  }
  private(set) var statistics: RecordingStatistics

  private let fileStore: RecordingFileStore
  private let wavRetentionInterval: TimeInterval
  @ObservationIgnored private var retentionStarted = false
  @ObservationIgnored private var audioExpirations: [URL: Date] = [:]
  @ObservationIgnored private var retentionTask: Task<Void, Never>?

  init(
    fileStore: RecordingFileStore = RecordingFileStore(),
    initialRecordings: [Recording] = [],
    wavRetentionInterval: TimeInterval = TimeInterval(RecordingHistory.audioRetentionMinutes * 60)
  ) {
    self.fileStore = fileStore
    self.recordings = initialRecordings
    self.statistics = RecordingStatistics(recordings: initialRecordings)
    self.wavRetentionInterval = wavRetentionInterval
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
    if retentionStarted {
      audioExpirations[recording.audioURL] = recording.createdAt.addingTimeInterval(
        wavRetentionInterval)
      scheduleRetention()
    }
  }

  func saveFailedRecording(_ recording: Recording) async throws {
    try await fileStore.saveFailedRecording(recording)
    insertRecording(recording)
  }

  func delete(_ recording: Recording) async throws {
    try await fileStore.delete(recording)
    recordings.removeAll { $0.id == recording.id }
    audioExpirations[recording.audioURL] = nil
    if retentionStarted { scheduleRetention() }
  }

  func discardCapture(at audioURL: URL) async {
    await fileStore.discardCapture(at: audioURL)
  }

  // MARK: - Loading

  func loadAll() async throws {
    recordings = try await fileStore.loadAll()
    if retentionStarted { rebuildRetentionSchedule() }
  }

  // MARK: - Query

  var latestTranscript: RecordingTranscription? {
    recordings.lazy.compactMap(\.transcription).first
  }

  // MARK: - Retention

  func startRetention() {
    guard !retentionStarted else { return }
    retentionStarted = true
    rebuildRetentionSchedule()
  }

  private func rebuildRetentionSchedule() {
    audioExpirations = [:]
    for recording in recordings {
      audioExpirations[recording.audioURL] = recording.createdAt.addingTimeInterval(
        wavRetentionInterval)
    }
    scheduleRetention()
  }

  private func scheduleRetention() {
    retentionTask?.cancel()
    guard let next = audioExpirations.values.min() else {
      retentionTask = nil
      return
    }
    let delay = max(0, next.timeIntervalSinceNow)
    retentionTask = Task(priority: .background) { [weak self] in
      do {
        try await Task.sleep(for: .seconds(delay))
      } catch {
        return
      }
      guard !Task.isCancelled, let self else { return }
      self.retentionTask = nil
      await self.expireDueAudio()
    }
  }

  private func expireDueAudio() async {
    let now = Date()
    let due = audioExpirations.filter { $0.value <= now }
    for url in due.keys { audioExpirations[url] = nil }
    scheduleRetention()

    let failed = await fileStore.removeAudioFiles(at: Array(due.keys))
    guard !failed.isEmpty else { return }
    let retryAt = Date().addingTimeInterval(60)
    let retainedURLs = Set(recordings.map(\.audioURL))
    for url in failed where retainedURLs.contains(url) && audioExpirations[url] == nil {
      audioExpirations[url] = retryAt
    }
    scheduleRetention()
  }

  #if DEBUG
    func awaitScheduledRetentionForTesting() async {
      await retentionTask?.value
    }
  #endif
}
