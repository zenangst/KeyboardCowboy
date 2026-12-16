import Commands
@testable import Configuration
@testable import ServiceApp
import Testing

struct XcodeChainSimulationTests {
  private func workflow(_ values: [String]) -> ConfigurationDocument.Workflow {
    let rows = values.enumerated().map { index, value -> ConfigurationDocument.CommandRow in
      let content: ConfigurationDocument.CommandRow.Content = switch value {
      case "Settings…": .menuBar(.init(tokens: [.menuItem(name: "Xcode"), .menuItem(name: value)]))
      case "close": .keyboardSequence(.init(layoutPlayback: .init(keys: [.init(label: "w", modifiers: [.command])], iterations: 1), meta: .init()))
      case "General": .uiElement(.init(role: .staticText, property: .value, value: value, meta: .init()))
      default: .uiElement(.init(property: value == "Comment" ? .title : .description, value: value, meta: .init()))
      }
      return .init(id: String(index), name: "", isEnabled: true, kind: nil, content: content)
    }
    return .init(id: "fixture", name: "", isEnabled: true, commands: rows, execution: values.first == "Settings…" ? "serial" : "concurrent")
  }

  @Test(arguments: ["AppearanceLight", "AppearanceDark"], ["ok", "unrelated", "extraWindow", "focus", "sheet", "revision", "rejected",
                                                           "samePane", "otherPane", "duplicate", "wrongChoice", "reusedWindow", "stillOpen"])
  func `settings owner selection and restoration are independently checked`(_ choice: String, _ fault: String) {
    let values = ["Settings…", "General", choice, "close"]
    let (done, trace) = XcodeChainFixture.run(workflow(values), expected: values, fault: fault)
    let count = switch fault {
    case "ok", "stillOpen": 4
    case "wrongChoice", "reusedWindow": 3
    case "samePane", "otherPane", "duplicate": 2
    default: 1
    }
    #expect(done == (fault == "ok"))
    #expect(trace == Array(values.prefix(count)))
  }

  @Test(arguments: [["Commit", "Comment", "Amend"], ["Approve", "Amend"]],
        ["ok", "focus", "sheet", "revision", "rejected", "repository", "branch", "worktree", "review", "duplicate", "wrongReview", "wrongProperty", "notAmended"])
  func `repository actions require exact state after every press including amend`(_ values: [String], _ fault: String) {
    let (done, trace) = XcodeChainFixture.run(workflow(values), expected: values, fault: fault)
    let count = switch fault {
    case "ok", "notAmended": values.count
    case "duplicate": 0
    case "wrongReview", "wrongProperty": values.count - 1
    default: 1
    }
    #expect(done == (fault == "ok"))
    #expect(trace == Array(values.prefix(count)))
  }

  @Test(arguments: ["missingResult", "otherCommit", "otherComment", "notApproved", "reordered"])
  func `unverified or reordered effects never advance to amend`(_ fault: String) {
    let values = fault == "notApproved" ? ["Approve", "Amend"] : ["Commit", "Comment", "Amend"]
    var row = workflow(values)
    if fault == "reordered" { row.commands.swapAt(0, 1) }
    let (done, trace) = XcodeChainFixture.run(row, expected: values, fault: fault)
    let count = fault == "otherComment" ? 2 : ["missingResult", "reordered"].contains(fault) ? 0 : 1
    #expect(!done && trace == Array(values.prefix(count)))
  }
}
