import Commands
import Configuration
import CryptoKit
import SwiftUI

@Injectable
struct ShellReviewButton: View {
  @Environment(EditorConfiguration.self) private var configuration
  @State private var draft: EditorConfiguration.ShellReviewDraft?
  @State private var reviewUnavailable = false

  let revision: EditorConfiguration.RenameDraft
  let command: ConfigurationDocument.CommandRow

  var content: some View {
    let language = command.editableRunShortcut != nil ? "Shortcut Keyboard Access" :
      (command.originalInlineAppleScript != nil || command
        .reviewedAppleScriptFile != nil ? "AppleScript" : "Shell Script")
    Button("Review \(language)…") {
      draft = configuration.shellReviewDraft(revision, commandID: command.id)
      reviewUnavailable = draft == nil
    }
    .accessibilityLabel("Review \(language) for \(command.name)")
    .sheet(item: $draft) { draft in
      ShellReviewSheet(draft: draft)
    }
    .alert("Review Unavailable", isPresented: $reviewUnavailable) {} message: {
      Text("This saved command does not have an eligible review.")
    }
  }
}

@Injectable
private struct ShellReviewSheet: View {
  @Environment(EditorConfiguration.self) private var configuration
  @Environment(\.dismiss) private var dismiss
  @FocusState private var closeFocused: Bool
  @State private var updateFailed = false
  @State private var becameStale = false
  @State private var pendingRevocation: Bool?

  let draft: EditorConfiguration.ShellReviewDraft

  var content: some View {
    let isCurrent = configuration.matches(draft.revision)
    let isStale = becameStale || !isCurrent
    VStack(alignment: .leading, spacing: 12) {
      Text(
        draft.review.shortcutID != nil ? "Review Shortcut Keyboard Access" :
          (draft.review.compiledAppleScript != nil ? "Review Compiled AppleScript" : draft.review
            .isKeyboardAppleScript ? "Review Inline AppleScript" : "Review Shell Script"),
      )
      .font(.headline)
      .accessibilityHeading(.h1)
      Text(draft.name).font(.subheadline)
      if draft.review.shortcutID != nil {
        Text(
          """
          Allows automatic execution of the Apple Shortcut with this UUID. Check its actions in Shortcuts first. \
          Changes to its contents under the same UUID do not require a new review.
          """,
        )
      } else if let snapshot = draft.review.compiledAppleScript {
        Text(
          """
          Compiled script. Source is not shown. Verify the file and SHA-256 before approving. Runs use these exact \
          bytes without a script location.
          """,
        )
        Text(verbatim: SHA256.hash(data: snapshot.bytes).map { String(format: "%02x", $0) }.joined())
          .font(.caption.monospaced())
          .textSelection(.enabled)
      } else if draft.review.executableShellArguments != nil || draft.review.usesLegacyDirectShell {
        Text(
          """
          Launches the executable paths below directly with literal arguments. Changes to an executable at the same \
          path do not require a new review.
          """,
        )
      } else {
        Text("Approval applies only to this source. It does not run the script or approve configuration activation.")
        let variables = Command.ContextVariable.referenced(inShell: draft.review.source)
        if !draft.review.isKeyboardAppleScript, !variables.isEmpty {
          Text(
            """
            Provides document values as environment variables: \
            \(variables.map(\.rawValue).sorted().joined(separator: ", "))
            """,
          )
        }
      }
      ScrollView([.horizontal, .vertical]) {
        Text(verbatim: draft.review.source)
          .font(.body.monospaced())
          .textSelection(.enabled)
          .padding(8)
      }
      .frame(height: draft.keyboardReview?.copyHandoff == nil ? 240 : 100)
      .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
      if let binding = draft.keyboardReview?.binding, !binding.keys.isEmpty {
        if let handoff = draft.keyboardReview?.copyHandoff {
          Text(
            """
            Keyboard approval covers both commands. After ⌘C copies the selection, the shortcut waits \
            \(handoff.copy.meta.delay ?? 0) ms and passes the first command’s number to the command below. The helper \
            can read your clipboard.
            """,
          )
          ScrollView([.horizontal, .vertical]) {
            Text(verbatim: handoff.finalSource).font(.body.monospaced()).textSelection(.enabled)
          }
          .frame(height: 50)
        }
        Text(
          draft
            .hasNarrowerKeyboardApproval ?
            "Already approved outside the guarded apps below. Approval expands access to them." :
            (draft.isKeyboardApproved ? "Keyboard approval: Approved" : "Keyboard approval: Not approved"),
        )
        .font(.subheadline.weight(.medium))
        Text("Keyboard shortcut: \(binding.keys.map(\.display).joined(separator: " → "))")
        if draft.keyboardReview?.compiledAppleScript != nil {
          Text(
            """
            Keyboard approval allows automatic execution once per press, independently of manual approval. Changing \
            the file invalidates approval.
            """,
          )
          .font(.caption)
          if let leaves = draft.keyboardReview?.reservedLeaves, !leaves.isEmpty {
            Text(
              """
              Each ending (\(leaves.map(\.display).joined(separator: ", "))) requires separate approval. Revoking or \
              changing any file blocks all these endings.
              """,
            )
            .font(.caption)
          }
        }
        if let delay = binding.prefixHoldMilliseconds {
          Text(
            """
            Hold the first key for at least \(delay) ms and keep it down through the second key. Runs once under an \
            independently approved prefix.
            """,
          )
          .font(.caption)
        } else if binding.isolatedShellContinuations != nil {
          Text(
            """
            Consumes the first key combination in this app even if you stop there. Only this script can complete the \
            sequence. Other mapped endings are suppressed. Runs once.
            """,
          )
          .font(.caption)
        } else if binding.claimsSharedPrefix == true {
          Text(
            """
            Runs once when you complete the sequence. Holding the final key won’t repeat the action. The prefix must \
            already be active.
            """,
          )
          .font(.caption)
        } else if draft.review.shortcutID != nil, binding.keys.count == 2 {
          Text(
            """
            Approving all \(draft.review.reservedLeaves.count) Shortcuts in this sequence consumes the first key \
            combination in every app, even if you stop there. Release Shift before the next key. Runs once. Revoking \
            any branch disables the whole sequence.
            """,
          )
          .font(.caption)
        } else if draft.review.shortcutID != nil {
          Text(
            "Consumes this function key in all applications and runs once per press. Media controls are not remapped.",
          )
          .font(.caption)
        }
        ScrollView {
          Text(
            verbatim: binding.allowedBundles
              .isEmpty ? "All applications" : "Only: \(binding.allowedBundles.joined(separator: ", "))",
          )
          if let excluded = binding.excludedBundleIdentifiers {
            Text(verbatim: "Except: \(excluded.joined(separator: ", "))")
          }
          if let prefixes = binding.scopedScriptPrefixes {
            ForEach(prefixes.keys.sorted(), id: \.self) { bundle in
              Text(verbatim: "\(bundle): standalone only, not after \(prefixes[bundle]?.display ?? "")")
            }
          }
        }
        .frame(maxHeight: 84)
        .textSelection(.enabled)
        HStack {
          Button("Revoke Keyboard Shortcut") { pendingRevocation = true }
          Button("Approve Keyboard Shortcut") { updateApproval(true, keyboard: true) }
        }
        .disabled(isStale || updateFailed)
      }
      if draft.review.binding == nil {
        Text(draft.isManuallyApproved ? "Manual approval: Approved" : "Manual approval: Not approved")
          .font(.subheadline.weight(.medium))
        Text("Manual route · this command only")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      if isStale {
        Text("The configuration changed. Close and reopen this review to see the current saved command.")
          .foregroundStyle(.secondary)
      } else if updateFailed {
        Text("The approval change could not be confirmed. Close and reopen this review before trying again.")
          .foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Close", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
          .focused($closeFocused)
        if draft.review.binding == nil {
          Button("Revoke Manual Approval") { pendingRevocation = false }
            .disabled(isStale || updateFailed)
          Button("Approve Manual Run") { updateApproval(true) }
            .disabled(isStale || updateFailed)
        }
      }
    }
    .padding(20)
    .frame(width: 560)
    .defaultFocus($closeFocused, true)
    .confirmationDialog(
      "Revoke \(pendingRevocation == true ? "Keyboard Shortcut" : "Manual Run") Grant?",
      isPresented: Binding(get: { pendingRevocation != nil }, set: { if !$0 { pendingRevocation = nil } }),
      titleVisibility: .visible,
    ) {
      Button("Revoke Grant", role: .destructive) {
        guard let keyboard = pendingRevocation else { return }

        pendingRevocation = nil
        updateApproval(false, keyboard: keyboard)
      }
      Button("Cancel", role: .cancel) { pendingRevocation = nil }
    } message: {
      Text(revocationDescription)
    }
    .onChange(of: isCurrent) { _, isCurrent in
      if !isCurrent { becameStale = true }
    }
  }

  private var revocationDescription: String {
    guard pendingRevocation == true else {
      return """
      Command “\(draft.name)” · Manual run · manual invocation only. Keyboard grants and configuration activation \
      are unchanged.
      """
    }
    guard let impact = draft.keyboardRevocationPreview else {
      let binding = draft.keyboardReview?.binding
      let route = binding?.keys.map(\.display).joined(separator: " → ") ?? "this keyboard route"
      let scope = binding?.allowedBundles.isEmpty == false
        ? "Only \(binding?.allowedBundles.joined(separator: ", ") ?? "")"
        : "All applications"
      return """
      Remove the keyboard grant for command “\(draft.name)” · \(route) · \(scope). Shared route impact could not be \
      verified.
      """
    }

    let affected = impact.affectedRoutes.isEmpty
      ? "No other approved routes become inactive."
      : "Also becomes inactive: \(impact.affectedRoutes.joined(separator: "; "))."
    return "Command “\(draft.name)” · \(impact.route) · \(impact.scope). \(affected)"
  }

  private func updateApproval(_ approve: Bool, keyboard: Bool = false) {
    guard !becameStale, !updateFailed else { return }

    do {
      try configuration.setShellApproval(approve, for: draft, keyboard: keyboard)
      dismiss()
    } catch ConfigurationWriter.SaveError.conflict {
      becameStale = true
    } catch {
      updateFailed = true
    }
  }
}
