import Commands
import Foundation

public extension ConfigurationFile.ImportedKeyboardRoute {
  /// Keep command payloads off the route compiler's worker stack.
  final class ApplicationScript: Codable, Equatable, Sendable {
    public let application: Command.Application
    public let script: Command.Script
    public let execution: String

    init(application: Command.Application, script: Command.Script, execution: String) {
      self.application = application
      self.script = script
      self.execution = execution
    }

    public static func == (lhs: ApplicationScript, rhs: ApplicationScript) -> Bool {
      lhs.application == rhs.application && lhs.script == rhs.script && lhs.execution == rhs.execution
    }
  }

  /// Keep both commands off the route compiler's worker stack, as for SheetHandoff.
  final class ApplicationMenu: Codable, Equatable, Sendable {
    public let open: Command.Application
    public let menu: Command.MenuBar

    init(open: Command.Application, menu: Command.MenuBar) {
      self.open = open
      self.menu = menu
    }

    public static func == (lhs: ApplicationMenu, rhs: ApplicationMenu) -> Bool {
      lhs.open == rhs.open && lhs.menu == rhs.menu
    }
  }
}

public extension ConfigurationDocument.Workflow {
  var originalApplicationScript: ConfigurationFile.ImportedKeyboardRoute.ApplicationScript? {
    guard execution == "concurrent", legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          commands.count == 2, commands.allSatisfy(\.isEffectivelyEnabled),
          commands[0].id != commands[1].id, commands[0].kind == "applicationCommand",
          commands[1].kind == "scriptCommand",
          case let .application(open) = commands[0].content, open.meta.id == commands[0].id,
          open.action == .open, open.modifiers == [.onlyIfNotRunning], open.supportsManualExecution,
          ConfigurationFile.isKeyboardPeekTarget(open.application.bundleIdentifier),
          case let .script(current) = commands[1].content,
          let script = commands[1].originalInlineAppleScript, current == script,
          case .appleScript(variant: .regular) = script.kind, script.meta.id == commands[1].id,
          script.meta.delay == nil, script.meta.notification == nil, script.meta.variableName == nil,
          case let .inline(source) = script.source, !source.isEmpty,
          case let .steps(steps) = executionSupport, steps.count == 2,
          case let .application(stepApplication) = steps[0], stepApplication == open,
          case let .appleScript(stepScript) = steps[1], stepScript == script else { return nil }

    let url = URL(fileURLWithPath: open.application.path)
    guard url.pathExtension == "app", let bundle = Bundle(url: url),
          bundle.bundleIdentifier == open.application.bundleIdentifier,
          GuardedApplicationLaunch.verifiedSafariWebAppUUID(
            identifier: open.application.bundleIdentifier, info: bundle.infoDictionary ?? [:],
          ) != nil else { return nil }

    return .init(application: open, script: script, execution: "concurrent")
  }

  var originalApplicationMenu: ConfigurationFile.ImportedKeyboardRoute.ApplicationMenu? {
    guard execution == "serial" else { return nil }

    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard enabled.count == 2, enabled[0].id != enabled[1].id,
          enabled[0].kind == "applicationCommand", enabled[1].kind == "menuBarCommand" else { return nil }

    var step = self
    step.commands = [enabled[0]]
    guard let open = step.originalApplicationSequenceOpen,
          open.modifiers.isSubset(of: [.waitForAppToLaunch, .switchSpace]) else { return nil }

    step.commands = [enabled[1]]
    guard let menu = step.originalMenuBar else { return nil }

    return .init(open: open, menu: menu)
  }

  /// Qualify the action only. The imported shortcut compiler still owns the
  /// physical path, app precedence, unsupported claims, and activation review.
  var originalApplicationSequenceOpen: Command.Application? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, row.kind == "applicationCommand",
          case let .application(command) = row.content, command.meta.id == row.id,
          command.action == .open, command.supportsManualExecution,
          ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
          command.meta.delay == nil, command.meta.notification == nil,
          command.meta.variableName == nil, command.application.path.hasPrefix("/") else { return nil }
    guard row.canRoundTripLegacyPayload("applicationCommand", as: Command.Application.self, accepting: { archived in
      let unchanged = archived.action == .open && archived.modifiers == command.modifiers
      let switchesSpace = (archived.action == .open || archived.action == .peek) &&
        command.modifiers == archived.modifiers.union([.switchSpace])
      return (unchanged || switchesSpace) && archived.application == command.application &&
        archived.meta == command.meta
    }) else { return nil }

    let url = URL(fileURLWithPath: command.application.path)
    guard url.pathExtension == "app", let bundle = Bundle(url: url),
          bundle.bundleIdentifier == command.application.bundleIdentifier,
          let executable = bundle.executableURL,
          FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }

    return command
  }
}

extension GuardedApplicationLaunch {
  static func verifiedSafariWebAppUUID(identifier: String, info: [String: Any]) -> String? {
    let prefix = "com.apple.Safari.WebApp."
    guard requiresWebAppIdentity(identifier), identifier.hasPrefix(prefix),
          let parameters = info["LSTemplateApplicationParameters"] as? [String: Any],
          let template = parameters["TemplateAppUUID"] as? String, UUID(uuidString: template) != nil,
          identifier == prefix + template,
          parameters["CFBundleIdentifier"] as? String == "com.apple.Safari.WebApp",
          info["CFBundleIdentifier"] as? String == identifier,
          let marker = info["LSTemplateApplication"] as? NSNumber,
          CFGetTypeID(marker) == CFBooleanGetTypeID(), marker.boolValue else { return nil }

    return template
  }
}
