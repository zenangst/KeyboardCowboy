import ApplicationCatalog
import Bonzai
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit.CommandsSection {
  enum EditorPlacement: Equatable {
    case stale, command(String), newCommand, none

    static func resolve(commandID: String?, hasDraft: Bool, isStale: Bool) -> Self {
      guard hasDraft else { return .none }

      if isStale { return .stale }
      guard let commandID else { return .newCommand }

      return .command(commandID)
    }
  }

  func editButton(for row: ConfigurationDocument.CommandRow, action: @escaping () -> Void) -> some View {
    let address = configuration.workflowAddress
    return Button("Edit…") {
      guard configuration.workflowAddress == address, configuration.canStartCommandDraft(for: row) else { return }

      action()
    }
    .accessibilityLabel("Edit \(row.editorDisplayName)")
    .focused($keyboardFocus, equals: .edit(row.id))
    .disabled(draft != nil || isSaving)
  }

  func editor(_ draft: Draft, command: ConfigurationDocument.CommandRow? = nil, isStale: Bool) -> some View {
    VStack {
      HStack {
        if let command {
          CommandIcon(command: command)
            .frame(width: brand.commandIconSize, height: brand.commandIconSize)
        }
        Text(command?.editorDisplayName ?? draft.title).font(.subheadline.weight(.medium))
      }
      if isStale {
        Text("Stale command draft").font(.subheadline.weight(.medium))
        Text("The saved configuration or script approvals changed. Your draft has been kept.")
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
