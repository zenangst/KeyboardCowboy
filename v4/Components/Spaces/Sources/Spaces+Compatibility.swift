import Foundation

extension Spaces {
  struct Compatibility: Sendable {
    enum WindowMove: Sendable {
      case bridgeThenDrag, dragOnly, unsupported
    }

    let version: OperatingSystemVersion

    var supportsSpaces: Bool { version.majorVersion == 27 }

    var windowMove: WindowMove {
      guard supportsSpaces else { return .unsupported }

      // 27.2.1 accepts the bridge. On 27.3 it still resolves, but WindowManager rejects the request.
      return version.minorVersion <= 2 ? .bridgeThenDrag : .dragOnly
    }
  }

  static let compatibility = Compatibility(version: ProcessInfo.processInfo.operatingSystemVersion)
  public static var isSupported: Bool { compatibility.supportsSpaces }
}
