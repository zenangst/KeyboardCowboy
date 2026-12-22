import Carbon
import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

extension DetailSplit.LegacyShortcutDetails {
  func previewWebApp(_ revision: EditorConfiguration.RenameDraft, shortcut: String) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.prompt = "Preview Together"
    panel.message = "Compare a separate copy scoped to the selected web app. Previewing does not save changes."
    guard panel.runModal() == .OK, let wrapper = panel.url, let file = revision.snapshot.file else { return }

    save {
      let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
      let address = revision.address
      let result = try await Task.detached {
        try file.previewWebDestination(at: address, wrapper: wrapper, layout: layout) { id in
          NSWorkspace.shared
            .urlsForApplications(withBundleIdentifier: id)
            .map(GuardedApplicationLaunch.Registration.init(url:))
        }
      }
      .value
      guard configuration.matches(revision), layout.isCurrent else { throw ConfigurationWriter.SaveError.conflict }

      let destination = Self.webDestination(
        result,
        revision: revision,
        layout: layout,
        wrapper: wrapper,
        shortcut: shortcut,
      )
      present(destination)
    }
  }

  func previewImport(_ revision: EditorConfiguration.RenameDraft) {
    guard let file = revision.snapshot.file else { return }

    save {
      let lookup = try KeyCodeSystem.Layout.ShortcutLookup.current()
      let address = revision.address
      let (staged, shortcuts, proposals, restrictedScope) = try await Task.detached {
        do {
          let preview = try file.previewOriginalKeyboardTrigger(at: address, layout: lookup)
          return (preview.file, [revision.name], preview.newShellProposals, String?.none)
        } catch ConfigurationWriter.SaveError.keyboardShortcutConflict {
          let limited = try? file.previewUnreservedTextOwner(at: address, layout: lookup)
          if let limited, let route = try limited.workflow(at: address).importedKeyboardRoute {
            return (limited, [revision.name], [], route.scopeDescription)
          }
          do {
            let family = try file.previewHeldShortcutFamily(at: address, layout: lookup)
            return (family.file, family.shortcuts, [], nil)
          } catch ConfigurationWriter.SaveError.keyboardShortcutConflict {
            guard let hint = file.keyboardPrefixReviewHint(at: address, layout: lookup) else {
              throw ConfigurationWriter.SaveError.keyboardShortcutConflict
            }

            throw PrefixReviewRequired(errorDescription: hint)
          }
        }
      }
      .value
      guard configuration.matches(revision), lookup.isCurrent else { throw ConfigurationWriter.SaveError.conflict }

      let review = ShortcutImport(
        revision: revision,
        layout: lookup,
        file: staged,
        shortcuts: shortcuts,
        proposals: proposals,
        restrictedScope: restrictedScope,
      )
      present(review)
    }
  }

  private struct PrefixReviewRequired: LocalizedError {
    let errorDescription: String?
  }

  func preview(_ revision: EditorConfiguration.RenameDraft, sourceID: String) {
    guard let file = revision.snapshot.file else { return }

    save {
      let source = try KeyCodeSystem.Layout(inputSourceID: sourceID).legacyShortcutLookup()
      let target = try KeyCodeSystem.Layout.ShortcutLookup.current()
      let result = try await Task.detached {
        try file.previewLayoutConversion(at: revision.address, sourceID: sourceID, source: source, target: target)
      }
      .value
      guard configuration.matches(revision), target.isCurrent else { throw ConfigurationWriter.SaveError.conflict }

      present(ConversionDraft(revision: revision, target: target, preview: result))
    }
  }
}
