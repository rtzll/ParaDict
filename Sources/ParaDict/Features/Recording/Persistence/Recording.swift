import Foundation

enum RecordingStatus: String, Codable, Equatable, Hashable, Sendable {
  case completed
  case failed
  case cancelled
}

struct RecordingInfo: Codable, Equatable, Hashable, Sendable {
  let duration: TimeInterval
  let sampleRate: Double
  let channels: Int
  let fileSize: Int64
  let inputDevice: String?
}

struct RecordingTranscription: Codable, Equatable, Hashable, Sendable {
  let text: String
  /// Original ASR text when `text` contains a post-processed transcript.
  let rawText: String?
  let segments: [TranscriptionSegment]
  let language: String?
  let model: String
  let transcriptionDuration: TimeInterval

  var rawAlternative: String? {
    guard let rawText, !rawText.isEmpty, rawText != text else { return nil }
    return rawText
  }

  init(
    text: String,
    rawText: String? = nil,
    segments: [TranscriptionSegment],
    language: String?,
    model: String,
    transcriptionDuration: TimeInterval
  ) {
    self.text = text
    self.rawText = rawText
    self.segments = segments
    self.language = language
    self.model = model
    self.transcriptionDuration = transcriptionDuration
  }
}

struct RecordingConfiguration: Codable, Equatable, Hashable, Sendable {
  let voiceModel: String
  let language: String?
}

struct Recording: Codable, Identifiable, Equatable, Hashable, Sendable {
  let id: String
  let createdAt: Date
  let recording: RecordingInfo
  var transcription: RecordingTranscription?
  let configuration: RecordingConfiguration
  var status: RecordingStatus

  init(
    id: String,
    createdAt: Date,
    recording: RecordingInfo,
    transcription: RecordingTranscription?,
    configuration: RecordingConfiguration,
    status: RecordingStatus = .completed
  ) {
    self.id = id
    self.createdAt = createdAt
    self.recording = recording
    self.transcription = transcription
    self.configuration = configuration
    self.status = status
  }

  enum CodingKeys: String, CodingKey {
    case id
    case createdAt
    case recording
    case transcription
    case configuration
    case status
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    createdAt = try container.decode(Date.self, forKey: .createdAt)
    recording = try container.decode(RecordingInfo.self, forKey: .recording)
    transcription = try container.decodeIfPresent(
      RecordingTranscription.self, forKey: .transcription)
    configuration = try container.decode(RecordingConfiguration.self, forKey: .configuration)
    status =
      try container.decodeIfPresent(RecordingStatus.self, forKey: .status)
      ?? (transcription == nil ? .failed : .completed)
  }

  var audioURL: URL {
    storageDirectory.appendingPathComponent("audio.wav")
  }

  var storageDirectory: URL {
    Self.baseDirectory.appendingPathComponent(id)
  }

  var hasAudioFile: Bool {
    FileManager.default.fileExists(atPath: audioURL.path)
  }

  static var baseDirectory: URL {
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    return docs.appendingPathComponent("ParaDict/recordings")
  }

  static func generateId() -> String {
    return UUID().uuidString
  }

  static func completed(
    id: String,
    audioURL: URL,
    transcriptionResult: TranscriptionResult,
    duration: TimeInterval,
    sampleRate: Double,
    inputDeviceName: String,
    createdAt: Date = Date()
  ) -> Recording {
    let fileSize =
      (try? FileManager.default.attributesOfItem(atPath: audioURL.path)[.size] as? Int64) ?? 0

    return Recording(
      id: id,
      createdAt: createdAt,
      recording: makeInfo(
        duration: duration,
        sampleRate: sampleRate,
        fileSize: fileSize,
        inputDeviceName: inputDeviceName
      ),
      transcription: RecordingTranscription(
        text: transcriptionResult.text,
        rawText: transcriptionResult.rawText,
        segments: transcriptionResult.segments,
        language: transcriptionResult.language,
        model: transcriptionResult.model,
        transcriptionDuration: transcriptionResult.duration
      ),
      configuration: RecordingConfiguration(
        voiceModel: transcriptionResult.model,
        language: transcriptionResult.language
      ),
      status: .completed
    )
  }

  static func failed(
    id: String,
    duration: TimeInterval,
    sampleRate: Double,
    inputDeviceName: String,
    createdAt: Date = Date()
  ) -> Recording {
    Recording(
      id: id,
      createdAt: createdAt,
      recording: makeInfo(
        duration: duration,
        sampleRate: sampleRate,
        fileSize: 0,
        inputDeviceName: inputDeviceName
      ),
      transcription: nil,
      configuration: RecordingConfiguration(
        voiceModel: "Parakeet",
        language: nil
      ),
      status: .failed
    )
  }

  private static func makeInfo(
    duration: TimeInterval,
    sampleRate: Double,
    fileSize: Int64,
    inputDeviceName: String
  ) -> RecordingInfo {
    RecordingInfo(
      duration: duration,
      sampleRate: sampleRate,
      channels: 1,
      fileSize: fileSize,
      inputDevice: inputDeviceName
    )
  }
}
