import SwiftUI

extension DetailSplit {
  @Injectable
  struct InfoButton: View {
    @State private var presented = false
    let title: LocalizedStringKey
    let message: String
    let style: AnyShapeStyle
    var warning: String?

    var content: some View {
      Button { presented.toggle() } label: {
        Image(systemName: "info.circle")
          .padding(\.small)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(Text(title))
      .accessibilityValue(Text(warning ?? message))
      .buttonStyle(.borderless)
      .controlSize(.small)
      .foregroundStyle(style)
      .help(Text(title))
      .popover(isPresented: $presented) {
        VStack(alignment: .leading, spacing: \.small) {
          if !message.isEmpty { Text(message) }
          if let warning { Text(warning).foregroundStyle(style) }
        }
        .font(.caption)
        .padding(\.large)
        .fixedSize()
      }
    }
  }
}
