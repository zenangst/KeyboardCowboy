import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

public extension ConfigurationDocument.Workflow {
  var originalTextDigest: Data? { textDigest(allowDelay: false) }

  internal struct LiteralSubmission: Equatable {
    let digest: Data
    let text: Command.Text.Insertion

    struct Request: Equatable {
      let plan: LiteralSubmission
      let keyboardRevision: UUID
      /// Issued by the destination for one empty prompt, never derived from AX or a PID.
      let prompt: UUID
    }

    @MainActor final class Receipt {
      private var approved: Request?

      init(approved: Request) { self.approved = approved }

      /// The destination must atomically verify the prompt and consume it with the literal. Never post Return.
      func submit(
        _ request: Request,
        current: () -> Request?,
        compareAndSubmit: (Request) throws -> Bool,
      ) rethrows -> Bool {
        let grant = approved
        approved = nil
        guard grant == request, !Task.isCancelled, current() == request, !Task.isCancelled else { return false }

        return try compareAndSubmit(request)
      }
    }
  }

  internal func literalSubmission(layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> LiteralSubmission? {
    guard isEnabled, execution == "concurrent", commands.count == 2, commands[0].id != commands[1].id,
          case let .text(command) = commands[0].content, case let .insertText(text) = command.kind,
          text.mode == .instant || text.mode == .typing, text.meta.notification == nil,
          text.input.utf8.allSatisfy({ (32 ... 126).contains($0) }),
          case let .keyboardSequence(sequence) = commands[1].content, sequence.meta.id == commands[1].id,
          sequence.keys == [.init(keyCode: UInt16(kVK_Return))] else { return nil }

    var part = self
    part.commands = [commands[1]]
    guard part.originalReplacement(layout: layout, allowFixed: true)?.code == UInt16(kVK_Return) else { return nil }

    part.commands = [commands[0]]
    guard part.originalTextDigest != nil, let first = commands[0].legacyPayload, let last = commands[1].legacyPayload,
          let bytes = try? JSONEncoder().encode([id, first.source, last.source]) else { return nil }

    return .init(digest: Data(SHA256.hash(data: bytes)), text: text)
  }

  internal func textDigest(allowDelay: Bool, selectionOnly: Bool = false) -> Data? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, row.kind == "textCommand",
          case let .text(command) = row.content, case let .insertText(text) = command.kind,
          text.isValid, !text.input.isEmpty, text.permitsKeyboardInsertion,
          text.meta.delay.map({ allowDelay && (0 ... 500).contains($0) }) ?? true,
          text.meta.variableName == nil, text.meta.id == row.id,
          selectionOnly ? text.input == "$SELECTED_TEXT" : Command.ContextVariable.referenced(in: text.input).isEmpty,
          let source = row.legacyPayload?.source, row.canRoundTripLegacyPayload("textCommand", as: Command.Text.self),
          let archived = try? JSONDecoder().decode([String: Command.Text].self, from: Data(source.utf8))["textCommand"],
          archived == command, case let .insertText(original) = archived.kind,
          original.input.utf8.elementsEqual(text.input.utf8),
          case let .steps(steps) = executionSupport, steps.count == 1 else { return nil }

    return Data(SHA256.hash(data: Data(source.utf8)))
  }

  /// A display-only literal is data, not permission to execute the archived shell.
  var originalNotifiedMenu: (menu: Command.MenuBar, digest: Data)? {
    let rows = commands.filter(\.isEffectivelyEnabled)
    guard execution == "serial", rows.count == 2, rows[0].id != rows[1].id,
          let first = rows[0].legacyPayload, let second = rows[1].legacyPayload,
          let script = rows[1].editableLiteralInlineShell, script.command.meta.notification != nil,
          !script.command.meta.name.isEmpty,
          script.command.meta.variableName == nil, script.command.meta.delay == nil,
          script.source.hasPrefix("echo \""), script.source.hasSuffix("\"") else { return nil }

    let literal = script.source.dropFirst(6).dropLast()
    guard !literal.isEmpty, literal.first != "-",
          literal.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " ") }) else { return nil }

    var part = self
    part.commands = [rows[1]]
    guard part.isArchivedInlineShell else { return nil }

    part.commands = [rows[0]]
    guard var menu = part.originalMenuBar, menu.meta.id == rows[0].id, menu.meta.notification == nil,
          menu.namedPath != nil, let data = try? JSONEncoder().encode([first.source, second.source]) else { return nil }

    menu.meta = script.command.meta
    menu.meta.name += " " + literal
    return (menu, Data(SHA256.hash(data: data)))
  }

  var originalMenuBar: Command.MenuBar? {
    guard let menu = savedMenuBar, menu.meta.delay == nil else { return nil }

    return menu
  }

  internal var savedMenuBar: Command.MenuBar? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, let command = row.editableMenuBarCommand,
          command.application == nil,
          command.meta.variableName == nil, let payload = row.legacyPayload,
          let original = try? JSONDecoder().decode([String: Command.MenuBar].self, from: Data(payload.source.utf8)),
          original["menuBarCommand"] == command, case let .steps(steps) = executionSupport, steps.count == 1
    else { return nil }

    return command
  }

  var originalSystemAction: (kind: String, meta: Command.Metadata)? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.kind == "systemCommand", row.isEffectivelyEnabled,
          let source = row.legacyPayload?.source else { return nil }

    let action: String
    let metadata: Command.Metadata
    switch row.content {
    case let .dock(kind, meta): (action, metadata) = (kind.rawValue, meta)
    case let .showNotificationCenter(meta): (action, metadata) = ("showNotificationCenter", meta)
    case let .windowSystem(command): (action, metadata) = (command.kind.rawValue, command.meta)
    case let .activateLastApplication(meta) where !row.id.isEmpty && row.id == meta.id: (action, metadata) = (
        "activateLastApplication",
        meta,
      )
    default: return nil
    }
    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], envelope.count == 1,
          let fields = envelope["systemCommand"] as? [String: Any], Set(fields.keys) == ["kind", "meta"],
          fields["kind"] as? String == action, let meta = fields["meta"] as? [String: Any],
          Set(meta.keys).isSubset(of: ["id", "name", "enabled"]),
          let original = try? JSONDecoder().decode(
            Command.Metadata.self,
            from: JSONSerialization.data(withJSONObject: meta),
          ),
          original == metadata, original.isEnabled else { return nil }

    return (action, metadata)
  }

  func originalKeyTap(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) -> ConfigurationFile.ImportedKeyboardRoute.Key? {
    // v3 rewrites a single-row binding in place, but emits a complete tap when other rows are disabled.
    guard commands.count > 1 else { return nil }

    return originalReplacement(layout: layout, allowFixed: true, tap: true)
  }

  var originalHideApplication: Command.Application? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled, row.kind == "applicationCommand",
          row.legacyPayload != nil, case let .application(command) = row.content,
          command.action == .hide, command.supportsManualExecution, command.modifiers.isEmpty,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          row.canRoundTripLegacyPayload(
            "applicationCommand",
            as: Command.Application.self,
            accepting: { $0 == command },
          ),
          command.application.path.hasPrefix("/"),
          ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
          Bundle(path: command.application.path)?.bundleIdentifier == command.application.bundleIdentifier
    else { return nil }

    return command
  }

  var originalSwitchSpaceApplication: Command.Application? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, let command = row.editableOpenAppCommand,
          command.modifiers == [.switchSpace], let payload = row.legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)),
          let archived = try? JSONDecoder()
            .decode([String: Command.Application].self, from: Data(payload.source.utf8))["applicationCommand"],
          archived.action == .open || archived.action == .peek, archived.modifiers.isEmpty,
          archived.application == command.application, archived.meta == command.meta,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          case let .steps(steps) = executionSupport, steps.count == 1 else { return nil }

    return command
  }

  internal var originalSwitchSpaceWebApp: Command.Application? {
    guard let command = originalSwitchSpaceApplication,
          command.application.path.hasPrefix("/"),
          Self.isSavedWebApp(command.application.bundleIdentifier) else { return nil }

    return command
  }

  internal static func isSavedWebApp(_ bundle: String) -> Bool {
    bundle.hasPrefix("com.apple.Safari.WebApp.") || bundle.hasPrefix("com.kagi.kagimacOS.WebApp.")
  }

  var sharedNotificationMetadata: Command.Metadata? {
    switch commands.first?.content {
    case let .dismissNotification(meta), let .openNotification(meta), let .openNotificationDetails(meta): meta
    default: nil
    }
  }

  var hasNativeImportedKeyboardAction: Bool {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled,
          case let .steps(steps) = executionSupport, steps.count == 1 else { return false }

    if importedOriginalWindowFullscreen != nil { return true }
    guard row.legacyPayload == nil else { return false }

    switch steps[0] {
    case .navigation, .dismissNotification, .openNotification, .openNotificationDetails: return true
    case let .windowFocus(kind, _): return !kind.isStageCycle
    default: return false
    }
  }

  var originalFolderOpenDestination: Command.Open? {
    guard let command = originalOpenDestination, !command.path.contains("$"), let url = command.literalURL,
          url.isFileURL,
          (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    else { return nil }

    return command
  }

  internal var archivedLiteralOpen: Command.Open? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, let command = row.editableOpenCommand,
          let payload = row.legacyPayload, row.kind == "openCommand",
          row.canRoundTripLegacyPayload("openCommand", as: Command.Open.self, accepting: { $0 == command }),
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)),
          command.meta.delay == nil, command.meta.variableName == nil,
          command.reuseBrowserTab == nil, Command.ContextVariable.referenced(in: command.path).isEmpty,
          case let .steps(steps) = executionSupport, steps.count == 1,
          let url = command.literalURL, command.meta.notification == nil || url.scheme == "https" else { return nil }

    return command
  }

  var originalOpenDestination: Command.Open? {
    guard let command = archivedLiteralOpen, let url = command.literalURL else { return nil }

    if let app = command.application {
      guard app.path.hasPrefix("/"), let bundle = Bundle(path: app.path),
            bundle.bundleIdentifier == app.bundleIdentifier else { return nil }

      // Safari template wrappers use a shared host; ordinary bundles need their own executable.
      if !app.bundleIdentifier.hasPrefix("com.apple.Safari.WebApp.") {
        guard let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path),
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
      }

      if url.isFileURL {
        guard app.bundleIdentifier == "com.apple.finder" else { return nil }
      } else {
        guard (app.bundleIdentifier == "com.apple.Safari" && app.displayName == "Safari")
          || Self.isSavedWebApp(app.bundleIdentifier) else { return nil }
      }
    }
    if url.isFileURL {
      // The original parser treats file: and ~ as literal path text.
      let resolved = url.resolvingSymlinksInPath()
      guard command.path.hasPrefix("/"), !command.path.hasPrefix("//"),
            let info = try? resolved.resourceValues(forKeys: [
              .isDirectoryKey,
              .isPackageKey,
              .isRegularFileKey,
              .isExecutableKey,
            ]),
            info.isPackage == false else { return nil }

      if info.isDirectory != true {
        guard info.isRegularFile == true, info.isExecutable == false,
              ["txt", "pdf", "png", "jpg", "jpeg"].contains(resolved.pathExtension.lowercased()),
              resolved.pathExtension.lowercased() == url.pathExtension.lowercased() else { return nil }
      }
    }
    return command
  }

  var importedOriginalWindowFocus: Command.WindowFocus? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled, let payload = row.legacyPayload,
          let focus = row.editableWindowFocus, focus.meta.isEnabled,
          let archived = try? JSONDecoder().decode([String: Command.WindowFocus].self, from: Data(payload.source.utf8)),
          archived["windowFocusCommand"] == focus,
          focus.meta.delay == nil, focus.meta.notification == nil, focus.meta.variableName == nil else { return nil }

    switch focus.kind {
    case .moveFocusToNextWindowOnLeft, .moveFocusToNextWindowOnRight, .moveFocusToNextWindowUpwards,
         .moveFocusToNextWindowDownwards, .moveFocusToNextWindowInStack, .moveFocusToPreviousWindowInStack:
      // The native directional selector has extra display fallbacks; stack is v4-only.
      return nil
    default: return focus
    }
  }
}
