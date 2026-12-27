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

extension ServiceRunner.Dispatcher {
  func perform(_ input: Input) async throws -> Result {
    let steps = input.request.steps
    if (3 ... 5).contains(steps.count), case .uiElement = steps[steps.count - 2].payload,
       case .keyboardSequence = steps.last?.payload {
      return try await pinnedUI(input)
    }
    if steps.count == 2, case .keyboardSequence = steps[0].payload, case .uiElement = steps[1].payload {
      return try await pinnedUI(input)
    }
    return switch input.step.payload {
    case .focus, .originalWindowFocus, .tiling, .management, .resizeChain, .tidy, .bulk: try await windows(input)
    case .savedSystem, .originalSystem, .notification, .legacyUserMode: try await system(input)
    case .space, .moveWindowToDesktop, .lastFocusedWindow, .inputSource: try await spacesAction(input)
    case .keyboardSequence: try await keyboard(input)
    case .menuAndTileNewWindow, .openAndTileNewWindow, .originalKeyTap: try await tiling(input)
    case .originalHide, .originalOpen, .open, .openDestination, .originalApplication, .originalApplicationOpen:
      try await open(input)
    case .wrapperOpen, .relocatedOpen: try await wrapper(input)
    default: try await performApplication(input)
    }
  }

  private func performApplication(_ input: Input) async throws -> Result {
    switch input.step.payload {
    case .launchForHandoff: try await launch(input)
    case .reviewedScriptAppOpen: try await reviewedScriptAppOpen(input)
    case .savedApplicationOpen: try await savedApplicationOpen(input)
    case .application: try await application(input)
    case .searchFieldText, .text: try await text(input)
    case .keyboardShortcut, .shortcut: try await shortcut(input)
    case .appleScript: try await appleScript(input)
    case .literalInlineShell: try await shell(input)
    case .inlineJXA: try await inlineJXA(input)
    default: try await performUI(input)
    }
  }

  private func performUI(_ input: Input) async throws -> Result {
    let steps = input.request.steps
    if steps.isPopupTextChain { return try await pinnedUI(input) }
    if steps.count == 3, case .menuBar = steps[0].payload,
       case .uiElement = steps[1].payload, case .uiElement = steps[2].payload {
      return try await pinnedUI(input)
    }
    if (2 ... 3).contains(steps.count), case .mouseClick = steps[0].payload,
       case .uiElement = steps[1].payload {
      return try await pinnedUI(input)
    }
    return switch input.step.payload {
    case .mouseClick, .menuBar: try await pointer(input)
    case .originalMenuBar: try await menu(input)
    case .buttonPredicate: try await predicate(input)
    case .uiElement: try await button(input)
    case .activateLastApplication: try await lastApp(input)
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
  }
}
