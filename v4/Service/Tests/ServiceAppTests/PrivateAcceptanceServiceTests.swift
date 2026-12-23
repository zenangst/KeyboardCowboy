#if PRIVATE_ACCEPTANCE
import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

@Test func `private acceptance exposes workflow metadata without execution`() throws {
  let document = try ConfigurationReader.parse(
    Data(
      """
      [{"id":"private","name":"Private","groups":[
        {"id":"group","name":"Group","workflows":[
          {"id":"enabled","name":"Enabled","enabled":true},
          {"id":"disabled","name":"Disabled","enabled":false}
        ]}
      ]}]
      """.utf8,
    ),
  )

  let list = PrivateAcceptanceService.workflowList(from: document)
  #expect(list.workflows.map(\.id) == ["enabled", "disabled"])
  #expect(list.workflows.map(\.isEnabled) == [true, false])
  #expect(!list.isStale)
  #expect(throws: ServiceIPC.Failure.accessDenied) {
    try PrivateAcceptanceService.listen(at: "", document: document)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
func `private IPC loads the pending snapshot and rejects every execution channel`() throws {
  let manager = FileManager.default
  let source = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
  let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
  let root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: "kc-private-\(token)")
  try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? manager.removeItem(at: root) }
  let file = root.appending(path: "workflows.json")
  let bytes = try Data(contentsOf: URL(filePath: source))
  try bytes.write(to: file, options: .withoutOverwriting)
  try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  let location = try ConfigurationLocation.privateAcceptance(
    arguments: ["test", "--configuration", file.path], root: root.path,
  )
  let endpoint = ServiceIPC.Endpoint(directory: root.appending(path: "ipc"))
  func start(
    id: String = PrivateAcceptanceService.privateBundleID, running: Bool = false, wrongSocket: Bool = false,
  ) throws -> ServiceIPC.Server {
    try PrivateAcceptanceService.start(
      bundleID: id, productionRunning: running, arguments: ["test", "--configuration", file.path],
      environment: ["KC_PRIVATE_ROOT": root.path, "KC_SOCKET_DIRECTORY": wrongSocket ? "/" : endpoint.directory.path],
    )
  }
  #expect(throws: ServiceIPC.Failure.accessDenied) { try start(id: PrivateAcceptanceService.productionBundleID) }
  #expect(throws: ServiceIPC.Failure.unavailable) { try start(running: true) }
  #expect(throws: ServiceIPC.Failure.accessDenied) { try start(wrongSocket: true) }
  #expect(!manager.fileExists(atPath: endpoint.directory.path))
  let server = try start()
  defer { server.stop() }
  #expect(try ServiceIPC.status(at: endpoint).status?.serviceVersion == "private-acceptance")
  let expected = try ConfigurationReader.parse(bytes).configurations.flatMap(\.groups).flatMap(\.workflows)
  let listed = try #require(ServiceIPC.workflowList(at: endpoint).workflowList)
  #expect(listed.workflows.map(\.id) == expected.map(\.id))
  #expect(try ServiceIPC.runWorkflow("fixture", at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.runCommand("window.fill", at: endpoint).error == .unsupportedMethod)
  #expect(throws: ServiceIPC.Failure.unsupportedMethod) {
    try ServiceIPC.runEditorWorkflow("fixture", configurationDigest: location.snapshotDigest(for: bytes), at: endpoint)
  }
  #expect(try Data(contentsOf: file) == bytes)
}
#endif
