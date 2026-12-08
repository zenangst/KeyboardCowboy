import SwiftUI

extension SidebarSplit {
  @Injectable
  struct AddGroup: View {
    @Environment(EditorConfiguration.self) private var configuration
    let action: () -> Void

    var content: some View {
      Button(action: action) {
        SwiftUI.Label("Add Group", systemImage: "folder.badge.plus")
      }
      .labelStyle(.iconOnly)
      .help("Add Group")
      .disabled(!configuration.canAddGroup)
    }
  }
}
