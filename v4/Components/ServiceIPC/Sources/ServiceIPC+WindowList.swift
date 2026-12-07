public extension ServiceIPC {
  enum WindowScope: String, Codable, Sendable {
    case visible, all, focused
  }

  struct WindowList: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
      public struct Frame: Codable, Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
          self.x = x
          self.y = y
          self.width = width
          self.height = height
        }

        var isValid: Bool {
          [x, y, width, height].allSatisfy(\.isFinite) && width >= 0 && height >= 0
        }
      }

      public let id: UInt32
      public let pid: Int32
      public let app: String
      public let bundleID: String?
      public let layer: Int
      public let isOnScreen: Bool
      public let frame: Frame
      public let spaceIDs: [UInt64]?

      public init(
        id: UInt32, pid: Int32, app: String, bundleID: String?, layer: Int, isOnScreen: Bool,
        frame: Frame, spaceIDs: [UInt64]?,
      ) {
        self.id = id
        self.pid = pid
        self.app = app
        self.bundleID = bundleID
        self.layer = layer
        self.isOnScreen = isOnScreen
        self.frame = frame
        self.spaceIDs = spaceIDs
      }
    }

    public let windows: [Row]
    public let focusedWindowID: UInt32?

    var isValidPointerResult: Bool {
      guard windows.count == 1, let window = windows.first else { return false }

      return window.id != 0 && window.pid > 0 && window.isOnScreen && window.frame.isValid
        && (focusedWindowID == nil || focusedWindowID == window.id)
    }

    public init(windows: [Row], focusedWindowID: UInt32?) {
      self.windows = windows
      self.focusedWindowID = focusedWindowID
    }
  }
}
