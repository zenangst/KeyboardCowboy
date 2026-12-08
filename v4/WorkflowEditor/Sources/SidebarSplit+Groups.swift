import Configuration
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct Groups: View {
    @Environment(EditorConfiguration.self) private var configuration
    let renameGroup: () -> Void

    var content: some View {
      VStack {
        HStack {
          Label("Groups")
        }

        VStack(spacing: \.none) {
          ContentList(configuration.selectedConfiguration?.groups) { group in
            groupRow(group)
          } noSource: {
            EmptyView()
          } empty: {
            Text("No groups").foregroundStyle(.secondary)
          }
        }
      }
    }

    private func groupRow(_ group: ConfigurationDocument.Group) -> some View {
      Button {
        configuration.selectGroup(group.id)
      } label: {
        let selected = group.id == configuration.selectedGroupID
        let stack = HStack {
          Circle()
            .fill(Color(hex: group.color))
            .overlay {
              Image(systemName: group.symbol)
                .resizable()
                .scaledToFit()
                .frame(width: 14)
            }
            .frame(width: 24)

          Text(group.name)
            .frame(maxWidth: .infinity, alignment: .leading)
            .minimumScaleFactor(0.75)
            .allowsTightening(true)
            .lineLimit(1)

          Menu(content: {
            Button(action: {
              renameGroup()
            }, label: {
              Text("Rename Group…")
            })
          }, label: {
            Image(systemName: "ellipsis.circle")
          })
          .contentShape(Rectangle())
          .disabled(!selected)
          .opacity(selected ? 1 : 0)
        }
        .padding(.horizontal, \.medium)
        .padding(.vertical, \.small)
        .frame(minHeight: 36)
        .contentShape(Rectangle())

        if selected {
          stack
            .background(.tint)
            .cornerRadius()
        } else {
          stack
        }
      }
      .tint(Color(hex: group.color).opacity(0.36))
      .buttonStyle(.plain)
    }
  }
}
