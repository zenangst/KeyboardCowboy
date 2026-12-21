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

@MainActor
extension ServiceRunner {
  var canRunKeyboardShell: Bool {
    workflowSession != nil && !configurationReloadFailed &&
      (runGate.canAcquireImmediately || runGate.canInterruptSearch)
  }

  func stop() {
    resetMacros()
    windowSwitcher?.dismiss()
    previousWindowFocus.stop()
    runGate.stop()
    scheduler.cancelAll()
    legacyUserModes.update(approvedModes: nil)
  }
}
