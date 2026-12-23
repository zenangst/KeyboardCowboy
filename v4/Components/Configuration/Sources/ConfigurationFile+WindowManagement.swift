import Commands
import Foundation
import Migration

public extension ConfigurationFile {
  mutating func setWindowManagement(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, kind: Command.WindowManagement.Kind,
  ) throws {
    guard kind.isValid else { throw ConfigurationWriter.SaveError.unsupportedWindowManagement }

    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              let previous = workflow.commands[index].editableWindowManagement
        else { throw ConfigurationWriter.SaveError.unsupportedWindowManagement }
        guard previous.kind != kind else { return }

        let row = workflow.commands[index]
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .windowManagement(.init(kind: kind, meta: previous.meta)), legacyPayload: row.legacyPayload,
        )
      } else {
        let name = kind.editorName
        let command = Command.WindowManagement(kind: kind, meta: .init(name: name))
        workflow.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "windowManagementCommand",
          content: .windowManagement(command),
        ))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}

public extension ConfigurationDocument.CommandRow {
  internal var archivedWindowManagement: Command.WindowManagement? {
    guard let legacyPayload else { return nil }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes) else { return nil }

    return try? V3WindowCommand.archivedManagement(from: bytes)
  }

  var editableWindowManagement: Command.WindowManagement? {
    guard !id.isEmpty, kind == nil || kind == "windowManagementCommand",
          case let .windowManagement(command) = content, command.kind.isValid,
          canRoundTripLegacyPayload("windowManagementCommand", as: Command.WindowManagement.self)
    else { return nil }

    return command
  }
}

private extension Command.WindowManagement.Kind {
  var editorName: String {
    switch self {
    case .center: "Center Window"
    case .fullscreen: "Fill Usable Display with Padding"
    case .move: "Move Window"
    case .increaseSize: "Grow Window"
    case .decreaseSize: "Shrink Window"
    case .anchor: "Anchor Window"
    case .moveToNextDisplay: "Move to Next Display"
    }
  }
}
