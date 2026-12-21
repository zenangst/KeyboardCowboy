import AccessibilitySystem
import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import FileSystem
import HostInput
import HostOpen
import KeyCodeSystem
import MachPortSystem
import MenuBarFeature
import OSLog
import ScriptingFeature
import ServiceIPC
import ShortcutsFeature
import Spaces
import SystemFeature
import WindowFeature
import WorkflowRuntime

extension ServiceRunner {
  func run(
    _ id: ServiceIPC.CommandID, argument: String?, applicationBundleID: String? = nil, includeOutput: Bool,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    guard !Task.isCancelled else { throw .runCancelled }

    if let applicationBundleID {
      guard id.supportsApplicationBundleID, Command.Open.isBundleIdentifier(applicationBundleID)
      else { throw .invalidRequest }
    }
    let action: Action
    if id.requiresArgument {
      guard let argument else { throw .invalidRequest }

      action = try Self.argumentAction(id, argument: argument, applicationBundleID: applicationBundleID,
                                       includeOutput: includeOutput)
    } else {
      action = try Self.directAction(id, argument: argument)
    }
    return try await execute(
      [.init(metadata: .init(), payload: action)],
      id: id.rawValue,
      lane: .serial,
      direct: true,
    )
  }

  private static func argumentAction(
    _ id: ServiceIPC.CommandID, argument: String, applicationBundleID: String?, includeOutput: Bool,
  ) throws(ServiceIPC.Failure) -> Action {
    let action: Action
    switch id {
    case .openApp, .openAppInSpace, .closeApp, .hideApp, .unhideApp:
      guard Command.Open.isBundleIdentifier(argument) else { throw .invalidRequest }

      let operation = applicationAction(id)
      action = id == .openAppInSpace ? Self.navigationAction(.openAppInSpace(bundleID: argument)) : .application(
        operation,
        bundleID: argument,
      )
    case .openURL:
      guard let url = Command.Open.webURL(argument) else { throw .invalidRequest }

      action = .openDestination(url, applicationBundleID: applicationBundleID)
    case .openFile:
      guard let url = Command.Open(path: argument).literalURL, url.isFileURL else { throw .invalidRequest }

      action = .openDestination(url, applicationBundleID: applicationBundleID)
    default: return try inputAction(id, argument: argument, includeOutput: includeOutput)
    }
    return action
  }

  private static func inputAction(
    _ id: ServiceIPC.CommandID, argument: String, includeOutput: Bool,
  ) throws(ServiceIPC.Failure) -> Action {
    let action: Action
    switch id {
    case .insertText, .pasteText, .typeText:
      let mode: Command.Text.Insertion.Mode = id == .insertText ? .instant : id == .pasteText ? .paste : .typing
      let insertion = Command.Text.Insertion(input: argument, mode: mode)
      guard insertion.isValid, !insertion.input.isEmpty else { throw .invalidRequest }

      action = .text(insertion)
    case .runShortcut:
      guard let uuid = UUID(uuidString: argument) else { throw .invalidRequest }

      action = .shortcut(uuid, captureOutput: includeOutput)
    case .desktopSpace, .moveWindowToDesktop:
      guard let desktop = Int(argument), desktop > 0 else { throw .invalidRequest }

      action = Self.navigationAction(id == .desktopSpace ? .desktop(desktop) : .moveWindowToDesktop(desktop))
    default: throw .invalidRequest
    }
    return action
  }

  private static func applicationAction(_ id: ServiceIPC.CommandID) -> Command.Application.Action {
    switch id {
    case .closeApp: .close
    case .hideApp: .hide
    case .unhideApp: .unhide
    default: .open
    }
  }

  private static func directAction(_ id: ServiceIPC.CommandID, argument: String?) throws(ServiceIPC.Failure) -> Action {
    switch id {
    case .lastFocusedWindow: navigationAction(.lastFocusedWindow(acrossSpaces: argument == "--across-spaces"))
    case .tidyWindows: .tidy(.init())
    case .nextSpace: navigationAction(.nextSpace(wrap: argument == "--wrap"))
    case .previousSpace: navigationAction(.previousSpace(wrap: argument == "--wrap"))
    case .backSpace: navigationAction(.backSpace)
    default:
      try fixedAction(id)
    }
  }

  private static func fixedAction(_ id: ServiceIPC.CommandID) throws(ServiceIPC.Failure) -> Action {
    guard let action = directActions[id] else { throw .invalidRequest }

    return action
  }

  private static let directActions: [ServiceIPC.CommandID: Action] = [
    .nextWindowInStack: .focus(.moveFocusToNextWindowInStack),
    .previousWindowInStack: .focus(.moveFocusToPreviousWindowInStack),
    .nextWindowInSpace: .focus(.moveFocusToNextWindowGlobal),
    .previousWindowInSpace: .focus(.moveFocusToPreviousWindowGlobal),
    .focusLeft: .focus(.moveFocusToNextWindowOnLeft),
    .focusRight: .focus(.moveFocusToNextWindowOnRight),
    .focusUp: .focus(.moveFocusToNextWindowUpwards),
    .focusDown: .focus(.moveFocusToNextWindowDownwards),
    .focusTopLeft: .focus(.moveFocusToNextWindowUpperLeftQuarter),
    .focusTopRight: .focus(.moveFocusToNextWindowUpperRightQuarter),
    .focusBottomLeft: .focus(.moveFocusToNextWindowLowerLeftQuarter),
    .focusBottomRight: .focus(.moveFocusToNextWindowLowerRightQuarter),
    .focusCenter: .focus(.moveFocusToNextWindowCenter),
    .nextWindowInApp: .focus(.moveFocusToNextWindowFront),
    .previousWindowInApp: .focus(.moveFocusToPreviousWindowFront),
    .fillWindow: .tiling(.fill),
    .centerWindow: .tiling(.center),
    .tileLeft: .tiling(.left),
    .tileRight: .tiling(.right),
    .tileTop: .tiling(.top),
    .tileBottom: .tiling(.bottom),
    .tileTopLeft: .tiling(.topLeft),
    .tileTopRight: .tiling(.topRight),
    .tileBottomLeft: .tiling(.bottomLeft),
    .tileBottomRight: .tiling(.bottomRight),
    .zoomWindow: .tiling(.zoom),
    .previousWindowSize: .tiling(.previousSize),
    .arrangeLeftRight: .tiling(.arrangeLeftRight),
    .arrangeRightLeft: .tiling(.arrangeRightLeft),
    .arrangeTopBottom: .tiling(.arrangeTopBottom),
    .arrangeBottomTop: .tiling(.arrangeBottomTop),
    .arrangeLeftQuarters: .tiling(.arrangeLeftQuarters),
    .arrangeRightQuarters: .tiling(.arrangeRightQuarters),
    .arrangeTopQuarters: .tiling(.arrangeTopQuarters),
    .arrangeBottomQuarters: .tiling(.arrangeBottomQuarters),
    .arrangeDynamicQuarters: .tiling(.arrangeDynamicQuarters),
    .arrangeQuarters: .tiling(.arrangeQuarters),
    .moveToNextDisplay: .management(.moveToNextDisplay(mode: .center)),
    .moveToNextDisplayRelative: .management(.moveToNextDisplay(mode: .relative)),
    .fillAllWindows: .bulk(.fillAllOpenWindows),
    .minimizeAllWindows: .bulk(.minimizeAllOpenWindows),
    .dismissNotification: .notification(.dismissNotification),
    .openNotification: .notification(.openNotification),
    .openNotificationDetails: .notification(.openNotificationDetails),
  ]
}
