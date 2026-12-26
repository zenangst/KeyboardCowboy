import Configuration
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct LegacyShortcutDetails: View {
    @Environment(EditorConfiguration.self) var configuration
    @State private var previewingMacroSlot = false
    @State private var importDraft: ShortcutImport?
    @State private var shellDraft: ShortcutImport?
    @State private var destination: DestinationDraft?
    @State private var conversion: ConversionDraft?

    let workflow: ConfigurationDocument.Workflow
    let legacy: LegacyShortcutSummary
    let layout: KeyCodeSystem.Layout?
    let revision: EditorConfiguration.RenameDraft?
    let isSaving: Bool
    let error: String?
    let save: (@escaping @MainActor () async throws -> Void) -> Void

    var content: some View {
      VStack(alignment: .leading) {
        if case let .chords(chords) = legacy, let summary = legacy.text {
          EditorChordChain(chords: chords) { keys in
            HStack(spacing: \.small) {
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
          if revision != nil, let blocker = ShortcutImportControls.importBlocker(for: workflow) {
            Text(blocker)
          } else if let revision {
            ShortcutImportControls(
              workflow: workflow, layout: layout,
              previewImport: { previewImport(revision) },
              previewWebApp: { previewWebApp(revision, shortcut: summary) },
              reviewDestination: { identifier in
                save {
                  destination = try Self.appDestination(
                    identifier, workflow: workflow, revision: revision, summary: summary,
                  )
                }
              },
              previewLayout: { preview(revision, sourceID: $0) },
            )
            .disabled(isSaving)
            if let error { Text(error).foregroundStyle(.red) }
          }
        } else {
          Text("Could not display the saved shortcut.")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(ShortcutReview(
        destination: $destination, conversion: $conversion, shellDraft: $shellDraft,
        importDraft: $importDraft, save: save,
      ))
    }

    func present(_ review: ShortcutImport) {
      if review.proposals.isEmpty {
        importDraft = review
      } else {
        shellDraft = review
      }
    }

    func present(_ review: DestinationDraft) { destination = review }
    func present(_ review: ConversionDraft) { conversion = review }
  }
}
