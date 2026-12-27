import ApplicationCatalog
import Bonzai
import Carbon
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit.CommandsSection {
  enum RowID: Hashable {
    case saved(String)
    case ambiguous(Int)
  }

  struct Row: Identifiable {
    let command: ConfigurationDocument.CommandRow
    let offset: Int
    let unique: Bool
    var id: RowID { unique ? .saved(command.id) : .ambiguous(offset) }
  }

  var rows: [Row] {
    let commandsByID = Dictionary(grouping: commands, by: \.id)
    return commands.enumerated().map { index, command in
      let unique = !command.id.isEmpty && commandsByID[command.id]?.count == 1
      return Row(command: command, offset: index, unique: unique)
    }
  }

  static func hasStandaloneButton(_ commands: [ConfigurationDocument.CommandRow]) -> Bool {
    if commands.contains(where: { $0.editableButtonPredicate != nil }) { return true }
    if ConfigurationFile.canEditUIElements(in: commands) { return !ConfigurationFile.canAppendUIElement(to: commands) }
    guard commands.count == 1, let row = commands.first, row.isEnabled != false,
          case let .uiElement(command) = row.content
    else { return false }

    return command.meta.isEnabled && command.isValid
  }

  func canReview(_ command: ConfigurationDocument.CommandRow) -> Bool {
    if command.migrationDiagnostic?.shortcutTarget != nil { return true }
    guard case .script = command.content else { return false }

    return (command.inlineShellRevision != nil && command.editableLiteralInlineShell != nil) ||
      command.editableInlineJXA != nil ||
      command.originalInlineAppleScript != nil || command.reviewedAppleScriptFile != nil
  }
}

extension DetailSplit {
  @Injectable
  struct CommandDetails: View {
    let command: ConfigurationDocument.CommandRow
    let inputSources: [InputSource]
    let standalone: Bool
    let manualChain: Bool

    var content: some View {
      VStack(alignment: .leading) {
        switch command.content {
        case let .windowFocus(value): commandDetails(value)
        case let .windowTiling(value): commandDetails(value)
        case let .windowManagement(value): commandDetails(value)
        case let .windowTidy(value): commandDetails(value)
        case let .windowSystem(value): commandDetails(value)
        case .navigation(.backSpace, _): Text("Back to Previous Space has no editable options.")
        case let .navigation(action, _): Text(ConfigurationFile.SystemCommand.navigation(action).name)
        case .dock, .showNotificationCenter:
          Text("This system action has no editable options.")
        case .legacyUserMode:
          Text("Read-only in Editor")
        case let .userMode(action, modeID, _): Text("\(action.rawValue.capitalized) User Mode (\(modeID))")
        case let .unresolvedUserMode(action, id, name, _, _):
          Text("\(action.rawValue.capitalized) User Mode: \(name) (\(id)). Missing definition; execution unavailable.")
        case .unresolvedCommandLine:
          Text("Interactive Command Line; execution unavailable.")
        case .dismissNotification: dismissNotificationDetails()
        case .openNotification: Text("Opens the first visible notification directly.")
        case .openNotificationDetails: Text(
            "Shows Options for the first visible notification, or opens it if there are no options.",
          )
        case let .inputSource(value): commandDetails(value, inputSources: inputSources)
        case let .open(value): commandDetails(value)
        case let .application(value): commandDetails(value)
        case .appFocus:
          Text("App Focus is no longer supported. Use Open App, Windows, or Spaces instead.")
        case let .text(value): commandDetails(value)
        case let .shortcut(value): commandDetails(value)
        case let .script(value): commandDetails(value)
        case let .mouse(value): commandDetails(value)
        case let .menuBar(value): commandDetails(value)
        case .activateLastApplication: Self.activateLastApplication
        case let .keyboardPanel(action, _, _):
          switch action {
          case .recordMacro: Text("Records a macro from a reviewed keyboard binding.")
          case .removeMacro: Text("Removes the recorded macro from a reviewed keyboard binding.")
          case .windowSwitcher: Text("Shows the keyboard window switcher. It has no options.")
          }
        case .repeatLastWorkflow: Self.repeatLastWorkflow
        case let .runWorkflow(value): commandDetails(value)
        case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace:
          legacyWorkspaceDetails()
        case let .uiElement(value): commandDetails(value)
        case let .buttonPredicate(.menuDescriptionSuffix(value), _, _):
          Text("Menu button description ends with “\(value)” (Keyboard Only)")
        case let .buttonPredicate(.anyTitle(values), _, _):
          Text("Match any title: \(values.joined(separator: ", ")) (Keyboard Only)")
        case let .keyboardSequence(value): commandDetails(value)
        case .selectionProducer: Text("Requires selected text. Execution unavailable.")
        case let .outputJXA(_, _, variable): Text("Requires script output $\(variable). Execution unavailable.")
        case .unsupported:
          Text(EditorCommandKindLabel.unsupportedDescription(for: command.kind))
        case let .invalid(message):
          Text(message)
        }
        if needsReadOnlyLabel {
          Text("Read-only in Editor")
        }
      }
    }

    private var needsReadOnlyLabel: Bool {
      switch command.content {
      case .windowFocus: command.editableWindowFocus == nil
      case .windowManagement: command.editableWindowManagement == nil
      case .windowTidy: command.editableWindowTidy == nil
      case .windowSystem: command.editableWindowSystem == nil
      case .appFocus, .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace: true
      case .script:
        command.editableInlineAppleScript == nil && command.editableInlineJXA == nil &&
          command.editableShellSource == nil && command.editableAppleScriptPath == nil
      case .mouse: command.editableMouseClick == nil
      case .uiElement: command.editableUIElementButton == nil
      default: false
      }
    }
  }
}
