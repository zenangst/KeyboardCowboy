import Carbon
import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

extension DetailSplit.ShortcutRow {
  struct DestinationDraft {
    let revision: EditorConfiguration.RenameDraft
    let layout: KeyCodeSystem.Layout.ShortcutLookup
    let wrapper: URL
    let isCopy: Bool
    let handler: String?
    let message: String
  }

  struct ShortcutImport: Identifiable {
    let id = UUID()
    let revision: EditorConfiguration.RenameDraft
    let layout: KeyCodeSystem.Layout.ShortcutLookup
    let file: ConfigurationFile
    let shortcuts: [String]
    let proposals: [ConfigurationFile.ShellProposal]
    let restrictedScope: String?
  }

  struct ConversionDraft {
    let revision: EditorConfiguration.RenameDraft
    let target: KeyCodeSystem.Layout.ShortcutLookup
    let preview: ConfigurationFile.LayoutPreview
  }

  struct ShortcutReview: ViewModifier {
    @Environment(EditorConfiguration.self) private var configuration
    @Binding var destination: DestinationDraft?
    @Binding var conversion: ConversionDraft?
    @Binding var shellDraft: ShortcutImport?
    @Binding var importDraft: ShortcutImport?
    let save: (@escaping @MainActor () async throws -> Void) -> Void

    func body(content: Content) -> some View {
      content
        .alert(
          "Review App Destination",
          isPresented: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } }),
          presenting: destination,
        ) { review in
          Button("Cancel", role: .cancel) {}
          if let handler = review.handler {
            Button(review.isCopy ? "Stage Shortcut Copy" : "Stage Shortcut") {
              stage(review, handler: handler)
            }
          }
        } message: { Text(verbatim: $0.message) }
        .alert(
          "Review Physical Key Conversion",
          isPresented: Binding(get: { conversion != nil }, set: { if !$0 { conversion = nil } }),
          presenting: conversion,
        ) { draft in
          Button("Cancel", role: .cancel) {}
          if let staged = draft.preview.staged ?? draft.preview.scopedAlternative {
            Button(draft.preview.scopedAlternative == nil ? "Stage Conversion" : "Stage App-Only Override") {
              save {
                try await configuration.saveRevision(draft.revision.snapshot, while: {
                  configuration.matches(draft.revision) && draft.target.isCurrent
                }, update: { $0 = staged })
              }
            }
          }
        } message: { draft in
          conversionMessage(draft)
        }
        .sheet(item: $shellDraft) { scriptReview($0) }
        .alert(
          "Review Shortcut Import",
          isPresented: Binding(get: { importDraft != nil }, set: { if !$0 { importDraft = nil } }),
          presenting: importDraft,
        ) { review in
          Button("Cancel", role: .cancel) {}
          Button(
            review.restrictedScope != nil ? "Stage Limited Shortcut" : review.shortcuts
              .count == 1 ? "Import Shortcut" : "Import \(review.shortcuts.count) Shortcuts",
          ) {
            commitImport(review)
          }
        } message: { review in
          importMessage(review)
        }
    }

    private func conversionMessage(_ draft: ConversionDraft) -> some View {
      let mapping = draft.preview.conversion
      let status = draft.preview.staged == nil ? draft.preview.blockers.joined(separator: "\n") :
        "No other reviewed shortcuts or proposals change."
      return Text(
        """
        \(draft.revision.name) · \(mapping.output ? "Output" : "Trigger")
        \(mapping.sourceID): \(mapping.original) \
        → current layout: \(mapping.destination) (code \(mapping.code)). Modifiers stay \
        unchanged.\n\(status)\nStaging preserves the original and pauses automatic triggers until activation review.
        """,
      )
    }

    private func importMessage(_ review: ShortcutImport) -> some View {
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
      return Text("\(description)\(scope)\nAutomatic triggers will pause until you review the configuration again.")
    }

    private func stage(_ review: DestinationDraft, handler: String) {
      save {
        let address = review.revision.address
        let wrapper = review.wrapper
        let layout = review.layout
        let isCopy = review.isCopy
        try await configuration.saveRevision(review.revision.snapshot, while: {
          configuration.matches(review.revision) && layout.isCurrent
        }, update: { file in
          func registrations(_ id: String) -> [GuardedApplicationLaunch.Registration] {
            NSWorkspace.shared
              .urlsForApplications(withBundleIdentifier: id)
              .map(GuardedApplicationLaunch.Registration.init(url:))
          }
          if isCopy {
            file = try file.stagingWebShortcutCopy(
              at: address,
              wrapper: wrapper,
              expectedHandler: handler,
              layout: layout,
              registrations: registrations,
            )
          } else if try file.workflow(at: address).wrapperOpenIdentifier == handler {
            file = try file.stagingWrapperOpen(
              at: address,
              destination: wrapper,
              layout: layout,
              registrations: registrations,
            )
          } else {
            file = try file.stagingRelocatedOpen(
              at: address,
              destination: wrapper,
              layout: layout,
              registrations: registrations,
            )
          }
        })
      }
    }

    private func scriptReview(_ review: ShortcutImport) -> some View {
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
          """,
        )
        List(review.proposals, id: \.workflowID) { proposal in
          VStack(alignment: .leading) {
            Text(verbatim: "\(proposal.group) › \(proposal.name)")
            Text(
              verbatim: """
              \(proposal.route.keys.map(\.display).joined(separator: " → ")) · \(proposal.route.scopeDescription)
              """,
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

    private func commitImport(_ review: ShortcutImport) {
      save {
        let staged = review.file
        let address = review.revision.address
        let lookup = review.layout
        let proposals = review.proposals
        try await configuration.saveRevision(review.revision.snapshot, while: {
          configuration.matches(review.revision) && lookup.isCurrent
        }, update: { file in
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
        })
      }
    }
  }

  static func webDestination(
    _ result: ConfigurationFile.WebDestinationPreview, revision: EditorConfiguration.RenameDraft,
    layout: KeyCodeSystem.Layout.ShortcutLookup, wrapper: URL, shortcut: String,
  ) -> DestinationDraft {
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
    return .init(
      revision: revision,
      layout: layout,
      wrapper: wrapper,
      isCopy: true,
      handler: canStage ? result.candidate : nil,
      message: message,
    )
  }

  static func appDestination(
    _ identifier: String, workflow: ConfigurationDocument.Workflow, revision: EditorConfiguration.RenameDraft,
    summary: String,
  ) throws -> DestinationDraft {
    let matches = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier)
    guard matches.count == 1,
          let url = matches.first else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let action = workflow.missingOrdinaryOpen.map { "Missing: \($0.application.path)" } ??
      """
      Open and switch Space once. May consume a previously inactive global prefix. Check scope \
      exclusions before activation. No release action or script approval.
      """
    return .init(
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
      """,
    )
  }
}
