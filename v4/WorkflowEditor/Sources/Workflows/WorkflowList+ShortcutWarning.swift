import SwiftUI

@Injectable
struct ShortcutWarning: View {
  let status: ShortcutStatus

  var content: some View {
    Text(status.message)
      .font(.caption2)
      .foregroundStyle(.primary)
      .lineLimit(1)
      .padding(\.small)
      .background(.orange)
      .cornerRadius()
      .help(status.message)
  }
}
