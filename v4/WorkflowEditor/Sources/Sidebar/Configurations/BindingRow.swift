import Configuration
import KeyCodeSystem
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct BindingRow: View {
    let binding: ConfigurationFile.KeyboardMode.Binding
    let layout: KeyCodeSystem.Layout?
    let scope: String

    var content: some View {
      VStack(spacing: \.compact) {
        Text(binding.workflowName)
          .font(.callout)
        Text(binding.groupName)
          .font(.caption)
          .foregroundStyle(.secondary)
        EditorShortcutBadge(activation: binding.chord, layout: layout)
        Text(scope)
          .font(.caption)
          .foregroundStyle(.secondary)
        if binding.excludedBundleIdentifiers == nil {
          Text("Unavailable in this configuration")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityElement(children: .combine)
    }
  }
}
