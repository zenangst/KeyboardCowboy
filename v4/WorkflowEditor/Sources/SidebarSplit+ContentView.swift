import SwiftUI

extension SidebarSplit {
  @Injectable
  struct ContentView: View {
    var content: some View {
      VStack(spacing: \.extraLarge) {
        Configurations()
        ScrollView {
          VStack(spacing: \.extraLarge) {
            Groups()
            UserModes()
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .surface()
      .padding()
      .frame(maxWidth: .infinity, alignment: .leading)
      .toolbar { Toolbar() }
    }
  }
}
