import Accessibility
import Configuration
import KeyCodeSystem
import SwiftUI

extension SidebarSplit {
  struct ActivationReviewSheet: View {
    private enum ReviewRow: Hashable {
      case workflow(String), peek(String), legacy(Int), noWorkflows, noLegacyTriggers
    }

    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?
    @State private var layout: KeyCodeSystem.Layout?
    @State private var selectedRow: ReviewRow?
    @FocusState private var isReviewFocused: Bool
    let draft: EditorConfiguration.ActivationDraft

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        Text("Review Configuration Activation")
          .font(.headline)
          .accessibilityAddTraits(.isHeader)
          .accessibilityHeading(.h1)
        Text("Approval applies to the entire configuration file. It does not run anything now.")
        reviewList
          .focused($isReviewFocused)
          .frame(height: 250)
        if let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
        HStack {
          Spacer()
          Button("Cancel", role: .cancel) { dismiss() }
            .keyboardShortcut(.cancelAction)
          Button("Approve Configuration") { approve() }
        }
        .disabled(saving)
      }
      .padding(20)
      .frame(width: 490)
      .defaultFocus($isReviewFocused, true)
      .interactiveDismissDisabled(saving)
      .onAppear { layout = try? KeyCodeSystem.Layout.current() }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
    }

    private var reviewList: some View {
      let peekRoutes = draft.review.keyboardActivations.filter { $0.peek != nil }
      return List(selection: $selectedRow) {
        Section {
          if draft.review.runnableWorkflows.isEmpty {
            Text("No workflows are available to run manually.").tag(ReviewRow.noWorkflows)
          }
          ForEach(draft.review.runnableWorkflows, id: \.id) { workflow in
            runnableWorkflow(workflow)
              .accessibilityElement(children: .combine)
              .tag(ReviewRow.workflow(workflow.id))
          }
        } header: {
          Text("Available to run manually").accessibilityHeading(.h2)
        }
        if !peekRoutes.isEmpty {
          Section {
            ForEach(peekRoutes, id: \.workflowID) { route in
              VStack(alignment: .leading) {
                Text(route.workflowName)
                if let target = route.peek?.application.bundleIdentifier {
                  Text("Peek at \(target).").font(.caption)
                }
                keyboardChord(route)
              }
              .accessibilityElement(children: .combine)
              .tag(ReviewRow.peek(route.workflowID))
            }
          } header: {
            Text("Keyboard Peek").accessibilityHeading(.h2)
          }
        }
        Section {
          if draft.review.legacyTriggerWorkflows.isEmpty {
            Text("No preserved legacy trigger or shortcut data.").tag(ReviewRow.noLegacyTriggers)
          }
          // Legacy workflow IDs can repeat; positions are stable in this immutable review draft.
          ForEach(draft.review.legacyTriggerWorkflows.indices, id: \.self) { index in
            workflowName(draft.review.legacyTriggerWorkflows[index])
              .accessibilityElement(children: .combine)
              .tag(ReviewRow.legacy(index))
          }
        } header: {
          Text("Legacy triggers and shortcuts stay inactive").accessibilityHeading(.h2)
        }
      }
      .listStyle(.plain)
      .accessibilityLabel("Activation review details")
    }

    private func runnableWorkflow(_ workflow: ConfigurationFile.ActivationReview.Workflow) -> some View {
      VStack(alignment: .leading) {
        workflowName(workflow)
        if let route = workflow.importedKeyboardRoute {
          Text("Original keyboard trigger: \(route.keys.map(\.display).joined(separator: ", then ")).")
            .font(.caption)
          if let replacement = route.replacement {
            let cadence = route.dispatchesRepeat == true ? "dispatches replacement repeats" : "suppresses repeats"
            Text("Rewrites the key press and release to \(replacement.display) in \(route.scopeDescription); \(cadence).")
              .font(.caption)
          } else if let tap = route.keyTap {
            Text("Sends \(tap.display) once in \(route.scopeDescription).").font(.caption)
          } else if let button = route.reviewedButton {
            Text("Presses one uniquely matching button (\(button.property.rawValue): \(button.value)) once in the original focused window of \(route.scopeDescription).").font(.caption)
            Text("The shortcut is consumed even if the button is missing, disabled or ambiguous.").font(.caption)
          } else if route.isStandalonePlayback || route.guardedSharedPlayback == true, let keys = route.generatedKeyboardSequence?.layoutPlayback?.keys {
            let output = keys.map { ($0.modifiers.map(\.rawValue) + [$0.label]).joined(separator: " ") }.joined(separator: ", then ")
            let cadence = route.dispatchesRepeat == true ? "on press and repeat, releasing the keys on key-up" : "once on press"
            Text("Sends \(output) \(cadence) in \(route.scopeDescription) while the original app stays focused.").font(.caption)
            if route.guardedSharedPlayback == true, let first = route.keys.first {
              if route.usesPlaybackEdges {
                Text("Only runs after another reviewed shortcut claims \(first.display).").font(.caption)
              } else {
                Text("Consumes \(first.display) as a prefix. Unavailable mapped continuations stay blocked.").font(.caption)
              }
            }
          } else if route.sharedMenuLeaf == true {
            let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
            Text("Selects the menu item in \(route.scopeDescription) only after another shortcut has claimed the prefix. The final key \(cadence).").font(.caption)
          } else if route.menuPassthrough == true {
            let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
            Text("Passes the key press and release through to \(route.scopeDescription). The menu action \(cadence); key repeats are consumed.").font(.caption)
          } else if route.menuHoldDuration != nil {
            if let delay = route.prefixHoldMilliseconds {
              Text("Hold the first key for \(delay) ms, then press the second key to select the menu item in \(route.scopeDescription).").font(.caption)
            } else {
              let cadence = route.dispatchesRepeat == true ? "repeats while held" : "does not repeat"
              Text("Selects the menu item immediately in \(route.scopeDescription), as in v3; \(cadence).").font(.caption)
            }
          } else {
            Text("Consumes matching key-downs in \(route.scopeDescription).")
              .font(.caption)
          }
        }
        if let route = draft.review.applicationActivation, route.workflowID == workflow.id {
          Text("Also runs when \(route.bundleIdentifier) becomes frontmost.")
            .font(.caption)
        }
        if let route = draft.review.keyboardActivations.first(where: { $0.workflowID == workflow.id }) {
          keyboardChord(route)
        }
        if let route = draft.review.keyboardSequenceActivations.first(where: { $0.workflowID == workflow.id }) {
          let chords = route.sequence.chords.map { chord in
            chordName(keyCode: chord.keyCode, modifiers: chord.modifiers.map(\.rawValue))
          }
          Text("Keyboard sequence: \(chords.joined(separator: ", then ")).").font(.caption)
          if route.sequence.heldLeader == true {
            Text("Hold the first key across matches. Tap it alone to send it normally.").font(.caption)
          } else if route.sequence.leaderKey == true {
            Text("Suppresses matched keystrokes and replays an unused prefix.").font(.caption)
          }
          if let bundle = route.sequence.bundleIdentifier {
            Text("Only when \(bundle) is frontmost.").font(.caption)
          } else if !route.excludedBundleIdentifiers.isEmpty {
            Text("Global except in: \(route.excludedBundleIdentifiers.sorted().joined(separator: ", ")).")
              .font(.caption)
          }
        }
      }
    }

    @ViewBuilder
    private func keyboardChord(_ route: ConfigurationFile.KeyboardActivation) -> some View {
      let chord = chordName(keyCode: route.chord.keyCode, modifiers: route.chord.modifiers.map(\.rawValue))
      Text("Keyboard trigger: \(chord).").font(.caption)
      if route.originalKey != nil {
        if route.chord.modifiers.contains(.command) { Text("Left modifiers only.").font(.caption) }
        Text("Original binding: consumes the press and repeats; passes the release.").font(.caption)
      } else if route.chord.consumesInput == true {
        Text("Consumes the matched keystroke.").font(.caption)
      }
      if let mode = route.chord.modeID {
        Text("Only in keyboard mode \(mode).").font(.caption)
      }
      if let bundle = route.chord.bundleIdentifier {
        Text("Only when \(bundle) is frontmost.").font(.caption)
      } else if !route.excludedBundleIdentifiers.isEmpty {
        let bundles = route.excludedBundleIdentifiers.sorted().joined(separator: ", ")
        Text("Global except in: \(bundles).").font(.caption)
      } else if route.chord.isImportedWorkflowShortcut == true {
        Text("Global shortcut. The matched keystroke is passed through.").font(.caption)
      }
    }

    private func chordName(keyCode: UInt16, modifiers: [String]) -> String {
      (modifiers.map(\.capitalized) + [EditorShortcutBadge.keyName(keyCode, layout: layout)])
        .joined(separator: " + ")
    }

    private func workflowName(_ workflow: ConfigurationFile.ActivationReview.Workflow) -> some View {
      VStack(alignment: .leading) {
        Text(workflow.name)
        Text("\(workflow.configurationName) › \(workflow.groupName)")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }

    private func approve() {
      saving = true
      error = nil
      Task {
        defer { saving = false }
        do {
          try await configuration.approveActivation(draft)
          dismiss()
        } catch {
          let message = error.localizedDescription
          self.error = message
          AccessibilityNotification.Announcement(message).post()
        }
      }
    }
  }
}
