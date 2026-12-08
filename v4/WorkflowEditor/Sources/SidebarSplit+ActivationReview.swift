import Configuration
import KeyCodeSystem
import SwiftUI

extension SidebarSplit {
  struct ActivationReviewButton: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var draft: EditorConfiguration.ActivationDraft?

    var body: some View {
      VStack {
        if configuration.canReviewActivation {
          Button("Review Activation…") { draft = configuration.activationDraft() }
        }
      }
      .sheet(item: $draft) { draft in
        ActivationReviewSheet(draft: draft)
      }
    }
  }

  struct ActivationReviewSheet: View {
    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?
    @State private var layout: KeyCodeSystem.Layout?
    let draft: EditorConfiguration.ActivationDraft

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        Text("Review Configuration Activation").font(.headline)
        Text("Approval applies to the entire configuration file. It does not run anything now.")
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            Text("Available to run manually").font(.subheadline.bold())
            if draft.review.runnableWorkflows.isEmpty {
              Text("No workflows are available to run manually.")
            }
            ForEach(draft.review.runnableWorkflows.indices, id: \.self) { index in
              let row = draft.review.runnableWorkflows[index]
              VStack(alignment: .leading) {
                workflowName(row)
                if let route = draft.review.applicationActivation, route.workflowID == row.id {
                  Text("Also runs when \(route.bundleIdentifier) becomes frontmost.")
                    .font(.caption)
                }
                if let route = draft.review.keyboardActivations.first(where: { $0.workflowID == row.id }) {
                  keyboardChord(route)
                }
                if let route = draft.review.keyboardSequenceActivations.first(where: { $0.workflowID == row.id }) {
                  let chords = route.sequence.chords.map { chord in
                    chordName(keyCode: chord.keyCode, modifiers: chord.modifiers.map(\.rawValue))
                  }
                  Text("Keyboard sequence: \(chords.joined(separator: ", then ")).").font(.caption)
                  if route.sequence.leaderKey == true {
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
            let peekRoutes = draft.review.keyboardActivations.filter { $0.peek != nil }
            if !peekRoutes.isEmpty {
              Text("Keyboard Peek").font(.subheadline.bold())
              ForEach(peekRoutes, id: \.workflowID) { route in
                VStack(alignment: .leading) {
                  Text(route.workflowName)
                  if let target = route.peek?.application.bundleIdentifier {
                    Text("Peek at \(target).").font(.caption)
                  }
                  keyboardChord(route)
                }
              }
            }
            Text("Legacy triggers and shortcuts stay inactive").font(.subheadline.bold())
            if draft.review.legacyTriggerWorkflows.isEmpty {
              Text("No preserved legacy trigger or shortcut data.")
            }
            ForEach(draft.review.legacyTriggerWorkflows.indices, id: \.self) { index in
              workflowName(draft.review.legacyTriggerWorkflows[index])
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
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
      .interactiveDismissDisabled(saving)
      .onAppear { layout = try? KeyCodeSystem.Layout.current() }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
    }

    @ViewBuilder
    private func keyboardChord(_ route: ConfigurationFile.KeyboardActivation) -> some View {
      let chord = chordName(keyCode: route.chord.keyCode, modifiers: route.chord.modifiers.map(\.rawValue))
      Text("Keyboard trigger: \(chord).").font(.caption)
      if route.chord.consumesInput == true {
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
          self.error = error.localizedDescription
        }
      }
    }
  }
}
