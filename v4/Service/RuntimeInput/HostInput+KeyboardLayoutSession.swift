import Carbon
import Commands
import Foundation
import InputSourceFeature
import InputSourceSystem
import KeyCodeSystem

public extension HostInput {
  /// Owns the current keyboard layout for a host input session. Reading
  /// `layout` is in-memory only; the session does not listen to key events.
  @MainActor
  final class KeyboardLayoutSession {
    static let sourceChanged = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

    private let center: NotificationCenter
    private let load: @MainActor () throws -> KeyCodeSystem.Layout
    private var observer: (any NSObjectProtocol)?
    public private(set) var layout: KeyCodeSystem.Layout?

    public convenience init() {
      self.init(center: DistributedNotificationCenter.default(), load: KeyCodeSystem.Layout.current)
    }

    init(center: NotificationCenter, load: @escaping @MainActor () throws -> KeyCodeSystem.Layout) {
      self.center = center
      self.load = load
      observer = center
        .addObserver(
          forName: Self.sourceChanged,
          object: nil,
          queue: .main,
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.refresh() }
        }
      refresh()
    }

    isolated deinit {
      if let observer { center.removeObserver(observer) }
    }

    /// Also available to the host on hardware changes. A failed read
    /// clears the old layout rather than resolving keys against stale data.
    public func refresh() {
      layout = try? load()
    }

    public func selectInputSource(_ command: Command.InputSource) async throws -> Bool {
      try await selectInputSource(command, using: .init())
    }

    func selectInputSource(
      _ command: Command.InputSource, using controller: InputSource.Controller, timeout: Duration = .seconds(1),
    ) async throws -> Bool {
      let id = command.inputSourceID
      try Task.checkCancellation()
      if try controller.currentInputSource().id == id {
        refresh()
        return false
      }

      let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      let observation = center.addObserver(forName: Self.sourceChanged, object: nil, queue: nil) { _ in
        signal.yield(())
      }
      defer {
        center.removeObserver(observation)
        signal.finish()
      }

      let request = InputSource.Request(id: command.meta.id, inputSourceId: id, name: command.meta.name)
      try await InputSource.Executor(controller: controller).run(request)
      // Reload synchronously once Carbon confirms the source, even if the cache observer has not run.
      defer { refresh() }
      try Task.checkCancellation()
      if try controller.currentInputSource().id == id { return true }

      let timer = Task {
        try await Task.sleep(for: timeout)
        signal.finish()
      }
      defer { timer.cancel() }
      for await _ in changes {
        try Task.checkCancellation()
        if try controller.currentInputSource().id == id { return true }
      }
      try Task.checkCancellation()
      guard try controller.currentInputSource().id == id else { throw InputSource.Error.failedToSelect(id: id) }

      return true
    }
  }
}
