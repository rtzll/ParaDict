import SwiftUI

struct FooterBarView: View {
  @Environment(MenuBarViewModel.self) private var viewModel
  let onShowHistory: () -> Void

  var body: some View {
    HStack {
      Button("History", systemImage: "clock.arrow.circlepath", action: onShowHistory)

      Spacer()

      Button("Quit ParaDict", systemImage: "power") {
        viewModel.quitApplication()
      }
      .labelStyle(.iconOnly)
      .foregroundStyle(.secondary)
      .help("Quit ParaDict")
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }
}
