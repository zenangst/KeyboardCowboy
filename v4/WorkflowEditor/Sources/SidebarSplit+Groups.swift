import Configuration
import KeyCodeSystem
import ModifierRemappingFeature
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct Groups: View {
    @Environment(EditorConfiguration.self) private var configuration
    let renameGroup: () -> Void
    @State private var importError: String?
    @State private var reviewMessage: String?
    @State private var removal: EditorConfiguration.GroupNameDraft?
    @State private var editError: String?
    @State private var saving = false
    @FocusState private var listFocused: Bool

    var content: some View {
      let groups = configuration.selectedConfiguration?.groups ?? []
      let draft = configuration.addGroupDraft()
      VStack {
        Label("Groups").accessibilityAddTraits(.isHeader)
        ScrollViewReader { proxy in
          List {
            if groups.isEmpty, configuration.selectedConfiguration != nil {
              Text("No groups").foregroundStyle(.secondary).selectionDisabled()
            }
            ForEach(groups) { group in
              groupRow(group)
                .id(group.id)
                .selectionDisabled()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .moveDisabled(draft == nil || saving)
                .contextMenu {
                  if let draft {
                    groupActionItems(group, draft: draft)
                  }
                }
            }
            .onMove { offsets, destination in
              guard let draft, offsets.count == 1, let index = offsets.first, groups.indices.contains(index)
              else { return }

              let id = groups[index].id
              edit(draft) { try $0.moveGroup(id, in: draft.configurationID, toOffset: destination) }
            }
            UserModes().selectionDisabled().listRowSeparator(.hidden)
          }
          .listStyle(.plain)
          .contentMargins(.horizontal, 0, for: .scrollContent)
          .scrollContentBackground(.hidden)
          .focused($listFocused)
          .onKeyPress(keys: [.upArrow, .downArrow]) { key in
            guard let index = groups.firstIndex(where: { $0.id == configuration.selectedGroupID })
            else { return .ignored }

            let next = index + (key.key == .upArrow ? -1 : 1)
            guard groups.indices.contains(next) else { return .handled }

            configuration.selectGroup(groups[next].id)
            proxy.scrollTo(groups[next].id)
            return .handled
          }
        }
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

    private func select(_ group: ConfigurationDocument.Group) {
      listFocused = true
      configuration.selectGroup(group.id)
    }

    private func groupRow(_ group: ConfigurationDocument.Group) -> some View {
      let selected = group.id == configuration.selectedGroupID
      return HStack {
        HStack {
          RoundedRectangle(cornerRadius: 4)
            .fill(Color(hex: group.color))
            .overlay {
              Image(systemName: group.symbol)
                .resizable()
                .scaledToFit()
                .frame(width: 16)
                .bold()
            }
            .frame(width: 24, height: 24)

          Text(group.name)
            .fontWeight(selected ? .semibold : .regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .minimumScaleFactor(0.75)
            .allowsTightening(true)
            .lineLimit(1)
        }
        .frame(minHeight: 42)
        .contentShape(Rectangle())
        .onTapGesture { select(group) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { select(group) }
        .accessibilityAddTraits(selected ? .isSelected : [])

        if selected, let draft = configuration.addGroupDraft() {
          Menu {
            groupActionItems(group, draft: draft)
          } label: {
            SwiftUI.Label("Actions for \(group.name)", systemImage: "ellipsis.circle")
              .labelStyle(.iconOnly)
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
          .frame(width: 22, height: 22)
        }
      }
      .frame(minHeight: 42)
      .background {
        if selected {
          Color(hex: group.color).opacity(0.18).cornerRadius()
        }
      }
      .contentShape(Rectangle())
    }

    @ViewBuilder
    private func groupEdits(
      _ group: ConfigurationDocument.Group, draft: EditorConfiguration.GroupNameDraft,
    ) -> some View {
      Button("Duplicate Group") {
        let id = UUID().uuidString
        edit(draft, select: id) { try $0.duplicateGroup(group.id, in: draft.configurationID, withID: id) }
      }
      .disabled(saving)
      Button("Delete Group…", role: .destructive) {
        configuration.selectGroup(group.id)
        removal = .init(
          snapshot: draft.snapshot, configurationID: draft.configurationID, groupID: group.id, name: group.name,
        )
      }
      .disabled(saving)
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

    @ViewBuilder
    private func groupActionItems(
      _ group: ConfigurationDocument.Group, draft: EditorConfiguration.GroupNameDraft,
    ) -> some View {
      Button("Rename Group…") {
        configuration.selectGroup(group.id)
        renameGroup()
      }
      Button("Import Original Keyboard Triggers") {
        Task { await importTriggers(group, draft: draft) }
      }
      if draft.snapshot.file?.migratedLayerSource == nil {
        Button("Import Saved Momentary Layer") {
          Task { await importLayer(group, draft: draft) }
        }
      }
      Divider()
      groupEdits(group, draft: draft)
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
