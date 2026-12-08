import SwiftUI

extension SidebarSplit {
  @Injectable
  struct ContentView: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var groupNameDraft: EditorConfiguration.GroupNameDraft?

    var content: some View {
      VStack(spacing: \.none) {
        Configurations()
          .padding()
          .surface()
        ScrollView {
          VStack(spacing: \.extraLarge) {
            Groups { groupNameDraft = configuration.renameGroupDraft() }
            UserModes()
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding()
          .surface()
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .toolbar { Toolbar { groupNameDraft = configuration.addGroupDraft() } }
      .sheet(item: $groupNameDraft) { GroupNameSheet(draft: $0) }
    }
  }
}
