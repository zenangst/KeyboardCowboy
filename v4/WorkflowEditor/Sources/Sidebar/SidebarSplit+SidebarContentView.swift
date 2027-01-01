import AppKit
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct SidebarContentView: View {
    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.brand) private var brand
    @State private var groupNameDraft: EditorConfiguration.GroupNameDraft?
    @State private var groupEditorWindow: NSWindow?
    let showsAddGroup: Bool

    var content: some View {
      VStack(spacing: \.none) {
        Configurations()
          .padding()
          .surface()
        Groups { group in
          configuration.selectGroup(group.id)
          guard let draft = configuration.renameGroupDraft() else { return }

          groupEditorWindow?.close()
          let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: brand.groupEditorWindowSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false,
          )
          window.isReleasedWhenClosed = false
          window.toolbarStyle = .unified
          window.title = "Edit Group"
          window.contentViewController = NSHostingController(
            rootView: GroupNameSheet(draft: draft, onClose: { [weak window] in window?.close() })
              .environment(configuration)
              .environment(\.brand, brand),
          )
          window.center()
          window.makeKeyAndOrderFront(nil)
          groupEditorWindow = window
          NSApp.activate(ignoringOtherApps: true)
        }
        .padding(.vertical)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .toolbar {
        if showsAddGroup {
          SidebarToolbar { groupNameDraft = configuration.addGroupDraft() }
        }
      }
      .sheet(item: $groupNameDraft) { GroupNameSheet(draft: $0) }
    }
  }
}
