import Bonzai
import Configuration
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct GroupRow: View {
    @Brand private var brand
    let group: ConfigurationDocument.Group
    let selected: Bool
    let focused: Bool
    let actions: GroupActions?

    var content: some View {
      HStack {
        HStack {
          groupIcon

          Text(group.name)
            .fontWeight(selected ? .semibold : .regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .minimumScaleFactor(0.75)
            .allowsTightening(true)
            .lineLimit(1)
          if !group.isEnabled {
            Text("Disabled")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize()
          }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        if selected, let actions {
          Menu {
            actions
          } label: {
            SwiftUI.Label("Actions for \(group.name)", systemImage: "ellipsis.circle")
              .labelStyle(.iconOnly)
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
          .frame(width: brand.groupMenuSize, height: brand.groupMenuSize)
        }
      }
      .frame(minHeight: brand.groupRowHeight)
      .padding(.horizontal, \.medium)
      .editorListRow(selected: selected, focused: focused, highlight: Color(hex: group.color))
    }

    @ViewBuilder
    private var groupIcon: some View {
      if let icon = CommandIconResolver.groupApplicationIcon(for: group.applicationRule) {
        icon
          .resizable()
          .scaledToFit()
          .frame(width: brand.groupIconSize, height: brand.groupIconSize)
      } else {
        RoundedRectangle(cornerRadius: brand.groupIconSize / 4)
          .fill(Color(hex: group.color))
          .overlay {
            Image(systemName: group.symbol)
              .resizable()
              .scaledToFit()
              .frame(width: brand.groupIconSize * 2 / 3, height: brand.groupIconSize * 2 / 3)
              .bold()
          }
          .frame(width: brand.groupIconSize, height: brand.groupIconSize)
      }
    }
  }
}
