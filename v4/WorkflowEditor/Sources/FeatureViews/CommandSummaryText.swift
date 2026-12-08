import SwiftUI

extension Text {
  func commandSummary(lines: Int = 2, label: Text? = nil) -> some View {
    let fullLabel = label ?? self
    return lineLimit(lines)
      .help(fullLabel)
      .accessibilityLabel(fullLabel)
  }
}
