import ShortcutsFeature
import SwiftUI

@Injectable
struct RunShortcutFields: View {
  @Binding var identifier: String
  @Binding var variableName: String
  let savedIdentifier: String
  let initialFocus: CommandEditorFocus

  @State private var entries: [Shortcuts.Entry]?
  @State private var listingFailed = false

  var content: some View {
    let savedID = UUID(uuidString: savedIdentifier)
    Picker("Shortcut", selection: $identifier) {
      if savedIdentifier.isEmpty {
        Text("Choose a Shortcut").tag("")
      } else if entries?.contains(where: { $0.id == savedID }) != true {
        if savedID == nil {
          Text("Saved legacy name: \(savedIdentifier)").tag(savedIdentifier)
        } else if entries == nil {
          Text("Saved shortcut: \(savedIdentifier)").tag(savedIdentifier)
        } else {
          Text("Unresolved shortcut: \(savedIdentifier)").tag(savedIdentifier)
        }
      }
      ForEach(entries ?? []) { entry in
        Text("\(entry.name) (\(entry.id.uuidString))").tag(entry.id == savedID ? savedIdentifier : entry.id.uuidString)
      }
    }
    .pickerStyle(.menu)
    if WorkflowEditorMain.isPrivateAcceptance {
      Text("Installed shortcuts are not queried in the Private Editor.").font(.caption).foregroundStyle(.secondary)
    } else if listingFailed {
      Text("Could not load installed shortcuts.").font(.caption).foregroundStyle(.secondary)
    } else if entries == nil {
      Text("Loading shortcuts…").font(.caption).foregroundStyle(.secondary)
    } else if entries?.isEmpty == true {
      Text("No installed shortcuts found.").font(.caption).foregroundStyle(.secondary)
    }
    TextField("Output Variable (Optional)", text: $variableName)
      .focused(initialFocus, equals: .editor)
      .help("Enter a name without the $ prefix. Use $name in later commands that support variables.")
    Text("Manual only · Run this workflow from the CLI.")
      .font(.caption)
      .foregroundStyle(.secondary)
      .task {
        guard !WorkflowEditorMain.isPrivateAcceptance else { return }

        do {
          entries = try await Shortcuts.Catalog().refresh()
        } catch {
          listingFailed = true
        }
      }
  }
}
