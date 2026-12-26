import KeyCodeSystem
import ModifierRemappingFeature
import SwiftUI

struct DualRoleRulesSection: View {
  private typealias Rule = ModifierRemapping.Document.DualRoleRule
  private typealias Modifier = ModifierRemapping.Modifier

  @Binding private var rules: [Rule]
  @Binding private var selectedKey: UInt16
  @State private var rejectedSource: UInt16?
  let layout: KeyCodeSystem.Layout?
  let reservedSources: Set<UInt16>

  init(
    rules: Binding<[ModifierRemapping.Document.DualRoleRule]>,
    selectedKey: Binding<UInt16>,
    layout: KeyCodeSystem.Layout?,
    reservedSources: Set<UInt16>,
  ) {
    _rules = rules
    _selectedKey = selectedKey
    self.layout = layout
    self.reservedSources = reservedSources
  }

  var body: some View {
    if let index = rules.firstIndex(where: { $0.sourceKeyCode == selectedKey }) {
      VStack(alignment: .leading, spacing: 8) {
        Toggle("Enable this mapping", isOn: binding(at: index, keyPath: \.isEnabled))
        PhysicalKeyRecorder(keyCode: selectedKey, layout: layout, title: "Source key") { code in
          recordSource(code, at: index)
        }
        if let rejectedSource {
          Text("\(name(for: rejectedSource)) is reserved or already has a mapping.")
            .foregroundStyle(.red)
        }
        PhysicalKeyRecorder(keyCode: rules[index].tapKeyCode, layout: layout, title: "Tap output key") { code in
          rules[index].tapKeyCode = code
        }
        Picker("Hold modifier", selection: binding(at: index, keyPath: \.holdModifier)) {
          ForEach(Modifier.allCases, id: \.self) { modifier in
            Text(name(for: modifier.keyCode)).tag(modifier)
          }
        }
        TextField("Hold threshold (ms)", value: binding(at: index, keyPath: \.holdMilliseconds), format: .number)
        Button("Remove Mapping", role: .destructive) {
          rules.remove(at: index)
        }
      }
      .onChange(of: selectedKey) { rejectedSource = nil }
    }
  }

  private func binding<Value>(
    at index: Int,
    keyPath: WritableKeyPath<Rule, Value>,
  ) -> Binding<Value> {
    Binding(
      get: { rules[index][keyPath: keyPath] },
      set: { rules[index][keyPath: keyPath] = $0 },
    )
  }

  private func recordSource(_ code: UInt16, at index: Int) {
    guard code != selectedKey else {
      rejectedSource = nil
      return
    }
    guard code < 128, !reservedSources.contains(code), !rules.contains(where: { $0.sourceKeyCode == code }) else {
      rejectedSource = code
      return
    }

    rules[index].sourceKeyCode = code
    selectedKey = code
  }

  private func name(for code: UInt16) -> String {
    ModifierKeyboardDiagram.accessibleName(for: code, layout: layout)
  }
}
