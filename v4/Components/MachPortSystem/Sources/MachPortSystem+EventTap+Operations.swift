import CoreFoundation
import CoreGraphics
import os

extension MachPortSystem.EventTap {
  /// A queued callback can outlive its tap. Never dereference userInfo or reuse it on reload.
  enum Callbacks {
    private static let state = OSAllocatedUnfairLock(uncheckedState: (next: 1, live: [Int: Context]()))

    static func register(_ context: Context) -> UnsafeMutableRawPointer {
      state.withLockUnchecked {
        let id = $0.next
        $0.next += 1
        $0.live[id] = context
        return UnsafeMutableRawPointer(bitPattern: id)!
      }
    }

    static func remove(_ token: UnsafeMutableRawPointer) {
      _ = state.withLockUnchecked { $0.live.removeValue(forKey: Int(bitPattern: token)) }
    }

    static func context(for token: UnsafeMutableRawPointer) -> Context? {
      state.withLockUnchecked { $0.live[Int(bitPattern: token)] }
    }
  }

  static func callbackResult(_ result: CGEvent?, original: CGEvent) -> Unmanaged<CGEvent>? {
    guard let result else { return nil }

    return result === original ? .passUnretained(result) : .passRetained(result)
  }

  struct Operations {
    let start: (MachPortSystem.TapConfiguration, CFRunLoop, Context) -> Handle?
    let stop: (Handle, CFRunLoop, CFRunLoopMode) -> Void
    let isEnabled: (Handle) -> Bool

    init<Value>(
      start: @escaping (MachPortSystem.TapConfiguration, CFRunLoop, Context) -> Value?,
      stop: @escaping (Value, CFRunLoop, CFRunLoopMode) -> Void,
      isEnabled: @escaping (Value) -> Bool = { _ in true },
    ) {
      self.start = { configuration, loop, context in
        start(configuration, loop, context).map {
          Handle($0, stop: stop, isEnabled: isEnabled)
        }
      }
      self.stop = { handle, loop, mode in handle.stop(loop, mode) }
      self.isEnabled = { handle in handle.isEnabled() }
    }

    static var live: Self {
      .init(start: { configuration, loop, context -> LiveHandle? in
        let pointer = Callbacks.register(context)
        guard let port = CGEvent.tapCreate(
          tap: configuration.location, place: configuration.placement,
          options: configuration.options, eventsOfInterest: configuration.eventMask,
          callback: { proxy, type, event, info in
            guard let info, let context = Callbacks.context(for: info) else { return Unmanaged.passUnretained(event) }

            return callbackResult(context.deliver(type: type, event: event, proxy: proxy), original: event)
          }, userInfo: pointer,
        ) else {
          Callbacks.remove(pointer)
          return nil
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
          Callbacks.remove(pointer)
          CFMachPortInvalidate(port)
          return nil
        }

        let handle = LiveHandle(port: port, source: source, token: pointer)
        CFRunLoopAddSource(loop, source, configuration.runLoopMode)
        CGEvent.tapEnable(tap: port, enable: true)
        return handle
      }, stop: { handle, loop, mode in
        Callbacks.remove(handle.token)
        CGEvent.tapEnable(tap: handle.port, enable: false)
        CFRunLoopRemoveSource(loop, handle.source, mode)
        CFMachPortInvalidate(handle.port)
      }, isEnabled: { handle in
        CGEvent.tapIsEnabled(tap: handle.port)
      })
    }
  }

  private final class LiveHandle {
    let port: CFMachPort
    let source: CFRunLoopSource
    let token: UnsafeMutableRawPointer
    init(port: CFMachPort, source: CFRunLoopSource, token: UnsafeMutableRawPointer) {
      self.port = port
      self.source = source
      self.token = token
    }
  }
}
