import SwiftUI

extension SidebarSplit {
  @Injectable
  struct GroupActions: View {
    let saving: Bool
    let canImportLayer: Bool
    let rename: () -> Void
    let importTriggers: () -> Void
    let importLayer: () -> Void
    let duplicate: () -> Void
    let delete: () -> Void

    var content: some View {
      Button("Rename Group…", action: rename)
      Button("Import Original Keyboard Triggers", action: importTriggers)
      if canImportLayer {
        Button("Import Saved Momentary Layer", action: importLayer)
      }
      Divider()
      Button("Duplicate Group", action: duplicate).disabled(saving)
      Button("Delete Group…", role: .destructive, action: delete).disabled(saving)
    }
  }
}
