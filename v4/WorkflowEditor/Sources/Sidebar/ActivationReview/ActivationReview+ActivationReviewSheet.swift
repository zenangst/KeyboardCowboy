import Accessibility
import Configuration
import KeyCodeSystem
import SwiftUI

extension SidebarSplit {
  @Injectable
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

    var content: some View {
      VStack(alignment: .leading, spacing: \.sectionGap) {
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
            .buttonStyle(EditorButtonStyle(positive: true))
        }
        .disabled(saving)
      }
      .padding(\.sheetInset)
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
        if !draft.review.keyboardOnlyWorkflows.isEmpty {
          Section("Keyboard only") {
            ForEach(draft.review.keyboardOnlyWorkflows, id: \.id) { workflow in
              ActivationWorkflowRow(workflow: workflow, review: draft.review, layout: layout)
                .accessibilityElement(children: .combine)
                .tag(ReviewRow.workflow(workflow.id))
            }
          }
        }
        Section {
          if draft.review.runnableWorkflows.isEmpty {
            Text("No workflows are available to run manually.").tag(ReviewRow.noWorkflows)
          }
          ForEach(draft.review.runnableWorkflows, id: \.id) { workflow in
            ActivationWorkflowRow(workflow: workflow, review: draft.review, layout: layout)
              .accessibilityElement(children: .combine)
              .tag(ReviewRow.workflow(workflow.id))
          }
        } header: {
          Text("Available to run manually").accessibilityHeading(.h2)
        }
        if !draft.review.triggerOnlyWorkflows.isEmpty {
          Section("Imported workflows — direct run unavailable") {
            ForEach(draft.review.triggerOnlyWorkflows, id: \.id) { workflow in
              ActivationWorkflowRow(workflow: workflow, review: draft.review, layout: layout)
                .accessibilityElement(children: .combine)
                .tag(ReviewRow.workflow(workflow.id))
            }
          }
        }
        if !peekRoutes.isEmpty {
          Section {
            ForEach(peekRoutes, id: \.routeID) { route in
              VStack(alignment: .leading) {
                if let workflow = peekWorkflow(id: route.workflowID) {
                  ActivationWorkflowRow(workflow: workflow, review: nil, layout: layout)
                } else {
                  Text(route.workflowName)
                }
                if let target = route.peek?.application.bundleIdentifier {
                  Text("Peek at \(target).").font(.caption)
                }
                KeyboardActivationDetails(trigger: .chord(route), layout: layout)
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
            ActivationWorkflowRow(workflow: draft.review.legacyTriggerWorkflows[index], review: nil, layout: layout)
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

    private func peekWorkflow(id: String) -> ConfigurationFile.ActivationReview.Workflow? {
      for configuration in draft.snapshot.configurations {
        for group in configuration.groups {
          if let workflow = group.workflows.first(where: { $0.id == id }) {
            return .init(source: workflow, groupName: group.name, configurationName: configuration.name)
          }
        }
      }
      return nil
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
