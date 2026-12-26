import Carbon
import KeyCodeSystem
import ModifierRemappingFeature
import Testing
@testable import WorkflowEditor

struct ModifierKeyboardMappingTests {
  @Test(arguments: [KeyCodeSystem.KeyboardGeometry.ansi, .iso, .jis])
  func `keyboard marks escape tab and physical remaps in each layout`(
    geometry: KeyCodeSystem.KeyboardGeometry,
  ) throws {
    var tab = ModifierRemapping.Document.WorkflowHold()
    tab.isEnabled = true
    let letters = [kVK_ANSI_W, kVK_ANSI_A, kVK_ANSI_S].map(UInt16.init)
    let document = ModifierRemapping.Document(
      mapping: ModifierRemapping.Document.legacyEscape,
      workflowHold: tab,
      dualRoleRules: letters.map { key in
        .init(
          isEnabled: key != UInt16(kVK_ANSI_S),
          sourceKeyCode: key,
          tapKeyCode: key,
          holdModifier: .leftControl,
          holdMilliseconds: 350,
        )
      },
    )

    let mappings = ModifierKeyboardDiagram.mappings(for: document)

    #expect(Set(mappings.keys) == Set(letters + [UInt16(kVK_Escape), UInt16(kVK_Tab)]))
    #expect(Set(mappings.keys).isSubset(of: Set(geometry.keys.map(\.id))))
    let escapeMapping = try #require(mappings[UInt16(kVK_Escape)])
    #expect(escapeMapping.accessibilityDescription(layout: nil) == "Tap Escape, hold Left Control, disabled")
    #expect(mappings[UInt16(kVK_Tab)]?.accessibilityDescription(layout: nil) == "Tap Tab, hold Fn, enabled")
    for key in letters {
      #expect(mappings[key] == .init(tap: key, hold: UInt16(kVK_Control), isEnabled: key != UInt16(kVK_ANSI_S)))
    }
  }

  @Test func `mapping projection retains configured keys beyond the compact keyboard`() {
    let source = UInt16(kVK_F13)
    let rule = ModifierRemapping.Document.DualRoleRule(
      sourceKeyCode: source,
      tapKeyCode: UInt16(kVK_Return),
      holdModifier: .rightOption,
      holdMilliseconds: 200,
    )
    let mappings = ModifierKeyboardDiagram.mappings(for: .init(dualRoleRules: [rule]))

    #expect(!KeyCodeSystem.KeyboardGeometry.ansi.keys.contains { $0.id == source })
    #expect(mappings[source]?.accessibilityDescription(layout: nil) == "Tap Return, hold Right Option, disabled")
    #expect(ModifierKeyboardDiagram.mappings(for: .init()).isEmpty)
  }
}
