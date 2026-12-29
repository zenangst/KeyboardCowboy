import Commands
import Configuration
import CryptoKit
import SwiftUI

@Injectable
struct ShellReviewSheet: View {
  @Environment(EditorConfiguration.self) private var configuration
  @Environment(\.dismiss) private var dismiss
  @FocusState private var closeFocused: Bool
  @State private var updateFailed = false
  @State private var becameStale = false
  @State private var pendingRevocation: Bool?
  @State private var keepManualApproval = false
  @State private var keepKeyboardApproval = false

  let draft: EditorConfiguration.ShellReviewDraft

  private var isCurrent: Bool {
    configuration.detailRevision == draft.detailRevision && configuration.matches(draft.revision)
  }

  var content: some View {
    VStack(alignment: .leading, spacing: \.sectionGap) {
      ScrollView { reviewDetails }
        .frame(idealHeight: 500, maxHeight: 500)
      HStack {
        Spacer()
        Button("Close", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
          .focused($closeFocused)
      }
    }
    .padding(\.sheetInset)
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
    .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
      becameStale = true
    }
    .task {
      if await configuration.waitForShellApprovalChange(draft), !Task.isCancelled {
        becameStale = true
      }
    }
  }

  private var reviewDetails: some View {
    let isStale = becameStale || !isCurrent
    return VStack(alignment: .leading, spacing: \.sectionGap) {
      reviewIntroduction
      ScrollView([.horizontal, .vertical]) {
        Text(verbatim: draft.review.source)
          .font(.body.monospaced())
          .textSelection(.enabled)
          .padding(\.large)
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
        approvalStatus(keyboard: true)
        if draft.hasNarrowerKeyboardApproval {
          Text("The existing grant has a narrower scope. Approving the shortcut below expands its access.")
            .font(.caption)
        }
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
        VStack(alignment: .leading) {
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
        .textSelection(.enabled)
        approvalControls(keyboard: true)
          .disabled(isStale || updateFailed)
      } else if draft.keyboardFollowsEditorEdits {
        approvalStatus(keyboard: true)
        Text("There is no keyboard route available to approve for this command.")
          .font(.caption)
        Button("Revoke Keyboard Shortcut") { pendingRevocation = true }
          .disabled(isStale || updateFailed)
      }
      if draft.hasManualReview {
        approvalStatus(keyboard: false)
        Text("Manual route · this command only")
          .font(.caption)
          .foregroundStyle(.secondary)
        if draft.canFollowEditorEdits(keyboard: false) {
          Text(manualScope)
            .font(.caption)
        }
        approvalControls(keyboard: false)
          .disabled(isStale || updateFailed)
      }
      if isStale {
        Text("The command, keyboard layout, or approvals changed. Close and reopen this review to check again.")
          .foregroundStyle(.secondary)
      } else if updateFailed {
        Text("The approval change could not be confirmed. Close and reopen this review before trying again.")
          .foregroundStyle(.red)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private extension ShellReviewSheet {
  @ViewBuilder
  private func approvalStatus(keyboard: Bool) -> some View {
    let route = keyboard ? "Keyboard approval" : "Manual approval"
    let available = keyboard ? draft.keyboardRouteAvailable : draft.manualRouteAvailable
    let state = draft.approvalState(keyboard: keyboard)
    let label = switch state {
    case .notApproved: "Not approved"
    case .revisionOnly: draft.canFollowEditorEdits(keyboard: keyboard) ? "This revision only" : "Approved"
    case .followsEditorEdits: "Follows Editor text edits"
    case .staleOptIn: "Follows Editor text edits · Stale; execution blocked"
    }
    Text("\(route): \(label)")
      .font(.subheadline.weight(.medium))
    if !available, state == .revisionOnly || state == .followsEditorEdits {
      Text("Current approval is saved, but this route is blocked by the current configuration or approvals.")
        .font(.caption)
    }
  }

  @ViewBuilder
  private func approvalControls(keyboard: Bool) -> some View {
    let follows = keyboard ? $keepKeyboardApproval : $keepManualApproval
    let alreadyFollows = draft.approvalState(keyboard: keyboard) == .followsEditorEdits
    let canFollow = draft.canFollowEditorEdits(keyboard: keyboard)
    if canFollow {
      if !alreadyFollows {
        Toggle("Keep approval for future script-text edits made in this Editor", isOn: follows)
          .accessibilityLabel(
            keyboard ? "Keep keyboard approval for future Editor text edits" :
              "Keep manual approval for future Editor text edits",
          )
      }
      Text(
        """
        This allows arbitrary future script text saved in this Editor to keep approval for this route without a \
        separate review. The script can read files and run other programs with the app’s access.
        """,
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    } else if keyboard, draft.approvalState(keyboard: true) == .staleOptIn {
      Text("Revoke the stale opt-in before enrolling this shortcut again.")
        .font(.caption)
    }
    HStack {
      Button(keyboard ? "Revoke Keyboard Shortcut" : "Revoke Manual Approval") { pendingRevocation = keyboard }
      if alreadyFollows, canFollow {
        Button("Keep This Revision Only") { updateApproval(true, keyboard: keyboard) }
          .accessibilityLabel(keyboard ? "Keep keyboard approval for this revision only" :
            "Keep manual approval for this revision only")
      } else {
        Button(approvalButtonTitle(keyboard: keyboard)) {
          updateApproval(true, keyboard: keyboard, followsEditorEdits: canFollow && follows.wrappedValue)
        }
      }
    }
  }

  private func approvalButtonTitle(keyboard: Bool) -> LocalizedStringKey {
    if !keyboard { return "Approve Manual Run" }
    return draft.hasNarrowerKeyboardApproval ? "Approve Broader Keyboard Scope" : "Approve Keyboard Shortcut"
  }

  private var manualScope: String {
    switch draft.manualApplicationRule {
    case .all: "Workflow group scope: All applications"
    case let .allow(bundles): "Workflow group scope: Only \(bundles.joined(separator: ", "))"
    case let .disallow(bundles): "Workflow group scope: Except \(bundles.joined(separator: ", "))"
    case nil: "Workflow group scope could not be verified"
    }
  }

  private var reviewIntroduction: some View {
    Group {
      Text(reviewTitle)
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
        if draft.review.isInlineJXA {
          Text("Manual approval applies only to this JXA source. It grants no shell or keyboard access.")
          Text("It does not approve activation. JXA may request macOS Automation access to control apps.")
        } else {
          Text(
            """
            Standard approval applies only to this source. Approval does not run the script or approve configuration \
            activation.
            """,
          )
        }
        let variables = Command.ContextVariable.referenced(inShell: draft.review.source)
        if draft.canFollowEditorEdits(keyboard: false) || draft.canFollowEditorEdits(keyboard: true) {
          interpreterDescription(variables: variables.map(\.rawValue))
        }
        if !draft.review.isKeyboardAppleScript, !draft.review.isInlineJXA, !variables.isEmpty {
          Text(
            """
            Provides document values as environment variables: \
            \(variables.map(\.rawValue).sorted().joined(separator: ", "))
            """,
          )
        }
      }
    }
  }

  @ViewBuilder
  private func interpreterDescription(variables: [String]) -> some View {
    let source = draft.review.source
    let shebang = source.hasPrefix("#!") ? source.split(separator: "\n").first : nil
    let interpreter = shebang.map { String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
      ?? "Service’s $SHELL (defaults to /bin/zsh), with login and interactive flags"
    Text("Interpreter: \(interpreter)")
      .font(.caption)
    Text("Uses the Service’s environment and working directory, with standard shell environment defaults.")
      .font(.caption)
    if variables.isEmpty {
      Text("Host-provided document variables: None")
        .font(.caption)
    }
  }

  private var reviewTitle: String {
    if draft.review.shortcutID != nil { return "Review Shortcut Keyboard Access" }
    if draft.review.compiledAppleScript != nil { return "Review Compiled AppleScript" }
    if draft.review.isInlineJXA { return "Review Inline JavaScript for Automation (JXA)" }
    return draft.review.isKeyboardAppleScript ? "Review Inline AppleScript" : "Review Shell Script"
  }

  private var revocationDescription: String {
    guard pendingRevocation == true else {
      return """
      Remove manual approval and any permission to keep it through future Editor text edits for “\(draft.name)”.
      """
    }
    guard let impact = draft.keyboardRevocationPreview else {
      if draft.keyboardReview == nil {
        return "Remove the stored keyboard grant and Editor text-edit opt-in for “\(draft.name)”."
      }
      let binding = draft.keyboardReview?.binding
      let route = binding?.keys.map(\.display).joined(separator: " → ") ?? "this keyboard route"
      let scope = binding?.allowedBundles.isEmpty == false
        ? "Only \(binding?.allowedBundles.joined(separator: ", ") ?? "")"
        : "All applications"
      return """
      Remove the keyboard grant and any Editor text-edit opt-in for “\(draft.name)” · \(route) · \(scope). \
      Shared route impact could not be verified.
      """
    }

    let affected = impact.affectedRoutes.isEmpty
      ? "No other approved routes become inactive."
      : "Also becomes inactive: \(impact.affectedRoutes.joined(separator: "; "))."
    return """
    Remove the keyboard grant and any Editor text-edit opt-in for “\(draft.name)”.
    \(impact.route) · \(impact.scope). \(affected)
    """
  }

  private func updateApproval(_ approve: Bool, keyboard: Bool = false, followsEditorEdits: Bool = false) {
    guard !becameStale, !updateFailed else { return }

    do {
      try configuration.setShellApproval(
        approve, for: draft, keyboard: keyboard, followsEditorEdits: followsEditorEdits,
      )
      dismiss()
    } catch ConfigurationWriter.SaveError.conflict {
      becameStale = true
    } catch {
      updateFailed = true
    }
  }
}
