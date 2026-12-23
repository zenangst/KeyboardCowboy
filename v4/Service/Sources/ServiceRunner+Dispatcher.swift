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
  @MainActor struct Dispatcher {
    typealias Step = WorkflowRuntime.Step<Action>
    typealias Request = WorkflowRuntime.Request<Action>
    typealias Context = WorkflowRuntime.Context<RunState>
    typealias Result = WorkflowRuntime.CommandResult<RunState>
    struct Input {
      let step: Step
      let request: Request
      let context: Context
      let frontmost: NSRunningApplication?
    }

    let windows: ServiceWindowCommands
    let frontmostApplication: @MainActor @Sendable ()
      -> NSRunningApplication?
    let hasAccessibility: () -> Bool
    let canPost: () -> Bool
    let makeScriptDispatcher: @MainActor () -> ScriptCommandDispatcher
    let appleScriptAllowed: @MainActor () -> Bool
    typealias SystemEffect = @MainActor (SystemCommand.Action, [Command.Application]) async throws
      -> SystemCommand.Completion
    let runSavedSystemAction: SystemEffect
    let runOriginalWindowFocus:
      @MainActor (ServiceWindowCommands.SavedFocus, NSRunningApplication) async throws -> Bool

    let focusedButtonWindow: @MainActor (NSRunningApplication) async throws -> WindowFocusTarget?
    let pinnedClick: @MainActor (Command.Mouse, NSRunningApplication, CGWindowID) async throws -> Bool
    let sheetFree: @MainActor (pid_t, CGWindowID) async throws -> Bool
    let captureTab: @MainActor (NSRunningApplication, CGWindowID, String) async throws -> TabPress?
    let pressPredicate: @MainActor (
      Command.UIElement.ButtonPredicate,
      NSRunningApplication,
      CGWindowID,
    ) async throws -> Bool
    let resizeChain:
      @MainActor ([Command.WindowManagement.Kind], NSRunningApplication, CGWindowID) async throws -> Bool

    let pressSheetButton: @MainActor (Command.UIElement, NSRunningApplication, CGWindowID) async throws
      -> Bool
    let pressButton: @MainActor (
      Command.UIElement,
      NSRunningApplication,
      CGWindowID,
      ServiceRunGate.Search?,
    ) async throws -> Bool
    let runNewWindowTiling: @MainActor (
      Command.KeyboardSequence,
      Command.WindowTiling.Kind,
      NSRunningApplication,
      HostInput.KeystrokeDelivery,
    ) async throws -> Bool
    let runApplication: @MainActor (Command.Application.Action, String, Set<Command.Application.Modifier>) async throws
      -> Bool
    let pickOriginalMenuBar: (@MainActor (Command.MenuBar, NSRunningApplication) async throws -> Bool)?
    let toolbarVisible: @MainActor (pid_t) async throws -> Bool
    let captureSelectionSearch: @MainActor (pid_t) async throws -> SearchCheck?
    let secureInput: @MainActor () -> Bool
    let modeHost: ModeLaunchHost
    let runKeyboardShortcut: @MainActor (UUID) async throws -> String?
    let postKeyboardSequence: (@MainActor (
      Command.KeyboardSequence,
      HostInput.KeystrokeDelivery,
      NSRunningApplication?,
    ) async throws -> Bool)?
    let openDestination: @MainActor (URL, String?) async throws -> Bool
    let openOriginalDestination: @MainActor (Command.Open) async throws -> Void
    let openSavedApplication: @MainActor (Command.Application) async throws -> Bool
    let launchForMenu: (@MainActor (Command.Application) async throws -> NSRunningApplication)?
    let recordAction: (@MainActor @Sendable (Action) -> Void)?
    let openOriginalApplication: @MainActor (URL, String) async throws -> Bool
    let previousWindowFocus: PreviousWindowFocus
    let poster: MachPortSystem.KeyboardEventPoster
    let accessibility: AccessibilitySystem.Client
    let runLog: Logger
    let layouts = HostInput.KeyboardLayoutSession()
    let shortcuts = Shortcuts.Executor()
    let spaces: Spaces.Navigator
  }
}
