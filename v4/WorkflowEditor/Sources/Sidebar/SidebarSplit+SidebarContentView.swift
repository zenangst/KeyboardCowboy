import SwiftUI

extension SidebarSplit {
  @Injectable
  struct SidebarContentView: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var groupNameDraft: EditorConfiguration.GroupNameDraft?

    var content: some View {
      VStack(spacing: \.none) {
        Configurations()
          .padding()
          .surface()
        Groups { groupNameDraft = configuration.renameGroupDraft() }
          .padding(.vertical)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .toolbar { SidebarToolbar { groupNameDraft = configuration.addGroupDraft() } }
      .sheet(item: $groupNameDraft) { GroupNameSheet(draft: $0) }
    }
  }
}
