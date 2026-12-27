import KeyboardTriggers
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  struct SavedShortcutInspector: View {
    let binding: KeyboardTriggers.Binding
    @State private var isPresented = false

    var body: some View {
      let inputChanges = DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)
      Button("Inspect using layout…") { isPresented = true }
        .popover(isPresented: $isPresented) {
          LayoutInspection(binding: binding)
        }
        .onReceive(inputChanges) { _ in
          isPresented = false
        }
    }
  }
}

private struct LayoutInspection: View {
  let binding: KeyboardTriggers.Binding
  @State private var sources: [String] = []
  @State private var filter = ""
  @State private var selection: String?
  @State private var inspection: SavedShortcutInspection?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Choose a source layout to see where the saved keys are. Your active layout stays unchanged.")
        .fixedSize(horizontal: false, vertical: true)
      TextField("Filter layouts", text: $filter)
      List(sources.filter { filter.isEmpty || $0.localizedStandardContains(filter) }, id: \.self) { id in
        Button(title(id)) { inspect(id) }
          .accessibilityAddTraits(selection == id ? .isSelected : [])
      }
      .frame(height: 180)
      if sources.isEmpty {
        Text("No installed keyboard layouts are available.")
      }
      if let selection {
        Text(title(selection)).font(.headline)
        if let inspection {
          Text(inspection.steps.map(description).joined(separator: "\n"))
            .textSelection(.enabled)
        } else {
          Text("This layout cannot resolve the complete saved shortcut.")
        }
      }
    }
    .padding()
    .frame(width: 360)
    .onAppear { sources = Array(Set(KeyCodeSystem.Layout.availableLayoutIDs)).sorted() }
  }

  private func inspect(_ id: String) {
    selection = id
    let layout = try? KeyCodeSystem.Layout(inputSourceID: id).legacyShortcutLookup()
    inspection = layout.flatMap { SavedShortcutInspection.resolve(binding, layout: $0) }
  }

  private func title(_ id: String) -> String {
    let prefix = "com.apple.keylayout."
    return id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id
  }

  private func description(_ step: SavedShortcutInspection.Step) -> String {
    switch step {
    case .anyKey:
      String(localized: "Any Key")
    case let .chord(key, code, modifiers):
      (modifiers.map(modifierName) + [String(localized: "\(key) (physical key code \(code))")])
        .joined(separator: " + ")
    }
  }

  private func modifierName(_ modifier: KeyboardTriggers.Modifier) -> String {
    switch modifier {
    case .leftCommand: String(localized: "Left Command")
    case .rightCommand: String(localized: "Right Command")
    case .leftShift: String(localized: "Left Shift")
    case .rightShift: String(localized: "Right Shift")
    case .leftOption: String(localized: "Left Option")
    case .rightOption: String(localized: "Right Option")
    case .leftControl: String(localized: "Left Control")
    case .rightControl: String(localized: "Right Control")
    case .function: String(localized: "Fn")
    case .capsLock: String(localized: "Caps Lock")
    }
  }
}
