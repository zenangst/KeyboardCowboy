import AppKit
import Commands
@testable import Configuration
@testable import ServiceApp
import Testing

@MainActor
struct ScriptDependencyPreviewTests {
  typealias Preview = ScriptDependencyPreview
  typealias Row = ConfigurationDocument.CommandRow

  let target = Preview.Recipient(
    destination: .init(bundle: "example.editor", focus: UUID()), processID: 7, revision: UUID(),
    selection: NSRange(location: 2, length: 10),
  )
  let selected = "e\u{301}\r\n$NEXT!"
  private let template = "'$SELECTED_TEXT' $SELECTED_TEXT\r\n"

  func workflow(
    jxa: Bool, link: String = "p", name: String = "result", middleOutput: String? = nil,
    shell: String? = nil, javascript: String = "'$result'\r\n",
  ) -> ConfigurationDocument.Workflow {
    var producer = Command.Script(
      kind: .shellScript, source: .inline(shell ?? (jxa ? "fixture" : template)),
      meta: .init(id: "p", variableName: name),
    )
    var rows: [Row]
    if jxa {
      producer.shellExecution = .shell
      let script = Command.Script(kind: .appleScript(variant: .jxa), source: .inline(javascript),
                                  meta: .init(id: "j"))
      rows = [
        .init(id: "p", name: "", isEnabled: true, kind: "scriptCommand", content: .script(producer),
              inlineShellRevision: UUID()),
        .init(id: "j", name: "", isEnabled: true, kind: "scriptCommand",
              content: .outputJXA(script, producerID: link, variable: "result")),
      ]
    } else {
      let menu = Command.MenuBar(tokens: [.menuItem(name: "Find")], meta: .init(id: "m", variableName: middleOutput))
      let text = Command.Text.Insertion(input: "$result", meta: .init(id: "t"))
      rows = [
        .init(id: "p", name: "", isEnabled: true, kind: "scriptCommand",
              content: .selectionProducer(producer, consumerID: "t")),
        .init(id: "m", name: "", isEnabled: true, kind: "menuBarCommand", content: .menuBar(menu)),
        .init(id: "t", name: "", isEnabled: true, kind: "textCommand", content: .text(.init(kind: .insertText(text)))),
      ]
    }
    var workflow = ConfigurationDocument.Workflow(id: "w", name: "", isEnabled: true, commands: rows)
    workflow.execution = "serial"
    return workflow
  }

  func field() -> SnippetSession.Field {
    let view = NSTextView(frame: .zero)
    view.string = "🙂\(selected)!"
    view.setSelectedRange(target.selection)
    return .init(destination: target.destination, processID: target.processID, revision: target.revision,
                 text: view.string, selection: view.selectedRange())
  }

  @Test(arguments: ["", " e\u{301}\r\n$SELECTED_TEXT $result ", "🙂'$LAST_KEY"])
  func `ordered dependencies preserve bytes without expanding replacement text`(_ output: String) async throws {
    for jxa in [false, true] {
      var reviews = [Preview.Review]()
      let draft = workflow(jxa: jxa, middleOutput: "other")
      let preview = Preview(workflow: draft, recipient: target) { target } authorize: { workflow, recipient, review in
        reviews.append(review)
        return workflow.id == "w" && recipient == target
      }
      var dispatched = [Preview.Review]()
      let result = try await preview.resolve(read: field, simulate: { review in
        #expect(reviews.last == review)
        dispatched.append(review)
        await Task.yield()
        if case .producer = review { return output }
        return "unrelated output"
      })
      let source = Data("'\(selected)' \(selected)\r\n".utf8)
      let bytes = Data((jxa ? "'\(output)'\r\n" : output).utf8)
      #expect(dispatched == (jxa ? [.producer("p", Data("fixture".utf8)), .jxa("j", bytes)] :
          [.producer("p", source), .intervening("m"), .text("t", bytes)]))
      #expect(result == bytes)
      #expect(reviews == (jxa ? [.producer("p", Data("fixture".utf8)), .producer("p", Data("fixture".utf8)),
                                 .jxa("j", bytes), .jxa("j", bytes)] :
          [.capture("p"), .producer("p", source), .producer("p", source), .intervening("m"), .intervening("m"),
           .text("t", bytes), .text("t", bytes)]))
      #expect(!draft.executionSupport.isRunnable && !draft.hasOnlyRepeatableCommands)
    }
  }

  @Test(arguments: ["secure", "focus", "process", "revision", "selection", "capture", "producer", "middle", "text",
                    "unavailable", "wrong field", "after output"])
  func `selection cannot cross a recipient or authorization boundary`(_ fault: String) async throws {
    var active: Preview.Recipient? = fault == "secure" ? nil : target
    var reads = 0
    var outputs = 0
    let preview = Preview(workflow: workflow(jxa: false), recipient: target) { active } authorize: { _, _, review in
      switch review {
      case .capture: fault != "capture"
      case .producer: fault != "producer"
      case .intervening: fault != "middle"
      case .text: fault != "text"
      case .jxa: false
      }
    }
    let result = try await preview.resolve {
      reads += 1
      if fault == "unavailable" { return nil }
      if fault == "wrong field" {
        return .init(destination: target.destination, processID: 8, revision: target.revision,
                     text: field().text, selection: target.selection)
      }
      active = .init(
        destination: fault == "focus" ? .init(bundle: target.destination.bundle, focus: UUID()) : target.destination,
        processID: fault == "process" ? 8 : target.processID, revision: fault == "revision" ? UUID() : target.revision,
        selection: fault == "selection" ? NSRange(location: 0, length: 2) : target.selection,
      )
      return field()
    } simulate: { review in
      guard case .producer = review else { return "" }

      outputs += 1
      if fault == "after output" { active = nil }
      return "fixture"
    }
    #expect(result == nil)
    #expect(reads == (["secure", "capture"].contains(fault) ? 0 : 1))
    #expect(outputs == (["middle", "text", "after output"].contains(fault) ? 1 : 0))
  }

  @Test(arguments: ["wrong ID", "wrong variable", "missing", "producer", "generated", "changed bytes", "lost focus"])
  func `JXA needs its own exact review after the linked output`(_ fault: String) async throws {
    let draft = workflow(jxa: true, link: fault == "wrong ID" ? "other" : "p",
                         name: fault == "wrong variable" ? "other" : "result")
    var active: Preview.Recipient? = target
    var outputs = 0
    let preview = Preview(workflow: draft, recipient: target) { active } authorize: { _, _, review in
      if case .producer = review { return fault != "producer" }
      if fault == "lost focus" { active = nil }
      return fault != "generated" && review == .jxa("j", Data("'é'\r\n".utf8))
    }
    let result = try await preview.resolve {
      Issue.record("Unexpected selection read")
      return nil
    } simulate: { review in
      guard case .producer = review else {
        Issue.record("Unapproved generated source reached interpreter")
        return nil
      }

      outputs += 1
      if fault == "missing" { return nil }
      return fault == "changed bytes" ? "e\u{301}" : "é"
    }
    #expect(result == nil)
    #expect(outputs == (["wrong ID", "wrong variable", "producer"].contains(fault) ? 0 : 1))
  }

  @Test func `generated output is discarded when its approval is revoked during simulation`() async throws {
    let generated = Preview.Review.jxa("j", Data("'é'\r\n".utf8))
    var approved = true
    let preview = Preview(workflow: workflow(jxa: true), recipient: target) { target } authorize: { _, _, review in
      review != generated || approved
    }
    let result = try await preview.resolve(read: field) { review in
      if case .producer = review { return "é" }
      approved = false
      return "fixture result"
    }

    #expect(result == nil)
  }

  @Test func `intervening output cannot replace the linked producer`() async throws {
    let draft = workflow(jxa: false, middleOutput: "result")
    let preview = Preview(workflow: draft, recipient: target) { target } authorize: { _, _, _ in
      Issue.record("Ambiguous producer reached review")
      return false
    }
    let result = try await preview.resolve {
      Issue.record("Unexpected capture")
      return nil
    } simulate: { _ in
      Issue.record("Unexpected dispatch")
      return nil
    }
    #expect(result == nil)
  }

  private func stage(_ review: Preview.Review) -> String {
    switch review {
    case .producer: "producer"
    case .intervening: "middle"
    case .text: "text"
    case .jxa: "jxa"
    case .capture: "unexpected"
    }
  }

  @Test(arguments: [
    ("producer", ["producer"]), ("middle", ["producer", "middle"]), ("text", ["producer", "middle", "text"]),
    ("jxa", ["producer", "jxa"]), ("cancel", ["producer", "middle"]), ("focus", ["producer", "middle"]),
    ("revoked", ["producer"]),
  ])
  func `executor stops on interpreter failure cancellation or stale recipient`(
    _ fault: String, expected: [String],
  ) async throws {
    enum FixtureError: Error { case failed }
    var active: Preview.Recipient? = target
    var authorized = true
    var dispatched = [String]()
    let draft = workflow(jxa: fault == "jxa" || fault == "revoked")
    let preview = Preview(workflow: draft, recipient: target) { active } authorize: { _, _, _ in
      authorized
    }
    let task = Task {
      try await preview.resolve(read: field, simulate: { review in
        let stage = stage(review)
        dispatched.append(stage)
        await Task.yield()
        if fault == "revoked" { authorized = false }
        if stage == fault { throw FixtureError.failed }
        if stage == "middle" {
          if fault == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
          if fault == "focus" { active = nil }
        }
        return "fixture"
      })
    }
    do {
      let result = try await task.value
      #expect(result == nil && (fault == "focus" || fault == "revoked"))
    } catch is CancellationError {
      #expect(fault == "cancel")
    } catch FixtureError.failed {
      #expect(dispatched.last == fault)
    }
    #expect(dispatched == expected)
  }
}
