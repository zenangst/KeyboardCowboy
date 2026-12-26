import CoreFoundation
import CoreGraphics
import Darwin
import Foundation
import Synchronization

private struct MembershipComparison {
  static let interval = 20

  struct Result {
    private(set) var reads = 0
    private(set) var confirmedAt: Int?

    mutating func record(_ confirmed: Bool, at elapsed: Int) {
      reads += 1
      if confirmed { confirmedAt = elapsed }
    }

    var summary: String {
      let confirmation = confirmedAt.map { "\($0) ms" } ?? "unconfirmed"
      return "\(confirmation), \(reads) reads"
    }
  }

  private(set) var nextPoll = 0
  private var usedWakeSlot = false
  private(set) var polling = Result()
  private(set) var wakeAndPolling = Result()

  mutating func observe(at elapsed: Int, woke: Bool, read: () -> Bool) {
    let scheduled = elapsed >= nextPoll
    if scheduled {
      nextPoll = (elapsed / Self.interval + 1) * Self.interval
      usedWakeSlot = false
    }

    let checkPolling = scheduled && polling.confirmedAt == nil
    let checkWake = (scheduled || (woke && !usedWakeSlot)) && wakeAndPolling.confirmedAt == nil
    guard checkPolling || checkWake else { return }

    let confirmed = read()
    if checkPolling { polling.record(confirmed, at: elapsed) }
    if checkWake { wakeAndPolling.record(confirmed, at: elapsed) }
    if !scheduled { usedWakeSlot = true }
  }

  var summary: String {
    "polling: \(polling.summary); wake + polling: \(wakeAndPolling.summary)"
  }
}

private struct WakeCounts: Equatable {
  static let codes: [UInt32] = [1325, 1326]
  let window: UInt32
  private(set) var code1325 = 0
  private(set) var code1326 = 0

  mutating func receive(_ code: UInt32, data: UnsafeRawPointer?, length: Int) {
    guard length >= 12, let data else { return }

    receive(code, for: data.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
  }

  mutating func receive(_ code: UInt32, for eventWindow: UInt32) {
    guard eventWindow == window else { return }

    switch code {
    case 1325: code1325 += 1
    case 1326: code1326 += 1
    default: break
    }
  }
}

private struct SelfTestCase {
  let name: String
  let events: [Int: [UInt32]]
  var arrival: Int? = 52
  var unrelatedWindowAt: Int?
  let wakeTime: Int?
  let wakeReads: Int

  func verify() {
    let destination: Set<UInt64> = [2]
    var comparison = MembershipComparison()
    var counts = WakeCounts(window: 1)
    for elapsed in 0 ..< 1000 {
      let previous = counts
      for code in events[elapsed, default: []] {
        counts.receive(code, for: elapsed == unrelatedWindowAt ? 2 : 1)
      }
      comparison.observe(at: elapsed, woke: counts != previous) {
        let membership: Set<UInt64>? = switch elapsed {
        case 0 ..< 25: [1]
        case 25 ..< 35: nil
        case 35 ..< 45: [1, 2]
        case let time where time >= (arrival ?? 1000): destination
        default: []
        }
        return membership == destination
      }
    }
    precondition(comparison.polling.confirmedAt == (arrival == nil ? nil : 60), name)
    precondition(comparison.polling.reads == (arrival == nil ? 50 : 4), name)
    precondition(comparison.wakeAndPolling.confirmedAt == wakeTime, name)
    precondition(comparison.wakeAndPolling.reads == wakeReads, name)
    print("\(name): \(comparison.summary)")
  }
}

private func selfTest() {
  let cases: [SelfTestCase] = [
    .init(name: "timely", events: [53: [1325]], wakeTime: 53, wakeReads: 4),
    .init(name: "missed", events: [:], wakeTime: 60, wakeReads: 4),
    .init(name: "delayed", events: [75: [1326]], wakeTime: 60, wakeReads: 4),
    .init(name: "duplicate", events: [53: [1325, 1325], 55: [1325]], arrival: 54, wakeTime: 60, wakeReads: 5),
    .init(name: "other window and code", events: [53: [1326], 54: [999]],
          unrelatedWindowAt: 53, wakeTime: 60, wakeReads: 4),
    .init(name: "matching wake without change", events: [34: [1326]], wakeTime: 60, wakeReads: 5),
    .init(name: "unavailable or ambiguous", events: [33: [1325], 77: [1326]],
          arrival: nil, wakeTime: nil, wakeReads: 52),
  ]
  for scenario in cases { scenario.verify() }
  verifyPayloadFilter()
  print("Offline self-test passed")
}

private func verifyPayloadFilter() {
  var counts = WakeCounts(window: 42)
  let bytes = [UInt8](repeating: 0, count: 9) + withUnsafeBytes(of: UInt32(42)) { Array($0) }
  bytes.withUnsafeBytes { buffer in
    let payload = buffer.baseAddress?.advanced(by: 1)
    counts.receive(1325, data: nil, length: 12)
    counts.receive(1325, data: payload, length: 11)
    precondition(counts.code1325 == 0)
    counts.receive(1325, data: payload, length: 12)
    precondition(counts.code1325 == 1)
  }
  print("Payload filter: nil and short ignored; unaligned fixture ID accepted")
}

private struct SkyLight {
  typealias Callback = @convention(c) (
    UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32,
  ) -> Void
  typealias Register = @convention(c) (Int32, Callback, UInt32, UnsafeMutableRawPointer?) -> Int32
  typealias WatchWindows = @convention(c) (Int32, UnsafePointer<UInt32>?, Int32) -> Int32
  typealias Connection = @convention(c) () -> Int32
  typealias Membership = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
  typealias GetEventPort = @convention(c) (Int32, UnsafeMutablePointer<mach_port_t>) -> Int32
  typealias NextEvent = @convention(c) (Int32) -> Unmanaged<CGEvent>?
  typealias SetPortOptions = @convention(c) (CFMachPort, Int32) -> Void

  static let counts = Mutex<WakeCounts?>(nil)
  static let notify: Callback = { code, data, length, _, _ in
    counts.withLock { $0?.receive(code, data: data, length: length) }
  }

  static let live = SkyLight()

  let connection: Int32
  let register: Register
  let remove: Register
  let watchWindows: WatchWindows
  let membership: Membership
  let getEventPort: GetEventPort
  let nextEvent: NextEvent
  let setPortOptions: SetPortOptions

  private init?() {
    // Keep the image loaded until exit so callbacks cannot outlive their code.
    guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL),
          let connect = dlsym(library, "SLSMainConnectionID"),
          let register = dlsym(library, "SLSRegisterConnectionNotifyProc"),
          let remove = dlsym(library, "SLSRemoveConnectionNotifyProc"),
          let watchWindows = dlsym(library, "SLSRequestNotificationsForWindows"),
          let membership = dlsym(library, "SLSCopySpacesForWindows"),
          let getEventPort = dlsym(library, "SLSGetEventPort"),
          let nextEvent = dlsym(library, "SLEventCreateNextEvent"),
          let setPortOptions = dlsym(library, "_CFMachPortSetOptions") else { return nil }

    connection = unsafeBitCast(connect, to: Connection.self)()
    self.register = unsafeBitCast(register, to: Register.self)
    self.remove = unsafeBitCast(remove, to: Register.self)
    self.watchWindows = unsafeBitCast(watchWindows, to: WatchWindows.self)
    self.membership = unsafeBitCast(membership, to: Membership.self)
    self.getEventPort = unsafeBitCast(getEventPort, to: GetEventPort.self)
    self.nextEvent = unsafeBitCast(nextEvent, to: NextEvent.self)
    self.setPortOptions = unsafeBitCast(setPortOptions, to: SetPortOptions.self)
  }

  func readMembership(_ window: UInt32) -> Set<UInt64>? {
    let windows = [NSNumber(value: window)] as CFArray
    let values = membership(connection, 0x7, windows)?.takeRetainedValue() as? [NSNumber]
    return values.map { Set($0.map(\.uint64Value)) }
  }

  func eventPort() -> CFMachPort? {
    var name: mach_port_t = 0
    guard getEventPort(connection, &name) == 0, name != 0,
          let port = CFMachPortCreateWithPort(nil, name, { _, _, _, _ in
            guard let sky = SkyLight.live else { return }

            // Drain a bounded batch from this CLI's own event queue without inspecting records.
            for _ in 0 ..< 32 {
              guard let event = sky.nextEvent(sky.connection) else { break }

              event.release()
            }
          }, nil, nil) else { return nil }

    setPortOptions(port, 0x40)
    return port
  }
}

private func reportError(_ message: String) {
  FileHandle.standardError.write(Data("\(message)\n".utf8))
}

private func observeFixture(window: UInt32, destination: UInt64, seconds: Int) -> Bool {
  // The process watchdog also bounds a blocked private call.
  alarm(UInt32(seconds + 2))
  defer { alarm(0) }
  guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27,
        let sky = SkyLight.live, sky.connection != 0,
        let initial = sky.readMembership(window), initial.count == 1, initial != [destination],
        let port = sky.eventPort()
  else {
    reportError("Live setup failed: requires macOS 27, a readable fixture on one other Space, and SkyLight APIs.")
    return false
  }

  defer { CFMachPortInvalidate(port) }
  guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
    reportError("Could not create the SkyLight event source.")
    return false
  }

  let mode = CFRunLoopMode.defaultMode
  let runLoop = CFRunLoopGetCurrent()
  CFRunLoopAddSource(runLoop, source, mode)
  defer { CFRunLoopRemoveSource(runLoop, source, mode) }

  return withNotifications(sky, window: window) {
    compareLive(seconds: seconds) { sky.readMembership(window) == [destination] }
  }
}

private func compareLive(seconds: Int, fixtureIsAtDestination: () -> Bool) {
  let start = DispatchTime.now().uptimeNanoseconds
  FileHandle.standardOutput.write(Data("Ready: handlers registered and fixture watch requested (\(seconds) s).\n".utf8))
  let deadline = seconds * 1000
  var comparison = MembershipComparison()
  var previous = SkyLight.counts.withLock { $0 }
  while true {
    let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    guard elapsed < deadline else { break }

    let counts = SkyLight.counts.withLock { $0 }
    comparison.observe(at: elapsed, woke: counts != previous, read: fixtureIsAtDestination)
    previous = counts
    let until = min(comparison.nextPoll, deadline)
    let now = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    if now < until {
      CFRunLoopRunInMode(.defaultMode, Double(until - now) / 1000, true)
    }
  }
  let counts = SkyLight.counts.withLock { $0 }
  print("Fixture callbacks: 1325=\(counts?.code1325 ?? 0) 1326=\(counts?.code1326 ?? 0)")
  print("Membership reads timed from observation start: \(comparison.summary)")
}

private func withNotifications(_ sky: SkyLight, window: UInt32, observe: () -> Void) -> Bool {
  var registered: [UInt32] = []
  SkyLight.counts.withLock { $0 = WakeCounts(window: window) }
  defer {
    SkyLight.counts.withLock { $0 = nil }
    for code in registered where sky.remove(sky.connection, SkyLight.notify, code, nil) != 0 {
      reportError("Could not unregister \(code); the process is exiting.")
    }
  }
  for code in WakeCounts.codes {
    let status = sky.register(sky.connection, SkyLight.notify, code, nil)
    guard status == 0 else {
      reportError("Could not register \(code) (status \(status)).")
      return false
    }

    registered.append(code)
  }
  defer {
    if sky.watchWindows(sky.connection, nil, 0) != 0 {
      reportError("Could not clear the fixture watch; the process is exiting.")
    }
  }
  var fixture = window
  let status = sky.watchWindows(sky.connection, &fixture, 1)
  guard status == 0 else {
    reportError("Could not request fixture notifications (status \(status)).")
    return false
  }

  observe()
  return true
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["--self-test"] {
  selfTest()
  exit(0)
}

guard arguments.count == 4, arguments[0] == "--live-disposable-session",
      let window = UInt32(arguments[1]), window > 0,
      let destination = UInt64(arguments[2]), destination > 0,
      let seconds = Int(arguments[3]), (1 ... 15).contains(seconds)
else {
  reportError("Usage: swift -swift-version 6 Scripts/SpaceMembershipWakeProbe.swift --self-test")
  reportError("Live (disposable login and fixture only): "
    + "--live-disposable-session WINDOW_ID DESTINATION_SPACE_ID SECONDS")
  exit(2)
}

exit(observeFixture(window: window, destination: destination, seconds: seconds) ? 0 : 1)
