import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

@Test func `diagnostics rotate privately and expire after seven UTC days`() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let log = RunDiagnostics(directory: directory, limit: 48)
  let day = Date(timeIntervalSince1970: 86400)
  for event in ["first", "second", "third"] { log.record(event, at: day) }
  log.close()
  let latest = directory.appending(path: "runs-1.log")
  let previous = directory.appending(path: "runs-1-previous.log")
  #expect(try String(contentsOf: latest, encoding: .utf8).contains("third"))
  #expect(try String(contentsOf: previous, encoding: .utf8).contains("second"))
  let manager = FileManager.default
  #expect(try manager.attributesOfItem(atPath: latest.path)[.posixPermissions] as? Int == 0o600)
  #expect(try manager.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int == 0o700)
  log.record("current", at: day.addingTimeInterval(7 * 86400))
  log.close()
  #expect(try manager.contentsOfDirectory(atPath: directory.path) == ["runs-8.log"])
}
