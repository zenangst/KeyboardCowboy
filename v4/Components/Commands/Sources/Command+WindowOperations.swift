import Foundation

public extension Command {
  struct WindowManagement: MetaDataProviding {
    public enum Direction: String, Codable, Sendable {
      case topLeading, top, topTrailing, leading, trailing, bottomLeading, bottom, bottomTrailing
    }

    public enum DisplayMode: String, Codable, Sendable { case center, relative }

    public enum Kind: Hashable, Codable, Sendable {
      case center, fullscreen(padding: Int)
      case move(by: Int, direction: Direction, padding: Int, constrainedToScreen: Bool)
      case increaseSize(by: Int, direction: Direction, padding: Int, constrainedToScreen: Bool)
      case decreaseSize(by: Int, direction: Direction, constrainedToScreen: Bool)
      case anchor(position: Direction, padding: Int)
      case moveToNextDisplay(mode: DisplayMode)

      public var isValid: Bool {
        switch self {
        case .center, .moveToNextDisplay: true
        case let .fullscreen(padding), let .anchor(_, padding): padding >= 0
        case let .move(distance, _, padding, _), let .increaseSize(distance, _, padding, _):
          distance >= 0 && padding >= 0
        case let .decreaseSize(distance, _, _): distance >= 0
        }
      }
    }

    public let kind: Kind
    public var meta: Metadata

    public init(kind: Kind, meta: Metadata = .init()) {
      self.kind = kind
      self.meta = meta
    }
  }

  struct WindowTidy: MetaDataProviding {
    public struct Rule: Hashable, Codable, Sendable {
      public static let supportedTilings: [WindowTiling.Kind] = [
        .left, .right, .top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight, .center, .fill,
      ]

      public let bundleIdentifier: String
      public let tiling: WindowTiling.Kind

      public var isValid: Bool {
        !bundleIdentifier.isEmpty && Self.supportedTilings.contains(tiling)
      }

      public init(bundleIdentifier: String, tiling: WindowTiling.Kind) {
        self.bundleIdentifier = bundleIdentifier
        self.tiling = tiling
      }
    }

    public let planID: String?
    public let rules: [Rule]
    public var meta: Metadata

    public init(planID: String? = UUID().uuidString, rules: [Rule] = [], meta: Metadata = .init()) {
      self.planID = planID
      self.rules = rules
      self.meta = meta
    }
  }

  struct WindowSystem: MetaDataProviding {
    public enum Kind: String, CaseIterable, Codable, Sendable { case fillAllOpenWindows, minimizeAllOpenWindows }

    public let kind: Kind
    public var meta: Metadata

    public init(kind: Kind, meta: Metadata = .init()) {
      self.kind = kind
      self.meta = meta
    }
  }
}
