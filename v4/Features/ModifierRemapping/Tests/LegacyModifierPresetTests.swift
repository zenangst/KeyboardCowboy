import Carbon
import Foundation
import ModifierRemappingFeature
import Testing

private typealias Document = ModifierRemapping.Document

@Test func `legacy modifier rules round trip together without enabling`() throws {
  var escape = Document.legacyEscape
  let tab = Document.WorkflowHold()
  let data = try JSONEncoder().encode(Document(mapping: escape, workflowHold: tab))
  let saved = try ModifierRemapping.DocumentStore.parse(data)
  #expect(saved.workflowHold == tab && !tab.isEnabled)
  #expect(saved.mapping == escape && escape.enabledRule == nil)
  #expect(Set(tab.sourceFlags).count == 9)
  #expect(Set(escape.sourceFlags ?? []).count == 8)
  #expect(!tab.sourceFlags.contains(CGEventFlags.maskNonCoalesced.union(.maskSecondaryFn).rawValue))
  escape.isEnabled = true
  let rule = try #require(escape.enabledRule)
  #expect(rule.holdDuration == .milliseconds(115))
  #expect(rule.tapDuration == .milliseconds(125))
  var session = ModifierRemapping.Session(rule: rule)
  let down = ModifierRemapping.Event(keyCode: rule.source.keyCode, phase: .down)
  let up = ModifierRemapping.Event(keyCode: rule.source.keyCode, phase: .up)
  _ = session.receive(down, at: .zero)
  #expect(session.receive(up, at: .milliseconds(125)).output == [down, up])
  _ = session.receive(down, at: .seconds(1))
  #expect(session.advance(to: .milliseconds(1115)).first?.phase == .down)
  #expect(session.receive(up, at: .milliseconds(1120)).output == [.init(
    keyCode: rule.holdModifier.keyCode,
    phase: .up,
  )])
}

@Test func `fn translation is one lookup and only adds numeric pad for the output`() throws {
  let rule = Document.WorkflowHold()
  #expect(rule.functionTranslations.count == 31)
  for (source, destination) in rule.functionTranslations {
    #expect(try rule.decorated(keyCode: #require(UInt16(source)), flags: []).keyCode == destination)
  }
  #expect(rule.decorated(keyCode: 96, flags: []).keyCode == kVK_ANSI_A)
  #expect(rule.decorated(keyCode: 71, flags: []).keyCode == kVK_ANSI_A)
  #expect(rule.decorated(keyCode: 36, flags: []).flags == [.maskNumericPad, .maskSecondaryFn])
  #expect(rule.decorated(keyCode: 124, flags: .maskNumericPad).flags == [.maskNumericPad, .maskSecondaryFn])
  #expect(rule.decorated(keyCode: 124, flags: []).flags == .maskSecondaryFn)
}
