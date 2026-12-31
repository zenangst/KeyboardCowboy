import AccessibilitySystem
import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import FileSystem
import HostInput
import HostOpen
import KeyCodeSystem
import MachPortSystem
import MenuBarFeature
import OSLog
import ScriptingFeature
import ServiceIPC
import ShortcutsFeature
import Spaces
import SystemFeature
import WindowFeature
import WorkflowRuntime

extension ServiceRunner {
  enum Action: Sendable {
    case focus(Command.WindowFocus.Kind), tiling(Command.WindowTiling.Kind), management(Command.WindowManagement.Kind)
    case originalWindowFocus(ServiceWindowCommands.SavedFocus)
    case resizeChain([Command.WindowManagement.Kind])
    case tidy(Command.WindowTidy), bulk(Command.WindowSystem.Kind), keyboardSequence(Command.KeyboardSequence)
    case openAndTileNewWindow(Command.KeyboardSequence, Command.WindowTiling.Kind)
    case menuAndTileNewWindow(Command.MenuBar, Command.WindowTiling.Kind)
    case savedSystem(SystemCommand.Action)
    case originalSystem(SystemCommand.Action)
    case originalHide(Command.Application)
    case originalApplication(URL, bundleID: String)
    case relocatedOpen(ConfigurationFile.RelocatedOpen)
    case wrapperOpen(ConfigurationFile.WrapperOpen)
    case originalMenuBar(Command.MenuBar)
    case launchForHandoff(Command.Application)
    case originalApplicationOpen(Command.Application, requiresRegisteredURL: Bool = false)
    case savedApplicationOpen(Command.Application, pin: GuardedApplicationLaunch.Inventory.PathlessOpen? = nil)
    case reviewedScriptAppOpen(Command.Application)
    case originalOpen(Command.Open)
    case originalKeyTap(ConfigurationFile.ImportedKeyboardRoute.Key)
    case open(Command.Open), openDestination(URL, applicationBundleID: String?)
    case application(Command.Application.Action, bundleID: String, modifiers: Set<Command.Application.Modifier> = [])
    case inputSource(Command.InputSource)
    case text(Command.Text.Insertion)
    case searchFieldText(String)
    case shortcut(UUID, captureOutput: Bool = false)
    case keyboardShortcut(ApprovedInlineShell)
    case appleScript(Command.Script, approval: ApprovedInlineShell? = nil)
    case literalInlineShell(ApprovedInlineShell)
    case inlineJXA(ApprovedInlineShell)
    case mouseClick(Command.Mouse)
    case menuBar(Command.MenuBar)
    case uiElement(Command.UIElement)
    case buttonPredicate(Command.UIElement.ButtonPredicate)
    case activateLastApplication
    case legacyUserMode(LegacyUserModeState.Action, LegacyUserModeState.Key)
    case space(Spaces.Navigation)
    case moveWindowToDesktop(Int)
    case notification(SystemCommand.Action)
    case lastFocusedWindow(acrossSpaces: Bool)
    indirect case runWorkflow(String, steps: [WorkflowRuntime.Step<Action>])

    var diagnosticName: String {
      switch self {
      case let .focus(kind), let .originalWindowFocus(.cycle(kind)): "focus.\(kind.rawValue)"
      case .originalWindowFocus: "focus.position"
      case let .tiling(kind): "tile.\(kind.rawValue)"
      case .management: "windowManagement"
      case .resizeChain: "resizeChain"
      case .tidy: "tidy"
      case let .bulk(kind): kind.rawValue
      case .keyboardSequence: "keyboardSequence"
      case .openAndTileNewWindow: "openAndTile"
      case .menuAndTileNewWindow: "menuAndTile"
      case let .savedSystem(action), let .originalSystem(action), let .notification(action): action.rawValue
      case .originalHide: "hide"
      case .originalApplication, .originalApplicationOpen, .launchForHandoff: "openApplication"
      case .savedApplicationOpen, .reviewedScriptAppOpen: "application.open"
      case let .application(action, _, _): "application.\(action.rawValue)"
      case .relocatedOpen, .wrapperOpen, .originalOpen, .open, .openDestination: "open"
      case .originalMenuBar, .menuBar: "menu"
      case .originalKeyTap: "keyTap"
      case .inputSource: "inputSource"
      case .text: "insertText"
      case .searchFieldText: "searchFieldText"
      case .shortcut, .keyboardShortcut: "shortcut"
      case .appleScript: "appleScript"
      case .literalInlineShell: "shell"
      case .inlineJXA: "jxa"
      case .mouseClick: "mouseClick"
      case .uiElement: "uiElement"
      case .buttonPredicate: "button"
      case .activateLastApplication: "lastApplication"
      case .legacyUserMode: "userMode"
      case let .space(.adjacent(direction, _)): "space.\(direction.rawValue)"
      case .space(.desktop): "space.desktop"
      case .space(.back): "space.back"
      case .moveWindowToDesktop: "moveWindowToDesktop"
      case let .lastFocusedWindow(acrossSpaces): acrossSpaces ? "lastFocusedWindow.acrossSpaces" : "lastFocusedWindow"
      case .runWorkflow: "childWorkflow"
      }
    }

    var needsAccessibility: Bool {
      switch self {
      case .open, .literalInlineShell: contextReferences.contains(where: \.usesAccessibility)
      case .openDestination, .originalOpen, .originalHide, .originalApplication, .originalApplicationOpen,
           .savedApplicationOpen, .reviewedScriptAppOpen, .application,
           .inputSource, .shortcut, .appleScript, .inlineJXA,
           .activateLastApplication, .savedSystem, .legacyUserMode: false
      case let .originalSystem(action): action == .fillAllOpenWindows || action == .minimizeAllOpenWindows
      case let .runWorkflow(_, steps): steps.contains { $0.payload.needsAccessibility }
      default: true
      }
    }

    var requiresManualOrigin: Bool {
      switch self {
      case let .focus(kind): kind.isStageCycle
      case .shortcut, .keyboardShortcut, .appleScript, .literalInlineShell, .mouseClick, .menuBar, .uiElement,
           .activateLastApplication, .inlineJXA,
           .savedSystem, .legacyUserMode, .keyboardSequence: true
      case .originalMenuBar: false
      case let .runWorkflow(_, steps): steps.contains { $0.payload.requiresManualOrigin }
      default: false
      }
    }

    var usesAppleScript: Bool {
      switch self {
      case .appleScript, .savedSystem(.showNotificationCenter), .originalSystem(.showNotificationCenter),
           .notification(.showNotificationCenter): true
      case let .runWorkflow(_, steps): steps.contains(where: \.payload.usesAppleScript)
      default: false
      }
    }

    var inlineShellApprovals: [ApprovedInlineShell] {
      switch self {
      case let .literalInlineShell(approval), let .inlineJXA(approval): [approval]
      case let .appleScript(_, .some(approval)): [approval]
      case let .runWorkflow(_, steps): steps.flatMap(\.payload.inlineShellApprovals)
      default: []
      }
    }

    var contextReferences: Set<Command.ContextVariable> {
      switch self {
      case let .open(command): Command.ContextVariable.referenced(in: command.path)
      case let .text(insertion): Command.ContextVariable.referenced(in: insertion.input)
      case let .literalInlineShell(approval)
        where !approval.review.isKeyboardAppleScript && !approval.review.usesLegacyDirectShell &&
        approval.review.executableShellArguments == nil:
        Command.ContextVariable.referenced(inShell: approval.review.source)
      case let .runWorkflow(_, steps): Set(steps.flatMap(\.payload.contextReferences))
      default: []
      }
    }

    var postsInput: Bool {
      switch self {
      case .originalKeyTap, .keyboardSequence, .openAndTileNewWindow, .text, .searchFieldText, .moveWindowToDesktop,
           .mouseClick: true
      case let .runWorkflow(_, steps): steps.contains { $0.payload.postsInput }
      default: false
      }
    }

    var switchesSpace: Bool {
      switch self {
      case .space, .wrapperOpen, .lastFocusedWindow(acrossSpaces: true): true
      case let .runWorkflow(_, steps): steps.contains { $0.payload.switchesSpace }
      default: false
      }
    }

    var isNavigation: Bool {
      switch self {
      case .focus, .originalWindowFocus, .space, .lastFocusedWindow: true
      default: false
      }
    }
  }
}

extension Array<WorkflowRuntime.Step<ServiceRunner.Action>> {
  var isStandaloneApplicationOpen: Bool {
    guard count == 1 else { return false }

    switch self[0].payload {
    case let .originalApplicationOpen(command, _), let .savedApplicationOpen(command, _):
      return command.action == .open
    case .application(.open, _, _): return true
    default: return false
    }
  }

  var isPopupTextChain: Bool {
    guard count == 2, case let .uiElement(popup) = self[0].payload,
          case let .uiElement(text) = self[1].payload else { return false }

    return popup.role == .popUpButton && popup.property == .identifier && text.role == .staticText
  }

  var postsInput: Bool { isPopupTextChain || contains(where: \.payload.postsInput) }
}
