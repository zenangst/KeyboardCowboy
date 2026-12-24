import Foundation
@testable import MenuBarFeature
import Testing

@Test(arguments: [false, true])
func `a lost target during a menu miss is not an unavailable item`(missingRoot: Bool) {
  var current = true
  var reads = 0
  #expect(throws: MenuBar.ManualSelectionError.frontmostTargetChanged) {
    try MenuBar.execute([.menuItem(name: "Export")], firstChildFallbackOnly: true, tree: .init(root: {
      reads += 1
      if missingRoot { current = false }
      return missingRoot ? nil : 0
    }, children: { $0 == 0 ? [1] : [] }, enabled: { _ in true }, title: { _ in
      current = false
      return "Other"
    }), checkpoint: {}, verifyMiss: {
      if !current { throw MenuBar.ManualSelectionError.frontmostTargetChanged }
    }, pick: { _ in Issue.record("Unexpected pick") })
  }
  #expect(reads == 1)
}

@Test func `picks first enabled prefix ahead of exact and supports alternate nested title`() throws {
  let fixture = Fixture(
    children: [0: [1, 2, 3, 4], 3: [5], 5: [6]],
    titles: [1: "File", 3: "File Actions", 4: "File", 6: "Save a Copy…"],
    disabled: [1, 5],
  )
  #expect(try fixture.execute([.menuItem(name: "File"), .menuItems(name: "Duplicate", fallbackName: "Save a Copy")]))
  #expect(fixture.picks == [6])
  #expect(fixture.titleReads == [2, 3, 6, 6])
  #expect(fixture.childReads == [0, 3, 5])
}

@Test(arguments: ["enabled", "disabled", "absent"])
func `imported menu paths prefer the exact top level title over an application prefix`(_ scenario: String) throws {
  let fixture = Fixture(
    children: [0: scenario == "absent" ? [1] : [1, 2], 1: [3], 2: [4], 3: [5], 4: [6]],
    titles: [1: "Device Hub", 2: "Device", 5: "Enter Resize Mode", 6: "Enter Resize Mode"],
    disabled: scenario == "disabled" ? [6] : [],
  )
  let picked = try fixture.execute(
    [.menuItem(name: "Device"), .menuItem(name: "Enter Resize Mode")],
    firstChildFallbackOnly: true,
  )
  #expect(picked == (scenario != "disabled"))
  #expect(fixture.picks == (scenario == "absent" ? [5] : scenario == "enabled" ? [6] : []))
}

@Test(arguments: [true, false])
func `imported share picks only the first enabled prefix in the original branch`(available: Bool) throws {
  let fixture = Fixture(
    children: [0: [1], 1: [2, 3], 2: [4, 5, 6], 3: [7], 5: [8]],
    titles: [1: "File", 4: "Share", 5: "Share…", 6: "Share", 7: "Share", 8: "Recipient"],
    disabled: available ? [4] : [4, 5, 6],
  )
  let picked = try fixture.execute([.menuItem(name: "File"), .menuItem(name: "Share")], firstChildFallbackOnly: true)
  #expect(picked == available)
  #expect(fixture.picks == (available ? [5] : []))
  #expect(!fixture.childReads.contains(3) && !fixture.childReads.contains(5))
}

@Test func `searches later sibling subtree after miss and skips cycles`() throws {
  let fixture = Fixture(
    children: [0: [1, 2], 1: [0, 1], 2: [3], 3: [2, 4]],
    titles: [4: "Zoom"],
  )
  #expect(try fixture.execute([.menuItem(name: "Zoom")]))
  #expect(fixture.childReads == [0, 1, 2, 3])
  #expect(fixture.picks == [4])
}

@Test func `direct match beats descendant and does not try later matches after nested miss`() throws {
  let fixture = Fixture(
    children: [0: [1, 2, 3], 1: [4], 3: [5], 4: [6]],
    titles: [2: "File Actions", 3: "File", 4: "File", 5: "Open", 6: "Open"],
  )
  #expect(try !fixture.execute([.menuItem(name: "File"), .menuItem(name: "Open")]))
  #expect(fixture.childReads == [0, 2])
  #expect(fixture.picks.isEmpty)
}

@Test func `empty tokens and absent menu bar are different from no match`() {
  let fixture = Fixture(hasRoot: false)
  #expect(throws: MenuBar.ExecutionError.emptyTokens) {
    try fixture.execute([])
  }
  #expect(fixture.rootReads == 0)
  #expect(throws: MenuBar.ExecutionError.menuBarUnavailable) {
    try fixture.execute([.menuItem(name: "File")])
  }
  #expect(fixture.rootReads == 1)
  #expect(fixture.picks.isEmpty)
}

@Test func `read and pick failures propagate without retry`() {
  let fixture = Fixture(children: [0: [1, 2]], titles: [2: "File"])
  fixture.unreadable = 1
  #expect(throws: Fixture.Failure.read) {
    try fixture.execute([.menuItem(name: "File")])
  }
  #expect(fixture.picks.isEmpty)
  fixture.unreadable = nil
  fixture.failPick = true
  #expect(throws: Fixture.Failure.pick) {
    try fixture.execute([.menuItem(name: "File")])
  }
  #expect(fixture.picks == [2])
}

@Test func `bounds traversal across tokens and checks cancellation before pick`() {
  let fixture = Fixture(children: [0: [1], 1: [2]], titles: [1: "File", 2: "Open"])
  let tokens: [MenuBar.Token] = [.menuItem(name: "File"), .menuItem(name: "Open")]
  #expect(throws: MenuBar.ExecutionError.traversalLimitReached) {
    try fixture.execute(tokens, nodes: 2)
  }
  #expect(throws: MenuBar.ExecutionError.traversalLimitReached) {
    try fixture.execute(tokens, depth: 1)
  }
  fixture.cancelAfterTitle = 2
  #expect(throws: CancellationError.self) {
    try fixture.execute(tokens)
  }
  #expect(fixture.picks.isEmpty)
}

@Test(arguments: ["title", "enabled"])
func `does not pick a leaf whose final title or enabled state changed`(_ change: String) throws {
  let fixture = Fixture(children: [0: [1]], titles: [1: "File"])
  fixture.changeBeforePick = change

  #expect(try !fixture.execute([.menuItem(name: "File")]))
  #expect(fixture.picks.isEmpty)
}

@Test func `decodes legacy token labels`() throws {
  let data = Data(#"[{"menuItem":{"name":"Window"}},{"menuItems":{"name":"Fill","fallbackName":"Zoom"}}]"#.utf8)
  #expect(try JSONDecoder().decode([MenuBar.Token].self, from: data) == [
    .menuItem(name: "Window"), .menuItems(name: "Fill", fallbackName: "Zoom"),
  ])
}

@Test(arguments: [0, 1, 2, 3, 4])
func `only menu read failures are marked for retry`(stage: Int) {
  func failAt(_ step: Int) throws {
    if stage == step { throw Fixture.Failure.read }
  }

  func execute() throws -> Bool {
    try MenuBar.execute(
      [.menuItem(name: "File")],
      tree: .init(root: { try failAt(0); return 0 },
                  children: { _ in try failAt(1); return [1] },
                  enabled: { _ in try failAt(2); return true },
                  title: { _ in try failAt(3); return "File" }),
      checkpoint: {},
      pick: { _ in try failAt(4) },
      mapReadError: { MenuBar.StartupReadFailure(underlying: $0) },
    )
  }

  if stage == 4 {
    #expect(throws: Fixture.Failure.read) { try execute() }
  } else {
    #expect(throws: MenuBar.StartupReadFailure.self) { try execute() }
  }
}

private final class Fixture {
  enum Failure: Error { case read, pick }

  var rootReads = 0
  var childReads: [Int] = []
  var titleReads: [Int] = []
  var picks: [Int] = []
  var unreadable: Int?
  var failPick = false
  var cancelAfterTitle: Int?
  var changeBeforePick: String?
  private var checkpointCount = 0
  private var cancelled = false
  private let hasRoot: Bool
  private let children: [Int: [Int]]
  private var titles: [Int: String]
  private var disabled: Set<Int>

  init(hasRoot: Bool = true, children: [Int: [Int]] = [:], titles: [Int: String] = [:], disabled: Set<Int> = []) {
    self.hasRoot = hasRoot
    self.children = children
    self.titles = titles
    self.disabled = disabled
  }

  func execute(
    _ tokens: [MenuBar.Token],
    nodes: Int = 1000,
    depth: Int = 64,
    firstChildFallbackOnly: Bool = false,
  ) throws -> Bool {
    try MenuBar.execute(
      tokens,
      budget: .init(maximumNodes: nodes, maximumDepth: depth),
      firstChildFallbackOnly: firstChildFallbackOnly,
      tree: .init(root: {
        self.rootReads += 1
        return self.hasRoot ? 0 : nil
      }, children: {
        self.childReads.append($0)
        return self.children[$0, default: []]
      }, enabled: {
        !self.disabled.contains($0)
      }, title: {
        self.titleReads.append($0)
        if $0 == self.unreadable { throw Failure.read }
        if $0 == self.cancelAfterTitle { self.cancelled = true }
        return self.titles[$0]
      }), checkpoint: {
        self.checkpointCount += 1
        if self.checkpointCount == 3, self.changeBeforePick == "title" {
          self.titles[1] = "Other"
        } else if self.checkpointCount == 3, self.changeBeforePick == "enabled" {
          self.disabled.insert(1)
        }
        if self.cancelled { throw CancellationError() }
      }, pick: {
        picks.append($0)
        if failPick { throw Failure.pick }
      },
    )
  }
}
