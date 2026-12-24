import Carbon
import Foundation
import ModifierRemappingFeature
import Testing

private typealias Remap = ModifierRemapping

@Test func `dual role document round trips enabled and disabled rules`() throws {
  let document = Remap.Document(dualRoleRules: [
    .init(isEnabled: true, sourceKeyCode: UInt16(kVK_ANSI_A), tapKeyCode: UInt16(kVK_Tab),
          holdModifier: .rightControl, holdMilliseconds: 175),
    .init(sourceKeyCode: UInt16(kVK_ANSI_S), tapKeyCode: UInt16(kVK_ANSI_S),
          holdModifier: .function, holdMilliseconds: 220),
  ])
  let encoder = JSONEncoder()
  let data = try encoder.encode(document)
  let decoded = try Remap.DocumentStore.parse(data)
  #expect(decoded == document)
  #expect(decoded.enabledDualRoleRules.count == 1)
  #expect(decoded.enabledDualRoleRules[0].source.keyCode == UInt16(kVK_ANSI_A))
  #expect(decoded.enabledDualRoleRules[0].holdModifier == .rightControl)
  #expect(decoded.dualRoleRulesAreValid)
}

@Test func `shortcut overrides default empty and round trip`() throws {
  let legacyRule = Data(
    #"{"isEnabled":false,"sourceKeyCode":0,"tapKeyCode":1,"holdModifier":"leftControl","holdMilliseconds":200}"#.utf8,
  )
  let decoded = try JSONDecoder().decode(Remap.Document.DualRoleRule.self, from: legacyRule)
  #expect(decoded.shortcutOverrides.isEmpty)

  let rule = Remap.Document.DualRoleRule(
    sourceKeyCode: UInt16(kVK_ANSI_A),
    tapKeyCode: UInt16(kVK_Tab),
    holdModifier: .rightControl,
    holdMilliseconds: 175,
  )
  #expect(rule.shortcutOverrides.isEmpty)

  let override = Remap.Document.DualRoleRule.ShortcutOverride(
    keyCode: UInt16(kVK_ANSI_C),
    outputKeyCode: UInt16(kVK_ANSI_V),
    modifiers: [.leftCommand, .rightShift],
  )
  let document = Remap.Document(dualRoleRules: [
    .init(
      isEnabled: true,
      sourceKeyCode: UInt16(kVK_ANSI_A),
      tapKeyCode: UInt16(kVK_Tab),
      holdModifier: .rightControl,
      holdMilliseconds: 175,
      shortcutOverrides: [override],
    ),
  ])
  let reloaded = try Remap.DocumentStore.parse(JSONEncoder().encode(document))
  #expect(reloaded == document)
  #expect(reloaded.enabledDualRoleRules.first?.shortcutOverrides == [override])
  #expect(reloaded.enabledDualRoleRules.first?.source.keyCode == UInt16(kVK_ANSI_A))
}

@Test func `shortcut overrides reject duplicate inputs invalid key codes and repeated modifiers`() throws {
  let duplicateInputs = [
    Remap.Document.DualRoleRule.ShortcutOverride(
      keyCode: UInt16(kVK_ANSI_H), outputKeyCode: UInt16(kVK_ANSI_J), modifiers: [.leftControl],
    ),
    Remap.Document.DualRoleRule.ShortcutOverride(
      keyCode: UInt16(kVK_ANSI_H), outputKeyCode: UInt16(kVK_ANSI_K), modifiers: [.function],
    ),
  ]
  let invalid = [
    Remap.Document.DualRoleRule.ShortcutOverride(
      keyCode: 128, outputKeyCode: UInt16(kVK_ANSI_J), modifiers: [],
    ),
    Remap.Document.DualRoleRule.ShortcutOverride(
      keyCode: UInt16(kVK_ANSI_H), outputKeyCode: UInt16(kVK_Control), modifiers: [],
    ),
    Remap.Document.DualRoleRule.ShortcutOverride(
      keyCode: UInt16(kVK_ANSI_H), outputKeyCode: UInt16(kVK_ANSI_J),
      modifiers: [.leftControl, .leftControl],
    ),
  ]
  for overrides in [duplicateInputs, invalid] {
    let document = Remap.Document(dualRoleRules: [
      .init(
        isEnabled: true,
        sourceKeyCode: UInt16(kVK_ANSI_A),
        tapKeyCode: UInt16(kVK_ANSI_A),
        holdModifier: .leftControl,
        holdMilliseconds: 200,
        shortcutOverrides: overrides,
      ),
    ])
    #expect(!document.dualRoleRulesAreValid)
    #expect(throws: Remap.DocumentStore.Failure.invalidMapping) {
      try Remap.DocumentStore.parse(JSONEncoder().encode(document))
    }
  }
}

@Test func `shortcut override decoder rejects unknown fields and unknown modifiers`() {
  #expect(throws: Remap.DocumentStore.Failure.unsupportedFields) {
    try Remap.DocumentStore.parse(Data(
      #"""
      {"schemaVersion":1,"dualRoleRules":[{"isEnabled":true,"sourceKeyCode":0,"tapKeyCode":0,
      "holdModifier":"leftControl","holdMilliseconds":200,"shortcutOverrides":[{"keyCode":4,
      "outputKeyCode":38,"modifiers":["function"],"future":true}]}]}
      """#
      .utf8,
    ))
  }
  #expect(throws: (any Error).self) {
    try Remap.DocumentStore.parse(Data(
      #"""
      {"schemaVersion":1,"dualRoleRules":[{"isEnabled":true,"sourceKeyCode":0,"tapKeyCode":0,
      "holdModifier":"leftControl","holdMilliseconds":200,"shortcutOverrides":[{"keyCode":4,
      "outputKeyCode":38,"modifiers":["unknown"]}]}]}
      """#
      .utf8,
    ))
  }
}

@Test func `A and S configuration exposes only enabled 100 millisecond rules`() {
  let document = Remap.Document(dualRoleRules: [
    .init(isEnabled: true, sourceKeyCode: UInt16(kVK_ANSI_A), tapKeyCode: UInt16(kVK_ANSI_A),
          holdModifier: .leftControl, holdMilliseconds: 100),
    .init(isEnabled: true, sourceKeyCode: UInt16(kVK_ANSI_S), tapKeyCode: UInt16(kVK_ANSI_S),
          holdModifier: .function, holdMilliseconds: 100),
  ])
  let session = Remap.MultiSession(rules: document.enabledDualRoleRules)
  #expect(session.rules.count == 2)
  #expect(session.rules.map(\.source.keyCode) == [UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_S)])
  #expect(session.rules.map(\.holdModifier) == [.leftControl, .function])
  #expect(session.rules.allSatisfy { $0.holdDuration == .milliseconds(100) })
}

@Test func `legacy documents stay disabled and preserve old fields`() throws {
  let data = Data(
    #"""
    {"schemaVersion":1,"mapping":{"isEnabled":false,"modifier":"leftControl","tapKeyCode":53,\#
    "holdMilliseconds":200}}
    """#
    .utf8,
  )
  let document = try Remap.DocumentStore.parse(data)
  #expect(document.dualRoleRules == nil)
  #expect(document.enabledDualRoleRules.isEmpty)
  #expect(try Remap.DocumentStore.parse(JSONEncoder().encode(document)) == document)
}

@Test func `empty and disabled collections remain canonical through store reload`() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let url = Remap.DocumentStore.defaultURL(homeDirectory: home)
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  let empty = try Remap.DocumentStore.load(from: url)
  let disabled = Remap.Document(dualRoleRules: [
    .init(sourceKeyCode: UInt16(kVK_ANSI_A), tapKeyCode: UInt16(kVK_ANSI_A),
          holdModifier: .leftControl, holdMilliseconds: 200),
  ])
  let saved = try Remap.DocumentStore.save(disabled, replacing: empty, at: url)
  let loaded = try Remap.DocumentStore.load(from: url)
  #expect(loaded == saved)
  #expect(loaded.document.enabledDualRoleRules.isEmpty)
  #expect(loaded.document.dualRoleRules?.allSatisfy { !$0.isEnabled } == true)
}

@Test(arguments: [
  [UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_A)],
  [UInt16(kVK_Tab), UInt16(kVK_ANSI_A)],
  [UInt16(kVK_Escape), UInt16(kVK_ANSI_A)],
])
func `dedicated and duplicate physical sources are rejected`(sources: [UInt16]) throws {
  let rules = sources.map {
    Remap.Document.DualRoleRule(isEnabled: true, sourceKeyCode: $0, tapKeyCode: UInt16(kVK_ANSI_B),
                                holdModifier: .leftControl, holdMilliseconds: 200)
  }
  let data = try JSONEncoder().encode(Remap.Document(dualRoleRules: rules))
  #expect(throws: Remap.DocumentStore.Failure.invalidMapping) {
    try Remap.DocumentStore.parse(data)
  }
}

@Test func `enabled legacy Escape and Tab sources conflict with new rules`() {
  let escapeMapping = Remap.Document.Mapping(
    isEnabled: true,
    source: .escape,
    tapKeyCode: UInt16(kVK_ANSI_A),
    holdModifier: .leftControl,
    holdMilliseconds: 200,
  )
  let doc = Remap.Document(mapping: escapeMapping, workflowHold: {
    var hold = Remap.Document.WorkflowHold()
    hold.isEnabled = true
    return hold
  }(), dualRoleRules: [
    .init(isEnabled: false, sourceKeyCode: UInt16(kVK_Escape), tapKeyCode: UInt16(kVK_ANSI_B),
          holdModifier: .leftShift, holdMilliseconds: 200),
  ])
  #expect(!doc.dualRoleRulesAreValid)
}

@Test(arguments: [
  (UInt16(kVK_ANSI_A), UInt16(kVK_Control), 200),
  (UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_B), 0),
  (UInt16(128), UInt16(kVK_ANSI_B), 200),
])
func `invalid source tap and threshold choices are rejected`(source: UInt16, tap: UInt16, hold: Int) {
  let document = Remap.Document(dualRoleRules: [
    .init(isEnabled: true, sourceKeyCode: source, tapKeyCode: tap, holdModifier: .leftControl,
          holdMilliseconds: hold),
  ])
  #expect(!document.dualRoleRulesAreValid)
}

@Test func `malformed and unknown rule fields are rejected`() {
  #expect(throws: (any Error).self) {
    try Remap.DocumentStore.parse(Data(#"{"schemaVersion":1,"dualRoleRules":[{"isEnabled":true}]}"#.utf8))
  }
  #expect(throws: Remap.DocumentStore.Failure.unsupportedFields) {
    try Remap.DocumentStore.parse(Data(
      #"""
      {"schemaVersion":1,"dualRoleRules":[{"isEnabled":false,"sourceKeyCode":0,"tapKeyCode":1,\#
      "holdModifier":"leftControl","holdMilliseconds":200,"future":true}]}
      """#
      .utf8,
    ))
  }
}
