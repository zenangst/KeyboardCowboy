import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Migration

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
          sequence.reviewedPlayback.keys == [.init(keyCode: UInt16(kVK_Return))] else { return nil }

    var part = self
    part.commands = [commands[1]]
    guard part.originalReplacement(layout: layout, allowFixed: true)?.code == UInt16(kVK_Return) else { return nil }

    part.commands = [commands[0]]
    guard part.originalTextDigest != nil, let first = commands[0].keyboardReviewSource,
          let last = commands[1].keyboardReviewSource,
          let bytes = try? JSONEncoder().encode([id, first, last]) else { return nil }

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
          let source = row.keyboardReviewSource,
          row.canRoundTripLegacyPayload("textCommand", as: Command.Text.self, accepting: { archived in
            guard archived == command, case let .insertText(original) = archived.kind else { return false }

            return original.input.utf8.elementsEqual(text.input.utf8)
          }),
          case let .steps(steps) = executionSupport, steps.count == 1 else { return nil }

    return Data(SHA256.hash(data: Data(source.utf8)))
  }

  /// A display-only literal is data, not permission to execute the archived shell.
  var originalNotifiedMenu: (menu: Command.MenuBar, digest: Data)? {
    let rows = commands.filter(\.isEffectivelyEnabled)
    guard execution == "serial", rows.count == 2, rows[0].id != rows[1].id,
          let first = rows[0].keyboardReviewSource, let second = rows[1].keyboardReviewSource,
          let script = rows[1].editableLiteralInlineShell, script.command.meta.notification != nil,
          !script.command.meta.name.isEmpty,
          script.command.meta.variableName == nil, script.command.meta.delay == nil,
          script.source.hasPrefix("echo \""), script.source.hasSuffix("\"") else { return nil }

    let literal = script.source.dropFirst(6).dropLast()
    guard !literal.isEmpty, literal.first != "-",
          literal.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " ") }) else { return nil }

    var part = self
    part.commands = [rows[1]]
    guard part.hasPinnedInlineShell else { return nil }

    part.commands = [rows[0]]
    guard var menu = part.originalMenuBar, menu.meta.id == rows[0].id, menu.meta.notification == nil,
          menu.namedPath != nil, let data = try? JSONEncoder().encode([first, second]) else { return nil }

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
          enabled.count == 1, let row = enabled.first, let command = row.menuBarCommand(requiringOriginal: true),
          !row.hasConflictingIdentity, command.application == nil, command.meta.variableName == nil,
          case let .steps(steps) = executionSupport, steps.count == 1
    else { return nil }

    return command
  }

  var originalSystemAction: (kind: String, meta: Command.Metadata)? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled,
          let action = row.systemAction, let metadata = row.content.commandMetadata,
          metadata.delay == nil, metadata.notification == nil, metadata.variableName == nil,
          row.canRoundTripLegacyPayload("systemCommand", as: V3SystemCommand.self, accepting: {
            $0.kind == action && $0.meta == metadata
          }) else { return nil }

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
          case let .application(command) = row.content, command.meta.id == row.id,
          command.action == .hide, command.supportsManualExecution, command.modifiers.isEmpty,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          row.matchesSavedApplication(command),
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
          command.modifiers == [.switchSpace], row.kind == "applicationCommand", command.meta.id == row.id,
          row.canRoundTripLegacyPayload("applicationCommand", as: Command.Application.self, accepting: {
            let currentPathIsVerified = $0.application.path == command.application.path ||
              Bundle(path: command.application.path).map {
                $0.bundleIdentifier == command.application.bundleIdentifier
              } == true
            return ($0.action == .open || $0.action == .peek) && $0.modifiers.isEmpty &&
              $0.application.bundleIdentifier == command.application.bundleIdentifier &&
              $0.application.bundleName == command.application.bundleName &&
              $0.application.displayName == command.application.displayName && currentPathIsVerified &&
              $0.meta == command.meta
          }),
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
    case let .windowFocus(kind, _): return !kind.isStageCycle && importedOriginalWindowFocus == nil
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

  internal var savedLiteralOpen: Command.Open? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, let command = row.editableOpenCommand,
          !row.hasConflictingIdentity, row.kind == "openCommand",
          row.canRoundTripLegacyPayload("openCommand", as: Command.Open.self, accepting: { $0 == command }),
          command.meta.delay == nil, command.meta.variableName == nil,
          command.reuseBrowserTab == nil, Command.ContextVariable.referenced(in: command.path).isEmpty,
          case let .steps(steps) = executionSupport, steps.count == 1,
          let url = command.literalURL, command.meta.notification == nil || url.scheme == "https" else { return nil }

    return command
  }

  var originalOpenDestination: Command.Open? {
    guard let command = savedLiteralOpen, let url = command.literalURL else { return nil }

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
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled, row.kind == "windowFocusCommand",
          case let .windowFocus(focus) = row.content, focus.meta.isEnabled, focus.meta.id == row.id, !row.id.isEmpty,
          row.canRoundTripLegacyPayload("windowFocusCommand", as: Command.WindowFocus.self, accepting: {
            $0 == focus
          }),
          focus.meta.delay == nil, focus.meta.notification == nil, focus.meta.variableName == nil else { return nil }

    switch focus.kind {
    case .moveFocusToNextWindowOnLeft, .moveFocusToNextWindowOnRight, .moveFocusToNextWindowUpwards,
         .moveFocusToNextWindowDownwards, .moveFocusToNextWindowInStack, .moveFocusToPreviousWindowInStack:
      // The native directional selector has extra display fallbacks; stack is v4-only.
      return nil
    default:
      // Existing native bindings without a saved-focus review use the native selector, not v3 selection.
      if row.legacyPayload == nil, let route = importedKeyboardRoute, route.windowFocusKind == nil { return nil }
      return focus
    }
  }
}
