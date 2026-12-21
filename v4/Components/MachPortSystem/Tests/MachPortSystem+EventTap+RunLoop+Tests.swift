#if DEBUG
  import CoreFoundation
  import CoreGraphics
  import Foundation
  @testable import MachPortSystem
  import Testing

  private final class RunLoopFakeHandle {
    let context: MachPortSystem.EventTap.Context

    init(_ context: MachPortSystem.EventTap.Context) {
      self.context = context
    }
  }

  private final class Calls {
    var values: [String] = []
  }

  private final class Handle {
    var value: RunLoopFakeHandle?
  }

  private func deliverOnRunLoop(
    owner: CFRunLoop,
    mode: CFRunLoopMode,
    context: MachPortSystem.EventTap.Context,
    event: CGEvent,
    delivered: UnsafeMutablePointer<Bool>,
  ) {
    CFRunLoopPerformBlock(owner, mode.rawValue) {
      #expect(context.deliver(type: .keyDown, event: event) == nil)
      delivered.pointee = true
      CFRunLoopStop(owner)
    }
    CFRunLoopWakeUp(owner)
    // A source keeps the run loop alive while its scheduled block executes.
    var sourceContext = CFRunLoopSourceContext()
    guard let source = CFRunLoopSourceCreate(nil, 0, &sourceContext) else {
      Issue.record("Could not create run-loop source")
      return
    }

    CFRunLoopAddSource(owner, source, mode)
    CFRunLoopRunInMode(mode, 2, false)
    CFRunLoopRemoveSource(owner, source, mode)
  }

  private func exerciseTap(
    _ tap: MachPortSystem.EventTap,
    calls: Calls,
    currentHandle: Handle,
    owner: CFRunLoop,
    mode: CFRunLoopMode,
  ) throws {
    try tap.start()
    #expect(tap.isRunning)
    try tap.reload()
    #expect(tap.isRunning)
    #expect(calls.values == ["start", "stop", "start"])

    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: true),
          let context = currentHandle.value?.context
    else {
      Issue.record("Could not create event or retrieve fake context")
      tap.stop()
      return
    }

    var delivered = false
    withUnsafeMutablePointer(to: &delivered) {
      deliverOnRunLoop(owner: owner, mode: mode, context: context, event: event, delivered: $0)
    }
    #expect(delivered)
    #expect(calls.values == ["start", "stop", "start", "callback", "stop"])
    tap.stop()
  }

  private func startAndWait(_ thread: Thread, finished: DispatchSemaphore) {
    thread.start()
    #expect(finished.wait(timeout: .now() + 5) == .success)
  }

  @Test func `tap lifecycle and callback stop on background run loop`() {
    let finished = DispatchSemaphore(value: 0)
    let thread = Thread {
      defer { finished.signal() }
      #expect(!Thread.isMainThread)
      let owner = CFRunLoopGetCurrent()!
      let mode = CFRunLoopMode.defaultMode!
      let calls = Calls()
      let currentHandle = Handle()
      var tap: MachPortSystem.EventTap?

      let operations = MachPortSystem.EventTap.Operations(
        start: { configuration, loop, context in
          #expect(!Thread.isMainThread)
          #expect(CFEqual(CFRunLoopGetCurrent(), owner))
          #expect(CFEqual(loop, owner))
          #expect(configuration.runLoopMode == mode)
          calls.values.append("start")
          let handle = RunLoopFakeHandle(context)
          currentHandle.value = handle
          return handle
        },
        stop: { handle, loop, actualMode in
          #expect(!Thread.isMainThread)
          #expect(CFEqual(CFRunLoopGetCurrent(), owner))
          #expect(CFEqual(loop, owner))
          #expect(actualMode == mode)
          #expect(handle === currentHandle.value)
          calls.values.append("stop")
          currentHandle.value = nil
        },
      )
      tap = .init(
        configuration: .init(runLoopMode: mode),
        syntheticSignature: 42,
        handler: { _ in
          #expect(CFEqual(CFRunLoopGetCurrent(), owner))
          calls.values.append("callback")
          tap?.stop()
          return .suppress
        },
        operations: operations,
      )

      do {
        guard let tap else { Issue.record("Tap was not created"); return }

        try exerciseTap(tap, calls: calls, currentHandle: currentHandle, owner: owner, mode: mode)
      } catch {
        Issue.record("Unexpected tap lifecycle failure: \(error)")
        tap?.stop()
      }
    }
    startAndWait(thread, finished: finished)
  }
#endif
