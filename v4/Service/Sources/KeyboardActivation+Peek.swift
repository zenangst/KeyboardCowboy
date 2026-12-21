import AppKit
import ApplicationsFeature
import Commands
import MachPortSystem

extension KeyboardActivation {
  /// Key identity belongs to this tap. InterceptedEvent.id instead follows the
  /// most recent key-down, even when it was for a different key.
  struct PeekKey: Hashable {
    let code: Int64
    let keyboardType: Int64

    init?(_ event: MachPortSystem.InterceptedEvent) {
      guard event.event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return nil }

      code = event.keyCode
      keyboardType = event.event.getIntegerValueField(.keyboardEventKeyboardType)
    }
  }

  @MainActor
  final class Peek {
    struct Pressed {
      let target: NSRunningApplication
      let previous: NSRunningApplication?
    }

    typealias Press = @MainActor (Command.Application, NSRunningApplication) async -> Pressed?
    typealias Release = @MainActor (Command.Application, Pressed) async -> Void
    typealias LastApplication = @MainActor (String, NSRunningApplication, NSRunningApplication?) async -> Pressed?

    enum InputDisposition { case unrelated, suppress, released }

    private let key: PeekKey
    private let command: Command.Application?
    private let returnToSource: (@MainActor (Pressed) async -> Void)?
    private let source: NSRunningApplication
    private let id = UUID()
    private let session = Application.PeekSession()
    private var press: Task<Pressed?, Never>?
    private var release: Task<Void, Never>?
    private var observedTarget: NSRunningApplication?
    private(set) var receivedUp = false

    convenience init(
      key: PeekKey, at timestamp: UInt64, command: Command.Application,
      source: NSRunningApplication, perform: @escaping Press,
    ) {
      self.init(key: key, at: timestamp, source: source, command: command, perform: { await perform(command, source) })
    }

    convenience init(
      key: PeekKey,
      at timestamp: UInt64,
      source: NSRunningApplication,
      workflowID: String,
      switchApp: @escaping LastApplication,
    ) {
      self.init(key: key, at: timestamp, source: source, command: nil, perform: {
        await switchApp(workflowID, source, nil)
      }, returnToSource: { pressed in
        _ = await switchApp(workflowID, pressed.target, source)
      })
    }

    private init(
      key: PeekKey,
      at timestamp: UInt64,
      source: NSRunningApplication,
      command: Command.Application?,
      perform: @escaping @MainActor () async -> Pressed?,
      returnToSource: (@MainActor (Pressed) async -> Void)? = nil,
    ) {
      self.key = key
      self.command = command
      self.returnToSource = returnToSource
      self.source = source
      if let command, source.bundleIdentifier == command.application.bundleIdentifier { observedTarget = source }
      press = Task { [id, session] in
        guard !Task.isCancelled, await session.begin(id: id, at: Self.time(timestamp)) else { return nil }
        guard !Task.isCancelled else {
          await session.cancel(id: id)
          return nil
        }

        let result = await perform()
        if result == nil || Task.isCancelled {
          await session.cancel(id: id)
          return nil
        }
        return result
      }
    }

    func applicationActivated(_ app: NSRunningApplication?) {
      guard let app else {
        cancel()
        return
      }

      if let observedTarget {
        if !Self.sameApplication(observedTarget, app) { cancel() }
      } else if command == nil {
        if !Self.sameApplication(source, app) { observedTarget = app }
      } else if app.bundleIdentifier == command?.application.bundleIdentifier {
        observedTarget = app
      } else if !Self.sameApplication(source, app) {
        cancel()
      }
    }

    func receive(_ event: MachPortSystem.InterceptedEvent, release: Release?) -> InputDisposition {
      guard !receivedUp, PeekKey(event) == key else { return .unrelated }

      switch event.type {
      case .keyUp where !event.isRepeat:
        keyUp(at: event.event.timestamp, perform: release)
        return .released
      case .keyDown, .keyUp:
        if !event.isRepeat { cancel() }
        return .suppress
      default:
        return .unrelated
      }
    }

    private func keyUp(at timestamp: UInt64, perform: Release?) {
      receivedUp = true
      guard let press, perform != nil || returnToSource != nil else { return }

      release = Task { [weak self, id, session, command] in
        guard let result = await press.value, !Task.isCancelled,
              await session.release(id: id, at: Self.time(timestamp)) == .hold,
              !Task.isCancelled, let self,
              observedTarget.map({ Self.sameApplication($0, result.target) }) ?? true else { return }

        if let command {
          await perform?(command, result)
        } else { await returnToSource?(result) }
      }
    }

    func cancel() {
      guard press != nil || release != nil else { return }

      press?.cancel()
      press = nil
      release?.cancel()
      release = nil
      Task { [id, session] in await session.cancel(id: id) }
    }

    func finish() async { await release?.value }

    static func sameApplication(_ lhs: NSRunningApplication, _ rhs: NSRunningApplication?) -> Bool {
      guard let rhs, let launchDate = lhs.launchDate else { return false }

      return !lhs.isTerminated && !rhs.isTerminated && lhs.processIdentifier == rhs.processIdentifier
        && launchDate == rhs.launchDate
    }

    private static func time(_ timestamp: UInt64) -> Duration {
      .nanoseconds(Int64(clamping: timestamp))
    }
  }
}
