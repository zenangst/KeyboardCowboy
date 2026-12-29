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

struct ApprovedInlineShell: Sendable {
  let review: InlineShellApproval.Review
  let location: ConfigurationLocation
  let revision: Data

  init(review: InlineShellApproval.Review, location: ConfigurationLocation, revision: Data) {
    self.review = review
    self.location = location
    self.revision = revision
  }

  init(
    document: ConfigurationDocument, location: ConfigurationLocation, workflowID: String, commandID: String,
  ) throws(ServiceIPC.Failure) {
    let addresses = document.configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.filter { $0.id == workflowID }.map {
          ConfigurationWriter.WorkflowAddress(configurationID: configuration.id, groupID: group.id, workflowID: $0.id)
        }
      }
    }
    guard addresses.count == 1, let address = addresses.first else { throw .unsupportedWorkflow }
    guard (try? FileSystem.RevisionedFile.read(at: location.url)) == document.source else { throw .staleConfiguration }
    guard let review = InlineShellApproval.review(in: document, at: location, workflow: address, commandID: commandID)
    else { throw .inlineShellApprovalRequired }
    guard let pinned = InlineShellApproval.pinManualReviewForExecution(review, at: location) else {
      guard (try? FileSystem.RevisionedFile.read(at: location.url)) == document.source
      else { throw .staleConfiguration }

      throw .inlineShellApprovalRequired
    }

    self.init(review: pinned, location: location, revision: document.source)
  }

  func approvedSource() throws(ServiceIPC.Failure) -> String {
    guard (try? FileSystem.RevisionedFile.read(at: location.url)) == revision else { throw .staleConfiguration }

    if review.isPinnedForExecution, let source = InlineShellApproval.approvedSource(for: review, at: location) {
      return source
    }

    // The approval read also checks the saved bytes, which may have changed since our first read.
    guard (try? FileSystem.RevisionedFile.read(at: location.url)) == revision else { throw .staleConfiguration }

    throw review.isKeyboardAppleScript ? .keyboardScriptApprovalRequired : .inlineShellApprovalRequired
  }

  func authorizedSource() throws -> String {
    do throws(ServiceIPC.Failure) {
      return try approvedSource()
    } catch { throw InlineShellLaunchFailure.authorization(error) }
  }
}

enum InlineShellLaunchFailure: Error {
  case authorization(ServiceIPC.Failure), dispatch
}

extension ScriptCommandDispatcher {
  func executeApprovedInlineShell(
    _ approval: ApprovedInlineShell,
    environment: [String: String],
    arguments: [String]? = nil, dependentOutput: Bool = false,
    validateLaunch: @MainActor @Sendable () throws -> Void,
  ) async throws -> String? {
    try await validateLaunch()
    do {
      return try executeReviewedInlineShell(
        usesLegacyDirectShell: approval.review.usesLegacyDirectShell,
        executableShellArguments: arguments ?? approval.review.executableShellArguments,
        environment: environment,
        dependentOutput: dependentOutput,
      ) {
        let source = try approval.authorizedSource()
        try Task.checkCancellation()
        return source
      }
    } catch let error as InlineShellLaunchFailure {
      throw error
    } catch {
      try Task.checkCancellation()
      if error is CancellationError { throw error }
      // Process errors may include output containing the approved source.
      throw InlineShellLaunchFailure.dispatch
    }
  }
}
