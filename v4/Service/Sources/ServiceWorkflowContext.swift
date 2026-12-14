import AccessibilitySystem
import AppKit
import Carbon
import Commands

enum ServiceWorkflowContext {
  enum Failure: Error { case sourceChanged, secureSelection }

  static func documentVariables(_ value: String, references: Set<Command.ContextVariable>) -> [String: String] {
    guard let url = Command.Open(path: value).literalURL, url.isFileURL else { return [:] }

    let directory = url.deletingLastPathComponent().path
    let isDirectory = url.hasDirectoryPath || value.hasSuffix("/")
    return references.reduce(into: [:]) { variables, reference in
      let expansion: String
      switch reference {
      case .selectedText, .pasteboard: return
      case .filePath: expansion = url.path
      case .file: expansion = url.lastPathComponent
      case .filename: expansion = url.deletingPathExtension().lastPathComponent
      case .fileExtension: expansion = url.pathExtension
      case .directory: expansion = directory
      case .currentWorkingDirectory: expansion = isDirectory ? url.path : directory
      }
      variables[reference.rawValue] = expansion
    }
  }

  static func shellEnvironment(_ variables: [String: String], source: String) -> [String: String] {
    let references = Command.ContextVariable.referenced(in: source).map(\.rawValue)
    return variables.filter { references.contains($0.key) }
  }

  @MainActor
  static func capture(
    _ references: Set<Command.ContextVariable>, in app: NSRunningApplication?,
    readPasteboard: () -> String? = { NSPasteboard.general.string(forType: .string) },
  ) async throws -> [String: String] {
    var captured: [String: String] = [:]
    if references.contains(.pasteboard) {
      captured[Command.ContextVariable.pasteboard.rawValue] = readPasteboard()
    }
    guard references.contains(where: \.usesAccessibility) else { return captured }
    guard let app else { throw Failure.sourceChanged }

    let pid = app.processIdentifier
    guard pid != getpid(), !app.isTerminated, NSWorkspace.shared.frontmostApplication == app else {
      throw Failure.sourceChanged
    }

    let readsSelection = references.contains(.selectedText)
    if readsSelection, IsSecureEventInputEnabled() { throw Failure.secureSelection }

    let values = try await AccessibilitySystem.Client().withApplication(processIdentifier: pid) { session in
      var values: [String: String] = [:]
      if readsSelection {
        guard !IsSecureEventInputEnabled() else { throw Failure.secureSelection }

        var selection = ""
        if let element = try session.focusedElementInApplication() {
          if (try? session.read(.subrole, of: element)) == NSAccessibility.Subrole.secureTextField.rawValue {
            throw Failure.secureSelection
          }
          selection = (try? session.read(.selectedText, of: element)) ?? ""
        }
        values[Command.ContextVariable.selectedText.rawValue] = selection
      }
      if references.contains(where: \.usesDocument), let window = try session.focusedWindow(),
         let document = try? session.read(.document, of: window) {
        values.merge(documentVariables(document, references: references)) { _, document in document }
      }
      return values
    }
    try Task.checkCancellation()
    guard !app.isTerminated, NSWorkspace.shared.frontmostApplication == app else { throw Failure.sourceChanged }

    if readsSelection, IsSecureEventInputEnabled() { throw Failure.secureSelection }

    captured.merge(values) { _, value in value }
    return captured
  }
}
