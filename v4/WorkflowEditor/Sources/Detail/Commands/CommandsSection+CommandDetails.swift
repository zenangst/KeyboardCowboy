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
    guard commands.count == 1, let row = commands.first, row.isEnabled != false,
          case let .uiElement(command) = row.content
    else { return false }

    return command.meta.isEnabled && command.isValid
  }

  func canReview(_ command: ConfigurationDocument.CommandRow) -> Bool {
    if let shortcut = command.editableRunShortcut, UUID(uuidString: shortcut.shortcutIdentifier) != nil {
      if command.legacyPayload != nil { return true }
    }
    guard case let .script(script) = command.content else { return false }

    return (command.inlineShellRevision != nil && script.kind == .shellScript) ||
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

    var content: some View {
      VStack(alignment: .leading) {
        switch command.content {
        case let .windowFocus(value): commandDetails(value)
        case let .windowTiling(value): commandDetails(value)
        case let .windowManagement(value): commandDetails(value)
        case let .windowTidy(value): commandDetails(value)
        case let .windowSystem(value): commandDetails(value)
        case .navigation, .dock, .showNotificationCenter, .legacyUserMode:
          Text("Read-only in Editor")
        case .dismissNotification: dismissNotificationDetails()
        case .openNotification: Text("Opens the first visible notification directly.")
        case .openNotificationDetails: Text(
            "Shows Options for the first visible notification, or opens it if there are no options.",
          )
        case let .inputSource(value): commandDetails(value, inputSources: inputSources)
        case let .open(value): commandDetails(value)
        case let .application(value): commandDetails(value)
        case let .appFocus(value):
          commandDetails(value)
          Text("Deprecated — this command no longer runs. Use Open App, Windows, or Spaces instead.")
        case let .text(value): commandDetails(value)
        case let .shortcut(value): commandDetails(value)
        case let .script(value): commandDetails(value)
        case let .mouse(value): commandDetails(value)
        case let .menuBar(value): commandDetails(value)
        case .activateLastApplication: Self.activateLastApplication
        case .repeatLastWorkflow: Self.repeatLastWorkflow
        case let .runWorkflow(value): commandDetails(value)
        case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace:
          legacyWorkspaceDetails()
        case let .uiElement(value): commandDetails(value)
        case let .keyboardSequence(value): commandDetails(value)
        case .unsupported:
          Text("Unsupported command: \(command.kind ?? "Unknown")")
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
      case .appFocus: command.editableAppFocus == nil
      case .script: command.editableInlineAppleScript == nil && command.editableInlineJXA == nil
      case .mouse: command.editableMouseClick == nil
      case .uiElement: !standalone || command.editableUIElementButton == nil
      default: false
      }
    }
  }
}
