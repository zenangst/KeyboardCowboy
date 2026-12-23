import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Migration

extension Command.KeyboardSequence {
  // Historical route reviews bind the ordered output and notification, not the editor's nested IDs.
  var reviewedPlayback: Self {
    if keys.contains(where: { $0.shortcutID != nil }) {
      return .init(keys: keys.map { .init(keyCode: $0.keyCode, modifiers: $0.modifiers) }, meta: meta)
    }
    guard let playback = layoutPlayback, playback.keys.contains(where: { $0.shortcutID != nil }) else { return self }

    let keys = playback.keys.map { LayoutPlayback.Key(label: $0.label, modifiers: $0.modifiers) }
    return .init(layoutPlayback: .init(keys: keys, iterations: playback.iterations), meta: meta)
  }
}

extension ConfigurationDocument.CommandRow {
  var keyboardReviewSource: String? {
    if let legacyPayload { return legacyPayload.source }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data: Data?
    switch content {
    case let .script(command) where pinnedShell != nil: data = try? encoder.encode(command)
    case .keyboardPanel where editableKeyboardPanel != nil: data = try? encoder.encode(content)
    case let .windowTiling(command) where kind == "windowTilingCommand" && command.meta.id == id:
      data = try? encoder.encode(command)
    case let .application(command) where kind == "applicationCommand" && command.meta.id == id:
      data = try? encoder.encode(command)
    case let .text(command) where kind == "textCommand" && !hasConflictingIdentity:
      data = try? encoder.encode(command)
    case let .keyboardSequence(sequence) where isNativeKeyboardOutput:
      data = try? encoder.encode(sequence.reviewedPlayback)
    case let .menuBar(menu) where !hasConflictingIdentity && editableMenuBarCommand != nil:
      data = try? encoder.encode(menu)
    default: return nil
    }
    guard let data else { return nil }

    return String(data: data, encoding: .utf8)
  }
}

extension ConfigurationDocument.Workflow {
  /// One reviewed helper, first with a literal argument, then with its decimal output as a single argument.
  func originalCopyHandoff(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) -> InlineShellApproval.CopyHandoff? {
    guard execution == "serial", commands.count == 3, commands.allSatisfy(\.isEffectivelyEnabled),
          Set(commands.map(\.id)).count == 3 else { return nil }

    func script(_ row: ConfigurationDocument.CommandRow) -> Command.Script? {
      if let native = row.pinnedShell, native.meta.delay == nil, native.meta.notification == nil { return native }
      guard row.inlineShellRevision != nil, let payload = row.legacyPayload,
            let archived = ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload),
            case let .script(command) = row.content, command == archived, command.meta.id == row.id,
            command.meta.delay == nil, command.meta.notification == nil else { return nil }

      return command
    }
    var middle = self
    middle.commands = [commands[1]]
    guard let start = script(commands[0]), start.shellExecution == nil || start.shellExecution == .direct,
          case let .inline(source) = start.source,
          let name = start.meta.variableName, name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil,
          let calls = Command.Script.legacyDirectInlineArguments(source), calls.count == 1, let args = calls.first,
          (2 ... 3).contains(args.count), args.dropLast().allSatisfy(Command.Script.isAbsoluteExecutablePath),
          source == args.joined(separator: " "),
          let finish = script(commands[2]), finish.meta.variableName == nil,
          case let .inline(finalSource) = finish.source,
          finalSource == args.dropLast().joined(separator: " ") + " $" + name,
          case let .keyboardSequence(copy) = commands[1].content, copy.meta.id == commands[1].id,
          copy.meta.notification == nil, copy.meta.variableName == nil, let delay = copy.meta.delay,
          (1 ... 1000).contains(delay),
          copy.reviewedPlayback.layoutPlayback?.keys == [.init(label: "c", modifiers: [.command])],
          middle.originalReplacement(layout: layout, allowFixed: false, allowDelay: true) != nil else { return nil }

    return .init(start: start, copy: copy, finish: finish, arguments: args, finalSource: finalSource, layout: layout)
  }

  func selectionSearchDigest(layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> Data? {
    guard execution == "serial", commands.count == 4, Set(commands.map(\.id)).count == 4,
          legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          case let .steps(steps) = executionSupport, steps.count == 4,
          let output = Self.originalGeneratedKeyboardSequence(commands[3], layout: layout, allowReturn: false),
          output.meta.id == commands[3].id, let keys = output.layoutPlayback?.keys, keys.count == 1,
          !keys[0].modifiers.isEmpty else { return nil }

    let sources = commands.compactMap(\.keyboardReviewSource)
    guard sources.count == 4,
          sources.allSatisfy({ ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data($0.utf8)) }),
          let bytes = try? JSONEncoder().encode(sources) else { return nil }

    var part = self
    for row in commands.prefix(3) {
      part.commands = [row]
      guard let menu = part.originalMenuBar, menu.meta.id == row.id, menu.meta.notification == nil else { return nil }
    }
    return Data(SHA256.hash(data: bytes))
  }

  func originalKeyboardPairDigest(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowTriple: Bool,
    allowMenuHandoff: Bool = false,
    nonRepeatingBundle: String? = nil,
  ) -> Data? {
    var rows = commands.filter(\.isEffectivelyEnabled)
    let concurrentKeys = execution == "concurrent" && allowTriple && (2 ... 3).contains(rows.count) &&
      rows.allSatisfy(\.isKeyboardClaim)
    guard execution == "serial" || concurrentKeys || (execution == "concurrent" && allowMenuHandoff && rows.count <= 3),
          legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          rows.count == 2 || (allowTriple && rows.count == 3) || (allowMenuHandoff && rows.count == 4),
          Set(rows.map(\.id)).count == rows.count,
          case var .steps(steps) = executionSupport, steps.count == rows.count else { return nil }

    let sources = rows.compactMap(\.keyboardReviewSource)
    guard sources.count == rows.count, let bytes = try? JSONEncoder().encode(sources) else { return nil }

    @inline(never) func concurrentMenuDigest() -> Data? {
      guard sources.allSatisfy({ ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data($0.utf8)) })
      else { return nil }

      var part = self
      if rows.count == 2, case let .text(text) = steps[1] {
        part.commands = [rows[0]]
        guard let menu = part.originalMenuBar, menu.meta.id == rows[0].id, menu.meta.notification == nil,
              text.mode == .instant, text.meta.notification == nil else { return nil }

        part.commands = [rows[1]]
        guard part.textDigest(allowDelay: false, selectionOnly: true) != nil else { return nil }

        return Data(SHA256.hash(data: bytes))
      }
      if rows.count == 2, case .keyboardSequence = steps[1] {
        part.commands = [rows[0]]
        guard nonRepeatingBundle != nil, let menu = part.originalMenuBar, menu.meta.id == rows[0].id,
              menu.meta.notification == nil,
              let output = Self.originalGeneratedKeyboardSequence(rows[1], layout: layout, allowReturn: false),
              output.meta.id == rows[1].id, let keys = output.layoutPlayback?.keys, keys.count == 1,
              !keys[0].modifiers.isEmpty else { return nil }

        return Data(SHA256.hash(data: bytes))
      }
      for row in rows {
        part.commands = [row]
        guard let menu = part.originalMenuBar, menu.meta.id == row.id, menu.meta.notification == nil else { return nil }
      }
      return Data(SHA256.hash(data: bytes))
    }

    if execution == "concurrent", !concurrentKeys { return concurrentMenuDigest() }

    if rows.count == 4 {
      guard validSearchEnvelope(rows, steps: steps) else { return nil }

      // Validate the inner search pair below, keeping all four commands in the digest.
      rows = Array(rows[1 ... 2])
      steps = Array(steps[1 ... 2])
    }
    if rows.count == 3 || concurrentKeys {
      return validPlayback(rows, layout: layout, concurrent: concurrentKeys) ? Data(SHA256.hash(data: bytes)) : nil
    }

    let output = Self.originalGeneratedKeyboardSequence(rows[1], layout: layout, allowReturn: false)
    guard validPairLead(rows, steps: steps, layout: layout, nonRepeatingBundle: nonRepeatingBundle, output: output),
          validPairTail(rows, steps: steps, allowMenuHandoff: allowMenuHandoff, output: output) else { return nil }

    return Data(SHA256.hash(data: bytes))
  }

  private func validSearchEnvelope(_ rows: [ConfigurationDocument.CommandRow], steps: [ExecutionStep]) -> Bool {
    guard case .menuBar = steps[1], case .text = steps[2] else { return false }

    var part = self
    for index in [0, 3] {
      part.commands = [rows[index]]
      guard let menu = part.savedMenuBar, menu.meta.id == rows[index].id,
            (menu.meta.delay ?? 0) == 0, menu.meta.notification == nil else { return false }
    }
    return true
  }

  private func validPlayback(
    _ rows: [ConfigurationDocument.CommandRow], layout: KeyCodeSystem.Layout.LegacyShortcutLookup, concurrent: Bool,
  ) -> Bool {
    for row in rows {
      guard case let .keyboardSequence(sequence) = row.content, sequence.meta.id == row.id,
            !concurrent || sequence.meta.delay == nil,
            sequence.meta.delay.map({ (0 ... 500).contains($0) }) ?? true else { return false }

      var single = self
      single.commands = [row]
      if let key = single.originalReplacement(layout: layout, allowFixed: true, allowDelay: true) {
        guard ![kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(key.code)) else { return false }
      } else if Self
        .originalGeneratedKeyboardSequence(row, layout: layout, allowReturn: false, allowDelay: true) ==
        nil { return false }
    }
    return true
  }

  private func validPairLead(
    _ rows: [ConfigurationDocument.CommandRow], steps: [ExecutionStep],
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    nonRepeatingBundle: String?, output: Command.KeyboardSequence?,
  ) -> Bool {
    let keys = output?.layoutPlayback?.keys

    var lead = self
    lead.commands = [rows[0]]
    switch steps[0] {
    case .application:
      guard let nonRepeatingBundle, let open = lead.originalApplicationSequenceOpen, open.meta.id == rows[0].id,
            open.modifiers.isEmpty, open.application.bundleIdentifier == nonRepeatingBundle,
            let keys, keys.count == 1, !keys[0].modifiers.isEmpty else { return false }

    case .menuBar:
      guard let menu = lead.savedMenuBar, menu.meta.id == rows[0].id,
            menu.meta.delay.map({ (0 ... 500).contains($0) }) ?? true else { return false }

    case let .text(text):
      guard nonRepeatingBundle != nil, lead.originalTextDigest != nil,
            !text.input.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
            let keys,
            keys.count == 1, let key = keys.first, key.modifiers.isEmpty, let code = key.expectedKeyCode,
            [kVK_LeftArrow, kVK_RightArrow].contains(Int(code)) else { return false }

    case let .keyboardSequence(sequence):
      guard sequence.meta.id == rows[0].id,
            sequence.meta.delay.map({ (0 ... 500).contains($0) }) ?? true else { return false }

      return lead.validLeadKey(layout: layout, next: steps[1], allowFixed: rows[1].kind == "menuBarCommand")

    default: return false
    }
    return true
  }

  private func validLeadKey(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup, next: ExecutionStep, allowFixed: Bool,
  ) -> Bool {
    if case .menuBar = next, originalMultiKeyPlayback(layout: layout) != nil { return true }
    guard let key = originalReplacement(layout: layout, allowFixed: allowFixed, allowDelay: true) else { return false }

    return ![kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(key.code))
  }

  private func validPairTail(
    _ rows: [ConfigurationDocument.CommandRow], steps: [ExecutionStep], allowMenuHandoff: Bool,
    output: Command.KeyboardSequence?,
  ) -> Bool {
    var tail = self
    tail.commands = [rows[1]]
    switch steps[1] {
    case let .text(text):
      guard allowMenuHandoff, case let .menuBar(menu) = steps[0], (menu.meta.delay ?? 0) == 0,
            text.mode == .instant, text.meta.notification == nil, tail.textDigest(allowDelay: true) != nil,
            !text.input.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains)
      else { return false }

    case .windowTiling:
      guard allowMenuHandoff, case let .menuBar(menu) = steps[0], (menu.meta.delay ?? 0) == 0,
            menu.meta.notification == nil, let kind = Self.savedTiling(rows[1]),
            [.arrangeRightLeft, .arrangeLeftRight, .arrangeTopBottom, .arrangeBottomTop].contains(kind)
      else { return false }

    case .menuBar:
      guard let menu = tail.savedMenuBar, menu.meta.id == rows[1].id,
            menu.meta.delay.map({ (0 ... 500).contains($0) }) ?? true else { return false }

    case .keyboardSequence:
      guard let output,
            output.meta.id == rows[1].id else { return false }

    default: return false
    }
    return true
  }

  static func originalGeneratedKeyboardSequence(
    _ row: ConfigurationDocument.CommandRow, layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowReturn: Bool = true,
    allowDelay: Bool = false, allowNotification: Bool = false,
  ) -> Command.KeyboardSequence? {
    guard row.isEffectivelyEnabled else { return nil }

    let sequence: Command.KeyboardSequence
    if row.isNativeKeyboardOutput, case let .keyboardSequence(current) = row.content {
      guard current.meta.variableName == nil, allowNotification || current.meta.notification == nil,
            current.meta.delay.map({ allowDelay && (0 ... 500).contains($0) }) ?? true else { return nil }

      sequence = current
    } else {
      guard let original = archivedPlayback(row, allowDelay: allowDelay, allowNotification: allowNotification)
      else { return nil }

      sequence = original
    }
    guard let playback = sequence.layoutPlayback, playback.iterations == 1 else { return nil }

    for key in playback.keys {
      guard let code = layout.keyCode(for: key.label, expectedFixedCode: key.expectedKeyCode)
        .flatMap(UInt16.init(exactly:)), Command.KeyboardSequence.Key(keyCode: code).isValid,
        allowReturn || ![kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(code)) else { return nil }
    }
    return sequence.reviewedPlayback
  }

  private static func archivedPlayback(
    _ row: ConfigurationDocument.CommandRow, allowDelay: Bool, allowNotification: Bool,
  ) -> Command.KeyboardSequence? {
    guard row.kind == "keyboardCommand", let source = row.legacyPayload?.source else { return nil }

    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let sequence = try? V3KeyboardCommand.archivedPlayback(
            from: data, allowDelay: allowDelay, allowNotification: allowNotification,
          ),
          sequence.meta.notification == nil || !row.id.isEmpty else { return nil }

    switch row.content {
    case let .keyboardSequence(current) where current == sequence || current == sequence.reviewedPlayback: break
    case .unsupported
      where sequence.meta.notification != nil && row.id == sequence.meta.id: break
    default: return nil
    }

    return sequence
  }
}
