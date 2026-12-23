import Foundation
import Migration
import Testing

@Test func `tidy conversion preserves repeated targets and rejects lossy plans`() throws {
  let rules = [["bundleIdentifier": "example", "tiling": "right"], ["bundleIdentifier": "example", "tiling": "left"]]
  func convert(_ plan: [String: Any]) throws -> Bool {
    let command = try V3WindowTidy.convert([
      "kind": ["tidy": ["command": plan]], "meta": ["id": "row", "name": "Tidy", "enabled": false],
    ])
    guard let command else { return false }

    #expect(command.planID == "inner" && command.meta.id == "row" && !command.meta.isEnabled)
    #expect(command.rules.map(\.tiling) == [.right, .left])
    return true
  }
  #expect(try convert(["id": "inner", "rules": rules]))
  #expect(try !convert(["id": "", "rules": rules]))
  #expect(try !convert(["id": "inner", "rules": rules, "future": true]))
  #expect(try !convert(["id": "inner", "rules": [["bundleIdentifier": "", "tiling": "left"]]]))
}
