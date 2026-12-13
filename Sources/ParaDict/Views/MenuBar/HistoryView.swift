import Accessibility
import SwiftUI

struct HistoryView: View {
  private enum TranscriptVersion: Hashable {
    case cleaned
    case raw
  }

  @Environment(MenuBarViewModel.self) private var viewModel
  @State private var selectedID: String?
  @State private var transcriptVersion: TranscriptVersion = .cleaned
  @State private var deletionCandidate: Recording?
  @State private var showingDelete = false
  @State private var deleteError: String?
  @State private var deletionInProgress = false
  let onBack: () -> Void

  private var selectedRecording: Recording? {
    guard let selectedID else { return nil }
    return viewModel.historyItems.first { $0.id == selectedID }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider().padding(.horizontal, 12)
      if let recording = selectedRecording {
        details(for: recording)
      } else {
        archive
      }
    }
    .frame(width: 340)
    .confirmationDialog(
      "Delete this recording?", isPresented: $showingDelete, titleVisibility: .visible,
      presenting: deletionCandidate
    ) { recording in
      Button("Delete Recording", role: .destructive) {
        Task { await delete(recording) }
      }
    } message: { _ in
      Text("The transcript and any remaining audio will be removed.")
    }
    .alert(
      "Couldn’t Delete Recording",
      isPresented: Binding(
        get: { deleteError != nil },
        set: { showing in if !showing { deleteError = nil } }
      )
    ) {
      Button("OK", role: .cancel) { deleteError = nil }
    } message: {
      Text(deleteError ?? "")
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Button {
        if selectedID != nil { selectedID = nil } else { onBack() }
      } label: {
        Image(systemName: "chevron.left")
          .font(.caption.weight(.semibold))
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .keyboardShortcut(.cancelAction)
      .accessibilityLabel(selectedRecording == nil ? "Back to controls" : "Back to History")
      .help("Back")

      Text(selectedRecording == nil ? "History" : "Recording")
        .font(.body.weight(.semibold))
      Spacer()

      if selectedRecording == nil {
        Button("Open Recordings Folder", systemImage: "folder") {
          viewModel.openRecordingsFolder()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Open Recordings Folder")
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }

  private var archive: some View {
    VStack(alignment: .leading, spacing: 10) {
      StatsBarView()
      Text(
        "Audio is kept for \(RecordingHistory.audioRetentionMinutes) minutes. Transcripts stay until you delete them."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 4)
      Divider()

      let recordings = viewModel.historyItems
      if recordings.isEmpty {
        Text("No recordings yet")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(8)
      } else if recordings.count <= 4 {
        historyRows(recordings)
      } else {
        ScrollView {
          historyRows(recordings)
        }
        .frame(height: 300)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private func historyRows(_ recordings: [Recording]) -> some View {
    LazyVStack(spacing: 2) {
      ForEach(recordings) { recording in
        HistoryRow(recording: recording) {
          transcriptVersion = .cleaned
          selectedID = recording.id
        }
      }
    }
  }

  private func details(for recording: Recording) -> some View {
    let rawText = recording.transcription?.rawAlternative
    let text = (transcriptVersion == .raw ? rawText : nil) ?? recording.transcription?.text
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(
          recording.createdAt.formatted(.dateTime.month(.abbreviated).day().year().hour().minute())
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        Spacer()
        if let text {
          TranscriptCopyButton(text: text).id(transcriptVersion)
        }
        Button("Delete Recording", systemImage: "trash", role: .destructive) {
          deletionCandidate = recording
          showingDelete = true
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .disabled(deletionInProgress)
        .help("Delete Recording")
      }

      if rawText != nil {
        Picker("Transcript Version", selection: $transcriptVersion) {
          Text("Cleaned").tag(TranscriptVersion.cleaned)
          Text("Raw").tag(TranscriptVersion.raw)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Transcript Version")
      }

      ScrollView {
        Text(text ?? "No transcription")
          .font(.body)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(height: 210)
      .id(transcriptVersion)
    }
    .padding(16)
  }

  private func delete(_ recording: Recording) async {
    guard !deletionInProgress else { return }
    deletionInProgress = true
    defer { deletionInProgress = false }
    do {
      try await viewModel.deleteRecording(recording)
      if selectedID == recording.id { selectedID = nil }
    } catch {
      deleteError = error.localizedDescription
    }
  }
}

private struct HistoryRow: View {
  let recording: Recording
  let onOpen: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Button(action: onOpen) {
        VStack(alignment: .leading, spacing: 3) {
          Text(recording.transcription?.text ?? "No transcription")
            .font(.body)
            .lineLimit(2)
            .foregroundStyle(recording.transcription == nil ? .secondary : .primary)

          Text(recording.createdAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Show recording details")

      if let text = recording.transcription?.text {
        TranscriptCopyButton(text: text)
      }
    }
    .padding(.horizontal, 4)
    .padding(.vertical, 8)
  }
}

private struct TranscriptCopyButton: View {
  private struct Feedback {
    let id = UUID()
    let succeeded: Bool
  }

  @Environment(MenuBarViewModel.self) private var viewModel
  @State private var feedback: Feedback?
  let text: String

  var body: some View {
    Button {
      let succeeded = viewModel.copyRecordingText(text)
      feedback = Feedback(succeeded: succeeded)
      if succeeded { AccessibilityNotification.Announcement("Transcript copied").post() }
    } label: {
      Group {
        if let feedback {
          Image(systemName: feedback.succeeded ? "checkmark" : "exclamationmark.triangle")
            .foregroundStyle(feedback.succeeded ? Color.green : Color.orange)
        } else {
          Text("Copy")
        }
      }
      .font(.caption.weight(.medium))
      .frame(width: 44, height: 22)
    }
    .buttonStyle(.borderless)
    .accessibilityLabel("Copy transcript")
    .accessibilityValue(accessibilityValue)
    .help(accessibilityValue.isEmpty ? "Copy Transcript" : accessibilityValue)
    .task(id: feedback?.id) { [id = feedback?.id] in
      guard let id else { return }
      do {
        try await Task.sleep(for: .milliseconds(1500))
        guard feedback?.id == id else { return }
        feedback = nil
      } catch {
        // A newer copy or a dismissed row cancels this timer.
      }
    }
  }

  private var accessibilityValue: String {
    guard let feedback else { return "" }
    return feedback.succeeded ? "Copied" : "Copy failed"
  }
}
