import SwiftUI

extension SidebarSplit {
  struct Toolbar: ToolbarContent {
    let addGroup: () -> Void

    var body: some ToolbarContent {
      ToolbarItem {
        AddGroup(action: addGroup)
      }
    }
  }
}
