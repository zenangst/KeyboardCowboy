import ApplicationCatalog
import Commands
import SwiftUI

@Injectable
struct WindowTidyFields: View {
  struct Item: Identifiable {
    let id = UUID()
    var application: ApplicationCatalog.Application?
    var tiling: Command.WindowTiling.Kind = .left

    init(rule: Command.WindowTidy.Rule? = nil) {
      if let rule {
        application = .init(bundleIdentifier: rule.bundleIdentifier, bundleName: "", path: "")
        tiling = rule.tiling
      }
    }

    var rule: Command.WindowTidy.Rule {
      .init(bundleIdentifier: application?.bundleIdentifier ?? "", tiling: tiling)
    }
  }

  @Binding var items: [Item]
  let initialFocus: CommandEditorFocus

  var content: some View {
    VStack(alignment: .leading, spacing: \.large) {
      if items.isEmpty {
        Text("No app-specific rules").font(.caption).foregroundStyle(.secondary)
      }
      ForEach($items) { $item in
        VStack(alignment: .leading, spacing: \.medium) {
          AppTargetPicker(
            application: $item.application, mode: .required,
            initialFocus: item.id == items.first?.id ? initialFocus : nil,
          )
          WindowTilingFields(kind: $item.tiling, actions: Command.WindowTidy.Rule.supportedTilings)
          Button("Remove Rule", role: .destructive) {
            let id = item.id
            items.removeAll { $0.id == id }
          }
          .accessibilityLabel("Remove rule for \(item.application?.bundleIdentifier ?? "unselected application")")
        }
        Divider()
      }
      Button("Add App Rule") { items.append(.init()) }
        .commandEditorFocus(initialFocus, when: items.isEmpty)
    }
  }
}
