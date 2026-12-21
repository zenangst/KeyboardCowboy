import Commands
@testable import Configuration
import CoreGraphics
import Foundation
import IOKit.hidsystem
import KeyCodeSystem
@testable import ServiceApp
import Testing

@MainActor
struct BookmarkSimulationTests {
  private typealias Sim = EditorChangeSimulation

  @Test(
    arguments: [false, true],
    [
      "complete",
      "ambiguous",
      "hit",
      "bounds",
      "invalidTail",
      "document",
      "line",
      "panel",
      "button",
      "duplicate",
      "disabled",
      "target",
      "refused",
      "unchanged",
      "other",
      "extra",
      "layout",
      "focus",
      "firstEffect",
    ],
  )
  func `only the exact bookmarked line and confirmed deletion permit the final key`(
    _ escape: Bool,
    _ change: String,
  ) throws {
    let (layout, line) = try makeBookmarkSimulationLayoutLine(change: change)
    let bookmark = UUID(), other = UUID(), marker = UUID()
    var state = Sim.BookmarkState(
      line: line,
      layout: layout.fingerprint,
      bookmarks: [bookmark, other],
      markersOnLine: [bookmark: marker],
      deletionTargets: [:],
    )
    if change == "ambiguous" { state.markersOnLine[other] = UUID() }
    let workflow = makeBookmarkSimulationWorkflow(bookmark: bookmark, change: change, escape: escape)
    var trace = [String]()
    func simulate() -> Bool {
      Sim.simulateBookmark(workflow, layout: layout, observe: { state }, hit: { point in
        #expect(point == CGPoint(x: 309, y: 65))
        return .init(line: line, element: change == "hit" ? other : marker, point: point)
      }, perform: { effect in
        switch effect {
        case let .key(stroke):
          if stroke.keyCode == 53 {
            #expect(stroke.flags == 0)
            trace.append("escape")
            if change == "firstEffect" { state.line.editor = UUID() }
          } else {
            #expect(Int(stroke.keyCode) == layout.keyCode(for: "\\"))
            #expect(stroke.flags & UInt64(NX_DEVICELALTKEYMASK) != 0)
            trace.append("option-backslash")
          }
        case let .click(id, owner):
          trace.append("click")
          showPanel(id, owner: owner, change: change, state: &state, targets: (bookmark, other))
        case let .delete(generation, item, id):
          #expect(generation == state.panel?.generation && id == bookmark && state.deletionTargets[item.element] == id)
          trace.append("delete")
          if change == "refused" { return false }
          deleteBookmark(change, state: &state, bookmark: bookmark, other: other)
        }
        return true
      })
    }
    let result = simulate()
    #expect(result == (change == "complete"))
    let expected = expectedTrace(change, escape: escape)
    #expect(trace == expected)
    if result {
      #expect(!simulate())
      #expect(trace == expected)
    }
  }

  private func showPanel(
    _ id: UUID,
    owner: Sim.Hit,
    change: String,
    state: inout Sim.BookmarkState,
    targets: (UUID, UUID),
  ) {
    let (bookmark, other) = targets
    if change == "firstEffect" { state.line.editor = UUID() }
    let item = Sim.Item(
      element: UUID(),
      role: change == "button" ? .staticText : .button,
      value: "trash",
      enabled: change != "disabled",
      pressable: true,
    )
    state.panel = .init(
      generation: UUID(),
      click: change == "panel" ? UUID() : id,
      owner: owner,
      items: change == "duplicate" ? [item, item] : [item],
    )
    state.deletionTargets[item.element] = change == "target" ? other : bookmark
    if change == "document" { state.line.document = UUID() }
    if change == "line" { state.line.range.location += 1 }
  }

  private func deleteBookmark(_ change: String, state: inout Sim.BookmarkState, bookmark: UUID, other: UUID) {
    state.panel = nil
    state.deletionTargets = [:]
    state.markersOnLine = [:]
    if change != "unchanged" { state.bookmarks.remove(change == "other" ? other : bookmark) }
    if change == "extra" { state.bookmarks.remove(other) }
    if change == "layout" { state.layout = Data() }
    if change == "focus" { state.line.systemFocusedPID += 1 }
  }

  private func expectedTrace(_ change: String, escape: Bool) -> [String] {
    var expected = escape ? ["escape", "click"] : ["click"]
    switch change {
    case "ambiguous", "hit", "bounds", "invalidTail": expected = []
    case "firstEffect": expected = escape ? ["escape"] : ["click"]
    case "refused", "unchanged", "other", "extra", "layout", "focus": expected.append("delete")
    case "complete": expected += ["delete", "option-backslash"]
    default: break
    }
    return expected
  }

  private func makeBookmarkSimulationLayoutLine(
    change: String,
  ) throws -> (KeyCodeSystem.Layout.ShortcutLookup, BookmarkSimulationTests.Sim.Line) {
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let rect = CGRect(x: 80, y: 50, width: change == "bounds" ? 30 : 0, height: 20)
    let line = Sim.Line(
      bundleID: "com.apple.dt.Xcode",
      systemFocusedPID: 100,
      target: .init(id: 42, pid: 100, launchDate: Date(timeIntervalSince1970: 10)),
      document: UUID(),
      revision: UUID(),
      editor: UUID(),
      range: NSRange(location: 10, length: 20),
      selection: NSRange(location: 12, length: 0),
      frame: CGRect(x: 20, y: 20, width: 300, height: 200),
      bounds: rect,
      startCaret: rect,
      endCaret: rect,
    )
    return (layout, line)
  }

  private func makeBookmarkSimulationWorkflow(
    bookmark _: UUID,
    change: String,
    escape: Bool,
  ) -> ConfigurationDocument.Workflow {
    var rows = [ConfigurationDocument.CommandRow]()
    func append(_ content: ConfigurationDocument.CommandRow.Content) {
      rows.append(.init(id: String(rows.count), name: "", isEnabled: true, kind: nil, content: content))
    }
    if escape { append(.keyboardSequence(.init(keys: [.init(keyCode: 53)]))) }
    append(.mouse(.init(kind: .click(.focused(.trailing)))))
    append(.uiElement(.init(role: .button, property: .description, value: "trash", meta: .init())))
    append(.keyboardSequence(.init(layoutPlayback: .init(
      keys: [.init(label: "\\", modifiers: [.option])],
      iterations: change == "invalidTail" ? 2 : 1,
    ), meta: .init())))
    return ConfigurationDocument.Workflow(
      id: "bookmark",
      name: "",
      isEnabled: true,
      commands: rows,
      execution: "concurrent",
    )
  }
}
