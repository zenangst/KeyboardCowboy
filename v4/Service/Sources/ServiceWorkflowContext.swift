import AccessibilitySystem
import AppKit
import Carbon
import Commands

enum ServiceWorkflowContext {
  enum Failure: Error { case sourceChanged, secureSelection }

  static func documentVariables(
    _ value: String,
    references: Set<Command.ContextVariable>,
    selectedFile: () -> URL? = { nil },
  ) -> [String: String] {
    guard var url = Command.Open(path: value).literalURL, url.isFileURL else { return [:] }

    let isDirectory = url.hasDirectoryPath || value.hasSuffix("/")
    let workingDirectory = isDirectory ? url.path : url.deletingLastPathComponent().path
    if isDirectory, references.contains(where: { $0.usesDocument && $0 != .currentWorkingDirectory }) {
      guard let selected = selectedFile(), !selected.hasDirectoryPath,
            let file = Command.Open(path: selected.absoluteString).literalURL, file.isFileURL, !file.hasDirectoryPath
      else {
        return references
          .contains(.currentWorkingDirectory) ?
          [Command.ContextVariable.currentWorkingDirectory.rawValue: workingDirectory] : [:]
      }

      url = file
    }
    return references.reduce(into: [:]) { variables, reference in
      let expansion: String
      switch reference {
      case .selectedText, .pasteboard: return
      case .filePath: expansion = url.path
      case .file: expansion = url.lastPathComponent
      case .filename: expansion = url.deletingPathExtension().lastPathComponent
      case .fileExtension: expansion = url.pathExtension
      case .directory: expansion = url.deletingLastPathComponent().path
      case .currentWorkingDirectory: expansion = workingDirectory
      }
      variables[reference.rawValue] = expansion
    }
  }

  static func shellEnvironment(_ variables: [String: String], source: String) -> [String: String] {
    Command.ContextVariable.referenced(inShell: source).reduce(into: [:]) { environment, reference in
      environment[reference.rawValue] = variables[reference.rawValue]
    }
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
      try read(references, in: session)
    }
    try Task.checkCancellation()
    guard !app.isTerminated, NSWorkspace.shared.frontmostApplication == app else { throw Failure.sourceChanged }

    if readsSelection, IsSecureEventInputEnabled() { throw Failure.secureSelection }

    captured.merge(values) { _, value in value }
    return captured
  }

  private static func read(
    _ references: Set<Command.ContextVariable>, in session: AccessibilitySystem.Session,
  ) throws -> [String: String] {
    var values: [String: String] = [:]
    if references.contains(.selectedText) {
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
    guard references.contains(where: \.usesDocument), let window = try session.focusedWindow(),
          let document = try? session.read(.document, of: window) else { return values }

    let variables = documentVariables(document, references: references) {
      try? session.selectedFileURL(in: window)
    }
    values.merge(variables) { _, document in document }
    return values
  }
}
