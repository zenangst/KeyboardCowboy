import Foundation

public extension ServiceIPC {
  struct SpaceList: Codable, Equatable, Sendable {
    public struct Group: Codable, Equatable, Sendable {
      public let displayIdentifier: String
      public let displayID: UInt32?
      public let displayUUID: UUID?
      public let currentSpaceID: UInt64?
      public let spaces: [Row]

      public init(
        displayIdentifier: String, displayID: UInt32?, displayUUID: UUID?, currentSpaceID: UInt64?, spaces: [Row],
      ) {
        self.displayIdentifier = displayIdentifier
        self.displayID = displayID
        self.displayUUID = displayUUID
        self.currentSpaceID = currentSpaceID
        self.spaces = spaces
      }
    }

    public struct Row: Codable, Equatable, Sendable {
      public let id: UInt64
      public let uuid: UUID?
      public let type: UInt64?
      public let desktopNumber: Int?
      public let isFullscreen: Bool?
      public let isVisible: Bool?

      public init(id: UInt64, uuid: UUID?, type: UInt64?, desktopNumber: Int?, isFullscreen: Bool?, isVisible: Bool?) {
        self.id = id
        self.uuid = uuid
        self.type = type
        self.desktopNumber = desktopNumber
        self.isFullscreen = isFullscreen
        self.isVisible = isVisible
      }
    }

    public let groups: [Group]

    public init(groups: [Group]) {
      self.groups = groups
    }

    var isValidSingleResult: Bool {
      guard groups.count == 1, let group = groups.first else { return false }

      return group.spaces.count == 1 && group.spaces[0].id != 0
    }
  }
}
