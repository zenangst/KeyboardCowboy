import SwiftUI

extension SidebarSplit {
  @Injectable
  struct GroupIconPicker: View {
    @Brand private var brand
    @Binding var symbol: String
    @State private var presented = false

    static let symbols = [
      "app", "app.connected.to.app.below.fill", "app.dashed", "applescript", "aqi.medium", "archivebox",
      "arrow.trianglehead.turn.up.right.diamond", "autostartstop", "bolt", "book", "bookmark", "calendar",
      "checkmark.seal", "cloud", "flame", "flowchart", "folder", "gearshape", "keyboard", "laptopcomputer",
      "link", "macwindow", "map", "message", "music.note", "pencil.tip", "rainbow", "safari", "sparkles",
      "star", "swirl.circle.righthalf.filled", "tag", "terminal", "touchid",
    ]

    var content: some View {
      Button("Choose Icon…") { presented.toggle() }
        .popover(isPresented: $presented) {
          let size = brand.groupRowHeight
          LazyVGrid(columns: Array(repeating: GridItem(.fixed(size)), count: 5)) {
            ForEach(Self.symbols, id: \.self) { icon in
              Button {
                symbol = icon
                presented = false
              } label: {
                Image(systemName: icon)
                  .frame(width: size, height: size)
                  .background(symbol == icon ? Color.accentColor : .clear, in: Circle())
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .help(icon)
              .accessibilityLabel(Text(icon.replacingOccurrences(of: ".", with: " ")))
              .accessibilityAddTraits(symbol == icon ? .isSelected : [])
            }
          }
          .padding(\.extraLarge)
          .fixedSize()
        }
    }
  }
}
