import SwiftUI

@main
enum WorkflowEditorMain {
  static let isDevelopmentEditor = Bundle.main.bundleIdentifier == "com.zenangst.v4.workflow-editor-dev"

  @MainActor
  static func main() {
    let focusBundle = Bundle.main.bundleIdentifier == "com.zenangst.v4.window-focus-dev"
    if focusBundle || CommandLine.arguments.dropFirst().contains("--window-focus-dev") {
      #if DEBUG
      WindowFocusDevApp.main()
      #else
      print("Window Focus Dev requires a Debug build.")
      #endif
      return
    }
    #if !DEBUG
    guard !isDevelopmentEditor else {
      print("Workflow Editor Dev requires a Debug build.")
      return
    }

    #endif
    V4App.main()
  }
}

struct V4App: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @StateObject private var dependencies = RootDependencies()
  private let editRemaps = !WorkflowEditorMain.isDevelopmentEditor &&
    CommandLine.arguments.dropFirst().contains("--edit-modifier-remaps")

  var body: some Scene {
    WindowGroup(windowTitle) {
      content
        .buttonStyle(EditorButtonStyle())
    }
    .windowToolbarStyle(.unified)
    .commands {
      CommandGroup(replacing: .appInfo) {
        Button("About Keyboard Cowboy") {
          NSApp.orderFrontStandardAboutPanel(nil)
          NSApp.activate(ignoringOtherApps: true)
        }
      }
    }
  }

  private var windowTitle: String {
    if WorkflowEditorMain.isDevelopmentEditor { return "Workflow Editor Dev" }
    return editRemaps ? "Modifier Remapping Editor" : "Workflow Editor"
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
