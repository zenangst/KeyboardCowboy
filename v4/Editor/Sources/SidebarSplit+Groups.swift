import Configuration
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct Groups: View {
    @Environment(EditorConfiguration.self) private var configuration

    var content: some View {
      VStack {
        Label("Groups")

        ContentList(configuration.selectedConfiguration?.groups) { group in
          groupRow(group)
        } noSource: {
          EmptyView()
        } empty: {
          Text("No groups").foregroundStyle(.secondary)
        }
      }
    }

    private func groupRow(_ group: ConfigurationDocument.Group) -> some View {
      Button {
        configuration.selectGroup(group.id)
      } label: {
        HStack {
          SwiftUI.Label(group.name, systemImage: group.symbol)
          Spacer()
          if group.id == configuration.selectedGroupID {
            Image(systemName: "checkmark")
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }
}
