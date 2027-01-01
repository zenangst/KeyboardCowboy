import AppKit
import Carbon

extension ServiceDelegate {
  func installApplicationAlerts(keyboard: KeyboardActivation, runner: ServiceRunner) {
    let alert = ApplicationFailureAlert()
    keyboard.reportApplicationFailure = { [weak self, weak keyboard] id, command in
      let route = keyboard?.sharedDestinations[id]?.importedKeyboardRoute
      self?.reportFailure(id, alert: alert) {
        ApplicationOpenFailure.unavailable(command, requiresRegisteredURL: route?.switchSpaceBundleIdentifier != nil)
      }
    }
    runner.reportApplicationFailure = { [weak self] id, failure in
      self?.reportFailure(id, alert: alert) { failure }
    }
  }

  private func reportFailure(
    _ id: String, alert: ApplicationFailureAlert, diagnose: @escaping @MainActor () -> ApplicationOpenFailure?,
  ) {
    let revision = runner.configurationRevision
    alert.schedule { [self] in
      guard !runner.runGate.isStopped, !runner.configurationReloadFailed,
            runner.configurationRevision == revision, modifierRemaps.sessionReady,
            !IsSecureEventInputEnabled(), let failure = diagnose() else { return }

      let arguments = configurationOverrideURL.map { ["--configuration", $0.path] } ?? []
      await ApplicationFailureAlert.show(
        title: failure.title, message: failure.message, workflowID: id, editorArguments: arguments,
      )
    }
  }
}

@MainActor
final class ApplicationFailureAlert {
  private var pending = false

  // Leave the keyboard event callback before diagnosing the destination or entering AppKit's modal loop.
  @discardableResult
  func schedule(_ present: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
    guard !pending else { return nil }

    pending = true
    return Task {
      defer { pending = false }
      await present()
    }
  }

  static func show(title: String, message: String, workflowID: String, editorArguments: [String]) async {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Edit Workflow…")
    NSApp.activate()
    guard alert.runModal() == .alertSecondButtonReturn else { return }

    do {
      let selection = "--edit-workflow=" + Data(workflowID.utf8).base64EncodedString()
      try await EditorLauncher.open(arguments: editorArguments + [selection])
    } catch {
      NSAlert(error: error).runModal()
    }
  }
}
