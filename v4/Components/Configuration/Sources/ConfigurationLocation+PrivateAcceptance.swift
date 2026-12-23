import Foundation

public extension ConfigurationLocation {
  var allowsPrivateEditing: Bool {
    #if PRIVATE_ACCEPTANCE
    let checked = try? Self.privateAcceptance(
      arguments: ["editor", "--configuration", url.path], root: url.deletingLastPathComponent().path,
    )
    return !isDefault && checked?.url == url
    #else
    return false
    #endif
  }

  #if PRIVATE_ACCEPTANCE
  static func privateAcceptance(arguments: [String], root: String?) throws -> Self {
    let manager = FileManager.default
    let temporary = manager.temporaryDirectory.resolvingSymlinksInPath()
    let prefix = "kc-private-"
    guard let root else { throw CocoaError(.fileReadNoPermission) }

    // A full UUID under macOS's user temp directory exceeds sockaddr_un.sun_path.
    let id = URL(filePath: root).lastPathComponent.dropFirst(prefix.count)
    guard (id.count == 16 && id.allSatisfy(\.isHexDigit)) || UUID(uuidString: String(id)) != nil,
          root == temporary.appending(path: prefix + id).path,
          arguments.count == 3, arguments.dropFirst() == ["--configuration", root + "/workflows.json"]
    else { throw CocoaError(.fileReadNoPermission) }

    func check(_ path: String, type: FileAttributeType, mode: Int) throws {
      let attributes = try manager.attributesOfItem(atPath: path)
      guard attributes[.type] as? FileAttributeType == type,
            attributes[.ownerAccountID] as? UInt32 == geteuid(),
            attributes[.posixPermissions] as? Int == mode,
            type == .typeDirectory || attributes[.referenceCount] as? Int == 1
      else { throw CocoaError(.fileReadNoPermission) }
    }
    try check(root, type: .typeDirectory, mode: 0o700)
    try check(arguments[2], type: .typeRegular, mode: 0o600)
    return try resolve(in: arguments)
  }
  #endif
}
