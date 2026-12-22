import Configuration
import KeyCodeSystem
import ModifierRemappingFeature
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct Groups: View {
    @Environment(EditorConfiguration.self) private var configuration
    let editGroup: (ConfigurationDocument.Group) -> Void
    @State private var importError: String?
    @State private var reviewMessage: String?
    @State private var removal: EditorConfiguration.GroupNameDraft?
    @State private var editError: String?
    @State private var saving = false
    @FocusState private var listFocused: Bool

    var content: some View {
      let groups = configuration.selectedConfiguration?.groups ?? []
      let draft = configuration.addGroupDraft()
      let selection = Binding(get: { configuration.selectedGroupID }, set: { id in
        if let id { configuration.selectGroup(id) }
      })
      VStack {
        SidebarLabel("Groups").padding(.horizontal, \.large).accessibilityAddTraits(.isHeader)
        List(selection: selection) {
          if groups.isEmpty, configuration.selectedConfiguration != nil {
            Text("No groups").foregroundStyle(.secondary).selectionDisabled()
          }
          ForEach(groups) { group in
            GroupRow(
              group: group, selected: group.id == configuration.selectedGroupID, focused: listFocused,
              actions: draft.map { actions(for: group, draft: $0) },
            )
            .tag(group.id)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .moveDisabled(draft == nil || saving)
          }
          .onMove { offsets, destination in
            guard let draft, offsets.count == 1, let index = offsets.first, groups.indices.contains(index)
            else { return }

            let id = groups[index].id
            edit(draft) { try $0.moveGroup(id, in: draft.configurationID, toOffset: destination) }
          }
          UserModes().selectionDisabled().listRowSeparator(.hidden)
        }
        .contextMenu(forSelectionType: String.self) { ids in
          if let draft, let group = groups.first(where: { ids.contains($0.id) }) {
            actions(for: group, draft: draft)
          }
        } primaryAction: { ids in
          guard draft != nil, !saving, let group = groups.first(where: { ids.contains($0.id) }) else { return }

          editGroup(group)
        }
        .focused($listFocused)
        .listStyle(.plain)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .scrollContentBackground(.hidden)
      }
      .alert("Delete Group?", isPresented: Binding(
        get: { removal != nil }, set: { if !$0 { removal = nil } },
      ), presenting: removal) { draft in
        Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        Button("Delete Group", role: .destructive) {
          guard let id = draft.groupID else { return }

          edit(draft) { try $0.removeGroup(id, in: draft.configurationID) }
        }
      } message: { draft in
        Text("“\(draft.name)” and all its workflows will be permanently deleted.")
      }
      .alert("Couldn’t edit group", isPresented: Binding(
        get: { editError != nil }, set: { if !$0 { editError = nil } },
      )) {
        Button("OK") {}
      } message: { Text(editError ?? "") }
      .alert(
        "Couldn’t import saved key bindings",
        isPresented: Binding(
          get: { importError != nil },
          set: { if !$0 { importError = nil } },
        ),
      ) {
        Button("OK") { importError = nil }
      } message: { Text(importError ?? "") }
      .alert("More shortcuts are available for review", isPresented: Binding(
        get: { reviewMessage != nil },
        set: { if !$0 { reviewMessage = nil } },
      )) {
        Button("OK") { reviewMessage = nil }
      } message: { Text(reviewMessage ?? "") }
    }

    private func actions(
      for group: ConfigurationDocument.Group, draft: EditorConfiguration.GroupNameDraft,
    ) -> GroupActions {
      GroupActions(
        saving: saving, canImportLayer: draft.snapshot.file?.migratedLayerSource == nil,
        edit: { editGroup(group) },
        importTriggers: { Task { await importTriggers(group, draft: draft) } },
        importLayer: { Task { await importLayer(group, draft: draft) } },
        duplicate: { duplicate(group, draft: draft) },
        delete: {
          configuration.selectGroup(group.id)
          removal = configuration.renameGroupDraft()
        },
      )
    }

    private func duplicate(_ group: ConfigurationDocument.Group, draft: EditorConfiguration.GroupNameDraft) {
      let id = UUID().uuidString
      edit(draft, select: id) { try $0.duplicateGroup(group.id, in: draft.configurationID, withID: id) }
    }

    private func edit(
      _ draft: EditorConfiguration.GroupNameDraft, select id: String? = nil,
      update: @escaping @Sendable (inout ConfigurationFile) throws -> Void,
    ) {
      guard !saving else { return }

      saving = true
      Task {
        defer { saving = false }
        do {
          try await configuration.saveRevision(draft.snapshot, while: { configuration.matches(draft) }, update: update)
          if let id { configuration.selectGroup(id) }
        } catch { editError = error.localizedDescription }
      }
    }

    private func importTriggers(_ group: ConfigurationDocument.Group, draft: EditorConfiguration.GroupNameDraft) async {
      do {
        let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
        try await configuration
          .saveRevision(draft.snapshot, while: { configuration.matches(draft) }, update: { file in
            try file.importOriginalKeyboardTriggers(in: group.id, layout: layout)
          })
        guard let before = draft.snapshot.file, let saved = configuration.groupEditingSnapshot,
              saved.source != draft.snapshot.source, let after = saved.file else { return }

        let groups = await after.newlyAvailableKeyboardGroups(since: before, layout: layout)
        guard configuration.groupEditingSnapshot?.source == saved.source, layout.isCurrent else { return }

        var sections: [String] = []
        if !groups.triggers.isEmpty {
          sections
            .append(
              String(
                localized: """
                Choose “Import Original Keyboard Triggers” in these \
                groups:\n\(groups.triggers.joined(separator: "\n"))
                """,
              ),
            )
        }
        if !groups.scripts.isEmpty {
          sections
            .append(
              String(
                localized: """
                After configuration approval, review keyboard access separately for scripts or Shortcuts \
                in these groups:\n\(groups.scripts.joined(separator: "\n"))
                """,
              ),
            )
        }
        if !sections.isEmpty { reviewMessage = sections.joined(separator: "\n\n") }
      } catch { importError = error.localizedDescription }
    }

    private func importLayer(_ group: ConfigurationDocument.Group, draft: EditorConfiguration.GroupNameDraft) async {
      do {
        let store = ModifierRemapping.LayerDocumentStore.self
        let url = store.defaultURL()
        let snapshot = try store.load(from: url)
        guard let mapping = snapshot.document.mapping else {
          importError = "No saved momentary layer was found."
          return
        }

        let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
        try await configuration.saveRevision(draft.snapshot, while: {
          configuration.matches(draft) && (try? store.load(from: url)) == snapshot
        }, update: { file in
          try file.importHeldKeyBindings(
            source: mapping.sourceKeyCode,
            bindings: mapping.bindings.map { ($0.sourceKeyCode, $0.targetKeyCode) },
            enabled: mapping.isEnabled,
            in: (draft.configurationID, group.id),
            layout: layout,
          )
        })
      } catch { importError = error.localizedDescription }
    }
  }
}
