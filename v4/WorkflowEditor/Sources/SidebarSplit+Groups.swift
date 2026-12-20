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

    var content: some View {
      VStack {
        HStack {
          Label("Groups")
        }

        VStack(spacing: \.none) {
          ContentList(configuration.selectedConfiguration?.groups) { group in
            groupRow(group)
          } noSource: {
            EmptyView()
          } empty: {
            Text("No groups").foregroundStyle(.secondary)
          }
        }
      }
      .alert(
        "Couldn’t import saved key bindings",
        isPresented: Binding(
          get: { importError != nil },
          set: { if !$0 { importError = nil } }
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

    private func groupRow(_ group: ConfigurationDocument.Group) -> some View {
      Button {
        configuration.selectGroup(group.id)
      } label: {
        let selected = group.id == configuration.selectedGroupID
        let stack = HStack {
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

          Menu(content: {
            Button(action: {
              renameGroup()
            }, label: {
              Text("Rename Group…")
            })
            if let draft = configuration.renameGroupDraft() {
              Button("Import Original Keyboard Triggers") {
                Task {
                  do {
                    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
                    try await configuration
                      .saveRevision(draft.snapshot, while: { configuration.matches(draft) }) { file in
                        try file.importOriginalKeyboardTriggers(in: group.id, layout: layout)
                      }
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
                            """
                          )
                        )
                    }
                    if !groups.scripts.isEmpty {
                      sections
                        .append(
                          String(
                            localized: """
                            After configuration approval, review keyboard access separately for scripts or Shortcuts \
                            in these groups:\n\(groups.scripts.joined(separator: "\n"))
                            """
                          )
                        )
                    }
                    if !sections.isEmpty { reviewMessage = sections.joined(separator: "\n\n") }
                  } catch { importError = error.localizedDescription }
                }
              }
            }
            if let draft = configuration.renameGroupDraft(), draft.snapshot.file?.migratedLayerSource == nil {
              Button("Import Saved Momentary Layer") {
                Task {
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
                    }) { file in
                      try file.importHeldKeyBindings(
                        source: mapping.sourceKeyCode,
                        bindings: mapping.bindings.map { ($0.sourceKeyCode, $0.targetKeyCode) },
                        enabled: mapping.isEnabled,
                        in: draft.configurationID,
                        groupID: group.id,
                        layout: layout
                      )
                    }
                  } catch { importError = error.localizedDescription }
                }
              }
            }
          }, label: {
            Image(systemName: "ellipsis.circle")
          })
          .contentShape(Rectangle())
          .disabled(!selected)
          .opacity(selected ? 1 : 0)
        }
        .padding(.horizontal, \.large)
        .frame(minHeight: 42)
        .contentShape(Rectangle())

        if selected {
          stack
            .background(.tint)
            .cornerRadius()
        } else {
          stack
        }
      }
      .tint(Color(hex: group.color).opacity(0.18))
      .buttonStyle(.plain)
    }
  }
}
