import CoreML
import CryptoKit
import Foundation

actor CleanupTaggerModelStore {
  static let shared = CleanupTaggerModelStore()

  private static let archiveURL = URL(
    string:
      "https://github.com/anomalyco/hex/releases/download/model-cleanup-tagger-3/HexCleanupTagger-3-macos.zip"
  )!
  private static let archiveSize = 30_444_561
  private static let archiveDigest =
    "7fe0c6d2d0330ad0ed7ceaf82c518cef4c04b12b28dfd12490a7dca9cdc1f603"
  private static let archiveRoot = "cleanup-v3"
  private static let packageName = "CleanupTaggerV3.mlpackage"
  private static let compiledName = "CleanupTaggerV3.mlmodelc"

  private let directory: URL

  init(
    directory: URL = URL.cachesDirectory.appending(
      path: "com.paradict.app/CleanupTagger", directoryHint: .isDirectory)
  ) {
    self.directory = directory
  }

  func load(from archive: URL? = nil) async throws -> CleanupTaggerModel {
    try Task.checkCancellation()
    let installed = directory.appending(path: Self.archiveDigest, directoryHint: .isDirectory)
    if let cached = try loadCachedModel(at: installed) { return cached }

    if let archive {
      return try install(archive: archive, at: installed)
    }
    let (download, response) = try await URLSession.shared.download(from: Self.archiveURL)
    defer { try? FileManager.default.removeItem(at: download) }
    try Task.checkCancellation()
    guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
      throw InstallError.downloadFailed((response as? HTTPURLResponse)?.statusCode)
    }

    // Another load can finish while this one is downloading.
    if let cached = try loadCachedModel(at: installed) { return cached }
    return try install(archive: download, at: installed)
  }

  private func loadCachedModel(at installed: URL) throws -> CleanupTaggerModel? {
    let files = FileManager.default
    guard files.fileExists(atPath: installed.path) else { return nil }
    do {
      return try loadModel(at: installed)
    } catch {
      // Recompile from a verified archive if the compiled cache became unusable.
      try files.removeItem(at: installed)
      return nil
    }
  }

  private func install(archive: URL, at installed: URL) throws -> CleanupTaggerModel {
    let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize
    guard size == Self.archiveSize else { throw InstallError.invalidArchive }
    let data = try Data(contentsOf: archive, options: .mappedIfSafe)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard digest == Self.archiveDigest else { throw InstallError.invalidArchive }
    try Task.checkCancellation()

    let files = FileManager.default
    let staging = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try files.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: staging) }
    try CleanupV3Archive.unpack(
      archive: archive,
      destination: staging,
      root: Self.archiveRoot,
      limits: .init(entries: 64, bytes: 64 << 20))

    let bundle = staging.appending(path: Self.archiveRoot, directoryHint: .isDirectory)
    let package = bundle.appending(path: Self.packageName, directoryHint: .isDirectory)
    // This synchronous compilation runs on the store actor during first-time setup.
    let compiled = try MLModel.compileModel(at: package)
    defer { try? files.removeItem(at: compiled) }
    try files.moveItem(
      at: compiled,
      to: bundle.appending(path: Self.compiledName, directoryHint: .isDirectory))
    try files.removeItem(at: package)
    try Task.checkCancellation()

    do {
      try files.moveItem(at: bundle, to: installed)
    } catch {
      // A second process may have published the same pinned model.
      guard files.fileExists(atPath: installed.path) else { throw error }
    }
    return try loadModel(at: installed)
  }

  private func loadModel(at bundle: URL) throws -> CleanupTaggerModel {
    try CleanupTaggerModel(
      directory: bundle,
      compiledModel: bundle.appending(path: Self.compiledName, directoryHint: .isDirectory))
  }

  private enum InstallError: LocalizedError {
    case downloadFailed(Int?)
    case invalidArchive

    var errorDescription: String? {
      switch self {
      case .downloadFailed(let status?):
        "Cleanup Tagger download failed (HTTP \(status))."
      case .downloadFailed(nil):
        "Cleanup Tagger download failed."
      case .invalidArchive:
        "The Cleanup Tagger download failed verification."
      }
    }
  }
}
