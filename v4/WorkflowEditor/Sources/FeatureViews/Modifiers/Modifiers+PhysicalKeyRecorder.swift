import AppKit
import KeyCodeSystem
import SwiftUI

enum PhysicalKeyRecorderEvent {
  static func shouldCaptureKeyDown(isRepeat: Bool, isLabeled: Bool, capturedKeyCode: UInt16?) -> Bool {
    !isRepeat && isLabeled && capturedKeyCode == nil
  }

  static func shouldConsumeKeyUp(_ keyCode: UInt16, capturedKeyCode: UInt16?) -> Bool {
    capturedKeyCode == keyCode
  }
}

struct PhysicalKeyRecorder: View {
  let keyCode: UInt16
  let layout: KeyCodeSystem.Layout?
  let title: String
  let onKeyCode: (UInt16) -> Void

  @State private var keyDownMonitor: Any?
  @State private var keyUpMonitor: Any?
  @State private var capturedKeyCode: UInt16?

  var body: some View {
    HStack {
      Text("\(title): \(label(for: keyCode) ?? "Unavailable")")
      Button(keyDownMonitor == nil ? "Record…" : "Cancel") {
        if keyDownMonitor == nil { beginRecording() } else { stopRecording() }
      }
    }
    .onDisappear(perform: stopRecording)
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
      stopRecording()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
      stopRecording()
    }
  }

  private func beginRecording() {
    guard keyDownMonitor == nil else { return }

    capturedKeyCode = nil
    keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      let code = event.keyCode
      guard PhysicalKeyRecorderEvent.shouldCaptureKeyDown(
        isRepeat: event.isARepeat, isLabeled: label(for: code) != nil, capturedKeyCode: capturedKeyCode,
      ) else { return event }

      capturedKeyCode = code
      keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { event in
        guard PhysicalKeyRecorderEvent.shouldConsumeKeyUp(event.keyCode, capturedKeyCode: capturedKeyCode) else {
          return event
        }

        stopRecording()
        return nil
      }
      onKeyCode(code)
      return nil
    }
  }

  private func stopRecording() {
    guard keyDownMonitor != nil || keyUpMonitor != nil else { return }

    if let keyDownMonitor { NSEvent.removeMonitor(keyDownMonitor) }
    if let keyUpMonitor { NSEvent.removeMonitor(keyUpMonitor) }

    keyDownMonitor = nil
    self.keyUpMonitor = nil
    capturedKeyCode = nil
  }

  private func label(for code: UInt16) -> String? {
    let value = Int(code)
    if let special = KeyCodeSystem.specialKeys[value] { return special }
    guard let label = layout?.displayValue(for: value), !label.isEmpty else { return nil }

    return label
  }
}
