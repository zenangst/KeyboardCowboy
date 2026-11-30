import AppKit
import SwiftUI

@main
struct ServiceApp: App {
  @NSApplicationDelegateAdaptor(ServiceDelegate.self) private var delegate

  var body: some Scene {
    MenuBarExtra("Keyboard Cowboy", systemImage: "keyboard") {
      Button("Edit Configuration…") {
        Task {
          do {
            let arguments = delegate.configurationOverrideURL.map { ["--configuration", $0.path] } ?? []
            try await EditorLauncher.open(arguments: arguments)
          } catch {
            NSAlert(error: error).runModal()
          }
        }
      }
      Divider()
      Button("Quit Keyboard Cowboy") { NSApp.terminate(nil) }
        .keyboardShortcut("q")
    }
  }
}
