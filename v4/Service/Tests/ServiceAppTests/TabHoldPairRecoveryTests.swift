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
  struct TabHoldPairRecoveryTests {
    private final class Application: NSRunningApplication, @unchecked Sendable {
      var pid: pid_t = 42
      var date: Date = .distantPast
      override var processIdentifier: pid_t { pid }
      override var launchDate: Date? { date }
      override var isTerminated: Bool { false }
      override var bundleIdentifier: String? { "org.example.Source" }
    }

    @MainActor private final class Stream {
      struct Delivery {
        let code: Int64
        let type: CGEventType
        let flags: CGEventFlags
        let pid: pid_t
      }

      let target = ModifierRemapRuntime.Target(pid: 42, launchDate: .distantPast)
      var current: ModifierRemapRuntime.Target?
      let running = Application()
      var tap: MachPortSystem.EventTap.Context?
      var heldKeys: Set<UInt16> = []
      var secure = false
      var canPost = true
      var delivered: [Delivery] = []

      init() {
        current = target
      }

      lazy var keyboard = KeyboardActivation(
        makeRemapTap: { [unowned self] signature, handler, disruption in
          .init(
            syntheticSignature: signature,
            handler: handler,
            onDisruption: disruption,
            operations: .init(
              start: { [unowned self] _, _, context in tap = context; return context },
              stop: { _, _, _ in },
            ),
          )
        },
        frontmost: { [unowned self] in current?.pid == running.pid ? running : nil },
        canPost: { [unowned self] in canPost },
        hasAccess: { true },
        secureInput: { [unowned self] in secure },
        postReplay: { _, _ in Issue.record("Unexpected leader replay") },
        postPlaybackEvent: { [unowned self] event, app, delivery in
          #expect(delivery == .originalApp)
          #expect(event.getIntegerValueField(.keyboardEventAutorepeat) == 1)
          record(event, pid: app.processIdentifier)
        },
      )

      lazy var runtime = ModifierRemapRuntime(
        keyboard: keyboard,
        host: .init(
          hasAccess: { true },
          secureInput: { [unowned self] in secure },
          sessionActive: { true },
          keyHeld: { [unowned self] in heldKeys.contains($0) },
          physicalFlags: { [] },
          canPost: { [unowned self] in canPost },
          frontmost: { [unowned self] in current },
          runningApplication: { [unowned self] pid in running.pid == pid ? running : nil },
          notifications: .init(),
          postSystem: { [unowned self] event, _ in record(event, pid: 0) },
          postToTarget: { [unowned self] event, pid in record(event, pid: pid) },
        ),
        isV3Running: { false },
      )

      func record(_ event: CGEvent, pid: pid_t) {
        delivered.append(.init(
          code: event.getIntegerValueField(.keyboardEventKeycode), type: event.type, flags: event.flags, pid: pid,
        ))
      }

      func start() {
        var rule = ModifierRemapping.Document.WorkflowHold()
        rule.isEnabled = true
        runtime.applyWorkflowHold(rule)
      }

      func edge(
        _ key: Int, _ type: CGEventType = .keyDown, repeating: Bool = false, targetPID: pid_t? = nil,
      ) throws -> CGEvent? {
        let context = try #require(tap)
        if type == .keyUp { heldKeys.remove(UInt16(key)) }
        if type == .keyDown, !repeating { heldKeys.insert(UInt16(key)) }
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(key), keyDown: type == .keyDown))
        event.flags = .maskNonCoalesced
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(targetPID ?? current?.pid ?? 0))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
        return context.deliver(type: type, event: event)
      }
    }

    @Test(arguments: [false, true])
    func `interruption closes translated keys in the original app once`(timeout: Bool) throws {
      let stream = Stream()
      stream.start()
      defer { stream.runtime.stop() }
      #expect(try stream.edge(kVK_Tab) == nil)
      #expect(try stream.edge(kVK_LeftArrow)?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Home))
      #expect(try stream.edge(kVK_Home) == nil)
      #expect(try stream.edge(kVK_ANSI_A)?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_A))

      let tap = try #require(stream.tap)
      let reason: MachPortSystem.EventTap.Disruption = timeout ? .timeout : .userInput
      tap.onDisruption(reason)
      tap.onDisruption(reason)

      let ups = stream.delivered.filter { $0.type == .keyUp }
      #expect(ups.map(\.code) == [Int64(kVK_Home)])
      #expect(ups.map(\.pid) == [stream.target.pid])
      let function = stream.delivered.filter { $0.type == .flagsChanged && $0.code == kVK_Function }
      #expect(function.map { $0.flags.contains(.maskSecondaryFn) } == [true, false])
    }

    @Test(arguments: [false, true])
    func `focus cleanup drains the translated physical release and rejects a reused PID`(reusedPID: Bool) throws {
      let stream = Stream()
      stream.start()
      defer { stream.runtime.stop() }
      #expect(try stream.edge(kVK_Tab) == nil)
      #expect(try stream.edge(kVK_LeftArrow)?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Home))
      #expect(try stream.edge(kVK_RightArrow)?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_End))

      let other = ModifierRemapRuntime.Target(pid: reusedPID ? stream.target.pid : 43, launchDate: .distantFuture)
      stream.current = other
      if reusedPID { stream.running.date = .distantFuture }
      stream.runtime.focusChanged(to: other)

      #expect(try stream.edge(kVK_LeftArrow, repeating: true) == nil)
      #expect(try stream.edge(kVK_LeftArrow, .keyUp) == nil)
      #expect(try stream.edge(kVK_RightArrow, .keyUp) == nil)
      #expect(try stream.edge(kVK_Tab, .keyUp) == nil)
      try #require(stream.tap).onDisruption(.timeout)
      let ups = stream.delivered.filter { $0.type == .keyUp }
      #expect(Set(ups.map(\.code)) == (reusedPID ? [] : [Int64(kVK_Home), Int64(kVK_End)]))
      #expect(ups.count == (reusedPID ? 0 : 2))
      #expect(ups.allSatisfy { $0.pid == stream.target.pid })
    }

    @Test(arguments: [false, true])
    func `interruption skips cleanup posting when secure input or posting permissions block it`(secure: Bool) throws {
      let stream = Stream()
      stream.start()
      defer { stream.runtime.stop() }
      #expect(try stream.edge(kVK_Tab) == nil)
      #expect(try stream.edge(kVK_LeftArrow) != nil)
      stream.delivered.removeAll()

      stream.secure = secure
      stream.canPost = secure
      try #require(stream.tap).onDisruption(.timeout)
      #expect(stream.delivered.isEmpty)
    }

    @Test func `a stale release closes only its own Tab pair while focus stays put`() throws {
      let stream = Stream()
      stream.start()
      defer { stream.runtime.stop() }
      #expect(try stream.edge(kVK_ANSI_A) != nil)
      #expect(try stream.edge(kVK_Tab) == nil)
      #expect(try stream.edge(kVK_LeftArrow) != nil)
      #expect(try stream.edge(kVK_RightArrow) != nil)

      #expect(try stream.edge(kVK_ANSI_A, .keyUp, targetPID: 43) != nil)
      #expect(stream.delivered.filter { $0.type == .keyUp }.isEmpty)
      #expect(try stream.edge(kVK_LeftArrow, .keyUp, targetPID: 43) == nil)
      let ups = stream.delivered.filter { $0.type == .keyUp }
      #expect(ups.map(\.code) == [Int64(kVK_Home)])
      #expect(ups.map(\.pid) == [stream.target.pid])
      let repeatDown = try #require(try stream.edge(kVK_RightArrow, repeating: true))
      #expect(repeatDown.getIntegerValueField(.keyboardEventKeycode) == kVK_End)
      #expect(repeatDown.flags.contains(.maskSecondaryFn))
      #expect(try stream.edge(kVK_RightArrow, .keyUp)?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_End))
    }

    @Test(arguments: [false, true])
    func `tap restart keeps the recipient for held same-key pairs`(changesFocus: Bool) throws {
      let stream = Stream()
      stream.start()
      defer { stream.runtime.stop() }
      #expect(try stream.edge(kVK_Tab) == nil)
      #expect(try stream.edge(kVK_LeftArrow) != nil)
      #expect(try stream.edge(kVK_ANSI_A) != nil)

      stream.runtime.stopTap()
      try stream.runtime.startTap()
      #expect(stream.runtime.functionTarget == stream.target)
      if changesFocus {
        stream.current = .init(pid: 43, launchDate: .distantFuture)
        stream.runtime.focusChanged(to: stream.current)
      }
      let up = try stream.edge(kVK_ANSI_A, .keyUp)
      #expect(up?.getIntegerValueField(.keyboardEventKeycode) == (changesFocus ? nil : Int64(kVK_ANSI_A)))
      #expect(try stream.edge(kVK_LeftArrow, .keyUp) == nil)
      stream.runtime.stopTap()
      let ups = stream.delivered.filter { $0.type == .keyUp }
      #expect(ups.map(\.code) == (changesFocus ? [Int64(kVK_Home), Int64(kVK_ANSI_A)] : [Int64(kVK_Home)]))
      #expect(ups.allSatisfy { $0.pid == stream.target.pid })
    }

    @Test func `ordinary repeat and release keep the translated identity without cleanup duplicates`() throws {
      let stream = Stream()
      stream.start()
      defer { stream.runtime.stop() }
      #expect(try stream.edge(kVK_Tab) == nil)
      #expect(try stream.edge(kVK_LeftArrow)?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Home))

      let repeatDown = try #require(try stream.edge(kVK_LeftArrow, repeating: true))
      #expect(repeatDown.getIntegerValueField(.keyboardEventKeycode) == kVK_Home)
      #expect(repeatDown.getIntegerValueField(.keyboardEventAutorepeat) == 1)
      #expect(try stream.edge(kVK_LeftArrow, .keyUp)?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Home))
      #expect(try stream.edge(kVK_Tab, .keyUp)?.type == .flagsChanged)
      try #require(stream.tap).onDisruption(.timeout)
      #expect(stream.delivered.map(\.type) == [.flagsChanged])
    }

    @Test(arguments: [false, true])
    func `composed replacement uses one final release across repeat and interruption`(interrupted: Bool) async throws {
      let fixture = try await OriginalRebindingTests().fixture(repeatField: "")
      let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: fixture.document).document
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let route = try #require(reviewed.file?.approvedImportedKeyboardRoutes(layout: layout)["w"])
      let source = try #require(route.keys.first)
      let final = try #require(route.replacement)
      try #require(route.dispatchesRepeat == true)

      let stream = Stream()
      stream.start()
      defer { stream.keyboard.stop(); stream.runtime.stop() }
      stream.keyboard.replace(
        from: reviewed, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected workflow dispatch") },
      )
      stream.runtime.functionInput.rule?.functionTranslations[String(kVK_LeftArrow)] = source.code
      #expect(try stream.edge(kVK_Tab) == nil)
      let down = try #require(try stream.edge(kVK_LeftArrow))
      #expect(down.getIntegerValueField(.keyboardEventKeycode) == Int64(final.code))
      #expect(down.flags.rawValue == final.flags)
      #expect(try stream.edge(kVK_LeftArrow, repeating: true) == nil)

      if !interrupted {
        let up = try #require(try stream.edge(kVK_LeftArrow, .keyUp))
        #expect(up.getIntegerValueField(.keyboardEventKeycode) == Int64(final.code) && up.flags.rawValue == final.flags)
        #expect(try stream.edge(kVK_Tab, .keyUp)?.type == .flagsChanged)
      }
      try #require(stream.tap).onDisruption(.timeout)
      let outputs = stream.delivered.filter { $0.pid != 0 }
      #expect(outputs.map(\.code) == Array(repeating: Int64(final.code), count: interrupted ? 2 : 1))
      #expect(outputs.map(\.pid).allSatisfy { $0 == stream.target.pid })
      #expect(outputs.map(\.flags.rawValue).allSatisfy { $0 == final.flags })
      #expect(outputs.map(\.type) == (interrupted ? [.keyDown, .keyUp] : [.keyDown]))
    }
  }
#endif
