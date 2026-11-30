import SwiftUI

@Injectable
struct MainContentView: View {
  @State private var configuration = EditorConfiguration()

  var content: some View {
    NavigationSplitView(sidebar: {
      SidebarSplit.ContentView()
    }, content: {
      ContentSplit.ContentView()
    }, detail: {
      DetailSplit.ContentView()
    })
    .environment(configuration)
    .task { await configuration.watchConfigurationOverride() }
  }
}
