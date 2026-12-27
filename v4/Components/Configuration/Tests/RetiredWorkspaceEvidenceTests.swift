@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

struct RetiredWorkspaceEvidenceTests {
  typealias Address = ConfigurationWriter.WorkflowAddress

  @Test(arguments: ["enabled", "different retired kind", "missing record"])
  func `native reader refuses broken Workspace evidence`(_ fault: String) throws {
    let kind = fault == "different retired kind" ? "appFocus" : "workspace"
    let archive = #"{"bundledCommand":{"kind":{"\#(kind)":{"command":{"appToggleModifiers":["@"]}}}}}"#
    let row = ConfigurationDocument.CommandRow(
      id: "archived", name: "Saved evidence", isEnabled: fault == "enabled", kind: "bundledCommand",
      content: .unsupported, legacyPayload: .init(archive),
    )
    let fixture = try EditorFixture.snapshot(commands: [row] + ConfigurationDocument.Workflow.nextWindow.commands)
    var file = try #require(fixture.file)
    file.schemaVersion = ConfigurationFile.nativeVersion
    file.configurations[0].groups[0].workflows[0].retainedWorkspaceEvidenceID =
      fault == "missing record" ? "missing" : row.id
    let bytes = try file.encoded()
    #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(bytes) }
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_RETIRED_FIXTURE"] != nil))
  func `stored publication retains Workspace claims without enabling retired commands`() async throws {
    let root = try URL(filePath: #require(ProcessInfo.processInfo.environment["KC_RETIRED_FIXTURE"]))
    let input = root.appending(path: "daily.json")
    let source = try #require(ConfigurationReader.load(from: input).file)
    let layout = try await KeyCodeSystem.Layout.ShortcutLookup.current()
    let draftData = try await ConfigurationWriter.prepareNativeUpgrade(Data(contentsOf: input), layout: layout)
    var draft = try JSONDecoder().decode(ConfigurationFile.self, from: draftData)
    draft.migrateGuardedPeeks(layout: layout)
    let baseline = try draft.withholdingIncompleteWorkflows(layout: layout)
    let publication = try await ConfigurationWriter.NativePublication(upgrading: input, layout: layout)
    let native = try #require(publication.document.file)
    let subjects = evidenceAddresses(in: native)
    try #require(subjects.count == 2)
    #expect(native.requiresActivationReview)
    #expect(native.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    try assertRoutes(baseline: baseline, draft: draft, native: native, subjects: subjects, layout: layout)
    for address in subjects {
      let sourceRow = try source.workflow(at: address)
      let report = try #require(publication.report.workflows.first { $0.workflowID == address.workflowID })
      #expect(!report.withheld && report.blockingCommandIDs == nil)
      #expect(report.commandIDs == sourceRow.commands.map(\.id))
      #expect(report.retiredCommandIDs.count == 1)
      try assertWorkflow(at: address, source: source, baseline: baseline, native: native)
      try await assertEdits(at: address, document: publication.document, layout: layout)
    }
    try writeCandidate(publication)
  }

  private func evidenceAddresses(in file: ConfigurationFile) -> [Address] {
    file.configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.filter { $0.retainedWorkspaceEvidenceID != nil }.map {
          .init(configurationID: configuration.id, groupID: group.id, workflowID: $0.id)
        }
      }
    }
  }

  private func assertRoutes(
    baseline: ConfigurationFile, draft: ConfigurationFile, native: ConfigurationFile, subjects: [Address],
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    var old = baseline
    var new = native
    old.requiresActivationReview = false
    new.requiresActivationReview = false
    let owners = old.approvedImportedKeyboardRoutes(layout: layout)
    #expect(new.approvedImportedKeyboardRoutes(layout: layout) == owners)
    let routes = new.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    let restored = Set(subjects.map(\.workflowID))
    let oldRoutes = old.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    #expect(routes.filter { !restored.contains($0.key) } == oldRoutes)
    #expect(new.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true) ==
      old.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true))
    #expect(new.legacyKeyboardRoutes(layout: layout, requireMarker: false, heldOnly: true) ==
      old.legacyKeyboardRoutes(layout: layout, requireMarker: false, heldOnly: true))
    let draftRoutes = draft.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    for address in subjects {
      let id = address.workflowID
      let route = try #require(routes[id])
      #expect(route == draftRoutes[id] && owners[id] == nil)
      if let owner = route.modeLaunch?.ownerID { #expect(owners[owner] != nil) }
      let preview = try native.previewOriginalKeyboardTrigger(at: address, layout: layout)
      #expect(preview.file.requiresActivationReview && preview.newShellProposals.isEmpty)
      #expect(preview.file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      #expect(try preview.file.workflow(at: address).importedKeyboardRoute == route)
    }
  }

  private func assertWorkflow(
    at address: Address, source: ConfigurationFile, baseline: ConfigurationFile, native: ConfigurationFile,
  ) throws {
    func group(in file: ConfigurationFile) throws -> ConfigurationDocument.Group {
      try #require(file.configurations.first { $0.id == address.configurationID }?.groups.first {
        $0.id == address.groupID
      })
    }
    let old = try source.workflow(at: address)
    let new = try native.workflow(at: address)
    let beforeGroup = try group(in: baseline)
    let afterGroup = try group(in: native)
    let claim = try #require(beforeGroup.shortcutReservations?.first { $0.id == old.id })
    #expect(beforeGroup.keyboardClaimRows.map(\.id) == afterGroup.keyboardClaimRows.map(\.id))
    #expect(claim.generatedModifiers == afterGroup.generatedModifiers(for: new))
    #expect(claim.keyboardBinding == new.keyboardBinding && claim.isEnabled == new.isEnabled)
    #expect(beforeGroup.applicationRule == afterGroup.applicationRule && beforeGroup.isEnabled == afterGroup.isEnabled)
    #expect(old.commands.map(\.id) == new.commands.map(\.id))
    let index = try #require(new.retainedWorkspaceEvidenceIndex)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(try encoder.encode(old.commands[index]) == encoder.encode(new.commands[index]))
    #expect(native.executionSupport(for: new).isRunnable == source.executionSupport(for: old).isRunnable)
    #expect(!new.hasOnlyRepeatableCommands && !old.hasOnlyRepeatableCommands)
    if case let .steps(steps) = native.executionSupport(for: new) { #expect(steps.count == 2) }
  }

  private func assertEdits(
    at address: Address, document: ConfigurationDocument, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws {
    let native = try #require(document.file)
    let row = try native.workflow(at: address)
    let retired = try #require(row.retainedWorkspaceEvidenceID)
    let firstEnabled = row.commands.first(where: \.isEffectivelyEnabled)
    let supported = try #require(firstEnabled)
    var edits = native
    #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try edits.setCommandEnabled(true, commandID: retired, at: address)
    }
    #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) { try edits.removeCommand(retired, at: address) }
    #expect(throws: ConfigurationWriter.SaveError.unsupportedWorkflowDuplication) {
      try edits.duplicateCommand(retired, at: address)
    }
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try await ConfigurationWriter.prepareEdit(in: document) { file in
        for c in file.configurations.indices {
          for g in file.configurations[c].groups.indices {
            file.configurations[c].groups[g].workflows.removeAll { $0.id == address.workflowID }
          }
        }
      }
    }

    try edits.setCommandEnabled(false, commandID: supported.id, at: address)
    #expect(edits.legacyKeyboardRoutes(layout: layout, requireMarker: false)[row.id] == nil)
    try edits.setCommandEnabled(true, commandID: supported.id, at: address)
    try edits.setWorkflowEnabled(false, at: address)
    #expect(edits.legacyKeyboardRoutes(layout: layout, requireMarker: false)[row.id] == nil)
    try edits.setWorkflowEnabled(true, at: address)
    let reviewed = try edits.previewOriginalKeyboardTrigger(at: address, layout: layout)
    #expect(reviewed.file.requiresActivationReview)
    #expect(reviewed.file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    #expect(try edits.workflow(at: address).workspaceEvidenceRecord() == row.workspaceEvidenceRecord())
    #expect(try edits.workflow(at: address).hasOnlyRepeatableCommands == false)

    var changed = reviewed.file
    try changed.setSentKeystrokes(at: address, commandID: supported.id, keys: [.init(keyCode: 122)])
    changed.requiresActivationReview = false
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)[row.id] == nil)
    let changedRow = try changed.workflow(at: address)
    #expect(!changedRow.hasOnlyRepeatableCommands)
    if row.preventsManualExecution == true { #expect(!changed.executionSupport(for: changedRow).isRunnable) }
  }

  private func writeCandidate(_ publication: ConfigurationWriter.NativePublication) throws {
    guard let output = ProcessInfo.processInfo.environment["KC_RETIRED_OUTPUT"] else { return }

    let destination = URL(filePath: output)
    let target = destination.appending(path: "publication")
    try publication.publish(at: target)
    try publication.receipt.write(to: destination.appending(path: "publication.receipt"), options: .withoutOverwriting)
    #expect(try Data(contentsOf: target.appending(path: "workflows.json")) == publication.candidate)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_RETIRED_FIXTURE"] != nil))
  func `fresh import does not inherit stored Workspace evidence policy`() async throws {
    let root = try URL(filePath: #require(ProcessInfo.processInfo.environment["KC_RETIRED_FIXTURE"]))
    let layout = try await KeyCodeSystem.Layout.ShortcutLookup.current()
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: root.appending(path: "fresh.json"))
    let plan = try ConfigurationWriter.NativePublication(importing: draft, layout: layout)
    let native = try #require(plan.document.file)
    #expect(evidenceAddresses(in: native).isEmpty)
    let rows = try #require(draft.document.file).configurations.flatMap(\.groups).flatMap(\.workflows)
    let claimants = Set(rows.filter { $0.commands.contains(where: \.isDisabledWorkspaceEvidence) }.map(\.id))
    #expect(!claimants.isEmpty && claimants.isSubset(of: plan.report.workflows.filter(\.withheld).map(\.workflowID)))
  }
}
