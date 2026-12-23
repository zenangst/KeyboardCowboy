import Commands
import Foundation

extension ConfigurationDocument.Workflow {
  var applicationCompanionCommand: Command.Application? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, case let .application(command) = row.content,
          command.action == .open, command.supportsManualExecution,
          command.modifiers == [.background, .hidden, .onlyIfNotRunning],
          command.meta.notification == nil, command.meta.delay == nil, command.meta.variableName == nil,
          command.application.path.hasPrefix("/"),
          ConfigurationFile.isExactBundleID(command.application.bundleIdentifier) else { return nil }

    return command
  }
}

public extension ConfigurationDocument.Workflow {
  internal var supportsSequenceActivation: Bool {
    let support = executionSupport
    if case let .steps(steps) = support, steps.count == 1, case .keyboardSequence = steps[0] { return true }
    return support.supportsKeyboardActivation
  }

  internal func supportsExplicitChord(allowsRepeatLast: Bool = true) -> Bool {
    let support = executionSupport
    if case .repeatLastWorkflow = support { return allowsRepeatLast }

    return support.supportsKeyboardActivation
  }

  internal var keyboardPeek: Command.Application? {
    var variables: Set<String> = []
    guard case let .steps(steps) = executionSupport(
            variables: &variables,
            allowsPeek: true,
            resolveChild: { _, _ in nil },
          ),
          steps.count == 1, case let .application(command) = steps[0],
          command.action == .peek, ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
          command.modifiers.isSubset(of: ConfigurationFile.keyboardPeekModifiers)
    else { return nil }

    return command
  }

  enum ExecutionSupport: Sendable {
    case unsupported
    case repeatLastWorkflow
    case steps([ExecutionStep])

    public var editorRunBlocker: ConfigurationFile.RunBlocker? {
      switch self {
      case .unsupported: .unsupported
      case .repeatLastWorkflow: .requiresExternalContext
      case let .steps(steps): steps.allSatisfy(\.canRunFromEditor) ? nil : .requiresExternalContext
      }
    }

    /// The planner has no consent store. These steps must be authorized before dispatch.
    public var literalInlineShellCommandIDsRequiringApproval: [String] {
      guard case let .steps(steps) = self else { return [] }

      return steps.compactMap { step in
        switch step {
        case let .literalInlineShell(_, _, commandID): commandID
        case let .inlineJXA(command): command.id
        case let .appleScript(command) where command.isSupportedAppleScriptFile: command.id
        default: nil
        }
      }
    }

    var isRunnable: Bool {
      switch self {
      case .unsupported: false
      case .repeatLastWorkflow: true
      case let .steps(steps): !steps.isEmpty
      }
    }

    /// The execution plan is safe for the normal keyboard dispatcher.
    public var supportsKeyboardActivation: Bool {
      guard case let .steps(steps) = self, !steps.isEmpty else { return false }

      if steps.count == 1, case let .application(command) = steps[0] {
        return command.action == .open && command.modifiers.isDisjoint(with: [.background, .hidden])
      }
      if steps.count == 1, case .openNotification = steps[0] { return true }
      if steps.count == 1, case .openNotificationDetails = steps[0] { return true }

      return steps.allSatisfy { step in
        guard case let .windowFocus(kind, _) = step else { return false }

        return kind.cycleAction != nil
      }
    }

    var supportsApplicationActivation: Bool {
      guard case let .steps(steps) = self, steps.count == 1,
            case let .windowFocus(kind, _) = steps[0] else { return false }

      return kind.cycleAction != nil
    }
  }

  enum ExecutionStep: Sendable {
    case windowFocus(Command.WindowFocus.Kind, metadata: Command.Metadata)
    case windowTiling(Command.WindowTiling)
    case windowManagement(Command.WindowManagement)
    case windowTidy(Command.WindowTidy)
    case windowSystem(Command.WindowSystem)
    case dock(ConfigurationDocument.CommandRow.DockAction, metadata: Command.Metadata)
    case showNotificationCenter(Command.Metadata)
    case navigation(ConfigurationDocument.CommandRow.NavigationAction, metadata: Command.Metadata)
    case dismissNotification(Command.Metadata)
    case openNotification(Command.Metadata)
    case openNotificationDetails(Command.Metadata)
    case inputSource(Command.InputSource)
    case keyboardSequence(Command.KeyboardSequence)
    case open(Command.Open)
    case application(Command.Application)
    case text(Command.Text.Insertion)
    case shortcut(Command.Shortcut)
    case appleScript(Command.Script)
    case inlineJXA(Command.Script)
    case literalInlineShell(Command.Script, workflowID: String, commandID: String)
    case mouseClick(Command.Mouse)
    case menuBar(Command.MenuBar)
    case uiElement(Command.UIElement)
    case activateLastApplication(Command.Metadata)
    case legacyUserMode(
      ConfigurationDocument.CommandRow.UserModeAction, configurationID: String, modeID: String,
      metadata: Command.Metadata,
    )
    indirect case runWorkflow(Command.WorkflowCall, steps: [ExecutionStep])

    fileprivate var canRunFromEditor: Bool {
      // shortcut: The Editor has no focus handoff; allow only explicitly targeted actions until it does.
      switch self {
      case let .open(command): Command.ContextVariable.referenced(in: command.path).isEmpty
      case let .application(command): !command.modifiers.contains(.switchSpace)
      case .legacyUserMode: true
      case let .runWorkflow(_, steps): steps.allSatisfy(\.canRunFromEditor)
      default: false
      }
    }
  }

  var executionSupport: ExecutionSupport {
    var variables: Set<String> = []
    return executionSupport(variables: &variables) { _, _ in nil }
  }

  /// Examine saved rows before enabled filtering. `kind` retains the original
  /// v3 envelope even when an imported command has a different v4 representation.
  var hasOnlyRepeatableCommands: Bool {
    guard preventsReplay != true, preventsManualExecution != true, !hasPinnedUIChain else { return false }

    return commands.allSatisfy { row in
      guard row.kind != "builtInCommand", row.kind != "bundledCommand" else { return false }

      switch row.content {
      case .inputSource, .keyboardSequence, .open, .text, .shortcut, .activateLastApplication, .windowTiling:
        return true
      case .openNotification, .dismissNotification:
        return commands.count == 1
      case .windowFocus:
        return importedKeyboardRoute != nil && importedOriginalWindowFocus != nil
      case let .application(command): return command.supportsManualExecution
      case let .script(command): return command.isSupportedInlineAppleScript
      case let .mouse(command): return command.isSupportedSavedLeftClick
      case let .menuBar(command): return command.isSupportedSavedMenuPath
      case let .uiElement(command): return command.isValid
      case let .windowManagement(command):
        if case .moveToNextDisplay = command.kind { return true }
        return false
      case .unresolvedUserMode, .unresolvedCommandLine, .selectionProducer, .outputJXA, .buttonPredicate,
           .navigation, .appFocus, .windowTidy,
           .windowSystem,
           .dock, .showNotificationCenter,
           .openNotificationDetails, .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace,
           .keyboardPanel, .userMode, .legacyUserMode, .repeatLastWorkflow, .runWorkflow, .unsupported, .invalid:
        return false
      }
    }
  }

  func executionSupport(
    variables: inout Set<String>, allowsPeek: Bool = false, allowsLiteralInlineShell: Bool = true,
    legacyUserModeOwner: (id: String, modeIDs: Set<String>)? = nil,
    resolveChild: (String, inout Set<String>) -> [ExecutionStep]?,
  ) -> ExecutionSupport {
    guard supportsExecutionPlan else { return .unsupported }

    var steps: [ExecutionStep] = []
    for row in commands where row.isEffectivelyEnabled {
      switch row.content {
      case .repeatLastWorkflow:
        return commands.count == 1 ? .repeatLastWorkflow : .unsupported
      case let .runWorkflow(command):
        guard command.isValid, let child = resolveChild(command.workflowID, &variables) else { return .unsupported }

        steps.append(.runWorkflow(command, steps: child))
      case let .text(command):
        let insertion = Self.insertion(command)
        guard insertion.isValid else { return .unsupported }

        if insertion.input.isEmpty { continue }
        steps.append(.text(insertion))
      default:
        guard let step = executionStep(row, variables: variables, allowsPeek: allowsPeek,
                                       allowsLiteralInlineShell: allowsLiteralInlineShell,
                                       legacyUserModeOwner: legacyUserModeOwner) else { return .unsupported }

        steps.append(step)
      }
      Self.recordVariable(row, in: &variables)
    }
    return validatedSteps(steps)
  }

  private var supportsExecutionPlan: Bool {
    preventsManualExecution != true && importedKeyboardRoute?.modeLaunch == nil &&
      !commands.contains {
        if case .unresolvedUserMode = $0.content { return true }
        if case .unresolvedCommandLine = $0.content { return true }
        return $0.hasConflictingIdentity || $0.hasUnresolvedScriptDependency
      }
  }

  private static func recordVariable(_ row: ConfigurationDocument.CommandRow, in variables: inout Set<String>) {
    if let name = row.content.commandMetadata?.variableName { variables.insert(name) }
  }

  private static func insertion(_ command: Command.Text) -> Command.Text.Insertion {
    switch command.kind {
    case let .insertText(insertion): insertion
    }
  }

  private func validatedSteps(_ steps: [ExecutionStep]) -> ExecutionSupport {
    if hasPinnedUIChain {
      let required = ConfigurationFile.isMenuSelectionChain(commands) ? 5 : commands.count
      return allowsPinnedChain(commands) && steps.count == required ? .steps(steps) : .unsupported
    }
    if steps.count > 1, steps.contains(where: { if case .uiElement = $0 { true } else { false } }) {
      // Only button presses can share the original window across steps.
      var buttonIDs = Set<String>()
      guard steps.allSatisfy({ step in
        guard case let .uiElement(command) = step else { return false }

        return command.role != .staticText && !command.id.isEmpty && buttonIDs.insert(command.id).inserted
      }) else { return .unsupported }
    }
    return .steps(steps)
  }
}
