import AccessibilitySystem
import AppKit
import Carbon
import Commands

enum ServiceWorkflowContext {
  enum Failure: Error { case sourceChanged, secureSelection }

  static func localDocumentPath(_ value: String) -> String? {
    guard let url = Command.Open(path: value).literalURL, url.isFileURL else { return nil }

    return url.path
  }

  @MainActor
  static func capture(
    _ references: Set<Command.ContextVariable>, in app: NSRunningApplication,
  ) async throws -> [String: String] {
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
      if references.contains(.filePath), let window = try session.focusedWindow(),
         let document = try? session.read(.document, of: window) {
        values[Command.ContextVariable.filePath.rawValue] = localDocumentPath(document)
      }
      return values
    }
    try Task.checkCancellation()
    guard !app.isTerminated, NSWorkspace.shared.frontmostApplication == app else { throw Failure.sourceChanged }
    if readsSelection, IsSecureEventInputEnabled() { throw Failure.secureSelection }

    return values
  }
}
