import ApplicationServices
import CoreGraphics
import Foundation

public enum Spaces {
  public enum Direction: String, Sendable {
    case next, previous

    func sign(naturalScrolling: Bool) -> Double {
      (self == .next) == naturalScrolling ? -1 : 1
    }
  }

  public enum SwipeTravel: String, Sendable {
    case standard, reduced, minimal, commit

    func progress(for phase: Phase) -> Double {
      switch self {
      case .standard: 0.1
      case .reduced: 0.05
      case .minimal: 0.03
      // Avoid dragging the desktop before the fling, but keep the validated
      // terminal progress. Near-zero progress throughout can land unpainted.
      case .commit: phase == .ended ? 0.1 : 0.000016
      }
    }
  }

  @MainActor
  public struct Swipe {
    fileprivate let phases: [[CGEvent]]

    /// Posts the prepared gesture(s) back to back. Reports submission, not arrival.
    public func post() -> Bool {
      guard Spaces.canPostSwipe else { return false }

      for phase in phases {
        for event in phase { event.post(tap: .cgSessionEventTap) }
      }
      return true
    }
  }

  public static var isSupported: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 }

  @MainActor
  public static var canPostSwipe: Bool {
    isSupported && AXIsProcessTrusted() && CGPreflightPostEventAccess()
  }

  /// Prepares all phases together so a failed encoding cannot post half a gesture.
  @MainActor
  public static func prepareSwipe(_ direction: Direction, travel: SwipeTravel = .standard) -> Swipe? {
    prepareSwipes(direction, count: 1, travel: travel)
  }

  /// Prepares an uninterrupted burst to an ID in the supplied snapshot.
  @MainActor
  public static func prepareJump(from start: Snapshot, toSpace id: UInt64, travel: SwipeTravel = .standard) -> Swipe? {
    guard let steps = start.distance(toSpace: id), steps != 0 else { return nil }

    return prepareSwipes(steps > 0 ? .next : .previous, count: abs(steps), travel: travel)
  }

  @MainActor
  private static func prepareSwipes(_ direction: Direction, count: Int, travel: SwipeTravel) -> Swipe? {
    guard isSupported else { return nil }

    let naturalScrolling = CFPreferencesCopyAppValue(
      "com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication,
    ) as? Bool ?? true
    var phases: [[CGEvent]] = []
    for _ in 0 ..< count {
      guard let swipe = events(direction: direction, naturalScrolling: naturalScrolling, travel: travel) else { return nil }

      phases.append(contentsOf: swipe)
    }
    return Swipe(phases: phases)
  }

  // Experimental macOS 27 wire format. See noswoosh and iss for the reverse-engineering background.
  enum Phase: UInt32, CaseIterable {
    case began = 1, changed = 2, ended = 4
  }

  // These control travel and fling, not animation duration. In particular,
  // zero progress can commit without painting the destination on macOS 27.
  static let position = 0.1
  static let fling = 9999.0

  static func events(direction: Direction, naturalScrolling: Bool, travel: SwipeTravel = .standard) -> [[CGEvent]]? {
    let sign = direction.sign(naturalScrolling: naturalScrolling)
    var sequence: [[CGEvent]] = []
    for phase in Phase.allCases {
      let timestamp = mach_absolute_time()
      guard let dock = CGEvent(source: nil), let companion = CGEvent(source: nil) else { return nil }

      dock.setIntegerValueField(field(55), value: 30) // DockControl
      dock.setIntegerValueField(field(110), value: 23) // Dock swipe
      dock.setIntegerValueField(field(123), value: 1) // Horizontal
      dock.setIntegerValueField(field(132), value: Int64(phase.rawValue))
      dock.setIntegerValueField(field(134), value: Int64(phase.rawValue)) // Phase alias
      dock.setDoubleValueField(field(138), value: 3) // Zoom delta Y
      dock.setDoubleValueField(field(169), value: Double(timestamp)) // Source PID alias
      dock.setDoubleValueField(field(124), value: sign * travel.progress(for: phase))
      dock.setDoubleValueField(field(125), value: position)
      if phase == .ended { dock.setDoubleValueField(field(129), value: sign * fling) }
      companion.setIntegerValueField(field(55), value: 29)

      guard var bytes = dock.__data(allocator: nil) as Data?, bytes.starts(with: [0, 0, 0, 2]) else { return nil }

      bytes.append(record(phase: phase, sign: sign, timestamp: timestamp, travel: travel))
      guard let augmented = CGEvent(withDataAllocator: nil, data: bytes as CFData) else { return nil }

      sequence.append([augmented, companion])
    }
    return sequence
  }

  // Serialized CGEvent field 4205 wraps a packed LE IOHID queue record.
  static func record(phase: Phase, sign: Double, timestamp: UInt64, travel: SwipeTravel = .standard) -> Data {
    let ended = phase == .ended
    var bytes = Data([0, ended ? 96 : 68, 0x10, 0x6D])
    func append(_ value: some FixedWidthInteger) {
      Swift.withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }
    // Queue header: timestamp, sender, options, attributes, event count.
    append(timestamp)
    append(UInt64(0))
    append(UInt32(0))
    append(UInt32(0))
    append(UInt32(ended ? 2 : 1))
    // Fluid touch: record header, position, mask, motion, flavor, progress.
    for word: UInt32 in [40, 23, phase.rawValue << 24, 0] { append(word) }
    append(Int32(position * 65536))
    for _ in 0 ..< 3 { append(UInt32(0)) }
    append(UInt16(1))
    append(UInt16(3))
    append(Int32(sign * travel.progress(for: phase) * 65536))
    if ended {
      // Velocity record at depth 1, with only the X component set.
      for word: UInt32 in [28, 9, 0, 1] { append(word) }
      append(Int32(sign * fling * 65536))
      append(UInt64(0))
    }
    return bytes
  }

  private static func field(_ rawValue: UInt32) -> CGEventField {
    unsafeBitCast(rawValue, to: CGEventField.self)
  }
}
