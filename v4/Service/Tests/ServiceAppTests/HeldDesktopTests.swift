#if DEBUG
import AppKit
import Carbon
@testable import Configuration
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct HeldDesktopTests {
  enum Transition: CaseIterable { case sameApp, otherApp, reload, disable, secure, lostTab, disruption, configuredApp,
                                       timeout, userInput }

  @Test(arguments: Transition.allCases)
  func desktops(transition: Transition) async throws {
    let keys = ["1", "2", "3", "4", "e"]
    let rows = keys.map { key in
      #"""
      {"id":"key-\#(key)","name":"Example","commands":[],"trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
      "shortcuts":[{"key":"\#(key)","modifiers":["fn"]}]}}}
      """#
    }
    let source = #"""
    [{"id":"example","name":"Example","groups":[{"id":"desktop","name":"Desktop",\#
    "workflows":[\#(rows.joined(separator: ","))]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["desktop"]
    for (index, key) in keys.enumerated() {
      let action = key == "e"
        ? #"{"openAppInSpace":{"bundleID":"org.example.Editor"}}"#
        : #"{"desktop":{"_0":\#(index + 1)}}"#
      let row = #"""
      {"id":"step-\#(key)","name":"Action","content":{"navigation":{"_0":\#(action),"metadata":{"id":"step-\#(key)",\#
      "name":"Action","enabled":true}}}}
      """#
      file.configurations[0].groups[0].workflows[index].commands = try [JSONDecoder().decode(
        ConfigurationDocument.CommandRow.self,
        from: Data(row.utf8)
      )]
    }
    await file.migrateLegacyKeyboardTriggers()
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let document = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var rule = ModifierRemapping.Document.WorkflowHold()
    rule.isEnabled = true
    var context: MachPortSystem.EventTap.Context?
    var app = try #require(NSWorkspace.shared.frontmostApplication)
    var secure = false
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { secure })
    let other = try #require(NSWorkspace.shared.runningApplications
      .first { $0.activationPolicy == .regular && $0 != app })
    var held: Set<UInt16> = []
    let notifications = NotificationCenter()
    var system: [CGEventType] = []
    var launches: [String] = []
    let host = ModifierRemapRuntime.Host(
      hasAccess: { true }, secureInput: { secure }, sessionActive: { true }, keyHeld: { held.contains($0) },
      frontmost: { ModifierRemapRuntime.target(for: app) }, notifications: notifications,
      postSystem: { event, _ in system.append(event.type) },
    )
    let runtime = ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
    defer { keyboard.stop(); runtime.stop() }
    var effects: [Int] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        if case let .space(.desktop(number)) = action { effects.append(number) }
        else if case let .application(.open, bundle, _) = action { launches.append(bundle) }
        else { Issue.record("Unexpected workflow") }
      },
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    var firstCompletion: CheckedContinuation<Void, Never>?
    func bind() {
      keyboard.replace(
        from: document,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { id, pid in
          do { _ = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) }
          catch { Issue.record(error) }
          if effects == [1] { await withCheckedContinuation { firstCompletion = $0 } }
        }
      )
    }
    if transition == .timeout || transition == .userInput {
      runtime.restoreKeyboardBindings = bind
      try JSONEncoder().encode(ModifierRemapping.Document(workflowHold: rule)).write(to: url)
      runtime.enable(from: url)
      let deadline = ContinuousClock.now + .seconds(3)
      while context == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
      let initial = try #require(context)
      bind()
      initial.onDisruption(transition == .timeout ? .timeout : .userInput)
      #expect(!keyboard.isRemappingTapEnabled)
      while context === initial, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
      try #require(context !== initial && runtime.isWorkflowHoldActive && keyboard.isRemappingTapEnabled)
    } else {
      runtime.applyWorkflowHold(rule)
      bind()
    }
    let tap = try #require(context)
    defer { firstCompletion?.resume() }
    func edge(_ code: Int, _ down: Bool, repeat repeating: Bool = false, pid: pid_t? = nil) throws -> CGEvent? {
      let key = UInt16(code)
      if down { held.insert(key) } else { held.remove(key) }
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down))
      event.flags = .maskNonCoalesced
      event.timestamp = DispatchTime.now().uptimeNanoseconds
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid ?? app.processIdentifier))
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      return tap.deliver(type: event.type, event: event)
    }
    #expect(try edge(kVK_Tab, true) == nil)
    if transition == .configuredApp || transition == .timeout || transition == .userInput {
      for down in [true, false] {
        #expect(try edge(kVK_ANSI_D, down)?.flags.contains(.maskSecondaryFn) == true)
      }
      #expect(try edge(kVK_ANSI_E, true) == nil)
      #expect(try edge(kVK_ANSI_E, true, repeat: true) == nil)
      #expect(try edge(kVK_ANSI_E, false) == nil)
      #expect(try edge(kVK_Tab, false)?.type == .flagsChanged)
      let deadline = ContinuousClock.now + .seconds(15)
      while launches.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
      #expect(launches == ["org.example.Editor"])
      return
    }
    for (index, key) in [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_4].enumerated() {
      #expect(try edge(key, true) == nil)
      #expect(try edge(key, true, repeat: true) == nil)
      if index == 4 { #expect(try edge(kVK_Tab, false)?.type == .flagsChanged) }
      let downPID = app.processIdentifier
      if index == 0 {
        let deadline = ContinuousClock.now + .seconds(15)
        while firstCompletion == nil, ContinuousClock.now < deadline { await Task.yield() }
        try #require(firstCompletion != nil)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        if transition == .otherApp { app = other }
        notifications.post(
          name: NSWorkspace.didActivateApplicationNotification,
          object: nil,
          userInfo: [NSWorkspace.applicationUserInfoKey: app]
        )
      }
      #expect(try edge(key, false, pid: downPID) == nil)
      if index == 1, transition != .sameApp, transition != .otherApp {
        switch transition {
        case .reload: bind()
        case .disable: runtime.applyWorkflowHold(nil)
        case .secure: secure = true
        case .lostTab: held.remove(UInt16(kVK_Tab))
        case .disruption: tap.onDisruption(.timeout)
        default: break
        }
        if transition != .disruption {
          #expect(try edge(kVK_ANSI_3, true)?.flags.contains(.maskSecondaryFn) == false)
          #expect(try edge(kVK_ANSI_3, false) != nil)
        }
        if transition == .secure || transition == .lostTab || transition == .disruption {
          #expect(system == [.flagsChanged])
        }
        firstCompletion?.resume()
        firstCompletion = nil
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(effects == [1])
        return
      }
    }
    firstCompletion?.resume()
    firstCompletion = nil
    let deadline = ContinuousClock.now + .seconds(15)
    while effects.count < 5, ContinuousClock.now < deadline { await Task.yield() }
    #expect(effects == [1, 2, 3, 4, 4])
    #expect(system == [.flagsChanged])
  }

  @Test(arguments: [false, true])
  func `directional focus routes queue after held Tab action`(crossApp: Bool) async throws {
    let directions = [
      ("h", "moveFocusToNextWindowOnLeft"),
      ("j", "moveFocusToNextWindowDownwards"),
      ("k", "moveFocusToNextWindowUpwards"),
      ("l", "moveFocusToNextWindowOnRight"),
    ]
    let rows = directions.map { key, _ in
      #"""
      {"id":"focus-\#(key)","name":"Focus","commands":[],"trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
      "shortcuts":[{"key":"\#(key)","modifiers":["fn"]}]}}}
      """#
    }
    let source = #"""
    [{"id":"example","name":"Example","groups":[{"id":"focus","name":"Focus",\#
    "workflows":[\#(rows.joined(separator: ","))]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["focus"]
    for (index, (key, kind)) in directions.enumerated() {
      let id = "step-\(key)"
      let command = #"""
      {"id":"\#(id)","name":"Focus","content":{"windowFocus":{"_0":{"kind":"\#(kind)","meta":{"id":"\#(id)",\#
      "name":"Focus","enabled":true}}}}}
      """#
      file.configurations[0].groups[0].workflows[index].commands = try [
        JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(command.utf8)),
      ]
    }
    await file.migrateLegacyKeyboardTriggers()
    let document = try await ConfigurationWriter.prepareActivationApproval(
      in: ConfigurationReader.parse(JSONEncoder().encode(file)),
    )
    .document
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(try Set(#require(document.file).approvedImportedKeyboardRoutes(layout: layout).keys) ==
      Set(directions.map { "focus-\($0.0)" }))

    var app = try #require(NSWorkspace.shared.frontmostApplication)
    var settledApp = app
    let other = try #require(NSWorkspace.shared.runningApplications
      .first { $0.activationPolicy == .regular && $0 != app })
    var held: Set<UInt16> = []
    var context: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in })
      )
    }, frontmost: { settledApp }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    let notifications = NotificationCenter()
    let host = ModifierRemapRuntime.Host(
      hasAccess: { true }, secureInput: { false }, keyHeld: { held.contains($0) },
      frontmost: { ModifierRemapRuntime.target(for: settledApp) }, notifications: notifications,
      postSystem: { _, _ in },
    )
    let runtime = ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
    var rule = ModifierRemapping.Document.WorkflowHold()
    rule.isEnabled = true
    runtime.applyWorkflowHold(rule)
    let tap = try #require(context)
    defer { keyboard.stop(); runtime.stop() }

    var actions: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { settledApp },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        guard case let .focus(kind) = action else { Issue.record("Unexpected action"); return }

        actions.append(String(describing: kind))
      },
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    var firstCompletion: CheckedContinuation<Void, Never>?
    defer { firstCompletion?.resume() }
    keyboard
      .replace(from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in }) { id, pid in
        do { _ = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) }
        catch { Issue.record(error) }
        if actions.count == 1 { await withCheckedContinuation { firstCompletion = $0 } }
      }
    func edge(_ code: Int, _ down: Bool, pid: pid_t? = nil) throws -> CGEvent? {
      let key = UInt16(code)
      if down { held.insert(key) } else { held.remove(key) }
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down))
      event.flags = .maskNonCoalesced
      event.timestamp = DispatchTime.now().uptimeNanoseconds
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid ?? app.processIdentifier))
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      return tap.deliver(type: event.type, event: event)
    }
    #expect(try edge(kVK_Tab, true) == nil)
    let oldPID = app.processIdentifier
    #expect(try edge(kVK_ANSI_H, true) == nil)
    let deadline = ContinuousClock.now + .seconds(4)
    while firstCompletion == nil, ContinuousClock.now < deadline { await Task.yield() }
    try #require(firstCompletion != nil)
    if crossApp {
      notifications.post(
        name: NSWorkspace.didActivateApplicationNotification,
        object: nil,
        userInfo: [NSWorkspace.applicationUserInfoKey: other]
      )
      app = other
      settledApp = other
    }
    let events = try [
      edge(kVK_ANSI_J, true), edge(kVK_ANSI_H, false, pid: oldPID),
      edge(kVK_ANSI_K, true), edge(kVK_ANSI_J, false),
      edge(kVK_ANSI_L, true), edge(kVK_ANSI_K, false),
      edge(kVK_ANSI_L, false), edge(kVK_Tab, false),
    ]
    #expect(events.dropLast().allSatisfy { $0 == nil })
    #expect(events.last??.type == .flagsChanged)
    firstCompletion?.resume()
    firstCompletion = nil
    let finish = ContinuousClock.now + .seconds(1)
    while actions.count < 4, ContinuousClock.now < finish { await Task.yield() }
    #expect(actions == [
      "moveFocusToNextWindowOnLeft", "moveFocusToNextWindowDownwards",
      "moveFocusToNextWindowUpwards", "moveFocusToNextWindowOnRight",
    ])
  }
}
#endif
