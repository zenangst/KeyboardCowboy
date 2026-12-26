import Configuration
import SwiftUI

@main
enum WorkflowEditorMain {
  static let isDevelopmentEditor = Bundle.main.bundleIdentifier == "com.zenangst.v4.workflow-editor-dev"
  private static let privateBundle = Bundle.main.bundleIdentifier == "com.zenangst.v4.private-editor"
  #if PRIVATE_ACCEPTANCE
  static let isPrivateAcceptance = true
  static let privateAcceptanceLocation = try? ConfigurationLocation.privateAcceptance(
    arguments: CommandLine.arguments, root: ProcessInfo.processInfo.environment["KC_PRIVATE_ROOT"],
  )
  #else
  static let isPrivateAcceptance = false
  #endif

  @MainActor
  static func main() {
    if CommandApprovalProbe.respondIfRequested() { return }

    #if PRIVATE_ACCEPTANCE
    guard privateBundle, privateAcceptanceLocation != nil else {
      print("Private Editor requires its dedicated bundle, exact arguments, and disposable root.")
      return
    }

    #else
    guard !privateBundle else {
      print("Private Editor requires a PRIVATE_ACCEPTANCE build.")
      return
    }

    #endif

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
    !WorkflowEditorMain.isPrivateAcceptance &&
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
    if WorkflowEditorMain.isPrivateAcceptance { return "Private Editor — Execution Disabled" }
    if WorkflowEditorMain.isDevelopmentEditor { return "Workflow Editor Dev" }
    return editRemaps ? "Modifier Remapping Editor" : "Workflow Editor"
  }

  @ViewBuilder
  private var content: some View {
    if WorkflowEditorMain.isPrivateAcceptance {
      editor
    } else if editRemaps {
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
