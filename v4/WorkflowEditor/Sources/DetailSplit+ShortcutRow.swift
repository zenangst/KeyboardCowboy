import Carbon
import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

extension DetailSplit {
  @Injectable
  struct ShortcutRow: View {
    private typealias Modifier = EditorShortcutBadge.Modifier

    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?
    @State private var draft: EditorConfiguration.RenameDraft?
    @State private var editingSequence = false
    @State private var previewingMacroSlot = false
    @State private var keyCode: UInt16?
    @State private var modifiers: Set<Modifier> = []
    @State private var confirmingRemoval = false
    @State private var importDraft: ShortcutImport?
    @State private var shellDraft: ShortcutImport?
    @State private var destination: DestinationDraft?

    @State private var conversion: ConversionDraft?
    @State private var sources: [String] = []

    @State private var isSaving = false
    @State private var error: String?

    let workflow: ConfigurationDocument.Workflow

    private func header(canClear: Bool, canClearSequence: Bool) -> some View {
      HStack {
        Label("Keyboard Shortcut", systemImage: "keyboard")
        Spacer()
        if let activation = workflow.keyboardActivation ?? workflow.keyboardModeActivation {
          EditorShortcutBadge(activation: activation, layout: layout)
        } else if workflow.keyboardSequenceActivation != nil {
          Text("Chord Chain").foregroundStyle(.secondary)
        } else if workflow.importedKeyboardRoute != nil || workflow.reviewedOriginalKeyCode != nil {
          Text("Original v3 Shortcut").foregroundStyle(.secondary)
        } else {
          Text("None").foregroundStyle(.secondary)
        }
        if draft == nil, canClear || configuration.canEditKeyboardShortcut {
          let title: LocalizedStringKey = if canClear || workflow.keyboardActivation != nil {
            "Edit Shortcut…"
          } else if workflow.needsConsumingPeekShortcut {
            "Add Peek Shortcut…"
          } else {
            "Add Shortcut…"
          }
          Button(title) { edit(sequence: false) }
        }
        if draft == nil, canClearSequence || configuration.canEditKeyboardSequence {
          let title = canClearSequence ? "Edit Chord Chain…" : "Add Chord Chain…"
          Button(title) { edit(sequence: true) }
        }
      }
    }

    var content: some View {
      let canClear = configuration.canClearKeyboardShortcut
      let canClearSequence = configuration.canClearKeyboardSequence
      VStack {
        header(canClear: canClear, canClearSequence: canClearSequence)
        if let sequence = workflow.keyboardSequenceActivation {
          sequenceSummary(sequence, layout: layout)
        }
        if workflow.keyboardActivation != nil || workflow.keyboardModeActivation != nil {
          Text("Saved in configuration. Live activation is not verified here.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let status = configuration.keyboardShortcutStatus(for: workflow) {
          Text(status).font(.caption).foregroundStyle(.orange)
        }
        if let legacy = LegacyShortcutSummary(workflow: workflow) {
          VStack(alignment: .leading) {
            if let route = workflow.importedKeyboardRoute {
              if let mapping = workflow.reviewedLayoutConversion {
                Text(
                  """
                  \(mapping.sourceID): \(mapping.original) → \(mapping.destination) (code \(mapping.code)) in \
                  \(route.scopeDescription).
                  """,
                )
              } else {
                Text("Original v3 shortcut in \(route.scopeDescription).")
              }
              Text(
                configuration.document?.file?.requiresActivationReview == true
                  ? "Pending activation review." : "Saved in configuration. Live activation is not verified here.",
              )
            } else if workflow.reviewedOriginalKeyCode != nil {
              Text("Reviewed original v3 shortcut")
            } else {
              Text("Original v3 Shortcut (Inactive)")
            }
            if case let .chords(chords) = legacy, let summary = legacy.text {
              EditorChordChain(chords: chords) { keys in
                HStack(spacing: 3) {
                  ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                    EditorKeycap(legend: key)
                  }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(keys.joined(separator: " + "))
              }
              if workflow.supportsMacroSlotPreview, let file = configuration.document?.file {
                Button("Check Macro Slot…") { previewingMacroSlot = true }
                  .sheet(isPresented: $previewingMacroSlot) { MacroSlotCheck(file: file) }
              }
              if let revision = importRevision {
                Button("Import This Shortcut…") { previewImport(revision) }
                  .disabled(isSaving)
                if workflow.missingWebHandler != nil {
                  Button("Preview Web App Copy…") { previewWebApp(revision, shortcut: summary) }
                    .disabled(isSaving)
                }
                let handler = workflow.wrapperOpenIdentifier ?? workflow.missingOrdinaryOpen?.application
                  .bundleIdentifier
                if let identifier = handler {
                  Button("Review App Destination…") {
                    save {
                      destination = try Self.appDestination(
                        identifier,
                        workflow: workflow,
                        revision: revision,
                        summary: summary,
                      )
                    }
                  }
                  .disabled(isSaving)
                }
                if let lookup = try? layout?.legacyShortcutLookup(), workflow.needsLayoutReview(on: lookup) {
                  Menu("Preview From Original Layout…") {
                    ForEach(sources, id: \.self) { id in
                      Button(id) { preview(revision, sourceID: id) }
                    }
                  }
                  .onAppear { sources = KeyCodeSystem.Layout.availableLayoutIDs }
                  .disabled(isSaving)
                }
                if let error { Text(error).foregroundStyle(.red) }
              }
            } else {
              Text("Could not display the saved shortcut.")
            }
          }
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let draft {
          if editingSequence {
            SequenceEditor(
              current: workflow.keyboardSequenceActivation, keys: keys, layout: layout,
              draft: draft, canClear: canClearSequence, error: error, cancel: { self.draft = nil },
              commit: { sequence in
                save {
                  if let sequence {
                    try await configuration.saveKeyboardSequence(draft, sequence: sequence)
                  } else {
                    try await configuration.clearKeyboardSequence(draft)
                  }
                }
              },
            )
            .disabled(isSaving)
          } else {
            editor(draft, canClear: canClear)
          }
        }
      }
      .onAppear { layout = try? KeyCodeSystem.Layout.current() }
      .modifier(ShortcutReview(destination: $destination, conversion: $conversion, shellDraft: $shellDraft,
                               importDraft: $importDraft, save: save))
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
    }

    private var importRevision: EditorConfiguration.RenameDraft? {
      guard draft == nil, workflow.isEnabled, workflow.importedKeyboardRoute == nil,
            workflow.reviewedOriginalKeyCode == nil,
            workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
            workflow.keyboardSequenceActivation == nil,
            let revision = configuration.renameDraft(), revision.address.workflowID == workflow.id
      else { return nil }

      return revision
    }
  }
}

extension DetailSplit.ShortcutRow {
  private func previewWebApp(_ revision: EditorConfiguration.RenameDraft, shortcut: String) {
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

      destination = Self.webDestination(
        result,
        revision: revision,
        layout: layout,
        wrapper: wrapper,
        shortcut: shortcut,
      )
    }
  }

  private func previewImport(_ revision: EditorConfiguration.RenameDraft) {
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
      if proposals.isEmpty {
        importDraft = review
      } else { shellDraft = review }
    }
  }

  private struct PrefixReviewRequired: LocalizedError {
    let errorDescription: String?
  }

  private func preview(_ revision: EditorConfiguration.RenameDraft, sourceID: String) {
    guard let file = revision.snapshot.file else { return }

    save {
      let source = try KeyCodeSystem.Layout(inputSourceID: sourceID).legacyShortcutLookup()
      let target = try KeyCodeSystem.Layout.ShortcutLookup.current()
      let result = try await Task.detached {
        try file.previewLayoutConversion(at: revision.address, sourceID: sourceID, source: source, target: target)
      }
      .value
      guard configuration.matches(revision), target.isCurrent else { throw ConfigurationWriter.SaveError.conflict }

      conversion = .init(revision: revision, target: target, preview: result)
    }
  }

  private var keys: [UInt16] {
    let modifiers = [
      kVK_Command, kVK_RightCommand, kVK_Control, kVK_RightControl, kVK_Option, kVK_RightOption,
      kVK_Shift, kVK_RightShift, kVK_CapsLock, kVK_Function,
    ]
    return (0 ..< 128)
      .map(UInt16.init)
      .filter { !modifiers.contains(Int($0)) && EditorShortcutBadge.keyLegend($0, layout: layout) != nil }
      .sorted { keyName($0).localizedStandardCompare(keyName($1)) == .orderedAscending }
  }

  private func editor(_ draft: EditorConfiguration.RenameDraft, canClear: Bool) -> some View {
    let canEdit = configuration.canEditKeyboardShortcut
    let modifiers = EditorShortcutBadge.modifiers.filter { self.modifiers.contains($0) }
    let issue: String? = if canEdit, let keyCode {
      configuration.keyboardShortcutIssue(draft, keyCode: keyCode, modifiers: modifiers)
    } else {
      nil
    }

    return VStack {
      if canEdit {
        DetailSplit.ChordPicker(title: "Key", keys: keys, layout: layout, keyCode: $keyCode, modifiers: $modifiers)
        peekExplanation
      }
      if let message = error ?? issue {
        Text(message).font(.caption).foregroundStyle(.red)
      }
      HStack {
        if canClear {
          Button("Remove Shortcut…", role: .destructive) { confirmingRemoval = true }
        }
        Spacer()
        Button("Cancel", role: .cancel) {
          self.draft = nil
        }
        if canEdit {
          Button("Save") {
            guard let keyCode else { return }

            save { try await configuration.saveKeyboardShortcut(draft, keyCode: keyCode, modifiers: modifiers) }
          }
          .buttonStyle(EditorButtonStyle(positive: true))
          .disabled(keyCode == nil || issue != nil)
        }
      }
    }
    .disabled(isSaving)
    .frame(maxWidth: .infinity, alignment: .leading)
    .surface(.quaternary)
    .alert("Remove Keyboard Shortcut?", isPresented: $confirmingRemoval) {
      Button("Cancel", role: .cancel) {}
      Button("Remove Shortcut", role: .destructive) {
        save { try await configuration.clearKeyboardShortcut(draft) }
      }
    } message: {
      Text("Automatic triggers will pause until you review the configuration again.")
    }
  }

  @ViewBuilder private var peekExplanation: some View {
    if workflow.needsConsumingPeekShortcut {
      Text(
        """
        This new shortcut consumes its keystrokes and uses Peek’s built-in tap and hold behavior. The legacy \
        trigger stays inactive. Activation requires review.
        """,
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private func keyName(_ keyCode: UInt16) -> String {
    EditorShortcutBadge.keyName(keyCode, layout: layout)
  }

  private func edit(sequence: Bool) {
    guard let draft = configuration.renameDraft() else { return }

    keyCode = workflow.keyboardActivation?.keyCode
    modifiers = Set(workflow.keyboardActivation?.modifiers ?? [])
    error = nil
    editingSequence = sequence
    self.draft = draft
  }

  private func save(_ action: @escaping @MainActor () async throws -> Void) {
    isSaving = true
    error = nil
    Task {
      defer { isSaving = false }
      do {
        try await action()
        draft = nil
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
