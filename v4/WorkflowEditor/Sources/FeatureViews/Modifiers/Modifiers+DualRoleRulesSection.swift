import Carbon
import KeyCodeSystem
import ModifierRemappingFeature
import SwiftUI

struct DualRoleRulesSection: View {
  private typealias Rule = ModifierRemapping.Document.DualRoleRule
  private typealias Modifier = ModifierRemapping.Modifier

  @Binding private var rules: [Rule]
  let layout: KeyCodeSystem.Layout?

  init(rules: Binding<[ModifierRemapping.Document.DualRoleRule]>, layout: KeyCodeSystem.Layout?) {
    _rules = rules
    self.layout = layout
  }

  var body: some View {
    Section("Physical key remaps") {
      ForEach(Array(rules.enumerated()), id: \.element.sourceKeyCode) { item in
        let (index, rule) = item
        VStack(alignment: .leading, spacing: 8) {
          Toggle("Enable \(name(for: rule.sourceKeyCode))", isOn: binding(at: index, keyPath: \.isEnabled))
          PhysicalKeyRecorder(keyCode: rule.sourceKeyCode, layout: layout, title: "Source key") { code in
            updateRule(at: index) { $0.sourceKeyCode = code }
          }
          PhysicalKeyRecorder(keyCode: rule.tapKeyCode, layout: layout, title: "Tap output key") { code in
            updateRule(at: index) { $0.tapKeyCode = code }
          }
          Picker("Hold modifier", selection: binding(at: index, keyPath: \.holdModifier)) {
            ForEach(Modifier.allCases, id: \.self) { modifier in
              Text(name(for: modifier.keyCode)).tag(modifier)
            }
          }
          TextField("Hold threshold (ms)", value: binding(at: index, keyPath: \.holdMilliseconds), format: .number)
          Button("Remove Rule", role: .destructive) { rules.remove(at: index) }
        }
        .padding(.vertical, 4)
      }
      Button("Add Physical Key Rule") {
        guard let source = availableSourceCode else { return }

        rules.append(
          .init(
            sourceKeyCode: source,
            tapKeyCode: source,
            holdModifier: rules.isEmpty ? .leftControl : .function,
            holdMilliseconds: 200,
          ),
        )
      }
      .disabled(availableSourceCode == nil)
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

  private func updateRule(at index: Int, _ update: (inout Rule) -> Void) {
    update(&rules[index])
  }

  private func name(for code: UInt16) -> String {
    ModifierKeyboardDiagram.accessibleName(for: code, layout: layout)
  }

  private var availableSourceCode: UInt16? {
    let choices = [UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_S), UInt16(kVK_ANSI_D), UInt16(kVK_ANSI_F)]
      + KeyCodeSystem.KeyboardGeometry.ansi.keys.map(\.id)
    let used = Set(rules.map(\.sourceKeyCode))
    return choices.first { !used.contains($0) }
  }
}
