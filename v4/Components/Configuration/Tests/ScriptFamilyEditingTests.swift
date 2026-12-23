@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor
struct ScriptFamilyEditingTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
  func `isolated script families keep their prefix reservations and peer owners after rekey`() throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let bytes = try Data(contentsOf: URL(filePath: path))
    var file = try #require(ConfigurationReader.parse(bytes).file)
    let lookup = try KeyCodeSystem.Layout.ShortcutLookup.current()
    try #require(file.requiresActivationReview)
    file.requiresActivationReview = false
    let scripts = file.legacyKeyboardRoutes(layout: lookup, requireMarker: false, shellOnly: true)
    let owners = file.approvedImportedKeyboardRoutes(layout: lookup)
    let config = try #require(file.configurations.first)
    var tested = Set<Int>(), independent = 0, guarded = 0
    for group in config.groups where group.isEnabled {
      for row in group.workflows where row.isEnabled && row.importedKeyboardRoute == nil {
        guard let route = scripts[row.id], route.keys.count > 1,
              route.keys.count == 2 || !tested.contains(route.keys.count),
              var chords = row.bindingChords(layout: lookup), let last = chords.last else { continue }

        let code: UInt16 = route.keys.count == 2 ? 43 : 6
        guard last.keyCode != code else { continue }

        let address = ConfigurationWriter.WorkflowAddress(
          configurationID: config.id, groupID: group.id, workflowID: row.id,
        )
        var edited = file
        chords[chords.count - 1] = .init(keyCode: code, modifiers: last.modifiers)
        do {
          try edited.setBindingChords(at: address, chords: chords, layout: lookup)
        } catch ConfigurationWriter.SaveError.keyboardShortcutConflict {
          #expect(try edited.encoded() == file.encoded())
          if route.keys.count == 2, try changesGuard(file, address, code, lookup, scripts) {
            guarded += 1
          }
          continue
        }
        var saved = try #require(ConfigurationReader.parse(edited.encoded()).file)
        let changed = try saved.workflow(at: address)
        #expect(saved.requiresActivationReview && changed.importedKeyboardRoute == nil)
        #expect(changed.hasOnlyRepeatableCommands == row.hasOnlyRepeatableCommands)
        #expect(saved.legacyKeyboardRoutes(layout: lookup, requireMarker: false, shellOnly: true).isEmpty)
        saved.requiresActivationReview = false
        let next = saved.legacyKeyboardRoutes(layout: lookup, requireMarker: false, shellOnly: true)
        #expect(next[row.id]?.keys.last?.code == code)
        #expect(next[row.id]?.keys.dropLast() == route.keys.dropLast())
        #expect(next.filter { $0.key != row.id } == scripts.filter { $0.key != row.id })
        #expect(saved.approvedImportedKeyboardRoutes(layout: lookup) == owners)
        try file.verifyClaimPeers(in: saved, excluding: [], layout: lookup, rekeying: row)
        if route.claimsSharedPrefix == true { tested.insert(route.keys.count) } else { independent += 1 }
      }
    }
    let shared = Set(scripts.values.filter { $0.claimsSharedPrefix == true }.map(\.keys.count))
    #expect(tested == shared && independent == (shared.isEmpty ? 0 : 1))
    #expect(guarded == (shared.isEmpty ? 4 : 1))
    #expect(try Data(contentsOf: URL(filePath: path)) == bytes)
  }

  private func changesGuard(
    _ file: ConfigurationFile, _ address: ConfigurationWriter.WorkflowAddress, _ code: UInt16,
    _ lookup: KeyCodeSystem.Layout.ShortcutLookup, _ scripts: [String: ConfigurationFile.ImportedKeyboardRoute],
  ) throws -> Bool {
    var preview = file
    let label = try #require(lookup.printableLabel(at: Int(code)))
    try preview.editWorkflow(at: address) { $0.keyboardBinding?.shortcuts[1].key = label }
    let next = preview.legacyKeyboardRoutes(layout: lookup, requireMarker: false, shellOnly: true)
    return scripts.contains { id, route in
      id != address.workflowID && next[id] != nil && next[id]?.guardedPrecedingKeys != route.guardedPrecedingKeys
    }
  }
}
