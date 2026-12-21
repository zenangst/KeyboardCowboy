#if DEBUG
  import Bonzai
  import Commands
  import SwiftUI

  struct WindowFocusDevApp: App {
    private enum Feature: Hashable { case windowFocus, text }

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var feature = Feature.windowFocus
    @State private var kind: Command.WindowFocus.Kind = .moveFocusToNextWindowGlobal
    @State private var text = "Example text"
    @State private var textMode: Command.Text.Insertion.Mode = .instant
    @State private var textInsertsReturn = false

    var body: some Scene {
      Window("Window Focus Dev", id: "window-focus-dev") {
        VStack {
          Picker("Feature", selection: $feature) {
            Text("Window Focus").tag(Feature.windowFocus)
            Text("Text").tag(Feature.text)
          }
          switch feature {
          case .windowFocus: WindowFocusFields(kind: $kind)
          case .text: TextCommandFields(text: $text, mode: $textMode, insertsReturn: $textInsertsReturn)
          }
        }
        .surface(BonzaiBrand.keyboardCowboy.card)
      }
      .windowResizability(.contentMinSize)
    }
  }
#endif
