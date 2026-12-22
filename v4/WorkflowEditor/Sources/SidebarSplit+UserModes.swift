import Configuration
import KeyCodeSystem
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct UserModes: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?

    var content: some View {
      if let selected = configuration.selectedConfiguration {
        let file = configuration.document?.file
        let modes = file?.configuredKeyboardModes(in: selected.id) ?? []
        VStack(spacing: 6) {
          Label("Keyboard Sets")
            .accessibilityAddTraits(.isHeader)
          if modes.isEmpty {
            Text("No keyboard sets configured.")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            Text(
              file?.requiresActivationReview == true
                ? "Read-only · Pending activation review"
                : "Read-only · Active keyboard set not shown",
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          }
          ForEach(modes) { mode in
            DisclosureGroup {
              VStack(spacing: 6) {
                ForEach(mode.bindings, content: bindingRow)
              }
            } label: {
              Text(mode.id)
                .font(.subheadline.weight(.semibold))
            }
          }
          if selected.userModes != nil || selected.groups.contains(where: { $0.userModes != nil }) {
            Text("Loading a session mode does not enable it.")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else if file == nil {
            Text("Legacy configurations do not supply v4 keyboard sets.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .onAppear { layout = try? KeyCodeSystem.Layout.current() }
        .onReceive(
          DistributedNotificationCenter.default()
            .publisher(for: EditorShortcutBadge.inputSourceChanged),
        ) { _ in
          layout = try? KeyCodeSystem.Layout.current()
        }
      }
    }

    private func bindingRow(_ binding: ConfigurationFile.KeyboardMode.Binding) -> some View {
      VStack(spacing: 2) {
        Text(binding.workflowName)
          .font(.callout)
        Text(binding.groupName)
          .font(.caption)
          .foregroundStyle(.secondary)
        EditorShortcutBadge(activation: binding.chord, layout: layout)
        Text(scope(of: binding))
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

    private func scope(of binding: ConfigurationFile.KeyboardMode.Binding) -> String {
      if let bundle = binding.chord.bundleIdentifier { return bundle }

      let exclusions = binding.excludedBundleIdentifiers ?? []
      return exclusions.isEmpty ? "All apps" : "All apps except \(exclusions.sorted().joined(separator: ", "))"
    }
  }
}
