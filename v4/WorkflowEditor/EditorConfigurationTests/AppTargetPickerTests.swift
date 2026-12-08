import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `choosing an application reads its bundle identity from the selected URL`() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let url = directory.appending(path: "Renamed.app")
  let contents = url.appending(path: "Contents")
  try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }

  let plist = [
    "CFBundleIdentifier": "com.example.RealIdentity",
    "CFBundleName": "Original Name",
    "CFBundlePackageType": "APPL",
  ]
  let data = try PropertyListEncoder().encode(plist)
  try data.write(to: contents.appending(path: "Info.plist"))

  let app = try AppTargetPicker.application(at: url)
  #expect(app.bundleIdentifier == "com.example.RealIdentity")
  #expect(app.bundleName == "Original Name")
  #expect(app.path == url.path)
  #expect(throws: ConfigurationWriter.SaveError.invalidOpenApplication) {
    try AppTargetPicker.application(at: directory)
  }
  #expect(throws: ConfigurationWriter.SaveError.invalidOpenApplication) {
    try AppTargetPicker.application(at: directory.appending(path: "Missing.app"))
  }
}
