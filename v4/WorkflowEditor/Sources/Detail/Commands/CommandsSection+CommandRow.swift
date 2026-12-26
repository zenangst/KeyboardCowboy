import Bonzai
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit.CommandsSection {
  @Injectable
  struct CommandRow<Actions: View, Edits: View, Approval: View>: View {
    @Brand private var brand
    let row: Row
    let selected: Bool
    let select: () -> Void
    let commands: [ConfigurationDocument.CommandRow]
    let inputSources: [InputSource]
    let dragToken: String?
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let edits: () -> Edits
    @ViewBuilder let approval: () -> Approval
    let move: (String, Int) -> Void

    var content: some View {
      let command = row.command
      VStack(alignment: .leading) {
        HStack(spacing: \.large) {
          CommandIcon(command: command)
            .frame(width: brand.commandIconSize, height: brand.commandIconSize)
          DetailSplit.CommandTitle(command: command)
          actions()
        }
        Divider()
        DetailSplit.CommandDetails(
          command: command, inputSources: inputSources, standalone: commands.count == 1,
          manualChain: ConfigurationFile.isPinnedUIChain(commands),
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        approval()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(\.small)
      .surface(brand.commandCardGradient, selectionWidth: selected ? brand.spacing.compact : 0)
      .accessibilityAddTraits(selected ? .isSelected : [])
      .shadow(color: .black.opacity(0.18), radius: brand.spacing.compact, y: brand.spacing.compact / 2)
      .contextMenu(menuItems: edits)
      .contentShape(Rectangle())
      .onTapGesture(perform: select)
      .draggable(dragToken.map { "\($0)|\(command.id)" } ?? "")
      .background {
        GeometryReader { geometry in
          Color.clear
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { payloads, location in
              guard let dragToken, payloads.count == 1, let payload = payloads.first,
                    payload.hasPrefix("\(dragToken)|") else { return false }

              let draggedID = String(payload.dropFirst(dragToken.count + 1))
              guard draggedID != command.id,
                    commands.contains(where: { $0.id == draggedID && !$0.hasConflictingIdentity })
              else { return false }

              move(draggedID, row.offset + (location.y > geometry.size.height / 2 ? 1 : 0))
              return true
            }
        }
      }
    }
  }
}
