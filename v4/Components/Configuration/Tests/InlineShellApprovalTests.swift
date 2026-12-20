import Commands
@testable import Configuration
import CryptoKit
import Foundation
import KeyCodeSystem
import Testing

struct InlineShellApprovalTests {
  @MainActor @Test func `reviewing new script eligibility preserves only the prior keyboard grant`() async throws {
    let fixture = try Fixture()
    let legacy = fixture.home.appending(path: "legacy.json")
    let source = #"""
    [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group","workflows":[
      {"id":"workflow","name":"Prior","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
    "shortcuts":[{"key":"p","modifiers":["fn"]}]}},"commands":[\#(Fixture.legacyPayload)]},
      {"id":"owner","name":"Folder","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},\#
    {"key":"f"},{"key":"a"}]}},
       "commands":[{"openCommand":{"path":"/","meta":{"id":"folder","name":"Folder","enabled":true}}}]},
      {"id":"leaf","name":"New","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
    "shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"g"},{"key":"b"}]}},
       "commands":[{"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"printf fixture"}},\#
    "meta":{"id":"second","name":"New","enabled":true}}}]}
    ]}]}]
    """#
    try Data(source.utf8).write(to: legacy)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let document = try ConfigurationWriter.saveImport(draft, at: fixture.location, approveAll: true)
    let grant = try #require(InlineShellApproval.keyboardReview(
      in: document,
      at: fixture.location,
      workflow: Fixture.address,
      commandID: "first"
    ))
    try InlineShellApproval.approve(grant, at: fixture.location)
    let store = InlineShellApproval.keyboardApprovalURL(at: fixture.location)
    let before = try Data(contentsOf: store)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let file = try #require(document.file)
    let preview = try file.previewOriginalKeyboardTrigger(
      at: .init(configurationID: "config", groupID: "group", workflowID: "owner"),
      layout: layout
    )
    #expect(preview.newShellProposals.map(\.workflowID) == ["leaf"])
    let edit = try await ConfigurationWriter.prepareEdit(in: document) { $0 = preview.file }
    try ConfigurationWriter.save(edit, at: fixture.location)
    let approval = try await ConfigurationWriter.prepareActivationApproval(in: edit.document)
    try ConfigurationWriter.save(approval, at: fixture.location)
    #expect(try Data(contentsOf: store) == before)
    #expect(!FileManager.default.fileExists(atPath: fixture.sidecar.path))
    #expect(Set(InlineShellApproval.approvedKeyboardReviews(in: approval.document, at: fixture.location).keys) ==
      ["workflow"])
  }

  @Test(arguments: [true, false])
  func `review follows the executable path across file edits`(pathSource: Bool) async throws {
    let fixture = try Fixture()
    let helper = fixture.home.appending(path: pathSource ? "fixture helper" : "helper")
    try Data("#!/bin/sh\n# first\n".utf8).write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    let source = pathSource ? helper.path : "\(helper.path) --example arg"
    let payload = Fixture.legacyPayload.replacingOccurrences(
      of: Fixture.legacySource,
      with: #"{"\#(pathSource ? "path" : "inline")":{"_0":"\#(source)"}}"#
    )
    let (_, preview) = try await fixture.previewLegacy(payload)
    let document = try ConfigurationWriter.saveImport(preview, at: fixture.location, approveAll: true)
    let initial = try #require(fixture.review(document))
    #expect(initial.executableShellArguments == (pathSource ? [helper.path] : nil))
    #expect(initial.usesLegacyDirectShell == !pathSource)
    try InlineShellApproval.approve(initial, at: fixture.location)
    try Data("#!/bin/bash\n# second\n".utf8).write(to: helper)
    let updated = try #require(fixture.review(document))
    #expect(InlineShellApproval.approvedSource(for: updated, at: fixture.location) == source)
    try FileManager.default.removeItem(at: helper)
    let missing = try #require(fixture.review(document))
    #expect(InlineShellApproval.approvedSource(for: missing, at: fixture.location) == source)
  }

  @Test(arguments: ["capsule", "bezel", "commandPanel"])
  func `retained notification reparse preserves exact source and cannot override the saved enabled bit`(
    option: String
  ) async throws {
    let fixture = try Fixture()
    let payload = Fixture.legacyPayload.replacingOccurrences(of: #""delay":125"#, with: #""notification":"\#(option)""#)
    let (_, preview) = try await fixture.previewLegacy(payload)
    var file = try #require(preview.document.file)
    let original = try #require(file.workflow(at: Fixture.address).commands.first)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: original.id,
        name: original.name,
        isEnabled: true,
        kind: "scriptCommand",
        content: .unsupported,
        legacyPayload: original.legacyPayload
      )
    }
    let bytes = try file.encoded()
    let parsed = try ConfigurationReader.parse(bytes)
    let restored = try #require(parsed.file?.workflow(at: Fixture.address).commands.first)
    #expect(parsed.source == bytes)
    #expect(restored.editableLiteralInlineShell?.command == original.editableLiteralInlineShell?.command)
    #expect(restored.legacyPayload?.source == original.legacyPayload?.source)
    let revision = try #require(restored.inlineShellRevision)
    #expect(try ConfigurationReader.parse(bytes).file?.workflow(at: Fixture.address).commands.first?
      .inlineShellRevision == revision)
    #expect(try ConfigurationReader.parse(#require(parsed.upgradedSource)).upgradedSource == nil)
    let review = try #require(fixture.review(parsed))
    #expect(review.source.utf8.elementsEqual(Fixture.source.utf8))
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == nil)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: original.id,
        name: original.name,
        isEnabled: false,
        kind: "scriptCommand",
        content: .unsupported,
        legacyPayload: original.legacyPayload
      )
    }
    #expect(try ConfigurationReader.parse(file.encoded()).upgradedSource == nil)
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
      commandID: "first"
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
      commandID: "first"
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
      trigger: #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"Space","modifiers":["fn"]}]}}"#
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
    let changedBytes = Data(
      String(decoding: document.source, as: UTF8.self)
        .replacingOccurrences(of: #""Configuration""#, with: #""Renamed configuration""#)
        .utf8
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

    let editedBytes = Data(
      String(decoding: changedBytes, as: UTF8.self)
        .replacingOccurrences(of: "printf 'é'", with: "printf changed")
        .utf8
    )
    try editedBytes.write(to: fixture.location.url)
    #expect(try InlineShellApproval.approvedKeyboardReviews(
      in: ConfigurationReader.parse(editedBytes), at: fixture.location,
    )
    .isEmpty)
  }

  @Test func `approval is separate and revocation preserves other rows`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first", "second"])
    let first = try #require(fixture.review(document))
    let second = try #require(fixture.review(document, "second"))
    #expect(InlineShellApproval.approvedSource(for: first, at: fixture.location) == nil)

    let location = fixture.location
    async let approveFirst: Void = InlineShellApproval.approve(first, at: location)
    async let approveSecond: Void = InlineShellApproval.approve(second, at: location)
    _ = try await (approveFirst, approveSecond)
    #expect(try Data(contentsOf: fixture.location.url) == document.source)
    #expect(InlineShellApproval.approvedSource(for: first, at: fixture.location) == first.source)
    #expect(InlineShellApproval.approvedSource(for: second, at: fixture.location) == second.source)

    try InlineShellApproval.revoke(first, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: first, at: fixture.location) == nil)
    #expect(InlineShellApproval.approvedSource(for: second, at: fixture.location) == second.source)
    try InlineShellApproval.revoke(second, at: fixture.location)
    try InlineShellApproval.approve(first, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: first, at: fixture.location) == first.source)
  }

  @Test func `changes invalidate stale reviews and edit revert needs new consent`() async throws {
    let fixture = try Fixture()
    let original = try await fixture.enroll(["first", "second"])
    let first = try #require(fixture.review(original))
    let second = try #require(fixture.review(original, "second"))
    try InlineShellApproval.approve(first, at: fixture.location)
    try InlineShellApproval.approve(second, at: fixture.location)

    let edited = try await fixture.edit(original, to: "printf 'e\u{301}'")
    let changed = try #require(fixture.review(edited))
    #expect(first.source == changed.source)
    #expect(Data(first.source.utf8) != Data(changed.source.utf8))
    #expect(InlineShellApproval.approvedSource(for: changed, at: fixture.location) == nil)
    #expect(InlineShellApproval.approvedSource(for: second, at: fixture.location) == nil)
    #expect(throws: (any Error).self) { try InlineShellApproval.approve(first, at: fixture.location) }
    #expect(throws: (any Error).self) { try InlineShellApproval.revoke(second, at: fixture.location) }
    let unchanged = try #require(fixture.review(edited, "second"))
    #expect(InlineShellApproval.approvedSource(for: unchanged, at: fixture.location) == second.source)

    let reverted = try await fixture.edit(edited, to: first.source)
    let needsReview = try #require(fixture.review(reverted))
    #expect(InlineShellApproval.approvedSource(for: needsReview, at: fixture.location) == nil)
    try InlineShellApproval.approve(needsReview, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: needsReview, at: fixture.location) == first.source)
  }

  @Test func `an opaque legacy payload cannot inherit consent or be edited as shell`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let native = try #require(fixture.review(document))
    let originalFile = try #require(document.file)
    let nonce = try #require(originalFile.workflow(at: Fixture.address).commands.first?.inlineShellRevision)
    try InlineShellApproval.approve(native, at: fixture.location)
    try FileManager.default.removeItem(at: fixture.location.url)

    let legacy = fixture.home.appending(path: "legacy.json")
    try Data(#"""
    [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group","workflows":[
      {"id":"workflow","name":"Workflow","commands":[{"scriptCommand":{
        "kind":"sh","source":{"inline":{"_0":"printf 'é'"}},"meta":{"id":"first","name":"Shell","enabled":true},
        "inlineShellRevision":"\#(nonce.uuidString)"
      }}]}
    ]}]}]
    """#.utf8).write(to: legacy)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let saved = try ConfigurationWriter.saveImport(imported, at: fixture.location, approveAll: true)
    let file = try #require(saved.file)
    let row = try #require(file.workflow(at: Fixture.address).commands.first)
    #expect(row.id == "first")
    #expect(row.legacyPayload != nil)
    #expect(row.inlineShellRevision == nil)
    #expect(fixture.review(saved) == nil)
    #expect(InlineShellApproval.approvedSource(for: native, at: fixture.location) == nil)
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try await fixture.edit(saved, to: native.source)
    }

    var replacement = originalFile
    try replacement.editWorkflow(at: Fixture.address) {
      $0.commands[0].legacyPayload = row.legacyPayload
    }
    #expect(try fixture.review(ConfigurationReader.parse(replacement.encoded())) == nil)
  }

  @Test func `import preserves literal source and payload with independent consent on edit rekey and reimport`(
  ) async throws {
    let fixture = try Fixture()
    let (browse, preview) = try await fixture.previewLegacy()
    #expect(browse.configurations[0].groups[0].workflows[0].commands[0].inlineShellRevision == nil)
    let imported = try ConfigurationWriter.saveImport(preview, at: fixture.location, approveAll: true)
    let row = try #require(imported.file?.workflow(at: Fixture.address).commands.first)
    let shell = try #require(row.editableLiteralInlineShell)
    let nonce = try #require(row.inlineShellRevision)
    #expect(Data(shell.source.utf8) == Data(Fixture.source.utf8))
    #expect(row.legacyPayload?.source == Fixture.legacyPayload)
    #expect(shell.command.meta.delay == 125)
    #expect(shell.command.meta.variableName == "result")
    let review = try #require(fixture.review(imported))
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == nil)
    try InlineShellApproval.approve(review, at: fixture.location)

    let same = try await fixture.edit(imported, to: shell.source)
    #expect(same.source == imported.source)
    let changed = try await fixture.edit(same, to: "printf 'edited'")
    let changedRow = try #require(changed.file?.workflow(at: Fixture.address).commands.first)
    #expect(changedRow.legacyPayload?.source == Fixture.legacyPayload)
    #expect(changedRow.inlineShellRevision != nonce)
    let edited = try #require(fixture.review(changed))
    #expect(InlineShellApproval.approvedSource(for: edited, at: fixture.location) == nil)
    try InlineShellApproval.approve(edited, at: fixture.location)

    let duplicate = try await ConfigurationWriter.prepareEdit(in: changed) {
      try $0.duplicateWorkflow(at: Fixture.address, withID: "copy")
    }
    try ConfigurationWriter.save(duplicate, at: fixture.location)
    let copyAddress = ConfigurationWriter.WorkflowAddress(
      configurationID: "config",
      groupID: "group",
      workflowID: "copy"
    )
    let copiedRow = try #require(duplicate.document.file?.workflow(at: copyAddress).commands.first)
    #expect(copiedRow.id != changedRow.id)
    #expect(copiedRow.inlineShellRevision != changedRow.inlineShellRevision)
    #expect(copiedRow.legacyPayload?.source == Fixture.legacyPayload)
    let copy = try #require(InlineShellApproval.review(
      in: duplicate.document, at: fixture.location, workflow: copyAddress, commandID: copiedRow.id,
    ))
    #expect(InlineShellApproval.approvedSource(for: copy, at: fixture.location) == nil)

    try FileManager.default.removeItem(at: fixture.location.url)
    let (_, reimport) = try await fixture.previewLegacy(
      Fixture.legacyPayload.replacingOccurrences(of: Fixture.source, with: edited.source),
    )
    let savedAgain = try ConfigurationWriter.saveImport(reimport, at: fixture.location, approveAll: true)
    let fresh = try #require(savedAgain.file?.workflow(at: Fixture.address).commands.first)
    #expect(fresh.inlineShellRevision != changedRow.inlineShellRevision)
    let freshReview = try #require(fixture.review(savedAgain))
    #expect(freshReview.source == edited.source)
    #expect(InlineShellApproval.approvedSource(for: freshReview, at: fixture.location) == nil)
  }

  @Test(arguments: [
    #"{"path":{"_0":"relative-fixture.sh"}}"#,
    #"{"path":{"_0":"/before\u0000after"}}"#,
    #"{"inline":{"_0":" "}}"#,
    #"{"inline":{"_0":"before\u0000after"}}"#,
    #"{"inline":{"_0":"printf '$SELECTED_TEXT'"}}"#,
    #"{"inline":{"_0":"printf '\\$PASTEBOARD'"}}"#,
    #"{"inline":{"_0":"printf '$LAST_KEY_CODE'"}}"#,
    ##"{"inline":{"_0":"#!/usr/bin/osascript -l JavaScript\nno-op"}}"##,
    #"{"inline":{"_0":"ok","_0":"duplicate"}}"#,
    #"{"inline":{"_0":"ok","extra":"unknown"}}"#,
  ])
  func `unsupported legacy sources stay opaque`(source: String) async throws {
    let fixture = try Fixture()
    let payload = Fixture.legacyPayload.replacingOccurrences(of: Fixture.legacySource, with: source)
    let (_, preview) = try await fixture.previewLegacy(payload)
    let row = try #require(preview.document.file?.workflow(at: Fixture.address).commands.first)
    #expect(row.inlineShellRevision == nil)
    #expect(row.legacyPayload?.source == payload)
    #expect(row.editableLiteralInlineShell == nil)
    #expect(fixture.review(preview.document) == nil)
  }

  @Test(arguments: [#""notification":"future""#, #""unknown":true"#, #""enabled":true"#])
  func `incompatible legacy metadata stays opaque`(field: String) async throws {
    let fixture = try Fixture()
    let payload = Fixture.legacyPayload.replacingOccurrences(of: #""delay":125"#, with: field)
    let (_, preview) = try await fixture.previewLegacy(payload)
    let row = try #require(preview.document.file?.workflow(at: Fixture.address).commands.first)
    #expect(row.inlineShellRevision == nil)
    #expect(row.legacyPayload?.source == payload)
  }

  @Test func `a supported shell shebang and ordinary environment reference stay literal`() async throws {
    let fixture = try Fixture()
    let payload = Fixture.legacyPayload.replacingOccurrences(
      of: Fixture.legacySource, with: ##"{"inline":{"_0":"#!/bin/sh\nprintf '%s' \"$HOME\""}}"##,
    )
    let (_, preview) = try await fixture.previewLegacy(payload)
    let review = try #require(fixture.review(preview.document))
    #expect(review.source == "#!/bin/sh\nprintf '%s' \"$HOME\"")

    let (_, jxa) = try await fixture.previewLegacy(
      payload.replacingOccurrences(of: #""sh""#, with: #"{"appleScript":{"variant":"jxa"}}"#),
    )
    #expect(fixture.review(jxa.document) == nil)
  }

  @Test(arguments: [
    (#"printf '%s' "$FILEPATH""#, true), ("printf '%s' $FILEPATH_SUFFIX", false),
    ("printf '%s' '$FILEPATH'", false), (#"printf '%s' \$FILEPATH"#, false), (#"printf '%s' "\$FILEPATH""#, false),
    ("cat <<'EOF'\n$FILEPATH\nEOF", false), ("cat <<EOF\n'$FILEPATH'\nEOF", true),
    ("cat <\\\n<'EOF'\n$FILEPATH\nEOF", false), ("cat <\\\n<EOF\n'$FILEPATH'\nEOF", true),
    ("cat <<-\\\n  'EOF'\n\t$FILEPATH\n\tEOF", false), ("cat <<-\\\n  EOF\n\t'$FILEPATH'\n\tEOF", true),
    ("cat <<EOF\nok\nE\\\nOF\necho '$FILEPATH'", false), ("cat <<EOF\n'$FILEPATH'\nE\\\nOF", true),
    ("printf '%s' $FILE\\\nPATH_SUFFIX", false), ("printf '%s' \"$FI\\\nLEPATH\"", true),
    (#"echo "`printf '%s' '$FILEPATH'`""#, false), (#"echo "`printf '%s' "$FILEPATH"`""#, true),
  ])
  func `plans context-variable shell only with a distinct approval policy`(
    source: String,
    needsContext: Bool
  ) async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let updated = try await fixture.edit(document, to: source)
    let review = try #require(fixture.review(updated))
    try InlineShellApproval.approve(review, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == source)
    let store = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.sidecar)) as? [String: Any])
    let entries = try #require(store["entries"] as? [[String: Any]])
    let policy = needsContext ? "context-environment" : "no-host-interpolation"
    #expect(entries.first?["policy"] as? String == "literal-inline-shell/\(policy)/v1")
  }

  @Test func `plans top level shell with row identity and excludes other origins`() async throws {
    let fixture = try Fixture()
    let (_, preview) = try await fixture.previewLegacy(
      Fixture.legacyPayload.replacingOccurrences(of: #""sh""#, with: #"{"shellScript":{}}"#),
    )
    var file = try #require(preview.document.file)
    try file.editWorkflow(at: Fixture.address) {
      $0.keyboardActivation = .init(keyCode: 42, modifiers: [.control])
      $0.keyboardSequenceActivation = .init(chords: [
        .init(keyCode: 42, modifiers: [.control]), .init(keyCode: 43, modifiers: []),
      ])
      $0.applicationActivationBundleID = "com.example.fixture"
    }
    let workflow = try file.workflow(at: Fixture.address)
    let support = file.executionSupport(for: workflow)
    guard case let .steps(steps) = support,
          case let .literalInlineShell(script, workflowID, commandID) = steps.first
    else {
      Issue.record("Expected a manual literal shell plan")
      return
    }

    #expect(workflowID == workflow.id)
    #expect(commandID == "first")
    #expect(script.source == .inline(Fixture.source))
    #expect(support.literalInlineShellCommandIDsRequiringApproval == ["first"])
    #expect(support.editorRunBlocker != nil)
    #expect(!workflow.hasOnlyRepeatableCommands)
    #expect(file.keyboardActivations().isEmpty)
    #expect(file.keyboardSequenceActivations().isEmpty)
    #expect(file.applicationActivation() == nil)
    #expect(file.activationReview().runnableWorkflows.isEmpty)
    #expect(file.activationReview().workflowsRequiringInlineShellApproval.map(\.id) == ["workflow"])

    let parent = ConfigurationDocument.Workflow(
      id: "parent", name: "Parent", isEnabled: true,
      commands: [.init(
        id: "call", name: "Call", isEnabled: true, kind: nil, content: .runWorkflow(.init(
          workflowID: workflow.id,
          meta: .init(id: "call")
        )),
      )],
    )
    file.configurations[0].groups[0].workflows.append(parent)
    guard case .unsupported = file.executionSupport(for: parent) else {
      Issue.record("Nested shell must stay blocked")
      return
    }

    let oldRow = try #require(workflow.commands.first)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: oldRow.id, name: oldRow.name, isEnabled: true, kind: oldRow.kind, content: .unsupported,
        legacyPayload: oldRow.legacyPayload,
      )
    }
    let olderDocument = try ConfigurationReader.parse(file.encoded())
    #expect(fixture.review(olderDocument) == nil)
    #expect(try file.workflow(at: Fixture.address).executionSupport.literalInlineShellCommandIDsRequiringApproval
      .isEmpty)
  }

  @Test func `prior workflow output cannot become shell source interpolation`() async throws {
    let fixture = try Fixture()
    let dependent = #"""
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf '$result'"}},"meta":{"id":"second",\#
    "name":"Dependent","enabled":true}}}
    """#
    let (_, preview) = try await fixture.previewLegacy(Fixture.legacyPayload + "," + dependent)
    let file = try #require(preview.document.file)
    let workflow = try file.workflow(at: Fixture.address)
    guard case .unsupported = file.executionSupport(for: workflow) else {
      Issue.record("A legacy shell depending on host output must not be planned")
      return
    }
  }

  @Test func `approval binds location and fails closed for invalid store`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let review = try #require(fixture.review(document))
    try InlineShellApproval.approve(review, at: fixture.location)
    let override = try ConfigurationLocation.resolve(in: ["--configuration", fixture.location.url.path])
    #expect(InlineShellApproval
      .review(in: document, at: override, workflow: Fixture.address, commandID: "first") == nil)
    #expect(InlineShellApproval.approvedSource(for: review, at: override) == nil)

    let copy = try Fixture()
    try document.source.write(to: copy.location.url)
    try FileManager.default.copyItem(at: fixture.sidecar, to: copy.sidecar)
    let copied = try #require(copy.review(document))
    #expect(InlineShellApproval.approvedSource(for: copied, at: copy.location) == nil)
    #expect(throws: InlineShellApproval.Failure.wrongLocation) {
      try InlineShellApproval.approve(review, at: copy.location)
    }

    let invalid = Data("{}".utf8)
    try invalid.write(to: fixture.sidecar)
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == nil)
    #expect(throws: InlineShellApproval.Failure.invalidStore) {
      try InlineShellApproval.approve(review, at: fixture.location)
    }
    #expect(try Data(contentsOf: fixture.sidecar) == invalid)
  }

  @Test func `exact source and policy are required even with the same row identity`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let original = try #require(fixture.review(document))
    try InlineShellApproval.approve(original, at: fixture.location)

    let changedBytes = Data(
      String(decoding: document.source, as: UTF8.self)
        .replacingOccurrences(of: "printf 'é'", with: "printf 'e\u{301}'")
        .utf8
    )
    #expect(changedBytes != document.source)
    try changedBytes.write(to: fixture.location.url)
    let changed = try #require(fixture.review(ConfigurationReader.parse(changedBytes)))
    #expect(InlineShellApproval.approvedSource(for: changed, at: fixture.location) == nil)

    try document.source.write(to: fixture.location.url)
    let grant = try String(contentsOf: fixture.sidecar, encoding: .utf8)
    try Data(grant.replacingOccurrences(of: "literal-inline-shell", with: "other-policy").utf8)
      .write(to: fixture.sidecar)
    #expect(InlineShellApproval.approvedSource(for: original, at: fixture.location) == nil)
  }

  @Test(arguments: ["configuration", "group", "workflow", "row"])
  func `ambiguous addresses cannot be reviewed`(level: String) async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    var file = try #require(document.file)
    switch level {
    case "configuration": file.configurations.append(file.configurations[0])
    case "group": file.configurations[0].groups.append(file.configurations[0].groups[0])
    case "workflow": file.configurations[0].groups[0].workflows.append(file.configurations[0].groups[0].workflows[0])
    default:
      try file.editWorkflow(at: Fixture.address) {
        $0.commands.append($0.commands[0])
      }
    }
    #expect(try fixture.review(ConfigurationReader.parse(file.encoded())) == nil)
  }

  private final class Fixture {
    static let address = ConfigurationWriter.WorkflowAddress(
      configurationID: "config", groupID: "group", workflowID: "workflow",
    )
    static let source = "printf 'é'"
    static let legacySource = #"{"inline":{"_0":"printf 'é'"}}"#
    static let legacyPayload = #"""
    {"scriptCommand":{"kind":"sh", "source":\#(legacySource), "meta":{"id":"first","name":"Shell","enabled":true,\#
    "variableName":"result","delay":125}}}
    """#

    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location: ConfigurationLocation
    var sidecar: URL { location.url.deletingLastPathComponent().appending(path: "inline-shell-approvals.json") }

    init() throws {
      location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func previewLegacy(
      _ commands: String = Fixture.legacyPayload,
      trigger: String? = nil,
      scope: String = ""
    ) async throws
      -> (ConfigurationDocument, ConfigurationWriter.LegacyImport) {
      let legacy = home.appending(path: "legacy.json")
      let binding = trigger.map { #","execution":"serial","trigger":\#($0)"# } ?? ""
      try Data(#"""
      [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group",\#(scope)"workflows":[
        {"id":"workflow","name":"Workflow","commands":[\#(commands)]\#(binding)}
      ]}]}]
      """#.utf8).write(to: legacy)
      return try await (ConfigurationReader.load(from: legacy), ConfigurationWriter.prepareLegacyImport(from: legacy))
    }

    func enroll(_ ids: [String]) async throws -> ConfigurationDocument {
      let rows = ids.map { id in
        ConfigurationDocument.CommandRow(
          id: id, name: "Shell", isEnabled: true, kind: "scriptCommand",
          content: .script(.init(kind: .shellScript, source: .inline(Self.source), meta: .init(id: id))),
        )
      }
      let workflow = ConfigurationDocument.Workflow(id: "workflow", name: "Workflow", isEnabled: true, commands: rows)
      let group = ConfigurationDocument.Group(
        id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
      )
      let file = ConfigurationFile(configurations: [.init(id: "config", name: "Configuration", groups: [group])])
      try file.encoded().write(to: location.url)
      let document = try ConfigurationReader.load(from: location.url)
      #expect(review(document) == nil)
      let edit = try await ConfigurationWriter.prepareEdit(in: document) { file in
        for id in ids {
          try file.setLiteralInlineShellSource(Self.source, commandID: id, at: Self.address)
        }
      }
      try ConfigurationWriter.save(edit, at: location)
      return edit.document
    }

    func edit(_ document: ConfigurationDocument, to source: String) async throws -> ConfigurationDocument {
      let edit = try await ConfigurationWriter.prepareEdit(in: document) {
        try $0.setLiteralInlineShellSource(source, commandID: "first", at: Self.address)
      }
      try ConfigurationWriter.save(edit, at: location)
      return edit.document
    }

    func review(_ document: ConfigurationDocument, _ id: String = "first") -> InlineShellApproval.Review? {
      InlineShellApproval.review(in: document, at: location, workflow: Self.address, commandID: id)
    }
  }
}
