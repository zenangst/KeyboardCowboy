import SwiftUI

extension SidebarSplit {
  struct SidebarToolbar: ToolbarContent {
    let addGroup: () -> Void

    var body: some ToolbarContent {
      ToolbarItem {
        AddGroup(action: addGroup)
      }
      .hideSharedBackground()
    }
  }
}

extension ToolbarContent {
  @ToolbarContentBuilder
  func hideSharedBackground() -> some ToolbarContent {
    if #available(macOS 26, *) {
      sharedBackgroundVisibility(.hidden)
    } else {
      self
    }
  }
}
