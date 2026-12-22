import Commands
import Configuration
import SwiftUI

extension DetailSplit.CommandsSection {
  @Injectable
  struct NewCommandMenu: View {
    let editing: Editing
    let notify: (ConfigurationFile.NotificationAction) -> Void

    var content: some View {
      Menu {
        Menu("Applications") {
          Button("Activate Last Application") { editing.newActivateLastApplication() }
          Button("Close App") { editing.editApplication(.close) }
          Button("Hide App") { editing.editApplication(.hide) }
          Button("Open App") { editing.editApplication(.open) }
          Button("Peek App") { editing.editApplication(.peek) }
          Button("Unhide App") { editing.editApplication(.unhide) }
        }
        Menu("Keyboard") {
          Button("Change Input Source") { editing.editInputSource() }
          Button("Send Keystrokes") { editing.editSentKeystrokes() }
        }
        Menu("Mouse") {
          Button("Mouse Click") { editing.editMouseClick() }
        }
        Menu("Open File/Folder") {
          Button("Open File, Folder, or URL") { editing.editOpen() }
        }
        Menu("Scripting") {
          Button("Inline AppleScript") { editing.editInlineAppleScript() }
          Button("Inline JavaScript for Automation (JXA)") { editing.editInlineJXA() }
          Button("Inline Shell Script") { editing.editInlineShell() }
        }
        Menu("Shortcuts") {
          Button("Run Shortcut") { editing.editRunShortcut() }
        }
        Menu("Spaces") {
          Button("Back to Previous Space") { editing.newSystem(.navigation(.backSpace)) }
          Button("Last Focused Window") { editing.newSystem(.navigation(.lastFocusedWindow(acrossSpaces: false))) }
          Button("Move Window to Desktop") { editing.newSystem(.navigation(.moveWindowToDesktop(1))) }
          Button("Next Space") { editing.newSystem(.navigation(.nextSpace(wrap: false))) }
          Button("Open App in Space") { editing.newSystem(.navigation(.openAppInSpace(bundleID: ""))) }
          Button("Previous Space") { editing.newSystem(.navigation(.previousSpace(wrap: false))) }
          Button("Switch to Desktop") { editing.newSystem(.navigation(.desktop(1))) }
        }
        Menu("System") {
          Button("Application Windows") { editing.newSystem(.dock(.applicationWindows)) }
          Button("Dismiss Notification…") { notify(.dismiss) }
          Button("Mission Control") { editing.newSystem(.dock(.missionControl)) }
          Button("Open Notification…") { notify(.open) }
          Button("Open Notification Details…") { notify(.details) }
          Button("Show Desktop") { editing.newSystem(.dock(.showDesktop)) }
          Button("Show Notification Center") { editing.newSystem(.showNotificationCenter) }
        }
        Menu("Text") {
          Button("Insert Text") { editing.editText() }
        }
        Menu("UI Automation") {
          Button("Menu Bar") { editing.editMenuBar() }
          let buttonTitle: LocalizedStringKey = editing.commands.isEmpty
            ? "UI Element Button" : "UI Element Button (Empty Workflow Only)"
          Button(buttonTitle) { editing.editUIElementButton() }
            .disabled(!editing.commands.isEmpty)
        }
        Menu("Window") {
          ForEach(Command.WindowSystem.Kind.allCases, id: \.self) { action in
            Button(action.actionLabel) { editing.editWindowSystem(action) }
          }
          Button("Next Window") { editing.edit(.moveFocusToNextWindowGlobal) }
          Button("Previous Window") { editing.edit(.moveFocusToPreviousWindowGlobal) }
          Button("Tidy Windows") { editing.editWindowTidy() }
          Button("Window Management") { editing.editWindowManagement(.center) }
          Button("Window Tiling") { editing.editTiling(.left) }
        }
        Menu("Workflow") {
          Button("Repeat Last Workflow") { editing.newRepeatLastWorkflow() }
          Button("Run Workflow") { editing.editWorkflowCall() }
        }
      } label: {
        Label("New Command", systemImage: "plus")
      }
    }
  }
}
