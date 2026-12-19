import AppKit
import HostInput
import SwiftUI

@main
struct ServiceApp: App {
  @NSApplicationDelegateAdaptor(ServiceDelegate.self) private var delegate

  var body: some Scene {
    MenuBarExtra("Keyboard Cowboy v4", systemImage: "keyboard") {
      let remaps = delegate.modifierRemaps
      let preferences = delegate.preferences
      Button("Edit Workflows…") {
        openEditor(arguments: delegate.configurationOverrideURL.map { ["--configuration", $0.path] } ?? [])
      }
      Text(preferences.workflowsEnabled ? "Workflows are enabled" : "Workflows are paused")
      Button(preferences.workflowsEnabled ? "Disable Workflows" : "Enable Workflows") {
        delegate.toggleWorkflows()
      }
      let modes = delegate.sessionModes
      if !modes.isEmpty {
        Menu("Session Modes") {
          Text("Changes mode state only. No scripts run.")
          Text("Active until this menu session ends")
          ForEach(modes) { mode in
            Button(mode.enabled ? "Disable \(mode.name)" : "Enable \(mode.name)") {
              delegate.toggleSessionMode(mode)
            }
            .accessibilityHint(mode.enabled ? "" : "Active until this menu session ends")
          }
        }
      }
      Divider()
      Button("Edit Modifier Remaps…") {
        openEditor(arguments: ["--edit-modifier-remaps"])
      }
      Text(remaps.isDraining && !remaps.isOptedIn
        ? "Release Escape to finish disabling modifier remaps"
        : remaps.status)
      Button(preferences.remappingRequested ? "Disable Remapping" : "Enable Remapping") {
        delegate.toggleModifierRemaps()
      }
      .disabled(!preferences.remappingRequested && (remaps.isDraining || remaps.isWorkflowHoldDraining))
      Divider()
      if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
      {
        Text("Version \(version) (Build \(build))")
      }
      SettingsLink { Text("Settings…") }
      Button("Quit Keyboard Cowboy v4") { NSApp.terminate(nil) }
        .keyboardShortcut("q")
    }
    Settings {
      let preferences = delegate.preferences
      Form {
        Picker("Generated keystrokes", selection: Binding(
          get: { preferences.keystrokeDelivery },
          set: { preferences.setKeystrokeDelivery($0) },
        )) {
          Text("System-wide").tag(HostInput.KeystrokeDelivery.systemWide)
          Text("Original app").tag(HostInput.KeystrokeDelivery.originalApp)
        }
      }
      .padding()
    }
  }

  private func openEditor(arguments: [String]) {
    Task {
      do {
        try await EditorLauncher.open(arguments: arguments)
      } catch {
        NSAlert(error: error).runModal()
      }
    }
  }
}
