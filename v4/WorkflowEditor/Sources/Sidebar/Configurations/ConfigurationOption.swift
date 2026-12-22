import Configuration
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct ConfigurationOption: View {
    let option: ConfigurationDocument.Configuration
    let selected: Bool
    let select: () -> Void

    var content: some View {
      Button(action: select) {
        HStack {
          Text(option.name)
          Spacer()
          if selected {
            Image(systemName: "checkmark")
              .foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, \.large)
        .padding(.vertical, \.small)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
