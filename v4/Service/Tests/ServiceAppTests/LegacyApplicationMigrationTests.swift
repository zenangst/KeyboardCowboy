import Configuration
import Foundation
@testable import ServiceApp
import Testing

@MainActor
struct LegacyApplicationMigrationTests {
  private let entry = #"""
  {"id":"t","application":{"bundleIdentifier":"org.example.Target","bundleName":"Target",\#
  "path":"/Applications/Target.app"},"contexts":["frontMost"]}
  """#
  private let focus = #"""
  {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"cmd","name":"Next","enabled":true}}}
  """#

  @Test(arguments: ["moveFocusToNextWindowGlobal", "moveFocusToPreviousWindowGlobal"])
  func `approved import plans only the original event and action`(kind: String) async throws {
    let trigger = #"{"application": [ \#(entry) ]}"#
    let draft = try await imported(
      trigger: trigger,
      command: focus.replacingOccurrences(of: "moveFocusToNextWindowGlobal", with: kind),
    )
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let pending = try ConfigurationWriter.saveImport(draft, at: location, approveAll: true)
    let file = try #require(pending.file)
    #expect(file.requiresActivationReview)
    #expect(ApplicationActivation.rule(in: pending) == nil)
    #expect(file.activationReview().applicationActivation?.bundleIdentifier == "org.example.Target")
    #expect(file.activationReview().legacyTriggerWorkflows.isEmpty)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let rule = try #require(ApplicationActivation.rule(in: approved))
    #expect(rule.bundleIdentifier == "org.example.Target" && rule.contexts == [.frontMost])
    let active = try #require(approved.file)
    let workflow = try active.workflowForRun(rule.workflowID)
    #expect(workflow.trigger?.source == trigger)
    guard case let .steps(steps) = active.executionSupport(for: workflow), steps.count == 1,
          case let .windowFocus(action, _) = steps[0]
    else {
      Issue.record("Expected one window-focus step")
      return
    }

    #expect(action.rawValue == kind)
  }

  @Test func `unsupported entries remain visible and inactive after approval`() async throws {
    let trigger = #"{"application":[\#(entry)]}"#
    let script = #"""
    {"scriptCommand":{"source":{"inline":{"_0":"true"}},"kind":"sh","meta":{"id":"cmd","name":"Script",\#
    "enabled":true}}}
    """#
    let cases = [
      (trigger.replacingOccurrences(of: "frontMost", with: "closed"), focus, "", "", false),
      (trigger.replacingOccurrences(of: "frontMost", with: "resignFrontMost"), focus, "", "", false),
      (trigger.replacingOccurrences(of: #""frontMost""#, with: #""frontMost","launched""#), focus, "", "", false),
      (#"{"application":[\#(entry),\#(entry)]}"#, focus, "", "", false),
      (trigger.replacingOccurrences(of: "org.example.Target", with: "*.*.*"), focus, "", "", false),
      (
        trigger.replacingOccurrences(of: "org.example.Target", with: ConfigurationFile.serviceBundleIdentifier),
        focus,
        "",
        "",
        false,
      ),
      (trigger, focus, #""userModes":["mode"],"#, "", false),
      (trigger, focus, #""rule":{"allowedBundleIdentifiers":["org.example.Other"]},"#, "", false),
      (trigger, focus, "", #""disabled":true,"#, false),
      (trigger, script, "", "", false),
      (trigger, focus + "," + script, "", "", false),
      (trigger, focus.replacingOccurrences(of: #""kind":"#, with: #""unknownOption":true,"kind":"#), "", "", false),
      (trigger, focus, "", "", true),
    ]
    for (trigger, command, groupFields, workflowFields, twoRules) in cases {
      let pending = try await imported(
        trigger: trigger,
        command: command,
        groupFields: groupFields,
        workflowFields: workflowFields,
        twoRules: twoRules,
      ).document
      let file = try #require(pending.file)
      let review = file.activationReview()
      #expect(review.legacyTriggerWorkflows.count == (twoRules ? 2 : 1))
      #expect(review.applicationActivation == nil)
      #expect(file.configurations[0].groups[0].workflows.allSatisfy {
        $0.trigger?.source == trigger && $0.applicationActivationBundleID == nil
      })
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
      #expect(ApplicationActivation.rule(in: approved) == nil)
    }
  }

  private func imported(
    trigger: String, command: String, groupFields: String = "", workflowFields: String = "", twoRules: Bool = false,
  ) async throws -> ConfigurationWriter.LegacyImport {
    let workflows = (twoRules ? ["one", "two"] : ["one"])
      .map { id in
        #"{\#(workflowFields)"id":"\#(id)","name":"Focus","trigger":\#(trigger),"commands":[\#(command)]}"#
      }
      .joined(separator: ",")
    let source = #"""
    [{"id":"c","name":"Config","groups":[{\#(groupFields)"id":"g","name":"Group","workflows":[\#(workflows)]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await ConfigurationWriter.prepareLegacyImport(from: url)
  }
}
