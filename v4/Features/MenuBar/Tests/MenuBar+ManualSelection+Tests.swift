import Commands
import CoreGraphics
import Foundation
@testable import MenuBarFeature
import Testing

@Test func `manual command requires a target matching the saved application`() throws {
  let bundleIdentifier = "com.example.editor"
  let command = Command.MenuBar(
    application: .init(bundleIdentifier: bundleIdentifier, bundleName: "Editor", path: "/Applications/Editor.app"),
    tokens: [.menuItem(name: "File"), .menuItem(name: "Close")],
  )
  try MenuBar.validateManualCommand(command, bundleIdentifier: bundleIdentifier)
  #expect(throws: MenuBar.ManualSelectionError.savedApplicationDoesNotMatch) {
    try MenuBar.validateManualCommand(command, bundleIdentifier: "com.example.other")
  }
}

@Test(arguments: [
  MenuBar.Token.menuItem(name: ""),
  .menuItem(name: "  "),
  .menuItems(name: "Save", fallbackName: ""),
])
func `manual command rejects blank titles that could match unrelated items`(token: MenuBar.Token) {
  #expect(throws: MenuBar.ManualSelectionError.invalidTokenTitle) {
    try MenuBar.validateManualCommand(.init(tokens: [token]), bundleIdentifier: nil)
  }
}

@Test func `a saved command without an application allows the verified frontmost app`() throws {
  try MenuBar.validateManualCommand(
    .init(tokens: [.menuItem(name: "File"), .menuItems(name: "Save", fallbackName: "Save As")]),
    bundleIdentifier: nil,
  )
}

@Test(arguments: [
  (false, true, true),
  (true, false, true),
  (true, true, false),
])
func `manual selection rejects anything other than an enabled leaf menu item`(
  isMenuItem: Bool, isLeaf: Bool, isEnabled: Bool,
) {
  #expect(throws: MenuBar.ManualSelectionError.notSelectableMenuItem) {
    try MenuBar.pressManualItem(
      isMenuItem: isMenuItem, isLeaf: isLeaf, isEnabled: isEnabled,
      verifyTarget: {}, perform: { _ in Issue.record("Unexpected action") },
    )
  }
}

@Test(arguments: [
  MenuBar.ManualSelectionError.frontmostTargetChanged,
  .accessibilityRequired,
])
func `manual selection does not press if target verification fails`(error: MenuBar.ManualSelectionError) {
  #expect(throws: error) {
    try MenuBar.pressManualItem(
      isMenuItem: true, isLeaf: true, isEnabled: true,
      verifyTarget: { throw error }, perform: { _ in Issue.record("Unexpected action") },
    )
  }
}

@Test(arguments: [false, true])
func `manual selection presses once even when action fails`(failPress: Bool) throws {
  enum ActionFailure: Error { case noAcknowledgment }
  var events: [String] = []
  func select() throws {
    try MenuBar.pressManualItem(
      isMenuItem: true, isLeaf: true, isEnabled: true,
      verifyTarget: { events.append("verified") },
      perform: { action in
        guard case .press = action else { Issue.record("Expected AXPress"); return }

        events.append("pressed")
        if failPress { throw ActionFailure.noAcknowledgment }
      },
    )
  }
  if failPress {
    #expect(throws: ActionFailure.noAcknowledgment) { try select() }
  } else {
    try select()
  }
  #expect(events == ["verified", "pressed"])
}

@Test func `ordinary manual menu selection does not require a focused window`() throws {
  var appChecks = 0
  try MenuBar.verifySelectionTarget(
    verifyApplication: { appChecks += 1 }, expectedWindowID: nil,
    focusedWindowID: { Issue.record("Unexpected focused-window read"); return nil },
  )
  #expect(appChecks == 1)
}

@Test(arguments: [CGWindowID?.some(17), .some(18), nil])
func `pinned menu press requires the original focused window`(focusedWindowID: CGWindowID?) throws {
  var events: [String] = []
  func select() throws {
    try MenuBar.pressManualItem(
      isMenuItem: true, isLeaf: true, isEnabled: true,
      verifyTarget: {
        try MenuBar.verifySelectionTarget(
          verifyApplication: { events.append("app") }, expectedWindowID: 17,
          focusedWindowID: { events.append("window"); return focusedWindowID },
        )
      },
      perform: { action in
        guard case .press = action else { Issue.record("Expected AXPress"); return }

        events.append("press")
      },
    )
  }

  if focusedWindowID == 17 {
    try select()
    #expect(events == ["app", "window", "app", "press"])
  } else {
    #expect(throws: MenuBar.ManualSelectionError.focusedWindowChanged) { try select() }
    #expect(events == ["app", "window"])
  }
}

@Test(arguments: [false, true])
func `pinned menu verifies the same process before and after reading focused window`(changedDuringRead: Bool) {
  let target = MenuBar.ManualTarget(processIdentifier: .max, launchDate: Date(timeIntervalSince1970: 1))
  let replacement = MenuBar.ManualTarget(processIdentifier: .max, launchDate: Date(timeIntervalSince1970: 2))
  var frontmost = changedDuringRead ? target : replacement
  var windowReads = 0

  #expect(throws: MenuBar.ManualSelectionError.frontmostTargetChanged) {
    try MenuBar.pressManualItem(
      isMenuItem: true, isLeaf: true, isEnabled: true,
      verifyTarget: {
        try MenuBar.verifySelectionTarget(
          verifyApplication: { try target.verify(frontmost: frontmost) }, expectedWindowID: 17,
          focusedWindowID: {
            windowReads += 1
            frontmost = replacement
            return 17
          },
        )
      },
      perform: { _ in Issue.record("Unexpected action") },
    )
  }
  #expect(windowReads == (changedDuringRead ? 1 : 0))
}

@Test func `pinned menu propagates an AX window read failure without pressing or retrying`() {
  enum ReadFailure: Error { case cannotComplete }
  var windowReads = 0

  #expect(throws: ReadFailure.cannotComplete) {
    try MenuBar.pressManualItem(
      isMenuItem: true, isLeaf: true, isEnabled: true,
      verifyTarget: {
        try MenuBar.verifySelectionTarget(
          verifyApplication: {}, expectedWindowID: 17,
          focusedWindowID: {
            windowReads += 1
            throw ReadFailure.cannotComplete
          },
        )
      },
      perform: { _ in Issue.record("Unexpected action") },
    )
  }
  #expect(windowReads == 1)
}

@MainActor
@Test(arguments: [true, false])
func `manual named selection waits for the resolved process before pressing`(alreadyFrontmost: Bool) async throws {
  let fixture = NamedTargetFixture()
  fixture.frontmost = alreadyFrontmost ? fixture.target : fixture.other
  fixture.frontmostAfterSleep = fixture.target

  #expect(try await fixture.execute())
  #expect(fixture.events == (alreadyFrontmost ? [] : [.activate, .sleep]) + [.select, .press])
}

@MainActor
@Test(arguments: [0, 2])
func `manual named selection requires exactly one running match`(count: Int) async {
  let fixture = NamedTargetFixture()
  fixture.running = Array([fixture.target, fixture.other].prefix(count))
  await #expect(throws: MenuBar.ManualSelectionError.namedApplicationNotUniquelyRunning) {
    try await fixture.execute()
  }
  #expect(fixture.events.isEmpty)
}

@MainActor
@Test(arguments: [true, false])
func `manual named selection stops when activation fails or never brings the exact process forward`(
  activationAccepted: Bool,
) async {
  let fixture = NamedTargetFixture()
  fixture.activationAccepted = activationAccepted
  fixture.frontmostAfterSleep = fixture.reusedPID
  await #expect(throws: MenuBar.TargetError.activationFailed(processIdentifier: fixture.target.processIdentifier)) {
    try await fixture.execute()
  }
  #expect(fixture.events == [.activate] + Array(repeating: .sleep, count: activationAccepted ? 20 : 0))
}

@MainActor
@Test(arguments: [true, false])
func `manual named selection does not press or reactivate after focus loss`(reusedPID: Bool) async {
  let fixture = NamedTargetFixture()
  fixture.frontmostAfterSleep = fixture.target
  fixture.frontmostBeforePress = reusedPID ? fixture.reusedPID : fixture.other

  await #expect(throws: MenuBar.ManualSelectionError.frontmostTargetChanged) {
    try await fixture.execute()
  }
  #expect(fixture.events == [.activate, .sleep, .select])
}

@MainActor
@Test func `manual named selection does not retry an unacknowledged press`() async {
  let fixture = NamedTargetFixture()
  fixture.frontmostAfterSleep = fixture.target
  fixture.failPress = true

  await #expect(throws: NamedTargetFixture.PressFailure.noAcknowledgment) { try await fixture.execute() }
  #expect(fixture.events == [.activate, .sleep, .select, .press])
}

@MainActor
@Test func `manual named selection checks cancellation after waiting for focus`() async {
  let fixture = NamedTargetFixture()
  fixture.frontmostAfterSleep = fixture.target
  fixture.cancelOnSleep = true

  let task = Task { try await fixture.execute() }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(fixture.events == [.activate, .sleep])
}

@MainActor
private final class NamedTargetFixture {
  enum PressFailure: Error { case noAcknowledgment }
  enum Event: Equatable { case activate, sleep, select, press }

  let target = MenuBar.ManualTarget(processIdentifier: Int32.max, launchDate: Date(timeIntervalSince1970: 1))
  let other = MenuBar.ManualTarget(processIdentifier: Int32.max - 1, launchDate: Date(timeIntervalSince1970: 1))
  var reusedPID: MenuBar.ManualTarget {
    .init(processIdentifier: target.processIdentifier, launchDate: Date(timeIntervalSince1970: 2))
  }

  var running: [MenuBar.ManualTarget]
  var frontmost: MenuBar.ManualTarget?
  var frontmostAfterSleep: MenuBar.ManualTarget?
  var frontmostBeforePress: MenuBar.ManualTarget?
  var activationAccepted = true
  var cancelOnSleep = false
  var failPress = false
  var events: [Event] = []
  private var instant = ContinuousClock.now

  init() {
    running = [target]
    frontmost = other
  }

  func execute() async throws -> Bool {
    let command = Command.MenuBar(
      application: .init(
        bundleIdentifier: "com.example.editor",
        bundleName: "Editor",
        path: "/Applications/Editor.app",
      ),
      tokens: [.menuItem(name: "File"), .menuItem(name: "Close")],
    )
    return try await MenuBar.executeManualInNamedApplication(
      command, workspace: .init(running: { identifier in
                                  #expect(identifier == "com.example.editor")
                                  return self.running
                                },
                                frontmost: { MainActor.assumeIsolated { self.frontmost } },
                                activate: { target in
                                  #expect(target == self.target)
                                  self.events.append(.activate)
                                  return self.activationAccepted
                                }),
      now: { self.instant },
      sleep: { until in
        self.events.append(.sleep)
        self.instant = until
        self.frontmost = self.frontmostAfterSleep
        if self.cancelOnSleep { withUnsafeCurrentTask { $0?.cancel() } }
      },
      select: { target, verifyFocus in
        #expect(target == self.target)
        self.events.append(.select)
        try verifyFocus()
        if let frontmostBeforePress = self.frontmostBeforePress { self.frontmost = frontmostBeforePress }
        try MenuBar.pressManualItem(
          isMenuItem: true, isLeaf: true, isEnabled: true,
          verifyTarget: verifyFocus,
          perform: { action in
            guard case .press = action else { Issue.record("Expected AXPress"); return }

            self.events.append(.press)
            if self.failPress { throw PressFailure.noAcknowledgment }
          },
        )
        return true
      },
    )
  }
}
