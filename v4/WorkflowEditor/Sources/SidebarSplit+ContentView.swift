import SwiftUI

extension SidebarSplit {
  @Injectable
  struct ContentView: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var groupNameDraft: EditorConfiguration.GroupNameDraft?

    var content: some View {
      VStack(spacing: \.extraLarge) {
        Configurations()
        ScrollView {
          VStack(spacing: \.extraLarge) {
            Groups { groupNameDraft = configuration.renameGroupDraft() }
            UserModes()
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .surface()
      .padding()
      .frame(maxWidth: .infinity, alignment: .leading)
      .toolbar { Toolbar { groupNameDraft = configuration.addGroupDraft() } }
      .sheet(item: $groupNameDraft) { GroupNameSheet(draft: $0) }
    }
  }
}
