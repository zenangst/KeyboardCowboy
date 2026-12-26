import ApplicationCatalog
import Bonzai
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit.CommandsSection {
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
