import CoreAudio
import Foundation
import os.log

protocol MediaRemoteClient: Sendable {
  func isSystemAudioActive() -> Bool
  func sendPause() -> Bool
  func sendPlay() -> Bool
  func isSystemAudioMuted() -> Bool?
  func setSystemAudioMuted(_ muted: Bool) -> Bool
}

struct MediaPlaybackTiming: Sendable {
  let muteFallbackDelay: Duration

  static let live = MediaPlaybackTiming(
    muteFallbackDelay: .milliseconds(220)
  )
  static let immediate = MediaPlaybackTiming(
    muteFallbackDelay: .zero
  )
}

// Detection uses CoreAudio (public API, works from signed apps).
// Commands use MediaRemote.framework via dlopen (send commands work from signed apps,
// only queries are blocked).
// Safe as Sendable because all instance state is immutable after initialization
// (`handle` and `sendCommand` are `static let`).
final class MediaRemoteFramework: MediaRemoteClient, @unchecked Sendable {
  nonisolated(unsafe) private static let handle: UnsafeMutableRawPointer? =
    dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW)

  private typealias SendCmdFn = @convention(c) (Int32, AnyObject?) -> Bool

  private static let sendCommand: SendCmdFn? = {
    guard let h = handle, let sym = dlsym(h, "MRMediaRemoteSendCommand") else { return nil }
    return unsafeBitCast(sym, to: SendCmdFn.self)
  }()

  func isSystemAudioActive() -> Bool {
    guard let deviceID = Self.defaultOutputDeviceID() else { return false }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var running: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &running)
    return status == noErr && running != 0
  }

  func sendPause() -> Bool { Self.sendCommand?(1, nil) ?? false }
  func sendPlay() -> Bool { Self.sendCommand?(0, nil) ?? false }

  func isSystemAudioMuted() -> Bool? {
    guard let deviceID = Self.defaultOutputDeviceID() else { return nil }
    var address = Self.outputMuteAddress
    guard AudioObjectHasProperty(deviceID, &address) else { return nil }

    var muted: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted)
    guard status == noErr else { return nil }
    return muted != 0
  }

  func setSystemAudioMuted(_ muted: Bool) -> Bool {
    guard let deviceID = Self.defaultOutputDeviceID() else { return false }
    var address = Self.outputMuteAddress
    guard AudioObjectHasProperty(deviceID, &address) else { return false }

    var isSettable: DarwinBoolean = false
    let settableStatus = AudioObjectIsPropertySettable(deviceID, &address, &isSettable)
    guard settableStatus == noErr, isSettable.boolValue else { return false }

    var value: UInt32 = muted ? 1 : 0
    let status = AudioObjectSetPropertyData(
      deviceID,
      &address,
      0,
      nil,
      UInt32(MemoryLayout<UInt32>.size),
      &value
    )
    return status == noErr
  }

  private static var outputMuteAddress: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyMute,
      mScope: kAudioDevicePropertyScopeOutput,
      mElement: kAudioObjectPropertyElementMain
    )
  }

  private static func defaultOutputDeviceID() -> AudioObjectID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var deviceID: AudioObjectID = 0
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
    return status == noErr ? deviceID : nil
  }
}

@MainActor
final class MediaPlaybackController {
  private let log = Logger(subsystem: Logger.subsystem, category: "MediaPlayback")
  private let client: MediaRemoteClient
  private let timing: MediaPlaybackTiming
  private let sleep: @Sendable (Duration) async -> Void
  private var resumePending = false
  private var didMuteSystemAudio = false
  private var muteFallbackTask: Task<Void, Never>?
  private var restorationTask: Task<Void, Never>?
  private var recordingGeneration = 0

  init(
    client: MediaRemoteClient = MediaRemoteFramework(),
    timing: MediaPlaybackTiming = .live,
    sleep: @escaping @Sendable (Duration) async -> Void = { duration in
      try? await Task.sleep(for: duration)
    }
  ) {
    self.client = client
    self.timing = timing
    self.sleep = sleep
  }

  func prepareForRecording() async {
    await restorationTask?.value
    muteFallbackTask?.cancel()
    muteFallbackTask = nil
    recordingGeneration &+= 1
    let generation = recordingGeneration
    resumePending = false
    guard client.isSystemAudioActive() else {
      log.info("prepareForRecording: no system audio, skipping")
      return
    }

    if client.sendPause() {
      resumePending = true
      log.info("prepareForRecording: paused and armed resume")
    } else {
      log.info("prepareForRecording: pause command was not accepted")
    }

    scheduleMuteFallback(generation: generation)
  }

  func restoreAfterRecording() async {
    beginRestoration()
    await restorationTask?.value
  }

  func beginRestoration(latency: DictationLatency? = nil) {
    muteFallbackTask?.cancel()
    muteFallbackTask = nil
    guard restorationTask == nil else { return }

    let shouldResume = resumePending
    let shouldRestoreMute = didMuteSystemAudio
    resumePending = false
    didMuteSystemAudio = false

    guard shouldResume || shouldRestoreMute else {
      latency?.mark(.mediaRestored)
      return
    }

    restorationTask = Task { [client, log, weak self] in
      await Self.restore(
        client: client, muteWasChanged: shouldRestoreMute, shouldResume: shouldResume, log: log)
      latency?.mark(.mediaRestored)
      self?.restorationTask = nil
    }
  }

  @concurrent
  private nonisolated static func restore(
    client: any MediaRemoteClient, muteWasChanged: Bool, shouldResume: Bool, log: Logger
  ) async {
    if muteWasChanged, client.isSystemAudioMuted() != false {
      if client.setSystemAudioMuted(false) {
        log.info("restoreAfterRecording: restored system audio")
      } else {
        log.error("restoreAfterRecording: failed to restore system audio")
      }
    }
    if shouldResume {
      if client.sendPlay() {
        log.info("restoreAfterRecording: resumed")
      } else {
        log.info("restoreAfterRecording: play command was not accepted")
      }
    }
  }

  private func scheduleMuteFallback(generation: Int) {
    let delay = timing.muteFallbackDelay
    let sleep = self.sleep
    muteFallbackTask = Task { @MainActor [weak self] in
      await sleep(delay)
      guard !Task.isCancelled, let self else { return }
      guard generation == self.recordingGeneration else { return }
      guard self.client.isSystemAudioActive() else {
        self.log.info("muteFallback: playback stopped, skipping system mute")
        return
      }
      guard self.client.isSystemAudioMuted() == false else {
        self.log.info("muteFallback: system audio was already muted")
        return
      }
      guard self.client.setSystemAudioMuted(true) else {
        self.log.info("muteFallback: output device could not be muted")
        return
      }

      self.didMuteSystemAudio = true
      self.log.info("muteFallback: muted active system audio")
    }
  }
}
