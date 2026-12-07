import AppKit
import ApplicationsFeature
import Commands
import MachPortSystem

extension KeyboardActivation {
  /// Key identity belongs to this tap. InterceptedEvent.id instead follows the
  /// most recent key-down, even when it was for a different key.
  struct PeekKey: Equatable {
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

    enum InputDisposition { case unrelated, suppress, released }

    private let key: PeekKey
    private let command: Command.Application
    private let source: NSRunningApplication
    private let id = UUID()
    private let session = Application.PeekSession()
    private var press: Task<Pressed?, Never>?
    private var release: Task<Void, Never>?
    private var observedTarget: NSRunningApplication?
    private(set) var receivedUp = false

    init(
      key: PeekKey, at timestamp: UInt64, command: Command.Application,
      source: NSRunningApplication, perform: @escaping Press,
    ) {
      self.key = key
      self.command = command
      self.source = source
      if source.bundleIdentifier == command.application.bundleIdentifier { observedTarget = source }
      press = Task { [id, session] in
        guard !Task.isCancelled, await session.begin(id: id, at: Self.time(timestamp)) else { return nil }
        guard !Task.isCancelled else {
          await session.cancel(id: id)
          return nil
        }

        let result = await perform(command, source)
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
      } else if app.bundleIdentifier == command.application.bundleIdentifier {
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
      guard let press, let perform else { return }

      release = Task { [weak self, id, session, command] in
        guard let result = await press.value, !Task.isCancelled,
              await session.release(id: id, at: Self.time(timestamp)) == .hold,
              !Task.isCancelled, let self,
              observedTarget.map({ Self.sameApplication($0, result.target) }) ?? true else { return }

        await perform(command, result)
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
