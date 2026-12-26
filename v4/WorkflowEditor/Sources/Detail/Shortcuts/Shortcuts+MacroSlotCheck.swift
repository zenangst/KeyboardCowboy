import Configuration
import KeyCodeSystem
import SwiftUI

@Injectable
struct MacroSlotCheck: View {
  typealias Modifier = ConfigurationFile.MacroSlotModifier
  let file: ConfigurationFile
  @Environment(\.dismiss) private var dismiss
  @State private var bundle = ""
  @State private var key = ""
  @State private var modifiers = Set<Modifier>()
  @State private var result: ConfigurationFile.MacroSlotPreview?
  @State private var failed = false

  var content: some View {
    VStack(alignment: .leading, spacing: \.sectionGap) {
      Text("Check Macro Slot").font(.headline)
      Text("Check saved shortcuts, including inactive and mode-dependent claims. No keys are recorded or assigned.")
      TextField("App bundle ID", text: $bundle)
      TextField("Key label on current layout", text: $key)
      LazyVGrid(columns: [.init(), .init()], alignment: .leading) {
        ForEach(Modifier.allCases, id: \.self) { modifier in
          Toggle(modifier.previewLabel, isOn: Binding(get: { modifiers.contains(modifier) }, set: { selected in
            if selected { modifiers.insert(modifier) } else { modifiers.remove(modifier) }
          }))
        }
      }
      if let result {
        Text("Key code \(result.keyCode) · \(result.claims.count) matching claims")
        if !result.unresolvedIDs.isEmpty {
          Text("\(result.unresolvedIDs.count) shortcuts could not be checked. Results are incomplete.")
            .foregroundStyle(.orange)
        }
        List(result.claims.indices, id: \.self) { index in
          let claim = result.claims[index]
          Text(
            "\(EditorCommandKindLabel.displayPath(for: claim.name)) · " +
              EditorCommandKindLabel.label(for: claim.kind),
          )
          .textSelection(.enabled)
        }.frame(height: 150)
      } else if failed {
        Text("Check the bundle ID, key label and current keyboard layout.").foregroundStyle(.orange)
      }
      HStack {
        Spacer()
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Check") {
          result = (try? KeyCodeSystem.Layout.ShortcutLookup.current()).flatMap {
            file.previewMacroSlot(key: key, modifiers: Array(modifiers), bundleIdentifier: bundle, layout: $0)
          }
          failed = result == nil
        }.disabled(bundle.isEmpty || key.isEmpty)
      }
    }
    .padding(\.sheetInset)
    .frame(width: 440)
    .onChange(of: key) { reset() }
    .onChange(of: bundle) { reset() }
    .onChange(of: modifiers) { reset() }
    .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
      reset()
    }
  }

  private func reset() {
    result = nil
    failed = false
  }
}
