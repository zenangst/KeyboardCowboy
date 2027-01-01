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
  func sessionModeItems() -> [SessionModeMenu.Item] {
    guard let session = workflowSession, !configurationReloadFailed, !runGate.isStopped,
          let file = configuration?.file, !file.requiresActivationReview, let config = file.configurations.first,
          config.groups.contains(where: { $0.workflows.contains { $0.importedKeyboardRoute?.disableModeID != nil } }),
          let routes = cachedOriginalRoutes(in: file) else { return [] }

    let exits = ConfigurationFile.sessionModeExits(in: routes)
    var items: [SessionModeMenu.Item] = []
    for group in config.groups {
      for workflow in group.workflows {
        guard let mode = exits[workflow.id], let bundle = routes[workflow.id]?.bundleIdentifier else { continue }

        let key = LegacyUserModeState.Key(configurationID: config.id, modeID: mode)
        let enabled = legacyUserModes.enabledModes.contains(key)
        guard let generation = legacyUserModes.generation(key, enabled: enabled) else { continue }

        items.append(.init(
          id: workflow.id,
          name: "\(group.name) — Esc in \(bundle)",
          key: key,
          enabled: enabled,
          generation: generation,
          session: session,
          revision: configurationRevision,
        ))
      }
    }
    return items
  }

  @discardableResult
  func toggleSessionMode(_ item: SessionModeMenu.Item) -> Bool {
    guard runGate.canAcquireImmediately, sessionModeItems().contains(item) else { return false }

    do {
      if item.enabled { return try legacyUserModes.apply(.disable, to: item.key) }
      try legacyUserModes.enterFromMenu(item.key)
      return true
    } catch { return false }
  }

  func resetMacros() {
    macroPanel?.dismiss()
    macros.close()
    macros = NavigationMacros()
  }

  func loadConfiguration(_ document: ConfigurationDocument, at url: URL? = nil) {
    if configuration?.source != document.source || configurationURL != url {
      legacyUserModes.endMenuSession()
      resetMacros()
      windowSwitcher?.dismiss()
      originalRoutes = nil
      configurationRevision &+= 1
      repeatHistory.clear()
      heldWorkflowIDs = Set(
        document.file?
          .keyboardSequenceActivations()
          .filter { $0.sequence.heldLeader == true }
          .map(\.workflowID) ?? [],
      )
    }
    configuration = document
    configurationURL = url
    configurationReloadFailed = false
  }

  func cachedOriginalRoute(
    _ id: String, in file: ConfigurationFile,
  ) -> ConfigurationFile.ImportedKeyboardRoute? {
    cachedOriginalRoutes(in: file)?[id]
  }

  func cachedOriginalRoutes(in file: ConfigurationFile) -> [String: ConfigurationFile.ImportedKeyboardRoute]? {
    if originalRoutes?.layout.isCurrent != true {
      guard let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current() else { return nil }

      let approved = file.approvedImportedKeyboardRoutes(layout: layout)
      originalRoutes = OriginalRoutes(
        layout: layout, routes: approved, inactive: file.inactiveModeFallbacks(layout: layout, approved: approved),
      )
    }
    return originalRoutes?.routes
  }

  func setWorkflowsEnabled(_ enabled: Bool) {
    guard enabled != (workflowSession != nil) else { return }

    workflowSession = enabled ? UUID() : nil
    legacyUserModes.endMenuSession()
    resetMacros()
    windowSwitcher?.dismiss()
    if !enabled { repeatHistory.clear() }
  }
}
