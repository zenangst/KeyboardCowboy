import AppKit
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
      .disabled(!preferences.remappingRequested && (remaps.isDraining || remaps.isLayerDraining || remaps.isTabPresetDraining))
      if preferences.remappingRequested || remaps.isLayerDraining {
        Text(remaps.isLayerDraining ? "Release held layer keys to finish disabling" : remaps.layerStatus)
        Button(remaps.isLayerOptedIn ? "Disable Momentary Layer" : "Enable Momentary Layer for This Launch") {
          delegate.toggleMomentaryLayer()
        }
        .disabled(!preferences.remappingRequested || (remaps.isLayerDraining && !remaps.isLayerOptedIn))
      }
      if preferences.remappingRequested || remaps.isTabPresetDraining {
        if remaps.isTabPresetDraining {
          Text("Release held Tab preset keys to finish disabling")
        } else if preferences.tabPresetEnabled {
          Text(remaps.tabPresetStatus)
        }
        Button(preferences.tabPresetEnabled ? "Disable Tab+D/E Preset" : "Enable Tab+D/E Preset") {
          delegate.toggleTabPreset()
        }
        .disabled(!preferences.remappingRequested || remaps.isTabPresetDraining)
        if preferences.remappingRequested, preferences.tabPresetEnabled, !remaps.isTabPresetOptedIn {
          Button("Resume Tab+D/E Preset") { delegate.resumeTabPreset() }
            .disabled(remaps.isTabPresetDraining)
        }
      }
      Divider()
      Button("Quit Keyboard Cowboy v4") { NSApp.terminate(nil) }
        .keyboardShortcut("q")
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
