@testable import Configuration
import Darwin
import Foundation
import KeyCodeSystem
import Testing

extension InlineShellApprovalTests {
  @MainActor @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
  func `Editor renewal carries only enrolled lanes through two edits and a revert`(
    manual: Bool, keyboard: Bool,
  ) async throws {
    let fixture = try RenewalFixture()
    var document = try fixture.makeDocument()
    try fixture.enroll(document, manual: manual, keyboard: keyboard)
    let original = try #require(fixture.manualReview(document)).source

    for source in ["printf first", "printf second", original] {
      let edit = try await fixture.prepareShellEdit(document, source: source)
      #expect(edit.renewsManual == manual)
      #expect(edit.renewsKeyboard == keyboard)
      let previous = try #require(fixture.manualReview(document))
      let candidate = try #require(fixture.manualReview(edit.document))
      #expect(previous.grant.nonce != candidate.grant.nonce)
      #expect((edit.document.file?.inlineShellPublication != nil) == (manual || keyboard))
      if manual || keyboard {
        #expect(document.file?.inlineShellPublication != edit.document.file?.inlineShellPublication)
      }
      #expect(try ConfigurationWriter.saveEditorEdit(edit, at: fixture.location))
      document = try ConfigurationReader.load(from: fixture.location.url)
      try fixture.expectApproval(document, source: source, manual: manual, keyboard: keyboard)
    }
  }

  @MainActor @Test func `Editor no-op leaves document and receipt bytes intact`() async throws {
    let fixture = try RenewalFixture()
    let document = try fixture.makeDocument()
    try fixture.enroll(document, manual: true, keyboard: true)
    let manual = try Data(contentsOf: fixture.manualStore)
    let keyboard = try Data(contentsOf: InlineShellApproval.keyboardApprovalURL(at: fixture.location))
    let source = try #require(fixture.manualReview(document)).source
    let edit = try await fixture.prepareShellEdit(document, source: source)
    #expect(edit.document.source == document.source)
    #expect(!edit.renewsManual && !edit.renewsKeyboard)
    #expect(try ConfigurationWriter.saveEditorEdit(edit, at: fixture.location))
    #expect(try Data(contentsOf: fixture.manualStore) == manual)
    #expect(try Data(contentsOf: InlineShellApproval.keyboardApprovalURL(at: fixture.location)) == keyboard)
  }

  @MainActor @Test func `Editor renewal preserves exclusions from a narrower keyboard grant`() async throws {
    let fixture = try RenewalFixture()
    let document = try fixture.makeDocument(guardsPrefix: true)
    let context = try #require(InlineShellApproval.ReviewContext(
      document: document, layout: KeyCodeSystem.Layout.ShortcutLookup.current(),
    ))
    var route = try #require(context.routes[Fixture.address.workflowID])
    try #require(route.guardedPrecedingKeys?.count == 1)
    let excluded = "org.example.Excluded"
    route.excludedBundleIdentifiers = [excluded]
    let prior = try #require(fixture.manualReview(document))
    let narrowed = try #require(InlineShellApproval.keyboardReview(
      prior, route: route, context: context, address: Fixture.address,
    ))
    try fixture.approve(narrowed)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: fixture.location)
      .values
      .first?
      .binding?
      .excludedBundleIdentifiers == [excluded])

    let edit = try await fixture.prepareShellEdit(document, source: "printf changed")
    #expect(edit.renewsKeyboard && !edit.renewsManual)
    #expect(try ConfigurationWriter.saveEditorEdit(edit, at: fixture.location))
    let saved = try #require(InlineShellApproval.approvedKeyboardReviews(in: edit.document, at: fixture.location)
      .values
      .first)
    #expect(saved.binding?.excludedBundleIdentifiers == [excluded])
    #expect(saved.binding?.guardedPrecedingKeys == route.guardedPrecedingKeys)
  }

  @MainActor @Test(arguments: [false, true])
  func `Editor rejects saves after a store changes from the captured revision`(initiallyApproved: Bool) async throws {
    let fixture = try RenewalFixture()
    let document = try fixture.makeDocument()
    try fixture.enroll(document, manual: initiallyApproved, keyboard: true)
    let edit = try await fixture.prepareShellEdit(document, source: "printf changed")
    if initiallyApproved {
      try InlineShellApproval.revoke(try #require(fixture.manualReview(document)), at: fixture.location)
    }
    try fixture.enroll(document, manual: true, keyboard: false)

    #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try ConfigurationWriter.saveEditorEdit(edit, at: fixture.location)
    }
    #expect(try Data(contentsOf: fixture.location.url) == document.source)
  }

  @MainActor @Test(arguments: [false, true])
  func `a first enrollment conflicts with an open Editor draft`(afterPreview: Bool) async throws {
    let fixture = try RenewalFixture(physical: false)
    let document = try fixture.makeDocument()
    let trust = try InlineShellApproval.editorTrust(in: document, at: fixture.location)
    func prepare() async throws -> ConfigurationWriter.EditorEdit {
      try await ConfigurationWriter.prepareShellEdit(
        workflow: Fixture.address, commandID: fixture.commandID,
        source: "printf changed", trust: trust, renew: true,
      )
    }
    if afterPreview {
      let preview = try await prepare()
      try fixture.enroll(document, manual: true, keyboard: false)
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try ConfigurationWriter.saveEditorEdit(preview, at: fixture.location)
      }
    } else {
      try fixture.enroll(document, manual: true, keyboard: false)
      await #expect(throws: ConfigurationWriter.SaveError.conflict) { try await prepare() }
    }
    #expect(try Data(contentsOf: fixture.location.url) == document.source)
    try fixture.expectApproval(document, source: Fixture.source, manual: true, keyboard: false)
  }

  @MainActor @Test(arguments: ["printf \"$FILENAME\"", "#!/bin/bash\nprintf \"$FILE\""])
  func `Editor requires review for another interpreter or host variable`(source: String) async throws {
    let fixture = try RenewalFixture()
    let document = try fixture.makeDocument(source: "printf \"$FILE\"")
    try fixture.enroll(document, manual: true, keyboard: true)
    let edit = try await fixture.prepareShellEdit(document, source: source)
    #expect(!edit.renewsManual && !edit.renewsKeyboard)
    #expect(try ConfigurationWriter.saveEditorEdit(edit, at: fixture.location))
    try fixture.expectApproval(edit.document, source: source, manual: false, keyboard: false)
  }

  @MainActor @Test
  func `generic Editor edit can rebind an unchanged command but cannot renew changed text`() async throws {
    let fixture = try RenewalFixture()
    let document = try fixture.makeDocument()
    try fixture.enroll(document, manual: true, keyboard: true)
    let rebound = try await fixture.saveEdit(document) {
      try $0.editWorkflow(at: Fixture.address) { $0.name = "Renamed" }
    }
    try fixture.expectApproval(rebound, source: Fixture.source, manual: true, keyboard: true)

    let commandID = fixture.commandID
    let changed = try await fixture.saveEdit(rebound) {
      try $0.setLiteralInlineShellSource("printf changed", commandID: commandID, at: Fixture.address)
    }
    try fixture.expectApproval(changed, source: "printf changed", manual: false, keyboard: false)
  }

  @MainActor @Test(arguments: ["scope", "trigger", "recreated"])
  func `an unchanged script cannot catch a changed scope, trigger or incarnation`(change: String) async throws {
    let fixture = try RenewalFixture()
    let document = try fixture.makeDocument()
    try fixture.enroll(document, manual: true, keyboard: true)
    let saved = try await fixture.saveEdit(document) { file in
      if change == "scope" {
        file.configurations[0].groups[0].applicationRule = .allow(["org.example.Tighter"])
      } else {
        try file.editWorkflow(at: Fixture.address) { workflow in
          if change == "recreated" {
            workflow.commands[0].inlineShellRevision = UUID()
          } else {
            workflow.trigger = LegacyJSON(#"""
            {"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"q","modifiers":["fn"]}]}}
            """#)
          }
        }
      }
    }
    try fixture.expectApproval(saved, source: Fixture.source, manual: false, keyboard: false)
    let review = try #require(fixture.manualReview(saved))
    #expect(InlineShellApproval.followsEditorEdits(review, at: fixture.location) == (change != "recreated"))
  }

  @MainActor @Test
  func `an interruption after configuration publication never catches up stale receipts`() async throws {
    let fixture = try RenewalFixture()
    let document = try fixture.makeDocument()
    try fixture.enroll(document, manual: true, keyboard: true)
    let receipts = try Data(contentsOf: fixture.manualStore)
    let interrupted = try await fixture.prepareShellEdit(document, source: "printf interrupted")
    #expect(interrupted.renewsManual && interrupted.renewsKeyboard)
    try interrupted.document.source.write(to: fixture.location.url, options: .atomic)
    try fixture.expectApproval(interrupted.document, source: "printf interrupted", manual: false, keyboard: false)

    let next = try await fixture.prepareShellEdit(interrupted.document, source: Fixture.source)
    #expect(!next.renewsManual && !next.renewsKeyboard)
    #expect(try ConfigurationWriter.saveEditorEdit(next, at: fixture.location))
    #expect(try Data(contentsOf: fixture.manualStore) == receipts)
    try fixture.expectApproval(next.document, source: Fixture.source, manual: false, keyboard: false)
  }

  @MainActor @Test func `one failed receipt write preserves the configuration and the successful lane`() async throws {
    let fixture = try RenewalFixture()
    let document = try fixture.makeDocument()
    try fixture.enroll(document, manual: true, keyboard: true)
    let edit = try await fixture.prepareShellEdit(document, source: "printf changed")
    #expect(edit.renewsManual && edit.renewsKeyboard)
    let keyboard = InlineShellApproval.keyboardApprovalURL(at: fixture.location)
    try #require(chflags(keyboard.path, UInt32(UF_IMMUTABLE)) == 0)
    defer { #expect(chflags(keyboard.path, 0) == 0) }

    #expect(try !ConfigurationWriter.saveEditorEdit(edit, at: fixture.location))
    let saved = try ConfigurationReader.load(from: fixture.location.url)
    #expect(saved.source == edit.document.source)
    try fixture.expectApproval(saved, source: "printf changed", manual: true, keyboard: false)
  }

  @MainActor @Test(arguments: [false, true])
  func `activation cannot recreate an earlier durable receipt's exact document revision`(durable: Bool) async throws {
    let fixture = try RenewalFixture()
    let approved = try fixture.makeDocument()
    try fixture.enroll(approved, manual: durable, keyboard: durable)
    let bytes = try #require(ConfigurationWriter.LegacyJSONSource.replacingTopLevelBoolean(
      "requiresActivationReview", with: true, in: approved.source,
    ))
    try bytes.write(to: fixture.location.url, options: .atomic)
    let pending = try ConfigurationReader.load(from: fixture.location.url)
    let raw = try await ConfigurationWriter.prepareActivationApproval(in: pending)
    #expect(raw.document.source == approved.source)
    if durable {
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try ConfigurationWriter.save(raw, at: fixture.location)
      }
    }
    let trust = try InlineShellApproval.editorTrust(in: pending, at: fixture.location)
    let activation = try await ConfigurationWriter.prepareEditorEdit(
      raw, in: pending, at: fixture.location, trust: trust,
    )
    #expect(!activation.renewsManual && !activation.renewsKeyboard)
    #expect((activation.document.source != approved.source) == durable)
    #expect(try ConfigurationWriter.saveEditorEdit(activation, at: fixture.location))
    try fixture.expectApproval(activation.document, source: Fixture.source, manual: false, keyboard: false)
  }

  @MainActor @Test func `save without renewal leaves other workflows' unchanged approvals current`() async throws {
    let fixture = try RenewalFixture()
    var document = try fixture.makeDocument()
    let commandID = fixture.commandID
    let otherAddress = ConfigurationWriter.WorkflowAddress(
      configurationID: "config", groupID: "group", workflowID: "other",
    )
    document = try await fixture.saveEdit(document) {
      try $0.duplicateWorkflow(at: Fixture.address, withID: otherAddress.workflowID)
    }
    let otherID = try #require(try document.file?.workflow(at: otherAddress).commands.first?.id)
    let other = try #require(InlineShellApproval.review(
      in: document, at: fixture.location, workflow: otherAddress, commandID: otherID,
    ))
    try fixture.approve(other)
    try fixture.enroll(document, manual: true, keyboard: true)
    let trust = try InlineShellApproval.editorTrust(in: document, at: fixture.location)
    let edit = try await ConfigurationWriter.prepareShellEdit(
      workflow: Fixture.address,
      commandID: commandID, source: "printf changed", trust: trust, renew: false,
    )
    #expect(!edit.renewsManual && !edit.renewsKeyboard)
    #expect(try ConfigurationWriter.saveEditorEdit(edit, at: fixture.location))
    try fixture.expectApproval(edit.document, source: "printf changed", manual: false, keyboard: false)
    let saved = try #require(InlineShellApproval.review(
      in: edit.document, at: fixture.location, workflow: otherAddress, commandID: otherID,
    ))
    #expect(InlineShellApproval.approvedSource(for: saved, at: fixture.location) == Fixture.source)
  }

  @MainActor private final class RenewalFixture {
    let home: URL
    let location: ConfigurationLocation
    var manualStore: URL { InlineShellApproval.manualApprovalURL(at: location) }
    private(set) var commandID = ""

    init(physical: Bool = true) throws {
      let temporaryDirectory = URL.temporaryDirectory
      let path = temporaryDirectory.path
      let pathWithAlias = path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
      let rootedPath = physical && pathWithAlias.hasPrefix("/var/") ? "/private" + pathWithAlias : pathWithAlias
      home = URL(filePath: rootedPath).appending(path: UUID().uuidString, directoryHint: .isDirectory)
      location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func makeDocument(source: String = Fixture.source, guardsPrefix: Bool = false) throws -> ConfigurationDocument {
      var workflow = ConfigurationDocument.Workflow(id: "workflow", name: "Workflow", isEnabled: true, commands: [])
      workflow.execution = "serial"
      workflow.trigger = LegacyJSON(#"""
      {"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"p","modifiers":["fn"]}]}}
      """#)
      var group = ConfigurationDocument.Group(
        id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
      )
      if guardsPrefix {
        var prefix = ConfigurationDocument.Workflow(id: "prefix", name: "Prefix", isEnabled: true, commands: [])
        prefix.trigger = LegacyJSON(#"""
        {"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"x","modifiers":["fn"]},
        {"key":"p","modifiers":["fn"]}]}}
        """#)
        group.workflows.append(prefix)
      }
      var file = ConfigurationFile(configurations: [.init(id: "config", name: "Configuration", groups: [group])])
      try file.appendInlineShell(source, at: Fixture.address)
      file.requiresActivationReview = false
      commandID = try #require(file.workflow(at: Fixture.address).commands.first?.id)
      try file.encoded().write(to: location.url)
      return try ConfigurationReader.load(from: location.url)
    }

    func manualReview(_ document: ConfigurationDocument) -> InlineShellApproval.Review? {
      InlineShellApproval.review(in: document, at: location, workflow: Fixture.address, commandID: commandID)
    }

    func enroll(_ document: ConfigurationDocument, manual: Bool, keyboard: Bool) throws {
      if manual { try approve(try #require(manualReview(document))) }
      if keyboard {
        try approve(try #require(InlineShellApproval.keyboardReview(
          in: document, at: location, workflow: Fixture.address, commandID: commandID,
        )))
      }
    }

    func approve(_ review: InlineShellApproval.Review) throws {
      let url = review.binding == nil ? manualStore : InlineShellApproval.keyboardApprovalURL(at: location)
      let revision = try FileManager.default.fileExists(atPath: url.path) ? Data(contentsOf: url) : nil
      try InlineShellApproval.setApproval(
        true, for: review, at: location, expectedStoreRevision: revision, followsEditorEdits: true,
      )
    }

    func prepareShellEdit(
      _ document: ConfigurationDocument, source: String,
    ) async throws -> ConfigurationWriter.EditorEdit {
      let trust = try InlineShellApproval.editorTrust(in: document, at: location)
      return try await ConfigurationWriter.prepareShellEdit(
        workflow: Fixture.address, commandID: commandID, source: source, trust: trust,
        renew: true,
      )
    }

    func saveEdit(
      _ document: ConfigurationDocument, update: @Sendable (inout ConfigurationFile) throws -> Void,
    ) async throws -> ConfigurationDocument {
      let trust = try InlineShellApproval.editorTrust(in: document, at: location)
      let edit = try await ConfigurationWriter.prepareEdit(in: document, update: update)
      let publication = try await ConfigurationWriter.prepareEditorEdit(edit, in: document, at: location, trust: trust)
      #expect(try ConfigurationWriter.saveEditorEdit(publication, at: location))
      return publication.document
    }

    func expectApproval(_ document: ConfigurationDocument, source: String, manual: Bool, keyboard: Bool) throws {
      let review = try #require(manualReview(document))
      #expect(InlineShellApproval.approvedSource(for: review, at: location) == (manual ? source : nil))
      let armed = InlineShellApproval.approvedKeyboardReviews(in: document, at: location)[Fixture.address.workflowID]
      #expect(armed?.source == (keyboard ? source : nil))
    }
  }
}
