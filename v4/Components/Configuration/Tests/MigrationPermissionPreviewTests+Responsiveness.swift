@testable import Configuration
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Testing

extension MigrationPermissionPreviewTests {
  @Test func `migration prepare and validate keep the main actor heartbeat running`() async throws {
    let fixture = try InlineShellApprovalTests.Fixture()
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let original = try largePermissionFixture(at: fixture.location, layout: layout)
    let baseUpgrade = MainActorHeartbeat()
    let publication = try await baseUpgrade.measure {
      try await upgradeWithoutPermissionComparison(at: fixture.location, layout: layout)
    }
    let preparation = MainActorHeartbeat()
    let preview = try await preparation.measure {
      try await ConfigurationWriter.prepareNativeMigrationReview(original, at: fixture.location).permissions
    }
    let pending = try ConfigurationReader.parse(preview.pendingSource)
    let comparison = MainActorHeartbeat()
    _ = try await comparison.measure {
      try await MigrationPermissionPreview.prepare(original: original, pending: pending, at: fixture.location)
    }
    let validation = MainActorHeartbeat()
    try await validation.measure {
      try await preview.validate(pending: pending, at: fixture.location)
    }
    let recheck = MainActorHeartbeat()
    try await recheck.measure {
      try await preview.validateRevisions(at: fixture.location)
    }
    print("Migration performance (total, longest main-actor gap): base \(baseUpgrade.metrics), " +
      "writer \(preparation.metrics), comparison \(comparison.metrics), validation \(validation.metrics), " +
      "revision recheck \(recheck.metrics)")
    #expect(publication.source == pending.source)
    #expect(preview.rows.count == 144)
    #expect(preview.rows.allSatisfy { $0.classification == .equivalent })
    #expect(preparation.longestGap < .milliseconds(150))
    #expect(comparison.longestGap < .milliseconds(150))
    #expect(validation.longestGap < .milliseconds(150))
    #expect(recheck.longestGap < .milliseconds(150))
  }

  private func largePermissionFixture(
    at location: ConfigurationLocation, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws -> ConfigurationDocument {
    let payload = LegacyJSON(InlineShellApprovalTests.Fixture.legacyPayload)
    let script = try #require(ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload))
    let printable = (0 ... 50).compactMap(layout.printableLabel).prefix(24)
    try #require(printable.count == 24)
    var workflows: [ConfigurationDocument.Workflow] = []
    let modifiers: [[KeyboardTriggers.Modifier]] = [[.function], [.function, .leftControl], [.function, .leftOption]]
    for keys in modifiers {
      for label in printable {
        let id = "workflow-\(workflows.count)"
        let binding = KeyboardTriggers.Binding(shortcuts: [.init(key: label, modifiers: keys)], allowRepeat: false)
        let trigger = try #require(String(bytes: JSONEncoder().encode(["keyboardShortcuts": binding]), encoding: .utf8))
        let row = ConfigurationDocument.CommandRow(
          id: "first", name: "Shell", isEnabled: true, kind: "scriptCommand", content: .script(script),
          legacyPayload: payload, inlineShellRevision: UUID(),
        )
        workflows.append(.init(id: id, name: id, isEnabled: true, commands: [row], execution: "serial",
                               trigger: LegacyJSON(trigger)))
      }
    }
    let group = ConfigurationDocument.Group(
      id: "group", name: "Group", symbol: "", color: "", isEnabled: true, workflows: workflows,
    )
    let configuration = ConfigurationDocument.Configuration(id: "config", name: "Configuration", groups: [group])
    let file = ConfigurationFile(configurations: [configuration], requiresActivationReview: false)
    let original = try ConfigurationReader.parse(file.encoded())
    try original.source.write(to: location.url)
    try seedPermissionReceipts(original, file: file, at: location, layout: layout)
    return original
  }

  private func seedPermissionReceipts(
    _ original: ConfigurationDocument, file: ConfigurationFile, at location: ConfigurationLocation,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    struct Store: Encodable { var entries: [InlineShellApproval.Grant] = [] }
    let context = try #require(InlineShellApproval.ReviewContext(document: original, layout: layout))
    var manual = Store()
    var keyboard = Store()
    for workflow in file.configurations[0].groups[0].workflows {
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: "config", groupID: "group", workflowID: workflow.id,
      )
      try manual.entries.append(#require(InlineShellApproval.review(
        in: original, at: location, workflow: address, commandID: "first",
      )?.grant))
      try keyboard.entries.append(#require(InlineShellApproval.keyboardReview(
        at: location, workflow: address, commandID: "first", context: context,
      )?.grant))
    }
    let encoder = JSONEncoder()
    try encoder.encode(manual).write(to: InlineShellApproval.manualApprovalURL(at: location))
    try encoder.encode(keyboard).write(to: InlineShellApproval.keyboardApprovalURL(at: location))
  }
}

@concurrent private func upgradeWithoutPermissionComparison(
  at location: ConfigurationLocation, layout: KeyCodeSystem.Layout.ShortcutLookup,
) async throws -> ConfigurationDocument {
  try await ConfigurationWriter.NativePublication(upgrading: location.url, layout: layout).document
}

@MainActor
private final class MainActorHeartbeat {
  private var last = ContinuousClock.now
  private(set) var longestGap: Duration = .zero
  private(set) var elapsed: Duration = .zero
  var metrics: String { "(\(elapsed), \(longestGap))" }

  func measure<Value>(_ operation: @MainActor () async throws -> Value) async rethrows -> Value {
    last = .now
    let start = last
    let heartbeat = Task {
      while !Task.isCancelled {
        try await Task.sleep(for: .milliseconds(5))
        tick()
      }
    }
    defer {
      heartbeat.cancel()
      tick()
      elapsed = start.duration(to: last)
    }
    return try await operation()
  }

  private func tick() {
    let now = ContinuousClock.now
    longestGap = max(longestGap, last.duration(to: now))
    last = now
  }
}
