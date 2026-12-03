import AppKit
import SwiftUI

@main
struct ServiceApp: App {
  @NSApplicationDelegateAdaptor(ServiceDelegate.self) private var delegate

  var body: some Scene {
    MenuBarExtra("Keyboard Cowboy v4", systemImage: "keyboard") {
      Button("Edit Workflows…") {
        openEditor(arguments: delegate.configurationOverrideURL.map { ["--configuration", $0.path] } ?? [])
      }
      Button("Edit Modifier Remaps…") {
        openEditor(arguments: ["--edit-modifier-remaps"])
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
