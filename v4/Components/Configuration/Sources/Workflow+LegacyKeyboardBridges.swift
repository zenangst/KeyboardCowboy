import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationDocument.Workflow {
  func originalMenuButton(radio: Bool, tab: Bool) -> ConfigurationFile.ImportedKeyboardRoute.SheetHandoff? {
    guard execution == (radio ? "concurrent" : "serial"), commands.count == 2,
          commands[0].id != commands[1].id, commands.allSatisfy(\.isEffectivelyEnabled),
          let source = commands[0].legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          case let .uiElement(button) = commands[1].content, button.isValid,
          button.role == (tab ? .wildcard : radio ? .radioButton : .button),
          button.property == (tab ? .title : .description),
          button.meta.delay == nil, button.meta.notification == nil, button.meta.variableName == nil,
          ConfigurationReader.retainedUIElement(commands[1], role: button.role) == button else { return nil }

    var first = self
    first.commands = [commands[0]]
    guard let menu = first.savedMenuBar, menu.meta.id == commands[0].id, menu.meta.notification == nil,
          !tab || (menu.namedPath?.count == 3 && menu.application == nil && menu.meta.variableName == nil),
          radio || tab ? menu.meta.delay == nil : (0 ... 500).contains(menu.meta.delay ?? -1) else { return nil }

    return .init(menu: menu, button: button)
  }

  var navigationMacro: ConfigurationFile.ImportedKeyboardRoute.NavigationMacro? {
    struct Archived: Codable {
      struct Action: Codable {
        enum Kind: Codable { case record, remove }
        let id: String
        let kind: Kind
      }

      enum Kind: Codable { case macro(action: Action) }
      let kind: Kind
      let meta: Command.Metadata
    }
    guard execution == "concurrent", legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          commands.count == 1, let row = commands.first, row.kind == "builtInCommand",
          case .unsupported = row.content, row.isEffectivelyEnabled, !row.id.isEmpty,
          let source = row.legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          row.canRoundTripLegacyPayload("builtInCommand", as: Archived.self),
          let saved = (try? JSONDecoder().decode([String: Archived].self, from: Data(source.utf8)))?["builtInCommand"],
          saved.meta.id == row.id, saved.meta.isEnabled, saved.meta.delay == nil,
          saved.meta.notification == nil, saved.meta.variableName == nil,
          case let .macro(action) = saved.kind, !action.id.isEmpty else { return nil }

    return .init(remove: action.kind == .remove, digest: Data(SHA256.hash(data: Data(source.utf8))))
  }

  var windowSwitcherDigest: Data? {
    struct Archived: Codable {
      enum Kind: Codable { case windowSwitcher }
      let kind: Kind
      let meta: Command.Metadata
    }
    guard execution == "serial", legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          commands.count == 1, let row = commands.first, row.kind == "builtInCommand",
          case .unsupported = row.content, row.isEffectivelyEnabled, !row.id.isEmpty,
          let source = row.legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          row.canRoundTripLegacyPayload("builtInCommand", as: Archived.self, accepting: {
            $0.meta.id == row.id && $0.meta.isEnabled && $0.meta.delay == nil && $0.meta.notification == nil && $0.meta
              .variableName == nil
          }) else { return nil }

    return Data(SHA256.hash(data: Data(source.utf8)))
  }

  var serialButtonPair: (Command.UIElement, Command.UIElement)? {
    guard execution == "serial", commands.count == 2, legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          case let .steps(steps) = executionSupport, steps.count == 2,
          case let .uiElement(first) = steps[0], first.role == .button, first.property == .description,
          let delay = first.meta.delay, (0 ... 500).contains(delay),
          case let .uiElement(second) = steps[1], second.property == .identifier, second.meta.delay == nil,
          first.meta.notification == nil, second.meta.notification == nil,
          first.meta.variableName == nil, second.meta.variableName == nil,
          ConfigurationReader.retainedUIElement(commands[0], role: first.role) == first,
          ConfigurationReader.retainedUIElement(commands[1], role: second.role) == second else { return nil }

    return (first, second)
  }

  var archivedButtonPredicate: Command.UIElement.ButtonPredicate? {
    struct Archived: Codable {
      struct Predicate: Codable {
        enum Comparison: Codable { case equals, hasSuffix }
        let id: String
        let kind: Command.UIElement.Role
        let compare: Comparison
        let properties: [Command.UIElement.Property]
        let value: String
      }

      let meta: Command.Metadata
      let predicates: [Predicate]
    }
    guard execution == "concurrent", legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          commands.count == 1, let row = commands.first, row.kind == "uiElementCommand",
          case .unsupported = row.content, row.isEffectivelyEnabled, !row.id.isEmpty,
          let source = row.legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          row.canRoundTripLegacyPayload("uiElementCommand", as: Archived.self),
          let command = (try? JSONDecoder().decode(
            [String: Archived].self,
            from: Data(source.utf8),
          ))?["uiElementCommand"],
          command.meta.id == row.id, command.meta.isEnabled, command.meta.delay == nil,
          command.meta.notification == nil, command.meta.variableName == nil else { return nil }

    let predicates = command.predicates
    guard let first = predicates.first, Set(predicates.map(\.id)).count == predicates.count,
          predicates.allSatisfy({ !$0.id.isEmpty && Command.UIElement.isValidMatchValue($0.value) }) else { return nil }

    let description = first.kind == .menuButton && first.properties == [.description]
    if predicates.count == 1, description, case .hasSuffix = first.compare {
      return .menuDescriptionSuffix(first.value)
    }
    guard predicates.count > 1, predicates.allSatisfy({ predicate in
      guard case .equals = predicate.compare else { return false }

      return predicate.kind == .wildcard && predicate.properties == [.title]
    }) else { return nil }

    return .anyTitle(predicates.map(\.value))
  }

  var originalButton: Command.UIElement? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first,
          case let .uiElement(command) = row.content, command.meta.delay == nil,
          command.meta.notification == nil, command.meta.variableName == nil,
          ConfigurationReader.retainedUIElement(row, role: command.role) == command,
          case let .steps(steps) = executionSupport, steps.count == 1 else { return nil }

    return command
  }

  private var archivedBridgeCommand: String? {
    execution == "serial" ? exactBridgeCommand : nil
  }

  var wrapperBridgeIdentifier: String? {
    guard execution == "concurrent" || execution == "serial", let command = exactBridgeCommand,
          let id = command.split(separator: " ").dropFirst().first,
          command == "open.app \(id) --switch-space", ConfigurationFile.isKeyboardPeekTarget(String(id)),
          id.lowercased() != "com.zenangst.keyboard-cowboy" else { return nil }

    if GuardedApplicationLaunch.requiresWebAppIdentity(String(id)) {
      guard execution == "concurrent",
            UUID(uuidString: String(id.dropFirst("com.apple.Safari.WebApp.".count))) != nil else { return nil }
    }

    return String(id)
  }

  private var exactBridgeCommand: String? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          isArchivedInlineShell, let row = commands.first, row.isEffectivelyEnabled,
          let shell = row.editableLiteralInlineShell,
          shell.command.meta.delay == nil, shell.command.meta.notification == nil,
          shell.command.meta.variableName == nil else { return nil }

    // Recognize only the literal kc bridge. Never evaluate or launch the archived shell.
    let prefix = "#!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run "
    guard shell.source.hasPrefix(prefix) else { return nil }

    return String(shell.source.dropFirst(prefix.count))
  }

  var dismissalBridgeDigest: Data? {
    guard archivedBridgeCommand == "system.notifications.dismiss",
          let archive = commands.first?.legacyPayload else { return nil }

    return Data(SHA256.hash(data: Data(archive.source.utf8)))
  }

  var focusBridgeKind: Command.WindowFocus.Kind? {
    switch archivedBridgeCommand {
    case "window.focus.left": .moveFocusToNextWindowOnLeft
    case "window.focus.right": .moveFocusToNextWindowOnRight
    case "window.focus.up": .moveFocusToNextWindowUpwards
    case "window.focus.down": .moveFocusToNextWindowDownwards
    case "window.focus.next-in-app": .moveFocusToNextWindowFront
    case "window.focus.previous-in-app": .moveFocusToPreviousWindowFront
    case "window.focus.next-in-space": .moveFocusToNextWindowGlobal
    case "window.focus.previous-in-space": .moveFocusToPreviousWindowGlobal
    case "window.focus.cycle-stack": .moveFocusToNextWindowInStack
    case "window.focus.previous-in-stack": .moveFocusToPreviousWindowInStack
    default: nil
    }
  }

  var spaceBridgeAction: ConfigurationDocument.CommandRow.NavigationAction? {
    guard let command = archivedBridgeCommand else { return nil }

    switch command {
    case "space.next --wrap": return .nextSpace(wrap: true)
    case "space.previous --wrap": return .previousSpace(wrap: true)
    case "space.back": return .backSpace
    default: break
    }
    guard let token = command.split(separator: " ").last,
          let number = Int(token), number > 0 else { return nil }

    switch command {
    case "space.desktop \(number)": return .desktop(number)
    case "window.move.to-desktop \(number)": return .moveWindowToDesktop(number)
    default: return nil
    }
  }

  var isArchivedInlineShell: Bool {
    guard commands.count == 1, let row = commands.first, let payload = row.legacyPayload,
          let archived = ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload),
          case let .inline(source) = archived.source, archived.meta.id == row.id, archived.meta.isEnabled,
          let current = row.editableLiteralInlineShell, current.command == archived else { return false }

    return current.source.utf8.elementsEqual(source.utf8)
  }

  func originalMultiKeyPlayback(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowNotification: Bool = false,
  ) -> Command.KeyboardSequence? {
    guard let sequence = originalGeneratedKeyboardSequence(
            layout: layout,
            allowReturn: false,
            allowNotification: allowNotification,
          ),
          sequence.meta.id == commands.first?.id, let keys = sequence.layoutPlayback?.keys,
          keys.count > 1 else { return nil }

    return sequence
  }

  func originalGeneratedKeyboardSequence(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowReturn: Bool = true,
    allowNotification: Bool = false,
  ) -> Command.KeyboardSequence? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first else { return nil }

    return Self.originalGeneratedKeyboardSequence(
      row,
      layout: layout,
      allowReturn: allowReturn,
      allowNotification: allowNotification,
    )
  }

  func originalNewWindowTiling(
    layout: KeyCodeSystem.Layout
      .LegacyShortcutLookup,
  ) -> (Command.KeyboardSequence, Command.WindowTiling.Kind)? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil, execution == "serial", commands.count == 2,
          let key = Self.originalGeneratedKeyboardSequence(commands[0], layout: layout),
          key.layoutPlayback?.keys == [.init(label: "n", modifiers: [.shift, .command])],
          let kind = Self.savedTiling(commands[1]),
          [.left, .right, .top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight].contains(kind)
    else { return nil }

    return (key, kind)
  }

  static func savedTiling(_ row: ConfigurationDocument.CommandRow) -> Command.WindowTiling.Kind? {
    guard row.isEffectivelyEnabled, row.kind == "windowTilingCommand",
          case let .windowTiling(tiling) = row.content, tiling.meta.id == row.id,
          let source = row.legacyPayload?.source else { return nil }

    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], envelope.count == 1,
          let payload = envelope["windowTilingCommand"] as? [String: Any], Set(payload.keys) == ["kind", "meta"],
          let meta = payload["meta"] as? [String: Any], Set(meta.keys).isSubset(of: ["id", "name", "enabled"]),
          case let .windowTiling(original) = ConfigurationReader.parseCommandContent(
            kind: "windowTilingCommand",
            payload: payload,
          ),
          original == tiling else { return nil }

    return tiling.kind
  }
}
