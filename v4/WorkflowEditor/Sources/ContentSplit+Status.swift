import SwiftUI

extension ContentSplit {
  @Injectable
  struct Status: View {
    let text: String

    var content: some View {
      Text(text)
        .font(.caption2)
        .foregroundStyle(.primary)
        .lineLimit(1)
        .padding(\.small)
        .background(.orange)
        .cornerRadius()
        .help(text)
    }
  }
}
