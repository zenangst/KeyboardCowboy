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
      command.originalInlineAppleScript != nil || command.reviewedAppleScriptFile != nil
  }

  @ViewBuilder func commandDetails(
    _ command: ConfigurationDocument.CommandRow, inputSources: [InputSource],
  ) -> some View {
    switch command.content {
    case let .windowFocus(value):
      commandDetails(value)
      if command.editableWindowFocus == nil {
        Text("Read-only in Editor")
      }
    case let .windowTiling(value): commandDetails(value)
    case let .windowManagement(value):
      commandDetails(value)
      if command.editableWindowManagement == nil {
        Text("Read-only in Editor")
      }
    case let .windowTidy(value):
      commandDetails(value)
      if command.editableWindowTidy == nil {
        Text("Read-only in Editor")
      }
    case let .windowSystem(value):
      commandDetails(value)
      if command.editableWindowSystem == nil {
        Text("Read-only in Editor")
      }
    default: systemDetails(command, inputSources: inputSources)
    }
  }

  @ViewBuilder private func systemDetails(
    _ command: ConfigurationDocument.CommandRow, inputSources: [InputSource],
  ) -> some View {
    switch command.content {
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
    default: contentDetails(command)
    }
  }

  @ViewBuilder private func contentDetails(_ command: ConfigurationDocument.CommandRow) -> some View {
    switch command.content {
    case let .appFocus(value):
      commandDetails(value)
      Text("Deprecated — this command no longer runs. Use Open App, Windows, or Spaces instead.")
      if command.editableAppFocus == nil {
        Text("Read-only in Editor")
      }
    case let .text(value): commandDetails(value)
    case let .shortcut(value): commandDetails(value)
    case let .script(value):
      commandDetails(value)
      if command.editableInlineAppleScript == nil {
        Text("Read-only in Editor")
      }
    default: inputDetails(command)
    }
  }

  @ViewBuilder private func inputDetails(_ command: ConfigurationDocument.CommandRow) -> some View {
    switch command.content {
    case let .mouse(value):
      commandDetails(value)
      if command.editableMouseClick == nil {
        Text("Read-only in Editor")
      }
    case let .menuBar(value): commandDetails(value)
    case .activateLastApplication: activateLastApplicationDetails()
    case .repeatLastWorkflow: repeatLastWorkflowDetails()
    case let .runWorkflow(value): commandDetails(value)
    case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace:
      legacyWorkspaceDetails()
    default: otherDetails(command)
    }
  }

  @ViewBuilder private func otherDetails(_ command: ConfigurationDocument.CommandRow) -> some View {
    switch command.content {
    case let .uiElement(value):
      commandDetails(value)
      if commands.count != 1 || command.editableUIElementButton == nil {
        Text("Read-only in Editor")
      }
    case let .keyboardSequence(value): commandDetails(value)
    case .unsupported:
      Text("Unsupported command: \(command.kind ?? "Unknown")")
    case let .invalid(message):
      Text(message)
    default: EmptyView()
    }
  }
}
