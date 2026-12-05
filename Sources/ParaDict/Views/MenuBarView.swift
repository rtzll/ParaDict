import SwiftUI

struct MenuBarView: View {
  @Environment(MenuBarViewModel.self) private var viewModel
  @State private var page: Page = .controls
  @State private var settingsExpanded = false
  @State private var copyStatus: String?

  var body: some View {
    Group {
      switch page {
      case .controls:
        controls
      case .history:
        HistoryView {
          page = .controls
        }
      }
    }
    .frame(width: 340)
    .environment(viewModel)
    .onAppear { viewModel.refreshPermissions() }
    .onDisappear {
      page = .controls
      copyStatus = nil
    }
  }

  private var controls: some View {
    VStack(spacing: 0) {
      RecordingHeaderView()
        .padding(.horizontal, 16)
        .padding(.vertical, 14)

      Divider()
        .padding(.horizontal, 12)

      Button {
        let copied = viewModel.copyLastTranscript()
        copyStatus = copied ? "Transcript Copied" : "Copy Failed"
        if copied { AccessibilityNotification.Announcement("Transcript copied").post() }
      } label: {
        Label(copyStatus ?? "Copy Last Transcript", systemImage: "doc.on.doc")
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .controlSize(.regular)
      .disabled(!viewModel.canCopyLastTranscript)
      .accessibilityLabel("Copy Last Transcript")
      .accessibilityValue(copyStatus ?? "")
      .padding(.horizontal, 16)
      .padding(.vertical, 12)

      if !viewModel.snapshot.allPermissionsGranted {
        PermissionsBanner()
          .padding(.horizontal, 16)
          .padding(.bottom, 12)
      }

      Divider()
        .padding(.horizontal, 12)

      DisclosureGroup(isExpanded: settingsExpansion) {
        VStack(spacing: 16) {
          MicrophoneSection()
          ShortcutSection()
          CleanupSection()
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 10)
      } label: {
        Label("Settings", systemImage: "gearshape")
          .font(.callout.weight(.medium))
      }
      .disclosureGroupStyle(SettingsDisclosureStyle())

      Divider()
        .padding(.horizontal, 12)

      FooterBarView {
        page = .history
      }
    }
  }

  private var settingsExpansion: Binding<Bool> {
    Binding(
      get: { settingsExpanded },
      set: { expanded in
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { settingsExpanded = expanded }
      }
    )
  }

  private enum Page {
    case controls
    case history
  }
}

private struct SettingsDisclosureStyle: DisclosureGroupStyle {
  func makeBody(configuration: Configuration) -> some View {
    VStack(spacing: 0) {
      Button {
        configuration.isExpanded.toggle()
      } label: {
        HStack(spacing: 8) {
          configuration.label
          Spacer(minLength: 0)
          Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")

      if configuration.isExpanded {
        configuration.content
      }
    }
  }
}
