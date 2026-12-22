import ApplicationCatalog
import Bonzai
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandRow(
    _ command: ConfigurationDocument.CommandRow, hasUniqueID: Bool,
    revision: EditorConfiguration.RenameDraft?, canReorder: Bool, offset: Int,
  ) -> some View {
    VStack(alignment: .leading) {
      HStack(alignment: .top) {
        CommandIcon(command: command)
          .frame(width: brand.commandIconSize, height: brand.commandIconSize)
        DetailSplit.CommandTitle(command: command)

        if let revision, hasUniqueID, !command.hasConflictingIdentity {
          rowActions(command, revision: revision, canReorder: canReorder)
        }
      }
      DetailSplit.CommandDetails(command: command, inputSources: values.inputSources, standalone: commands.count == 1)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .surface(brand.card)
    .contextMenu {
      if let revision, hasUniqueID, !command.hasConflictingIdentity, draft == nil, !isSaving {
        commandEdits(command, revision: revision, canReorder: canReorder)
      }
    }
    .draggable(canReorder && hasUniqueID && draft == nil && !isSaving ? "\(dragToken)|\(command.id)" : "")
    .background {
      GeometryReader { geometry in
        Color.clear
          .contentShape(Rectangle())
          .dropDestination(for: String.self) { payloads, location in
            guard canReorder, hasUniqueID, draft == nil, !isSaving, payloads.count == 1,
                  let revision, let payload = payloads.first,
                  payload.hasPrefix("\(dragToken)|")
            else { return false }

            let draggedID = String(payload.dropFirst(dragToken.count + 1))
            guard draggedID != command.id, !command.hasConflictingIdentity,
                  commands.contains(where: { $0.id == draggedID && !$0.hasConflictingIdentity })
            else { return false }

            let insertionOffset = offset + (location.y > geometry.size.height / 2 ? 1 : 0)
            update { try await configuration.moveCommand(revision, commandID: draggedID, toOffset: insertionOffset) }
            return true
          }
      }
    }
  }

  func editor(_ draft: Draft, command: ConfigurationDocument.CommandRow? = nil, isStale: Bool) -> some View {
    VStack {
      HStack {
        if let command {
          CommandIcon(command: command)
            .frame(width: brand.commandIconSize, height: brand.commandIconSize)
        }
        Text(command?.name ?? draft.title).font(.subheadline.weight(.medium))
      }
      if isStale {
        Text("Stale command draft").font(.subheadline.weight(.medium))
        Text("The configuration changed on disk. Your draft has been kept.")
          .foregroundStyle(.secondary)
        if configuration.canRenameWorkflow, configuration.workflowAddress == draft.revision.address {
          Button("Reload Current Revision") { reload(draft) }
        } else {
          Text(configuration.reloadError ?? "This workflow is unavailable for editing in the current revision.")
            .foregroundStyle(.secondary)
        }
      }
      DetailSplit.CommandFields(draft: draft, form: $values, focus: $keyboardFocus)
      if let error {
        Text(error).font(.caption).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { closeEditor(draft) }
          .focused($keyboardFocus, equals: .cancel)
        Button("Save") { save(draft) }
          .buttonStyle(EditorButtonStyle(positive: true))
          .disabled(isStale || !values.canSave(draft.kind))
      }
    }
    .disabled(isSaving || isReviewing)
    .frame(maxWidth: .infinity, alignment: .leading)
    .surface(brand.card)
    .task {
      guard !isStale else { return }

      await Task.yield()
      guard !Task.isCancelled else { return }

      keyboardFocus = switch draft.kind {
      case .repeatLastWorkflow, .activateLastApplication: .cancel
      case .inputSource where values.inputSources.isEmpty: .cancel
      case let .workflowCall(targets) where targets.isEmpty: .cancel
      default: .editor
      }
    }
  }
}
