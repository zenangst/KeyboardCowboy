#if PRIVATE_ACCEPTANCE
import Configuration
import Foundation
import Testing

@Test func `private acceptance requires one explicit owner-only disposable file`() throws {
  let manager = FileManager.default
  let root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: "kc-private-\(UUID())")
  let file = root.appending(path: "workflows.json")
  try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? manager.removeItem(at: root) }
  try Data().write(to: file)
  try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  let args = ["test", "--configuration", file.path]
  func load() throws -> ConfigurationLocation {
    try .privateAcceptance(arguments: args, root: root.path)
  }
  let location = try load()
  #expect(!location.isDefault && location.url.path == file.path)
  #expect(throws: CocoaError.self) { try ConfigurationLocation.privateAcceptance(arguments: args, root: nil) }
  for invalid in [[], ["test"], args + ["--enable-modifier-remaps"], ["test", "--configuration", root.path]] {
    #expect(throws: CocoaError.self) {
      try ConfigurationLocation.privateAcceptance(arguments: invalid, root: root.path)
    }
  }
  try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
  #expect(throws: CocoaError.self) { try load() }
  try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  let other = root.appending(path: "other")
  try manager.linkItem(at: file, to: other)
  #expect(throws: CocoaError.self) { try load() }
  try manager.removeItem(at: file)
  try manager.createSymbolicLink(at: file, withDestinationURL: other)
  #expect(throws: CocoaError.self) { try load() }
  #expect(!location.allowsPrivateEditing)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
func `private native session edits a disposable copy but cannot activate it`() async throws {
  let manager = FileManager.default
  let source = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
  let bytes = try Data(contentsOf: URL(filePath: source))
  let root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: "kc-private-\(UUID())")
  let file = root.appending(path: "workflows.json")
  try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? manager.removeItem(at: root) }
  try bytes.write(to: file, options: .withoutOverwriting)
  try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  let location = try ConfigurationLocation.privateAcceptance(
    arguments: ["test", "--configuration", file.path], root: root.path,
  )
  let original = try ConfigurationReader.load(from: location.url)
  let groups = try #require(original.configurations.first?.groups)
  let index = try #require(groups.firstIndex { !$0.workflows.isEmpty })
  let workflows = groups.flatMap(\.workflows)
  #expect(workflows.count == 1370)
  #expect(workflows.flatMap(\.commands).count == 1926)
  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    $0.configurations[0].groups[index].workflows[0].name = "Private session"
  }
  try ConfigurationWriter.save(edit, at: location)
  let reopened = try ConfigurationReader.load(from: location.url)
  #expect(reopened.source == edit.document.source)
  #expect(reopened.configurations[0].groups[index].workflows[0].name == "Private session")
  #expect(reopened.file?.requiresActivationReview == true)
  #expect(throws: ConfigurationWriter.SaveError.conflict) { try ConfigurationWriter.save(edit, at: location) }
  let approval = try await ConfigurationWriter.prepareActivationApproval(in: reopened)
  #expect(throws: ConfigurationWriter.SaveError.readOnlyLocation) {
    try ConfigurationWriter.save(approval, at: location)
  }
  #expect(try Data(contentsOf: file) == reopened.source)
  #expect(try Data(contentsOf: URL(filePath: source)) == bytes)
}
#endif
