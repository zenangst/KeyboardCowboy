import Carbon
import ModifierRemappingFeature
import Testing

private typealias Remap = ModifierRemapping

@Test func `overlapping pending keys emit earlier tap in typing order`() throws {
  let a = UInt16(kVK_ANSI_A)
  let s = UInt16(kVK_ANSI_S)
  let f = UInt16(kVK_ANSI_F)
  let rules = try [
    #require(Remap.Rule(source: .keyCode(a), tapKeyCode: a, holdModifier: .leftControl,
                        holdDuration: .milliseconds(200))),
    #require(Remap.Rule(source: .keyCode(s), tapKeyCode: s, holdModifier: .leftOption,
                        holdDuration: .milliseconds(200))),
  ]
  var session = Remap.MultiSession(rules: rules)
  #expect(!session.receive(.init(keyCode: a, phase: .down), at: .zero).forwardsInput)
  let rolled = session.receive(.init(keyCode: s, phase: .down), at: .milliseconds(30))
  #expect(rolled.output == [.init(keyCode: a, phase: .down), .init(keyCode: a, phase: .up)])
  #expect(!rolled.forwardsInput)
  #expect(session.receive(.init(keyCode: s, phase: .up), at: .milliseconds(50)).output
    == [.init(keyCode: s, phase: .down), .init(keyCode: s, phase: .up)])

  _ = session.receive(.init(keyCode: s, phase: .down), at: .seconds(1))
  #expect(session.receive(.init(keyCode: f, phase: .down), at: .seconds(1) + .milliseconds(20)).output
    == [.init(keyCode: s, phase: .down), .init(keyCode: s, phase: .up)])
}

@Test func `reverse roll and third key keep pending taps in physical press order`() throws {
  let a = UInt16(kVK_ANSI_A)
  let s = UInt16(kVK_ANSI_S)
  let f = UInt16(kVK_ANSI_F)
  let rules = try [
    #require(Remap.Rule(source: .keyCode(a), tapKeyCode: a, holdModifier: .leftControl,
                        holdDuration: .milliseconds(200))),
    #require(Remap.Rule(source: .keyCode(s), tapKeyCode: s, holdModifier: .function,
                        holdDuration: .milliseconds(200))),
  ]
  var session = Remap.MultiSession(rules: rules)
  _ = session.receive(.init(keyCode: s, phase: .down), at: .zero)
  let reverseRoll = session.receive(.init(keyCode: a, phase: .down), at: .milliseconds(20))
  #expect(reverseRoll.output == [.init(keyCode: s, phase: .down), .init(keyCode: s, phase: .up)])
  let thirdKey = session.receive(.init(keyCode: f, phase: .down), at: .milliseconds(40))
  #expect(thirdKey.output == [.init(keyCode: a, phase: .down), .init(keyCode: a, phase: .up)])
  #expect(thirdKey.forwardsInput)
}

@Test func `overlapping holds with the same modifier emit one balanced pair`() throws {
  let a = UInt16(kVK_ANSI_A)
  let s = UInt16(kVK_ANSI_S)
  let control = UInt16(kVK_Control)
  let rules = try [
    #require(Remap.Rule(source: .keyCode(a), tapKeyCode: a, holdModifier: .leftControl,
                        holdDuration: .milliseconds(100))),
    #require(Remap.Rule(source: .keyCode(s), tapKeyCode: s, holdModifier: .leftControl,
                        holdDuration: .milliseconds(100))),
  ]
  var session = Remap.MultiSession(rules: rules)
  _ = session.receive(.init(keyCode: a, phase: .down), at: .zero)
  #expect(session.advance(to: .milliseconds(100)) == [.init(keyCode: control, phase: .down)])
  _ = session.receive(.init(keyCode: s, phase: .down), at: .milliseconds(150))
  #expect(session.advance(to: .milliseconds(250)).isEmpty)
  #expect(session.receive(.init(keyCode: a, phase: .up), at: .milliseconds(260)).output.isEmpty)
  #expect(session.receive(.init(keyCode: s, phase: .up), at: .milliseconds(270)).output
    == [.init(keyCode: control, phase: .up)])
}

@Test func `reset balances shared and distinct held modifiers in reverse acquisition order`() throws {
  let a = UInt16(kVK_ANSI_A)
  let s = UInt16(kVK_ANSI_S)
  let control = UInt16(kVK_Control)
  let function = UInt16(kVK_Function)
  let rules = try [
    #require(Remap.Rule(source: .keyCode(a), tapKeyCode: a, holdModifier: .leftControl,
                        holdDuration: .milliseconds(100))),
    #require(Remap.Rule(source: .keyCode(s), tapKeyCode: s, holdModifier: .leftControl,
                        holdDuration: .milliseconds(100))),
  ]
  var session = Remap.MultiSession(rules: rules)
  _ = session.receive(.init(keyCode: a, phase: .down), at: .zero)
  #expect(session.advance(to: .milliseconds(100)) == [.init(keyCode: control, phase: .down)])
  _ = session.receive(.init(keyCode: s, phase: .down), at: .milliseconds(150))
  #expect(session.advance(to: .milliseconds(250)).isEmpty)
  #expect(session.reset() == [.init(keyCode: control, phase: .up)])

  let distinctRules = try [
    #require(Remap.Rule(source: .keyCode(a), tapKeyCode: a, holdModifier: .leftControl,
                        holdDuration: .milliseconds(100))),
    #require(Remap.Rule(source: .keyCode(s), tapKeyCode: s, holdModifier: .function,
                        holdDuration: .milliseconds(100))),
  ]
  var distinct = Remap.MultiSession(rules: distinctRules)
  _ = distinct.receive(.init(keyCode: a, phase: .down), at: .zero)
  #expect(distinct.advance(to: .milliseconds(100)) == [.init(keyCode: control, phase: .down)])
  _ = distinct.receive(.init(keyCode: s, phase: .down), at: .milliseconds(150))
  #expect(distinct.advance(to: .milliseconds(250)) == [.init(keyCode: function, phase: .down)])
  #expect(distinct.reset() == [
    .init(keyCode: function, phase: .up),
    .init(keyCode: control, phase: .up),
  ])
}

@Test func `deadline commits hold and reset cleans it`() throws {
  let a = UInt16(kVK_ANSI_A)
  let rule = try #require(Remap.Rule(source: .keyCode(a), tapKeyCode: UInt16(kVK_Tab),
                                     holdModifier: .function, holdDuration: .milliseconds(100)))
  var session = Remap.MultiSession(rules: [rule])
  _ = session.receive(.init(keyCode: a, phase: .down), at: .zero)
  #expect(session.holdDeadlines[a] == .milliseconds(100))
  #expect(session.advance(to: .milliseconds(100)) == [.init(keyCode: UInt16(kVK_Function), phase: .down)])
  #expect(session.reset() == [.init(keyCode: UInt16(kVK_Function), phase: .up)])
}
