@preconcurrency import FluidAudio
import Foundation
import os

enum OverlayStatusKind: Sendable {
  case success
  case info
  case warning
  case error
}

struct OverlayStatus: Sendable, Equatable {
  let kind: OverlayStatusKind
  let title: String
  let message: String?
}

struct OverlayHint: Sendable, Equatable {
  let message: String
}

struct AudioDeviceSnapshot: Sendable {
  let inputMode: MicInputMode
  let selectedDeviceUID: String?
  let systemDefaultDeviceName: String
  let effectiveDeviceName: String
  let isSelectedDeviceAvailable: Bool
  let availableDevices: [AudioInputDevice]
}

struct OverlaySnapshot: Equatable, Sendable {
  let state: RecordingState
  let duration: TimeInterval
  let meterLevel: Double
  let partialTranscript: String
  let status: OverlayStatus?
  let hint: OverlayHint?
}

struct RecordingPresentationSnapshot: Sendable {
  let overlay: OverlaySnapshot
  let modelReadiness: ModelReadinessMenuPresentation
  let audioDevice: AudioDeviceSnapshot
}

/// Loads the ASR model and turns a recorded audio file into text.
/// Default conformer: `ParakeetProvider`.
@MainActor
protocol TranscriptionProviding: AnyObject {
  var isInitialized: Bool { get }
  func initialize() async throws
  func models() async throws -> AsrModels
  func transcribe(audioURL: URL) async throws -> TranscriptionResult
  func transcribe(_ capture: CompletedRecordingCapture) async throws -> TranscriptionResult
}

extension TranscriptionProviding {
  func transcribe(_ capture: CompletedRecordingCapture) async throws -> TranscriptionResult {
    try await transcribe(audioURL: capture.audioURL)
  }
}

/// Durable history for completed and failed recordings.
/// Default conformer: `RecordingHistory`.
@MainActor
protocol RecordingHistoryWriting: AnyObject {
  func saveCompletedRecording(_ recording: Recording) async -> RecordingSaveOutcome
  func saveFailedRecording(_ recording: Recording) async throws
  func discardCapture(at audioURL: URL) async
}

/// Writes transcribed text to the system pasteboard and triggers a paste
/// into the frontmost app. Default conformer: `PasteboardService`.
@MainActor
protocol PasteboardWriting: AnyObject {
  func captureDestination() -> PasteDestination?
  @discardableResult func copy(_ text: String) -> Bool
  func copyAndPaste(
    _ text: String, to destination: PasteDestination?, latency: DictationLatency?
  ) -> TranscriptDelivery
}

struct DictationLatency: Sendable {
  enum Stage: String {
    case stopRequested, stopAccepted, captureStopped, mediaRestored, transcriptionFinished,
      cleanupFinished
    case audioPrepared, tailAccepted, tailRejected, clipboardSnapshotted, pasteDispatched,
      readyForShortcut
  }

  private static let logger = Logger(subsystem: Logger.subsystem, category: "DictationLatency")
  private let id = UUID()
  private let start = ContinuousClock.now

  func mark(_ stage: Stage) {
    let elapsed = start.duration(to: .now).components
    let milliseconds = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
    Self.logger.debug(
      "\(id.uuidString, privacy: .public) \(stage.rawValue, privacy: .public) \(milliseconds)ms")
  }
}

struct CompletedRecordingCapture: Sendable {
  let audioURL: URL
  let recordingId: String
  let duration: TimeInterval
  let sampleRate: Double
  let inputDeviceName: String
  var latency: DictationLatency? = nil
  var streamedAudio: StreamingCaptureAudio? = nil
  var pasteDestination: PasteDestination? = nil
}

extension ParakeetProvider: TranscriptionProviding {}
extension RecordingHistory: RecordingHistoryWriting {}
extension PasteboardService: PasteboardWriting {}
