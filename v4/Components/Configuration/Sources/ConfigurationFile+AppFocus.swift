import ApplicationCatalog
import Commands

public extension ConfigurationFile {
  mutating func setAppFocus(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, bundleIdentifier: String,
    tiling: Command.AppFocus.Tiling?, createNewWindow: Bool, hideOtherApps: Bool,
  ) throws {
    let workflow = try workflow(at: address)
    let index = commandID.flatMap { Self.uniqueIndex($0, in: workflow.commands) }
    let previous = index.flatMap { workflow.commands[$0].editableAppFocus }
    guard commandID == nil || previous != nil else { throw ConfigurationWriter.SaveError.unsupportedAppFocus }

    let name = "App Focus"
    // Preserve omitted defaults and keep the window option when its control is hidden.
    let isCurrent = bundleIdentifier == ApplicationCatalog.WildCard.current.rawValue
    let windowOption = isCurrent && createNewWindow != (previous?.createNewWindow ?? true)
      ? createNewWindow : previous?.createNewWindow
    let hideOption = hideOtherApps != (previous?.hideOtherApps ?? false) ? hideOtherApps : previous?.hideOtherApps
    let command = Command.AppFocus(
      bundleIdentifier: bundleIdentifier, tiling: tiling, createNewWindow: windowOption, hideOtherApps: hideOption,
      meta: previous?.meta ?? .init(name: name),
    )
    guard command.isValid else { throw ConfigurationWriter.SaveError.invalidAppFocusTarget }

    if let previous, previous.bundleIdentifier == command.bundleIdentifier, previous.tiling == command.tiling,
       previous.createNewWindow == command.createNewWindow, previous.hideOtherApps == command.hideOtherApps {
      return
    }

    try editWorkflow(at: address) { workflow in
      if let index {
        let row = workflow.commands[index]
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .appFocus(command), legacyPayload: row.legacyPayload,
        )
      } else {
        workflow.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "bundledCommand", content: .appFocus(command),
        ))
      }
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableAppFocus: Command.AppFocus? {
    guard !id.isEmpty, kind == nil || kind == "bundledCommand",
          case let .appFocus(command) = content, command.isValid,
          canRoundTripLegacyPayload("bundledCommand", as: LegacyAppFocus.self)
    else { return nil }

    return command
  }
}

private struct LegacyAppFocus: Codable {
  enum Kind: Codable {
    struct Focus: Codable {
      let id: String
      let bundleIdentifer: String
      let tiling: Command.AppFocus.Tiling?
      let createNewWindow: Bool?
      let hideOtherApps: Bool
    }

    case appFocus(command: Focus)
  }

  let kind: Kind
  let meta: Command.Metadata
}
