import CryptoKit
import Foundation

extension ConfigurationFile {
  func allowsDirectInvocation(_ workflow: ConfigurationDocument.Workflow) -> Bool {
    guard workflow.requiresTriggerForRun == true else { return true }
    guard let reviewed = workflow.manualInvocationReviewDigest, let revision = try? manualInvocationRevision()
    else { return false }

    return Self.manualInvocationDigest(for: workflow.id, revision: revision) == reviewed
  }

  mutating func discardStaleManualInvocationReviews() throws {
    guard configurations.lazy
      .flatMap(\.groups)
      .flatMap(\.workflows)
      .contains(where: { $0.manualInvocationReviewDigest != nil }) else { return }

    let revision = try manualInvocationRevision()
    updateManualInvocationReviews { row in
      let valid = row.manualInvocationReviewDigest == Self.manualInvocationDigest(for: row.id, revision: revision)
      return valid ? row.manualInvocationReviewDigest : nil
    }
  }

  fileprivate func manualInvocationRevision() throws -> Data {
    var reviewed = withoutManualInvocationReviews()
    reviewed.inlineShellPublication = nil
    return Data(SHA256.hash(data: try reviewed.encoded()))
  }

  // Binding edits must compare execution with the same authority on both sides of the edit.
  func withoutManualInvocationReviews() -> Self {
    var file = self
    file.updateManualInvocationReviews { _ in nil }
    return file
  }

  fileprivate static func manualInvocationDigest(for id: String, revision: Data) -> Data {
    Data(SHA256.hash(data: revision + Data(id.utf8)))
  }

  private mutating func updateManualInvocationReviews(_ update: (ConfigurationDocument.Workflow) -> Data?) {
    for c in configurations.indices {
      for g in configurations[c].groups.indices {
        for w in configurations[c].groups[g].workflows.indices {
          let row = configurations[c].groups[g].workflows[w]
          guard row.manualInvocationReviewDigest != nil else { continue }

          configurations[c].groups[g].workflows[w].manualInvocationReviewDigest = update(row)
        }
      }
    }
  }
}

public extension ConfigurationFile {
  func canReviewManualInvocation(of id: String) -> Bool {
    guard schemaVersion == Self.nativeVersion, let row = try? workflowForRun(id, throughTrigger: true),
          row.requiresTriggerForRun == true, row.preventsManualExecution != true, !allowsDirectInvocation(row)
    else { return false }

    return executionSupport(for: row).isRunnable
  }

  func canRevokeManualInvocation(at address: ConfigurationWriter.WorkflowAddress) -> Bool {
    guard schemaVersion == Self.nativeVersion, let row = try? workflow(at: address),
          row.requiresTriggerForRun == true else { return false }

    return allowsDirectInvocation(row)
  }
}

public extension ConfigurationWriter {
  /// Call only after separate, explicit manual-run review of this exact snapshot.
  /// The normal revision-checked save still applies; no effect approval is issued here.
  @concurrent static func prepareManualInvocationOptIn(
    in snapshot: ConfigurationDocument, workflow address: WorkflowAddress,
  ) async throws -> Edit {
    guard let file = snapshot.file, file.canReviewManualInvocation(of: address.workflowID),
          let row = try? file.workflow(at: address)
    else { throw SaveError.unsupportedSource }

    let digest = try ConfigurationFile.manualInvocationDigest(for: row.id, revision: file.manualInvocationRevision())
    return try await prepareEdit(in: snapshot) { edited in
      try edited.editWorkflow(at: address) { $0.manualInvocationReviewDigest = digest }
    }
  }

  @concurrent static func prepareManualInvocationRevocation(
    in snapshot: ConfigurationDocument, workflow address: WorkflowAddress,
  ) async throws -> Edit {
    guard var file = snapshot.file, file.canRevokeManualInvocation(at: address), isEditable(snapshot)
    else { throw SaveError.unsupportedSource }

    // Unlike a general edit, revocation leaves even stale peer decisions untouched.
    try file.editWorkflow(at: address) { $0.manualInvocationReviewDigest = nil }
    // A no-carry save must not recreate an older byte-bound script approval revision.
    file.inlineShellPublication = UUID()
    return try Edit(source: snapshot.source, document: ConfigurationReader.parse(file.encoded()))
  }
}
