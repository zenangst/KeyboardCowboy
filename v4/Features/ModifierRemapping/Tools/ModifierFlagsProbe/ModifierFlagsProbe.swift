import CoreGraphics
import Darwin
import Foundation
import MachPortSystem
import ModifierRemappingFeature

@main
@MainActor
struct ModifierFlagsProbe {
  private typealias Modifier = ModifierRemapping.Modifier
  private struct ExpectedEdge {
    let changed: Modifier
    let leftHeld: Bool
    let rightHeld: Bool
  }

  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--tab-fn-self-test"] {
      exit(TabFnProbe.selfTest() ? 0 : 1)
    }
    if isSpecialProbe(arguments) {
      runSpecialProbe(arguments)
      return
    }
    guard arguments.isEmpty || arguments == ["--control"] else {
      print("""
      Usage: ModifierFlagsProbe [--control | --tap-hold | --escape-tap-hold | --tab-fn-self-test]
      Default and --control observe flags without modifying events.
      Launch tap-hold and --tab-fn with Tools/run-tap-hold-probe.sh.
      The Tab / Fn self-test checks the witness without opening a window.
      """)
      exit(arguments == ["--help"] ? 0 : 2)
    }

    do {
      try exit(check(useControl: arguments == ["--control"]))
    } catch {
      say("Modifier flags probe could not start: \(error).")
      exit(2)
    }
  }

  private static func isSpecialProbe(_ arguments: [String]) -> Bool {
    let escapeSource = arguments.first == "--escape-tap-hold"
    return (arguments.first == "--tab-fn" && arguments.count == 2)
      || ((arguments.first == "--tap-hold" || escapeSource) && arguments.count <= 2)
  }

  private static func runSpecialProbe(_ arguments: [String]) {
    let escapeSource = arguments.first == "--escape-tap-hold"
    let tabFn = arguments.first == "--tab-fn" && arguments.count == 2
    let result = specialProbeResult(tabFn: tabFn, escapeSource: escapeSource)
    writeSpecialProbeResult(result, arguments: arguments, tabFn: tabFn)
    if !tabFn { say(result.message) }
    exit(result.code)
  }

  private static func specialProbeResult(tabFn: Bool, escapeSource: Bool) -> (message: String, code: Int32) {
    do {
      if tabFn {
        return try (TabFnProbe.run(), 0)
      }
      try ModifierTapHoldProbe.run(escapeSource: escapeSource)
      let hold = escapeSource ? "Control" : "Shift"
      return (
        """
        PASS: one Escape pair; logical \(hold) released before the physical release; early \(hold)+A delivered once.
        """,
        0,
      )
    } catch {
      return ("FAIL: \(error)", 1)
    }
  }

  private static func writeSpecialProbeResult(
    _ result: (message: String, code: Int32),
    arguments: [String],
    tabFn: Bool,
  ) {
    guard arguments.count == 2, let resultPath = arguments.last else { return }

    do {
      try (result.message + "\n").write(to: URL(fileURLWithPath: resultPath), atomically: true, encoding: .utf8)
    } catch {
      let message = "Could not write the probe result: \(error)."
      if tabFn {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
      } else {
        say(message)
      }
      exit(2)
    }
  }

  private static func check(useControl: Bool) throws -> Int32 {
    guard CGPreflightListenEventAccess() else {
      say("Input Monitoring is unavailable. No modifier tap was started.")
      return 2
    }

    let left: Modifier = useControl ? .leftControl : .leftShift
    let right: Modifier = useControl ? .rightControl : .rightShift
    let name = useControl ? "Control" : "Shift"
    let expected = [
      ExpectedEdge(changed: left, leftHeld: true, rightHeld: false),
      ExpectedEdge(changed: right, leftHeld: true, rightHeld: true),
      ExpectedEdge(changed: left, leftHeld: false, rightHeld: true),
      ExpectedEdge(changed: right, leftHeld: false, rightHeld: false),
    ]
    var samples: [(keyCode: UInt16, flags: CGEventFlags)] = []
    var disruption: MachPortSystem.EventTap.Disruption?
    let tap = MachPortSystem.EventTap(
      configuration: .init(eventMask: 1 << CGEventType.flagsChanged.rawValue),
      syntheticSignature: Int64.random(in: 1 ..< Int64.max),
    ) { event in
      if let code = UInt16(exactly: event.keyCode) {
        let isObservedModifier = code == left.keyCode || code == right.keyCode
        if isObservedModifier, samples.count < expected.count {
          samples.append((code, event.event.flags))
        }
      }
      return .passThrough
    } onDisruption: {
      disruption = $0
    }
    defer { tap.stop() }
    try tap.start()

    say("Probe ready. Hold left \(name), then hold right \(name). Release left \(name), then release right \(name).")
    let deadline = ContinuousClock.now + .seconds(30)
    while samples.count < expected.count, disruption == nil, ContinuousClock.now < deadline {
      if CFRunLoopRunInMode(.defaultMode, 0.05, false) == .finished { break }
    }
    tap.stop()

    if let disruption {
      say("Modifier flags probe interrupted: \(disruption).")
      return 2
    }
    guard samples.count == expected.count else {
      say("Modifier flags probe timed out after \(samples.count) of four edges.")
      return 2
    }

    let passed = verify(samples, expected: expected, left: left, right: right)
    say(passed ? "Modifier flags probe passed." : "Modifier flags probe did not pass. Check the four edges in the log.")
    return passed ? 0 : 1
  }

  private static func verify(
    _ samples: [(keyCode: UInt16, flags: CGEventFlags)],
    expected: [ExpectedEdge],
    left: Modifier,
    right: Modifier,
  ) -> Bool {
    var passed = true
    for ((code, flags), step) in zip(samples, expected) {
      let leftPhase = Modifier.transition(keyCode: left.keyCode, flags: flags)?.phase
      let rightPhase = Modifier.transition(keyCode: right.keyCode, flags: flags)?.phase
      let matches = code == step.changed.keyCode
        && leftPhase == (step.leftHeld ? .down : .up) && rightPhase == (step.rightHeld ? .down : .up)
      print(
        "\(matches ? "PASS" : "FAIL") keycode=\(code) flags=0x\(String(flags.rawValue, radix: 16)) "
          + "left=\(String(describing: leftPhase)) right=\(String(describing: rightPhase))",
      )
      passed = passed && matches
    }
    return passed
  }

  static func say(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    let speech = Process()
    speech.executableURL = URL(filePath: "/usr/bin/say")
    speech.arguments = [message]
    try? speech.run()
  }
}
