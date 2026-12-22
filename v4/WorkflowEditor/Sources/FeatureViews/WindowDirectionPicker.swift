import Commands
import SwiftUI

extension WindowManagementFields {
  @Injectable
  struct WindowDirectionPicker: View {
    private static let directions: [Direction] = [
      .topLeading, .top, .topTrailing, .leading, .trailing, .bottomLeading, .bottom, .bottomTrailing,
    ]
    let label: LocalizedStringResource
    @Binding var direction: Direction

    var content: some View {
      Picker(selection: $direction) {
        ForEach(Self.directions, id: \.self) { direction in
          Text(direction.windowManagementLabel).tag(direction)
        }
      } label: {
        Text(label)
      }
      .pickerStyle(.menu)
    }
  }
}
