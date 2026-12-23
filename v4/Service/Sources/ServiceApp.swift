import AppKit
import HostInput
import SwiftUI

#if !PRIVATE_ACCEPTANCE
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
      let info = Bundle.main.infoDictionary
      let version = info?["CFBundleShortVersionString"] as? String
      if let version, let build = info?["CFBundleVersion"] as? String {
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
        Section {
          Toggle("Allow workflow AppleScripts to run in the isolated helper", isOn: Binding(
            get: { preferences.appleScriptHostApproved },
            set: { delegate.setAppleScriptHostApproved($0) },
          ))
          .disabled(!delegate.hasAppleScriptHelper && !preferences.appleScriptHostApproved)
          Text(delegate.hasAppleScriptHelper
            ? """
            Applies to existing and new workflows, including Show Notification Center. \
            “current application” can identify a different host. \
            Scripts time out after two minutes. Script and shortcut approvals are still required where applicable.
            """
            : "The signed AppleScript helper is unavailable. Workflow AppleScripts are blocked.")
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(width: 460)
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
#endif
