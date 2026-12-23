@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test func `inventory preserves AX positions and duplicates but never reuses compositor ownership`() throws {
  try withGeometryFixture { fixture, session, window in
    let first = try session.element(fixture.first)
    let windows = [first, session.application, window, first]
    var reads = 0
    func inventory() throws -> [CGWindowID?] {
      try session.verifiedWindowIDs(for: windows, ownedBy: 42, lookup: { $0 == fixture.first ? 7 : 8 }, rows: { ids in
        #expect(ids.sorted() == [7, 8])
        reads += 1
        return [
          [kCGWindowNumber: 8, kCGWindowOwnerPID: 42],
          [kCGWindowNumber: 7, kCGWindowOwnerPID: reads == 1 ? 42 : 43],
        ]
      })
    }
    let initial = try inventory()
    let changed = try inventory()
    #expect(initial == [7, nil, 8, 7])
    #expect(changed == [nil, nil, 8, nil])
    #expect(reads == 2)
  }
}

@Test func `inventory refuses missing conflicting or unexpected compositor descriptions`() {
  let first: NSDictionary = [kCGWindowNumber: 7, kCGWindowOwnerPID: 42]
  let second: NSDictionary = [kCGWindowNumber: 8, kCGWindowOwnerPID: 42]
  func check(_ rows: [NSDictionary]?) -> [CGWindowID?] {
    AXS.WindowID.verified([7, 8], ownedBy: 42) { _ in rows }
  }
  #expect(check(nil) == [nil, nil])
  #expect(check([first]) == [7, nil])
  #expect(check([first, first, second]) == [nil, 8])
  #expect(check([first, [kCGWindowNumber: 7, kCGWindowOwnerPID: 43], second]) == [nil, 8])
  #expect(check([first, [kCGWindowNumber: 8]]) == [7, nil])
  #expect(check([first, [kCGWindowNumber: 9, kCGWindowOwnerPID: 42]]) == [nil, nil])
}

@Test(arguments: [false, true])
func `cancelled inventory cannot return a window after AX or Quartz lookup`(duringQuartz: Bool) throws {
  let request = AXS.Request()
  try withGeometryFixture(request: request) { _, session, window in
    var lookups = 0
    var reads = 0
    #expect(throws: CancellationError.self) {
      try session.verifiedWindowIDs(for: [window, window], ownedBy: 42, lookup: { _ in
        lookups += 1
        if !duringQuartz { request.cancel() }
        return 7
      }, rows: { _ in
        reads += 1
        request.cancel()
        return [[kCGWindowNumber: 7, kCGWindowOwnerPID: 42]]
      })
    }
    #expect(lookups == (duringQuartz ? 2 : 1))
    #expect(reads == (duringQuartz ? 1 : 0))
  }
}

@Test func `target search skips unrelated IDs and checks the owner again before use`() throws {
  try withGeometryFixture { _, session, window in
    var reads = 0
    func match(_ id: CGWindowID) throws -> CGWindowID? {
      try session.verifiedWindowID(for: window, ownedBy: 42, matching: 7, lookup: { _ in id }, rows: { candidate in
        reads += 1
        return [[kCGWindowNumber: candidate, kCGWindowOwnerPID: reads == 1 ? 42 : 43]]
      })
    }
    let unrelated = try match(8)
    let initial = try match(7)
    let stale = try match(7)
    #expect(unrelated == nil && initial == 7 && stale == nil && reads == 2)
  }
}
