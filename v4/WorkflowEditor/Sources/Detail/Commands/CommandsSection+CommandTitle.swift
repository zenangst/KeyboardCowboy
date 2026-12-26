import Configuration
import SwiftUI

extension DetailSplit {
  @Injectable
  struct CommandTitle: View {
    let command: ConfigurationDocument.CommandRow

    var content: some View {
      VStack(alignment: .leading, spacing: \.compact) {
        Text(command.editorDisplayName).font(.subheadline.weight(.medium))
        if command.hasConflictingIdentity {
          Text("Conflicting command IDs. This workflow cannot run until repaired.")
            .font(.caption)
        }
        if !command.isEffectivelyEnabled {
          Text("Disabled").font(.caption).foregroundStyle(.secondary)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
