import Accessibility
import SwiftUI

struct HistoryView: View {
  @Environment(MenuBarViewModel.self) private var viewModel
  let onBack: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Button(action: onBack) {
          Image(systemName: "chevron.left")
            .font(.caption.weight(.semibold))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Back to controls")
        .help("Back")

        Text("History")
          .font(.body.weight(.semibold))

        Spacer()

        Button {
          viewModel.openRecordingsFolder()
        } label: {
          Image(systemName: "folder")
            .font(.body)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open Recordings Folder")
        .help("Open Recordings Folder")
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 14)

      Divider()
        .padding(.horizontal, 12)

      StatsBarView()
        .padding(.horizontal, 16)
        .padding(.vertical, 8)

      VStack(alignment: .leading, spacing: 6) {
        Text("Recent Transcripts")
          .font(.caption.weight(.semibold))
          .foregroundColor(.secondary)
          .textCase(.uppercase)
          .tracking(0.5)
          .padding(.horizontal, 10)

        if viewModel.recentHistoryItems.isEmpty {
          Text("No recent transcripts")
            .font(.body)
            .foregroundColor(.secondary)
            .italic()
            .padding(.vertical, 10)
            .padding(.horizontal, 10)
        } else {
          VStack(spacing: 2) {
            ForEach(viewModel.recentHistoryItems) { recording in
              HistoryRow(recording: recording)
            }
          }
        }
      }
      .padding(12)
    }
    .frame(width: 340)
  }
}

private struct HistoryRow: View {
  let recording: Recording

  var body: some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 3) {
        Text(recording.transcription?.text ?? "No transcription")
          .font(.body)
          .lineLimit(2)
          .foregroundStyle(recording.transcription == nil ? .secondary : .primary)

        Text(recording.createdAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Spacer(minLength: 12)

      if let text = recording.transcription?.text {
        TranscriptCopyButton(text: text)
      }
    }
    .padding(.horizontal, 10)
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
