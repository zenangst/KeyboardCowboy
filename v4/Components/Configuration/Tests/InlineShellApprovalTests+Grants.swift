import Commands
@testable import Configuration
import CryptoKit
import Foundation
import KeyCodeSystem
import Testing

extension InlineShellApprovalTests {
  @MainActor @Test func `archived scope decoding never normalizes a keyboard grant`() async throws {
    let fixture = try Fixture()
    let trigger = #"""
    {"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[
      {"key":"Space","modifiers":["fn"]},{"key":"q","modifiers":["fn"]}]}}
    """#
    let scope = #""rule":{"id":"scope","allowedBundleIdentifiers":["com.example.fixture"]},"#
    let (_, draft) = try await fixture.previewLegacy(trigger: trigger, scope: scope)
    let document = try ConfigurationWriter.saveImport(draft, at: fixture.location, approveAll: true)
    let prior = try #require(InlineShellApproval.keyboardReview(
      in: document, at: fixture.location, workflow: Fixture.address, commandID: "first",
    ))
    try InlineShellApproval.approve(prior, at: fixture.location)
    let store = InlineShellApproval.keyboardApprovalURL(at: fixture.location)
    let grant = try Data(contentsOf: store)
    var file = try #require(document.file)
    let group = file.configurations[0].groups[0]
    let archived = try #require(group.rule)
    #expect(group.applicationRule == .allow(["com.example.fixture"]))
    #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: fixture.location).count == 1)
    file.configurations[0].groups[0].rule = LegacyJSON(" " + archived.source)
    let changed = try ConfigurationReader.parse(file.encoded())
    try changed.source.write(to: fixture.location.url)
    let next = try #require(InlineShellApproval.keyboardReview(
      in: changed, at: fixture.location, workflow: Fixture.address, commandID: "first",
    ))
    #expect(next.binding == prior.binding)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: changed, at: fixture.location).isEmpty)
    #expect(try Data(contentsOf: store) == grant)
  }

  @MainActor @Test func `native scope identity is part of keyboard consent even for identical bundles`() async throws {
    let fixture = try Fixture()
    let trigger = #"""
    {"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[
      {"key":"Space","modifiers":["fn"]},{"key":"q","modifiers":["fn"]}]}}
    """#
    let scope = #""rule":{"id":"scope","allowedBundleIdentifiers":["com.example.fixture"]},"#
    let (_, draft) = try await fixture.previewLegacy(trigger: trigger, scope: scope)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let bytes = try await ConfigurationWriter.prepareNativeUpgrade(draft.document.source, layout: layout)
    let upgraded = try #require(ConfigurationReader.parse(bytes).file)
    let pending = try ConfigurationReader.parse(upgraded.withholdingIncompleteWorkflows(layout: layout).encoded())
    let document = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    try document.source.write(to: fixture.location.url)
    let prior = try #require(InlineShellApproval.keyboardReview(
      in: document, at: fixture.location, workflow: Fixture.address, commandID: "first",
    ))
    try InlineShellApproval.approve(prior, at: fixture.location)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: fixture.location).count == 1)
    var file = try #require(document.file)
    let group = file.configurations[0].groups[0]
    #expect(group.applicationScope?.id == "scope" && group.rule == nil)
    file.configurations[0].groups[0].applicationScope = .init(.allow(["com.example.fixture"]), id: "other")
    let changed = try ConfigurationReader.parse(file.encoded())
    try changed.source.write(to: fixture.location.url)
    let next = try #require(InlineShellApproval.keyboardReview(
      in: changed, at: fixture.location, workflow: Fixture.address, commandID: "first",
    ))
    #expect(next.binding == prior.binding)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: changed, at: fixture.location).isEmpty)
  }

  @MainActor @Test func `native shell rekey never carries keyboard consent or replay eligibility`() async throws {
    let fixture = try Fixture()
    let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"p","modifiers":["fn"]}]}}"#
    let (_, draft) = try await fixture.previewLegacy(trigger: trigger)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let bytes = try await ConfigurationWriter.prepareNativeUpgrade(draft.document.source, layout: layout)
    let upgraded = try #require(ConfigurationReader.parse(bytes).file)
    let pending = try ConfigurationReader.parse(upgraded.withholdingIncompleteWorkflows(layout: layout).encoded())
    let document = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    try document.source.write(to: fixture.location.url)
    func review(_ document: ConfigurationDocument) -> InlineShellApproval.Review? {
      InlineShellApproval.keyboardReview(
        in: document, at: fixture.location, workflow: Fixture.address, commandID: "first",
      )
    }
    let prior = try #require(review(document))
    try InlineShellApproval.approve(prior, at: fixture.location)
    let store = InlineShellApproval.keyboardApprovalURL(at: fixture.location)
    let grant = try Data(contentsOf: store)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: fixture.location).count == 1)
    let edit = try await ConfigurationWriter.prepareEdit(in: document) {
      try $0.setBindingChords(at: Fixture.address, chords: [.init(keyCode: 6, modifiers: [.function])], layout: layout)
    }
    try ConfigurationWriter.save(edit, at: fixture.location)
    #expect(review(edit.document) == nil)
    let approval = try await ConfigurationWriter.prepareActivationApproval(in: edit.document)
    try ConfigurationWriter.save(approval, at: fixture.location)
    let saved = approval.document
    let row = try #require(try saved.file?.workflow(at: Fixture.address))
    let proposal = try #require(review(saved))
    #expect(proposal.binding?.keys.first?.code == 6 && proposal.source.utf8.elementsEqual(prior.source.utf8))
    #expect(row.importedKeyboardRoute == nil && !row.hasOnlyRepeatableCommands)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: saved, at: fixture.location).isEmpty)
    #expect(try Data(contentsOf: store) == grant)
  }

  @Test func `legacy direct launch requires its own consent and exact archived source`() async throws {
    let fixture = try Fixture()
    let original = "\(fixture.home.appending(path: "fixture-tool").path)  --fixture result"
    let (_, preview) = try await fixture.previewLegacy(#"""
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"\#(original)"}},"meta":{"id":"first","name":"Shell",\#
    "enabled":true}}}
    """#)
    let document = try ConfigurationWriter.saveImport(preview, at: fixture.location, approveAll: true)
    let review = try #require(fixture.review(document))
    #expect(review.usesLegacyDirectShell)
    #expect(review.source.utf8.elementsEqual(original.utf8))

    try InlineShellApproval.approve(review, at: fixture.location)
    let sidecar = fixture.location.url.deletingLastPathComponent().appending(path: "inline-shell-approvals.json")
    var store = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sidecar)) as? [String: Any])
    var entries = try #require(store["entries"] as? [[String: Any]])
    entries[0]["policy"] = "yabai-message/headless/user-only/v1"
    store["entries"] = entries
    try JSONSerialization.data(withJSONObject: store).write(to: sidecar, options: .atomic)
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == nil)

    try InlineShellApproval.approve(review, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == original)
    let edited = try await fixture.edit(document, to: "/usr/bin/printf changed")
    let newReview = try #require(fixture.review(edited))
    #expect(!newReview.usesLegacyDirectShell)
    #expect(InlineShellApproval.approvedSource(for: newReview, at: fixture.location) == nil)
    let reverted = try await fixture.edit(edited, to: original)
    let revertedReview = try #require(fixture.review(reverted))
    #expect(revertedReview.usesLegacyDirectShell)
    #expect(InlineShellApproval.approvedSource(for: revertedReview, at: fixture.location) == nil)
  }

  @MainActor @Test func `shell-only single chord is editable without activating or rewriting consent`() async throws {
    let fixture = try Fixture()
    let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"l","modifiers":["@","fn"]}]}}"#
    let (_, imported) = try await fixture.previewLegacy(trigger: trigger)
    let document = try ConfigurationWriter.saveImport(imported, at: fixture.location, approveAll: true)
    let review = try #require(InlineShellApproval.keyboardReview(
      in: document, at: fixture.location, workflow: Fixture.address, commandID: "first",
    ))
    try InlineShellApproval.approve(review, at: fixture.location)
    let store = InlineShellApproval.keyboardApprovalURL(at: fixture.location)
    let grant = try Data(contentsOf: store)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let file = try #require(document.file)

    try file.checkKeyboardShortcutEligibility(at: Fixture.address, layout: layout)
    let chord = try #require(file.editableKeyboardShortcutChord(at: Fixture.address, layout: layout))
    let unchanged = try await ConfigurationWriter.prepareEdit(in: document) {
      try $0.setKeyboardShortcut(
        at: Fixture.address, keyCode: chord.keyCode, modifiers: chord.modifiers, layout: layout,
      )
    }
    #expect(unchanged.document.source == document.source)
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == review.source)
    #expect(try Data(contentsOf: store) == grant)

    let replacement = try #require(layout.triggerKeyCode(for: "k", matchDisplayValue: false))
    let changed = try await ConfigurationWriter.prepareEdit(in: document) {
      try $0.setKeyboardShortcut(
        at: Fixture.address, keyCode: UInt16(replacement), modifiers: chord.modifiers, layout: layout,
      )
    }
    #expect(changed.document.file?.requiresActivationReview == true)
    #expect(try changed.document.file?.workflow(at: Fixture.address).importedKeyboardRoute == nil)
    try ConfigurationWriter.save(changed, at: fixture.location)
    let reopened = try ConfigurationReader.load(from: fixture.location.url)
    let changedChord = try #require(reopened.file?.editableKeyboardShortcutChord(
      at: Fixture.address, layout: layout,
    ))
    #expect(changedChord.keyCode == UInt16(replacement))
    #expect(reopened.file?.requiresActivationReview == true)
    #expect(try Data(contentsOf: store) == grant)
    try await verifyRevertedKeyboardReview(from: reopened, original: review, fixture: fixture, layout: layout)

    let cleared = try await ConfigurationWriter.prepareEdit(in: reopened) {
      try $0.clearKeyboardShortcut(at: Fixture.address, layout: layout)
    }
    #expect(cleared.document.file?.requiresActivationReview == true)
    try ConfigurationWriter.save(cleared, at: fixture.location)
    let clearedAgain = try ConfigurationReader.load(from: fixture.location.url)
    #expect(clearedAgain.file?.requiresActivationReview == true)
    #expect(clearedAgain.file?.editableKeyboardShortcutChord(at: Fixture.address, layout: layout) == nil)
    #expect(try Data(contentsOf: store) == grant)
  }

  @MainActor private func verifyRevertedKeyboardReview(
    from snapshot: ConfigurationDocument, original: InlineShellApproval.Review,
    fixture: Fixture, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws {
    let key = try #require(original.binding?.keys.first)
    let address = Fixture.address
    let reverted = try await ConfigurationWriter.prepareEdit(in: snapshot) {
      try $0.setKeyboardShortcut(at: address, keyCode: key.code, modifiers: [.command, .function], layout: layout)
    }
    let preview = try await ConfigurationWriter.prepareActivationApproval(in: reverted.document)
    let review = try #require(InlineShellApproval.keyboardReview(
      in: preview.document, at: fixture.location, workflow: address, commandID: original.commandID,
    ))
    #expect(review.binding == original.binding)
    #expect(review.grant.nonce != original.grant.nonce)
    #expect(review.grant.fingerprint != original.grant.fingerprint)
  }

  @MainActor
  @Test(arguments: [(1, false), (1, true), (2, false), (3, false)])
  func `saved shell trigger shapes preserve source and ordered non-repeating sequences are reviewable`(
    strokes: Int, inheritRepeat: Bool,
  ) async throws {
    let fixture = try Fixture()
    let keys = [#"{"key":"Space","modifiers":["fn"]}"#, #"{"key":"q","modifiers":["fn"]}"#, #"{"key":"x"}"#]
      .prefix(strokes)
    let options = inheritRepeat ? "" : #""allowRepeat":false,"#
    let trigger = #"{"keyboardShortcuts":{\#(options)"shortcuts":[\#(keys.joined(separator: ","))]}}"#
    let scope = strokes > 1 ? #""rule":{"allowedBundleIdentifiers":["com.example.fixture"]},"# : ""
    let (_, saved) = try await fixture.previewLegacy(Fixture.legacyPayload, trigger: trigger, scope: scope)
    let document = try ConfigurationWriter.saveImport(saved, at: fixture.location, approveAll: true)
    let manual = try #require(fixture.review(document))
    #expect(manual.source.utf8.elementsEqual(Fixture.source.utf8))
    let review = InlineShellApproval.keyboardReview(
      in: document,
      at: fixture.location,
      workflow: Fixture.address,
      commandID: "first",
    )
    #expect(review?.binding?.keys.count == (inheritRepeat || strokes > 2 ? nil : strokes))
    #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: fixture.location).isEmpty)
  }

  @MainActor
  @Test func `ordered script policy cannot match an existing one chord grant`() async throws {
    let fixture = try Fixture()
    let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"Space","modifiers":["fn"]}]}}"#
    let (_, preview) = try await fixture.previewLegacy(Fixture.legacyPayload, trigger: trigger)
    let document = try ConfigurationWriter.saveImport(preview, at: fixture.location, approveAll: true)
    let review = try #require(InlineShellApproval.keyboardReview(
      in: document,
      at: fixture.location,
      workflow: Fixture.address,
      commandID: "first",
    ))
    let first = try #require(review.binding?.keys.first)
    let second = ConfigurationFile.ImportedKeyboardRoute.Key(display: "Q", code: 12, flags: 0)
    let language = "literal-inline-shell"
    let legacy = InlineShellApproval.keyboardPolicy(language: language, keys: [first])
    let ordered = try #require(InlineShellApproval.keyboardPolicy(language: language, keys: [first, second]))
    #expect(legacy == "physical-keyboard/\(language)/v2/\(first.code)/\(first.flags)")
    #expect(ordered == "physical-keyboard/\(language)/v3/2/\(first.code)/\(first.flags)/\(second.code)/\(second.flags)")
    #expect(ordered != legacy)
    #expect(ordered != InlineShellApproval.keyboardPolicy(language: language, keys: [second, first]))
    #expect(ordered != InlineShellApproval.keyboardPolicy(language: language, keys: [
      first, .init(display: second.display, code: second.code, flags: 1),
    ]))

    try InlineShellApproval.approve(review, at: fixture.location)
    let storeBeforePreview = try Data(contentsOf: InlineShellApproval.keyboardApprovalURL(at: fixture.location))
    let configurationBeforePreview = try Data(contentsOf: fixture.location.url)
    let impact = try #require(InlineShellApproval.keyboardRevocationPreview(review, in: document, at: fixture.location))
    #expect(impact.commandID == "first")
    #expect(impact.route == first.display)
    #expect(impact.scope == "All applications")
    #expect(impact.affectedRoutes.isEmpty)
    #expect(try Data(contentsOf: InlineShellApproval.keyboardApprovalURL(at: fixture.location)) == storeBeforePreview)
    #expect(try Data(contentsOf: fixture.location.url) == configurationBeforePreview)
    try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: fixture.location).count == 1)
    let url = InlineShellApproval.keyboardApprovalURL(at: fixture.location)
    var store = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    var entries = try #require(store["entries"] as? [[String: Any]])
    entries[0]["policy"] = ordered
    store["entries"] = entries
    try JSONSerialization.data(withJSONObject: store).write(to: url, options: .atomic)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: fixture.location).isEmpty)
  }

  @MainActor
  @Test(arguments: [false, true])
  func `only fingerprinted keyboard grants survive unrelated document edits`(legacy: Bool) async throws {
    let fixture = try Fixture()
    let (_, preview) = try await fixture.previewLegacy(
      Fixture.legacyPayload,
      trigger: #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"Space","modifiers":["fn"]}]}}"#,
    )
    let document = try ConfigurationWriter.saveImport(preview, at: fixture.location, approveAll: true)
    let review = try #require(InlineShellApproval.keyboardReview(
      in: document, at: fixture.location, workflow: Fixture.address, commandID: "first",
    ))
    try InlineShellApproval.approve(review, at: fixture.location)
    if legacy {
      let url = InlineShellApproval.keyboardApprovalURL(at: fixture.location)
      var store = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
      var entries = try #require(store["entries"] as? [[String: Any]])
      entries[0]["fingerprint"] = nil
      entries[0]["documentDigest"] = Data(SHA256.hash(data: document.source)).base64EncodedString()
      store["entries"] = entries
      try JSONSerialization.data(withJSONObject: store).write(to: url)
      #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == review.source)
      #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: fixture.location).count == 1)
    }
    let changedBytes = try Data(
      #require(String(data: document.source, encoding: .utf8)?
        .replacingOccurrences(of: #""Configuration""#, with: #""Renamed configuration""#)
        .utf8),
    )
    #expect(changedBytes != document.source)
    try changedBytes.write(to: fixture.location.url)
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == nil)
    let changed = try ConfigurationReader.parse(changedBytes)
    if legacy {
      #expect(InlineShellApproval.approvedKeyboardReviews(in: changed, at: fixture.location).isEmpty)
      return
    }
    let approved = try #require(InlineShellApproval
      .approvedKeyboardReviews(in: changed, at: fixture.location)["workflow"])
    #expect(InlineShellApproval.approvedSource(for: approved, at: fixture.location) == review.source)

    let editedBytes = try Data(
      #require(String(data: changedBytes, encoding: .utf8)?
        .replacingOccurrences(of: "printf 'é'", with: "printf changed")
        .utf8),
    )
    try editedBytes.write(to: fixture.location.url)
    #expect(try InlineShellApproval.approvedKeyboardReviews(
      in: ConfigurationReader.parse(editedBytes), at: fixture.location,
    )
    .isEmpty)
  }
}
