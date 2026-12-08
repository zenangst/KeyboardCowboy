import SwiftUI

@main
enum WorkflowEditorMain {
  @MainActor
  static func main() {
    if Bundle.main.bundleIdentifier == "com.zenangst.v4.window-focus-dev"
      || CommandLine.arguments.dropFirst().contains("--window-focus-dev")
    {
      #if DEBUG
        WindowFocusDevApp.main()
      #else
        print("Window Focus Dev requires a Debug build.")
      #endif
      return
    }
    V4App.main()
  }
}

struct V4App: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @StateObject private var dependencies = RootDependencies()
  private let editRemaps = CommandLine.arguments.dropFirst().contains("--edit-modifier-remaps")

  var body: some Scene {
    WindowGroup(editRemaps ? "Modifier Remapping Editor" : "Workflow Editor") {
      content
    }
    .commands {
      CommandGroup(replacing: .appInfo) {
        Button("About Keyboard Cowboy") {
          NSApp.orderFrontStandardAboutPanel(nil)
          NSApp.activate(ignoringOtherApps: true)
        }
      }
    }
  }

  @ViewBuilder
  private var content: some View {
    if editRemaps {
      ModifierRemappingEditor()
    } else {
      #if DEBUG
      if let preview = CapturePreview(arguments: Array(CommandLine.arguments.dropFirst())) {
        preview
      } else {
        editor
      }
      #else
      editor
      #endif
    }
  }

  private var editor: some View {
    MainContentView()
      .frame(minWidth: 480, minHeight: 320)
      .environment(\.brand, dependencies.brand)
      .environment(\.cornerRadiusValue, dependencies.brand.cornerRadius.large)
  }
}
