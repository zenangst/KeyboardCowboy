import AppKit
import Carbon
@testable import Configuration
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
struct StandaloneReplacementRecoveryTests {
  enum Boundary: CaseIterable {
    case ordinary, focus, eventTarget, stop, interruption, reusedPID, secure, postingDenied, reload
  }

  enum RepeatBoundary: CaseIterable {
    case ordinary, focus, eventTarget, reusedPID, secure, postingDenied
  }

  @Test(arguments: [false, true], RepeatBoundary.allCases)
  func `same-key repeats post only to the verified original process`(
    changesModifiers: Bool, boundary: RepeatBoundary,
  ) throws {
    let stream = Stream()
    defer { stream.keyboard.stopTap() }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let source = Stream.Key(display: "^ J", code: UInt16(kVK_ANSI_J), flags: 0x40101)
    let output = changesModifiers ? Stream.Key(display: "~ J", code: source.code, flags: 0x80120) : source
    let route = ConfigurationFile.ImportedKeyboardRoute(
      keys: [source], bundleIdentifier: stream.original.bundleIdentifier, replacement: output, dispatchesRepeat: true,
    )
    stream.install(route, layout: layout)
    let down = try #require(try stream.edge(source, type: .keyDown))
    #expect(down.flags.rawValue == output.flags)

    let eventPID = stream.enterRepeatBoundary(boundary)
    let repeatResult = try stream.edge(source, type: .keyDown, repeating: true, pid: eventPID)
    #expect((repeatResult != nil) == (boundary == .secure))
    #expect(stream.repeats.map(\.code) == (boundary == .ordinary ? [output.code] : []))
    #expect(stream.repeats.allSatisfy { $0.flags == output.flags })

    let rawUp = Stream.Key(display: "J", code: source.code, flags: CGEventFlags.maskNonCoalesced.rawValue)
    let up = try #require(try stream.edge(rawUp, type: .keyUp))
    #expect(up.getIntegerValueField(.keyboardEventKeycode) == Int64(source.code))
    #expect(up.getIntegerValueField(.eventSourceUnixProcessID) == 0)
    #expect(up.flags.rawValue == (boundary == .secure ? rawUp.flags : output.flags))
    #expect(up.getIntegerValueField(.eventTargetUnixProcessID) == (boundary == .focus ? 43 : 42))
    stream.keyboard.stopTap()
    #expect(stream.releases.isEmpty)
  }

  @Test(arguments: Boundary.allCases)
  func `standalone arrow replacement releases only through its original process`(boundary: Boundary) throws {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let route = try Self.arrowRoute()
    let source = try #require(route.keys.first)
    let output = try #require(route.replacement)
    try #require(source.code == kVK_LeftArrow && source.code != output.code && route.dispatchesRepeat == true)

    let stream = Stream()
    defer { stream.keyboard.stopTap() }
    stream.install(route, layout: layout)
    let down = try #require(try stream.edge(source, type: .keyDown))
    #expect(down.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code))
    #expect(try stream.edge(source, type: .keyDown, repeating: true) == nil)
    #expect(stream.repeats.map(\.code) == [output.code])

    try stream.finish(boundary, route: route, layout: layout)
    stream.keyboard.stopTap()
    let needsCleanup: Set<Boundary> = [.focus, .eventTarget, .stop, .interruption]
    #expect(stream.releases.map(\.code) == (needsCleanup.contains(boundary) ? [output.code] : []))
    #expect(stream.releases.allSatisfy { $0.pid == stream.original.processIdentifier && $0.flags == output.flags })
  }

  @Test(arguments: [false, true])
  func `a suppressed candidate or passthrough observation generates no release`(observed: Bool) throws {
    let stream = Stream()
    defer { stream.keyboard.stopTap() }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var route = try Self.arrowRoute()
    route.suppressForwardedRepeats = observed
    let source = try #require(route.keys.first)
    stream.install(route, layout: layout)
    if observed {
      let down = try #require(try stream.edge(source, type: .keyDown))
      #expect(down.getIntegerValueField(.keyboardEventKeycode) == Int64(source.code))
      #expect(stream.keyboard.rebinding.isDraining)
    } else {
      let down = try stream.event(source, type: .keyDown)
      let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
      #expect(router.route(down, type: .keyDown) { input in
        stream.keyboard.handle(input, remap: { _ in true }, finishMatch: { _, _ in false }) ? .passThrough : .suppress
      } == nil)
      _ = try stream.edge(source, type: .keyDown, repeating: true)
    }
    stream.keyboard.stopTap()
    #expect(stream.releases.isEmpty && stream.repeats.isEmpty)
  }

  private static func arrowRoute() throws -> ConfigurationFile.ImportedKeyboardRoute {
    try JSONDecoder().decode(ConfigurationFile.ImportedKeyboardRoute.self, from: Data("""
    {"keys":[{"display":"←","code":123,"flags":1048832}],
    "replacement":{"display":"→","code":124,"flags":2097408},"dispatchesRepeat":true}
    """.utf8))
  }

  private final class Application: NSRunningApplication, @unchecked Sendable {
    var pid: pid_t = 42
    var date: Date = .distantPast
    override var processIdentifier: pid_t { pid }
    override var launchDate: Date? { date }
    override var isTerminated: Bool { false }
    override var bundleIdentifier: String? { "org.example.Source" }
  }

  @MainActor
  private final class Stream {
    typealias Key = ConfigurationFile.ImportedKeyboardRoute.Key
    struct PostedEdge {
      let pid: pid_t
      let code: UInt16
      let flags: UInt64
    }

    let original = Application()
    var other: Application?
    var secure = false
    var canPost = true
    var tap: MachPortSystem.EventTap.Context?
    var releases: [PostedEdge] = []
    var repeats: [PostedEdge] = []
    lazy var keyboard = KeyboardActivation(
      frontmost: { [unowned self] in other ?? original },
      canPost: { [unowned self] in canPost },
      hasAccess: { true },
      secureInput: { [unowned self] in secure },
      postReplay: { [unowned self] event, pid in
        #expect(event.type == .keyUp)
        releases.append(.init(
          pid: pid, code: UInt16(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags.rawValue,
        ))
      },
      postPlaybackEvent: { [unowned self] event, app, delivery in
        #expect(event.type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 1)
        #expect(app === original && delivery == .originalApp)
        repeats.append(.init(
          pid: app.processIdentifier, code: UInt16(event.getIntegerValueField(.keyboardEventKeycode)),
          flags: event.flags.rawValue,
        ))
      },
    )

    init() {
      keyboard.runningReplacementApplication = { [unowned self] pid in
        if let other, pid == other.pid { return other }
        return pid == original.pid ? original : nil
      }
      keyboard.makeBindingTap = { configuration in
        { [unowned self] signature, handler, disruption in
          .init(
            configuration: configuration,
            syntheticSignature: signature,
            handler: handler,
            onDisruption: disruption,
            operations: .init(
              start: { [unowned self] _, _, context in tap = context; return context },
              stop: { [unowned self] _, _, _ in tap = nil },
            ),
          )
        }
      }
    }

    func install(_ route: ConfigurationFile.ImportedKeyboardRoute, layout: KeyCodeSystem.Layout.LegacyShortcutLookup) {
      keyboard.replace(
        from: nil, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected dispatch") },
      )
      keyboard.binding = .init(
        matcher: .init(rules: []), intercepts: true, peeks: [:], pressPeek: { _, _ in nil },
        releasePeek: { _, _ in }, run: { _, _ in Issue.record("Unexpected dispatch") }, runMatchedMenu: nil,
        runWindow: nil,
      )
      keyboard.originalLayout = layout
      keyboard.rebinding.replace(with: ["arrow": route])
      keyboard.refreshTap()
    }

    func edge(_ key: Key, type: CGEventType, repeating: Bool = false, pid: pid_t? = nil) throws -> CGEvent? {
      let context = try #require(tap)
      return try context.deliver(type: type, event: event(key, type: type, repeating: repeating, pid: pid))
    }

    func event(_ key: Key, type: CGEventType, repeating: Bool = false, pid: pid_t? = nil) throws -> CGEvent {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid ?? (other ?? original).processIdentifier))
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      return event
    }

    func enterRepeatBoundary(_ boundary: RepeatBoundary) -> pid_t? {
      switch boundary {
      case .ordinary: break
      case .focus, .reusedPID:
        let replacement = Application()
        replacement.pid = boundary == .focus ? 43 : original.pid
        replacement.date = .distantFuture
        other = replacement
      case .eventTarget: return 43
      case .secure: secure = true
      case .postingDenied: canPost = false
      }
      return nil
    }

    func finish(
      _ boundary: Boundary, route: ConfigurationFile.ImportedKeyboardRoute,
      layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    ) throws {
      let source = try #require(route.keys.first)
      let output = try #require(route.replacement)
      switch boundary {
      case .ordinary, .reload:
        if boundary == .reload {
          var updated = route
          updated.replacement = .init(display: "↓", code: UInt16(kVK_DownArrow), flags: output.flags)
          install(updated, layout: layout)
          #expect(try edge(source, type: .keyDown, repeating: true) == nil)
          #expect(repeats.map(\.code) == [output.code])
        }
        let up = try #require(try edge(source, type: .keyUp))
        #expect(up.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code))

      case .focus, .reusedPID:
        let other = Application()
        other.pid = boundary == .focus ? 43 : original.pid
        other.date = .distantFuture
        self.other = other
        if boundary == .focus { keyboard.releaseDisplacedReplacements() }
        #expect(try edge(source, type: .keyDown, repeating: true) == nil)
        #expect(try edge(source, type: .keyUp) == nil)
        #expect(repeats.map(\.code) == [output.code])

      case .eventTarget:
        #expect(try edge(source, type: .keyUp, pid: 43) == nil)

      case .stop:
        keyboard.stopTap()
        install(route, layout: layout)
        let up = try #require(try edge(source, type: .keyUp))
        #expect(up.getIntegerValueField(.keyboardEventKeycode) == Int64(source.code))

      case .interruption:
        try #require(tap).onDisruption(.timeout)

      case .secure:
        secure = true
        #expect(try edge(source, type: .keyDown, repeating: true) != nil)
        keyboard.stopTap()
        secure = false

      case .postingDenied:
        canPost = false
        keyboard.stopTap()
      }
    }
  }
}
