import Carbon
import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

extension DetailSplit {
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

    private struct DestinationDraft {
      let revision: EditorConfiguration.RenameDraft
      let layout: KeyCodeSystem.Layout.ShortcutLookup
      let wrapper: URL
      let isCopy: Bool
      let handler: String?
      let message: String
    }

    private struct ShortcutImport: Identifiable {
      let id = UUID()
      let revision: EditorConfiguration.RenameDraft
      let layout: KeyCodeSystem.Layout.ShortcutLookup
      let file: ConfigurationFile
      let shortcuts: [String]
      let proposals: [ConfigurationFile.ShellProposal]
      let restrictedScope: String?
    }

    @State private var conversion: ConversionDraft?
    @State private var sources: [String] = []

    private struct ConversionDraft {
      let revision: EditorConfiguration.RenameDraft
      let target: KeyCodeSystem.Layout.ShortcutLookup
      let preview: ConfigurationFile.LayoutPreview
    }

    @State private var isSaving = false
    @State private var error: String?

    let workflow: ConfigurationDocument.Workflow

    var body: some View {
      let canClear = configuration.canClearKeyboardShortcut
      let canClearSequence = configuration.canClearKeyboardSequence
      VStack {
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
        if let sequence = workflow.keyboardSequenceActivation {
          sequenceSummary(sequence)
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
                  """
                )
              } else {
                Text("Original v3 shortcut in \(route.scopeDescription).")
              }
              Text(
                configuration.document?.file?.requiresActivationReview == true
                  ? "Pending activation review." : "Saved in configuration. Live activation is not verified here."
              )
            } else if workflow.reviewedOriginalKeyCode != nil {
              Text("Reviewed original v3 shortcut")
            } else {
              Text("Original v3 Shortcut (Inactive)")
            }
            switch legacy {
            case let .chords(summary):
              Text(verbatim: summary)
              if workflow.supportsMacroSlotPreview, let file = configuration.document?.file {
                Button("Check Macro Slot…") { previewingMacroSlot = true }
                  .sheet(isPresented: $previewingMacroSlot) { MacroSlotCheck(file: file) }
              }
              if draft == nil, workflow.isEnabled, workflow.importedKeyboardRoute == nil,
                 workflow.reviewedOriginalKeyCode == nil,
                 workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
                 workflow.keyboardSequenceActivation == nil,
                 let revision = configuration.renameDraft(), revision.address.workflowID == workflow.id {
                Button("Import This Shortcut…") { previewImport(revision) }
                  .disabled(isSaving)
                if workflow.missingWebHandler != nil {
                  Button("Preview Web App Copy…") { previewWebApp(revision, shortcut: summary) }
                    .disabled(isSaving)
                }
                if let identifier = workflow.wrapperOpenIdentifier ?? workflow.missingOrdinaryOpen?.application
                  .bundleIdentifier {
                  Button("Review App Destination…") {
                    save {
                      let matches = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier)
                      guard matches.count == 1,
                            let url = matches.first else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

                      let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
                      let action = workflow.missingOrdinaryOpen.map { "Missing: \($0.application.path)" } ??
                        """
                        Open and switch Space once. May consume a previously inactive global prefix. Check scope \
                        exclusions before activation. No release action or script approval.
                        """
                      destination = .init(
                        revision: revision,
                        layout: layout,
                        wrapper: url,
                        isCopy: false,
                        handler: identifier,
                        message: """
                        \(revision.name) · \(summary)
                        \(identifier)
                        \(action)
                        Registered: \(url.path)
                        Only this shortcut will open the registered app. The archived command and manual action stay \
                        unchanged. Automatic triggers pause until activation review.
                        """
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
            case .unavailable:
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
      .alert(
        "Review App Destination",
        isPresented: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } }),
        presenting: destination
      ) { review in
        Button("Cancel", role: .cancel) {}
        if let handler = review.handler {
          Button(review.isCopy ? "Stage Shortcut Copy" : "Stage Shortcut") {
            save {
              let address = review.revision.address
              let wrapper = review.wrapper
              let layout = review.layout
              let isCopy = review.isCopy
              try await configuration.saveRevision(review.revision.snapshot, while: {
                configuration.matches(review.revision) && layout.isCurrent
              }) { file in
                func registrations(_ id: String) -> [GuardedApplicationLaunch.Registration] {
                  NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
                    .map(GuardedApplicationLaunch.Registration.init(url:))
                }
                if isCopy {
                  file = try file.stagingWebShortcutCopy(
                    at: address,
                    wrapper: wrapper,
                    expectedHandler: handler,
                    layout: layout,
                    registrations: registrations
                  )
                } else if try file.workflow(at: address).wrapperOpenIdentifier == handler {
                  file = try file.stagingWrapperOpen(
                    at: address,
                    destination: wrapper,
                    layout: layout,
                    registrations: registrations
                  )
                } else {
                  file = try file.stagingRelocatedOpen(
                    at: address,
                    destination: wrapper,
                    layout: layout,
                    registrations: registrations
                  )
                }
              }
            }
          }
        }
      } message: { Text(verbatim: $0.message) }
      .alert(
        "Review Physical Key Conversion",
        isPresented: Binding(get: { conversion != nil }, set: { if !$0 { conversion = nil } }),
        presenting: conversion
      ) { draft in
        Button("Cancel", role: .cancel) {}
        if let staged = draft.preview.staged ?? draft.preview.scopedAlternative {
          Button(draft.preview.scopedAlternative == nil ? "Stage Conversion" : "Stage App-Only Override") {
            save {
              try await configuration.saveRevision(draft.revision.snapshot, while: {
                configuration.matches(draft.revision) && draft.target.isCurrent
              }) { $0 = staged }
            }
          }
        }
      } message: { draft in
        let mapping = draft.preview.conversion
        let status = draft.preview.staged == nil ? draft.preview.blockers.joined(separator: "\n") :
          "No other reviewed shortcuts or proposals change."
        Text(
          """
          \(draft.revision.name) · \(mapping.output ? "Output" : "Trigger")\n\(mapping.sourceID): \(mapping.original) \
          → current layout: \(mapping.destination) (code \(mapping.code)). Modifiers stay \
          unchanged.\n\(status)\nStaging preserves the original and pauses automatic triggers until activation review.
          """
        )
      }
      .sheet(item: $shellDraft) { review in
        VStack(alignment: .leading, spacing: 12) {
          Text("Review Newly Available Script Shortcuts").font(.headline)
          if let route = try? review.file.workflow(at: review.revision.address).importedKeyboardRoute {
            Text(verbatim: "\(route.keys.map(\.display).joined(separator: " → ")) · \(route.scopeDescription)")
          }
          Text(
            """
            Importing “\(review.revision.name)” makes \(review.proposals.count) other shortcuts eligible for review. \
            Only the selected shortcut will be imported. This grants no script or Shortcut permissions. Existing \
            approvals are unchanged.
            """
          )
          List(review.proposals, id: \.workflowID) { proposal in
            VStack(alignment: .leading) {
              Text(verbatim: "\(proposal.group) › \(proposal.name)")
              Text(
                verbatim: """
                \(proposal.route.keys.map(\.display).joined(separator: " → ")) · \(proposal.route.scopeDescription)
                """
              )
              Text(verbatim: proposal.workflowID).font(.caption).foregroundStyle(.secondary)
            }
          }
          Text("Automatic triggers will pause until you review the configuration again.")
          HStack {
            Spacer()
            Button("Cancel", role: .cancel) { shellDraft = nil }.keyboardShortcut(.cancelAction)
            Button("Stage Selected Shortcut Only") {
              shellDraft = nil
              commitImport(review)
            }
          }
        }
        .padding()
        .frame(minWidth: 540, minHeight: 380)
      }
      .alert(
        "Review Shortcut Import",
        isPresented: Binding(get: { importDraft != nil }, set: { if !$0 { importDraft = nil } }),
        presenting: importDraft
      ) { review in
        Button("Cancel", role: .cancel) {}
        Button(
          review.restrictedScope != nil ? "Stage Limited Shortcut" : review.shortcuts
            .count == 1 ? "Import Shortcut" : "Import \(review.shortcuts.count) Shortcuts"
        ) {
          commitImport(review)
        }
      } message: { review in
        let description = review.shortcuts
          .count == 1 ? "Import only the original shortcut for \(review.revision.name)." :
          """
          This held prefix requires joint review. Import all of these shortcuts \
          together?\n\(review.shortcuts.joined(separator: "\n"))
          """
        let scope = review.restrictedScope
          .map {
            """
            \nThe original global shortcut cannot be imported everywhere. Enable text insertion in \($0) only. \
            The saved group and other shortcuts stay unchanged.
            """
          } ?? ""
        Text("\(description)\(scope)\nAutomatic triggers will pause until you review the configuration again.")
      }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
    }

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
            NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
              .map(GuardedApplicationLaunch.Registration.init(url:))
          }
        }
        .value
        guard configuration.matches(revision), layout.isCurrent else { throw ConfigurationWriter.SaveError.conflict }

        let scope = result.matchesManifest
          ? "URL matches the declared web scope."
          : "URL is outside the declared scope or could not be verified."
        let claims = result.exactClaims.joined(separator: "\n")
        let canStage = result.jointReview?.preservesRoutes == true
        let joint = canStage
          ? """
          Staging adds one copy in a new group scoped to this web app. The original stays unchanged. Automatic \
          triggers pause until activation review.
          """
          : "Cannot stage a copy. Check conflicts, the destination and prerequisite shortcuts."
        let message = """
        \(revision.name) · \(shortcut)
        \(result.destination)
        Missing handler and shortcut scope: \(result.savedHandler)
        Registered candidate: \(wrapper.path)
        \(result.candidate)
        \(scope)
        Conflicting shortcut paths: \(result.exactClaims.count) (\(result.sameURLClaims.count) with the same URL and \
        candidate handler)
        \(claims)
        Other shared-prefix claims: \(result.prefixClaims.count). Incoming sequences: \(result.incomingClaims.count). \
        Unresolved: \(result.unresolved).
        \(joint)
        Account identity is not verified. Confirm the destination and account before staging.
        """
        destination = .init(
          revision: revision,
          layout: layout,
          wrapper: wrapper,
          isCopy: true,
          handler: canStage ? result.candidate : nil,
          message: message
        )
      }
    }

    private func commitImport(_ review: ShortcutImport) {
      save {
        let staged = review.file
        let address = review.revision.address
        let lookup = review.layout
        let proposals = review.proposals
        try await configuration.saveRevision(review.revision.snapshot, while: {
          configuration.matches(review.revision) && lookup.isCurrent
        }) { file in
          if !proposals.isEmpty {
            let latest = try file.previewOriginalKeyboardTrigger(at: address, layout: lookup)
            guard latest.newShellProposals == proposals,
                  try latest.file.workflow(at: address).importedKeyboardRoute == staged.workflow(at: address)
                    .importedKeyboardRoute
            else {
              throw ConfigurationWriter.SaveError.conflict
            }
          }
          file = staged
        }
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
            if let limited = try? file.previewUnreservedTextOwner(at: address, layout: lookup),
               let route = try limited.workflow(at: address).importedKeyboardRoute {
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
          restrictedScope: restrictedScope
        )
        if proposals.isEmpty { importDraft = review }
        else { shellDraft = review }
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

    private func sequenceSummary(_ sequence: SequenceEditor.Sequence) -> some View {
      let chords = sequence.chords.map { chord in
        let modifiers = EditorShortcutBadge.modifiers.filter { modifier in
          chord.modifiers.contains { $0.rawValue == modifier.rawValue }
        }
        return (modifiers.map(\.rawValue.capitalized) + [keyName(chord.keyCode)]).joined(separator: " + ")
      }
      return VStack(alignment: .leading) {
        Text(chords.joined(separator: ", then "))
        Text(sequence.bundleIdentifier.map { "Only when \($0) is frontmost." } ?? "Global")
        if sequence.heldLeader == true {
          Text("Hold the first key across matches. Tap it alone to send it normally.")
        } else if sequence.leaderKey == true {
          Text("Suppresses matched keystrokes and replays an unused prefix.")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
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
          ChordPicker(title: "Key", keys: keys, layout: layout, keyCode: $keyCode, modifiers: $modifiers)
          if workflow.needsConsumingPeekShortcut {
            Text(
              """
              This new shortcut consumes its keystrokes and uses Peek’s built-in tap and hold behavior. The legacy \
              trigger stays inactive. Activation requires review.
              """
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          }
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

  struct ChordPicker: View {
    let title: String
    let keys: [UInt16]
    let layout: KeyCodeSystem.Layout?
    @Binding var keyCode: UInt16?
    @Binding var modifiers: Set<EditorShortcutBadge.Modifier>

    var body: some View {
      Picker(title, selection: $keyCode) {
        Text("Choose a key").tag(nil as UInt16?)
        if let keyCode, !keys.contains(keyCode) {
          Text(EditorShortcutBadge.keyName(keyCode, layout: layout)).tag(Optional(keyCode))
        }
        ForEach(keys, id: \.self) { key in
          Text(EditorShortcutBadge.keyName(key, layout: layout)).tag(Optional(key))
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack { modifierToggles }
        VStack(alignment: .leading) { modifierToggles }
      }
    }

    private var modifierToggles: some View {
      ForEach(EditorShortcutBadge.modifiers, id: \.self) { modifier in
        Toggle(modifier.rawValue.capitalized, isOn: Binding(
          get: { modifiers.contains(modifier) },
          set: { enabled in
            if enabled {
              modifiers.insert(modifier)
            } else {
              modifiers.remove(modifier)
            }
          },
        ))
        .toggleStyle(.checkbox)
      }
    }
  }
}

@MainActor
enum LegacyShortcutSummary: Equatable {
  case chords(String)
  case unavailable

  private typealias Key = Command.KeyboardSequence.LayoutPlayback.Key

  init?(workflow: ConfigurationDocument.Workflow) {
    let trigger = Self.json(workflow.trigger) as? [String: Any]
    let payload = trigger?["keyboardShortcuts"] ?? Self.json(workflow.keyboardShortcuts)
    guard !(payload is NSNull), payload != nil || workflow.keyboardShortcuts != nil else { return nil }

    let entries = (payload as? [String: Any])?["shortcuts"] ?? payload
    // shortcut: Unusually large bindings are hidden; raise the display limits if valid v3 exports need them.
    guard let chords = entries as? [[String: Any]], (1 ... 16).contains(chords.count) else {
      self = .unavailable
      return
    }

    let labels = chords.compactMap(Self.chordLabel)
    self = labels.count == chords.count ? .chords(labels.joined(separator: ", then ")) : .unavailable
  }

  private static func json(_ legacy: LegacyJSON?) -> Any? {
    guard let bytes = legacy?.source.utf8.prefix(4097), bytes.count <= 4096 else { return nil }

    return try? JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed)
  }

  private static func chordLabel(_ chord: [String: Any]) -> String? {
    guard let key = chord["key"] as? String, key.utf8.count <= 32,
          key == " " || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          key.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    else { return nil }

    let rawModifiers = chord["modifiers"]
    let tokens = rawModifiers == nil || rawModifiers is NSNull ? [] : rawModifiers as? [String]
    guard let tokens, tokens.count <= 10 else { return nil }

    let modifiers = tokens.compactMap(Key.Modifier.init(rawValue:))
    guard modifiers.count == tokens.count, Set(modifiers).count == modifiers.count else { return nil }

    let keyName: String = switch key {
    case "any": "Any Key"
    case " ", "Space", "SPACE": "Space"
    case "⏎": "Return"
    case "⌤": "Keypad Enter"
    default:
      Key(label: key).expectedKeyCode.map { EditorShortcutBadge.keyName($0, layout: nil) } ?? key
    }
    return (modifiers.map(Self.modifierName) + [keyName]).joined(separator: " + ")
  }

  private static func modifierName(_ modifier: Key.Modifier) -> String {
    switch modifier {
    case .command: "Left Command"
    case .control: "Left Control"
    case .option: "Left Option"
    case .shift: "Left Shift"
    case .rightCommand: "Right Command"
    case .rightControl: "Right Control"
    case .rightOption: "Right Option"
    case .rightShift: "Right Shift"
    case .function: "Fn"
    case .capsLock: "Caps Lock"
    }
  }
}

extension ConfigurationFile.ImportedKeyboardRoute {
  var scopeDescription: String {
    if let excludedBundleIdentifiers, !excludedBundleIdentifiers.isEmpty {
      return "all applications except " + excludedBundleIdentifiers.joined(separator: ", ")
    }
    return allowedBundles.isEmpty ? "all applications" : allowedBundles.joined(separator: ", ")
  }
}
