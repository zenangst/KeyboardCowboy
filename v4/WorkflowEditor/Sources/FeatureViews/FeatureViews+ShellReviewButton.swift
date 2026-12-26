import Configuration
import SwiftUI

enum EditorCommandApprovalStatus: Hashable {
  case notRequired, disabled, unavailable, manualRequired, manualApproved, keyboardRequired, keyboardApproved

  struct Context {
    let isReviewable: Bool
    var isActive = true
    var isUnsupported = false
    var hasReview = true
    var hasManualReview = true
    var hasKeyboardReview = false
    var isKeyboardApproved = false
    var isManuallyApproved = false
  }

  static func resolve(_ context: Context) -> [Self] {
    guard context.isReviewable else { return [context.isUnsupported ? .unavailable : .notRequired] }
    guard context.hasReview else { return [context.isActive ? .unavailable : .disabled] }

    var statuses: [Self] = []
    if context.hasKeyboardReview, context.isActive || context.isKeyboardApproved {
      statuses.append(context.isKeyboardApproved ? .keyboardApproved : .keyboardRequired)
    }
    if context.hasManualReview, context.isActive || context.isManuallyApproved {
      statuses.append(context.isManuallyApproved ? .manualApproved : .manualRequired)
    }
    return statuses.isEmpty ? [.disabled] : statuses
  }

  var label: LocalizedStringKey {
    switch self {
    case .notRequired: "Approval not required"
    case .disabled: "Approval not required while disabled"
    case .unavailable: "Approval unavailable"
    case .manualRequired: "Manual run: Not approved"
    case .keyboardRequired: "Keyboard shortcut: Not approved"
    case .manualApproved: "Manual run: Approved"
    case .keyboardApproved: "Keyboard shortcut: Approved"
    }
  }
}

@Injectable
struct ShellReviewButton: View {
  @Environment(EditorConfiguration.self) private var configuration

  let revision: EditorConfiguration.RenameDraft?
  let command: ConfigurationDocument.CommandRow
  let isReviewable: Bool
  let isActive: Bool
  let review: () -> Void

  var content: some View {
    let draft = isReviewable ? revision.flatMap {
      configuration.shellReviewDraft($0, commandID: command.id, includeKeyboardDetails: false)
    } : nil
    let isUnsupported: Bool = switch command.content {
    case .unsupported, .invalid, .unresolvedCommandLine, .selectionProducer, .outputJXA: true
    default: command.hasConflictingIdentity
    }
    let statuses = EditorCommandApprovalStatus.resolve(.init(
      isReviewable: isReviewable,
      isActive: isActive,
      isUnsupported: isUnsupported,
      hasReview: draft != nil,
      hasManualReview: draft?.hasManualReview == true,
      hasKeyboardReview: draft?.keyboardReview != nil,
      isKeyboardApproved: draft?.isKeyboardApproved == true,
      isManuallyApproved: draft?.isManuallyApproved == true,
    ))

    VStack(alignment: .leading, spacing: \.compact) {
      ForEach(statuses, id: \.self) { status in
        Text(status.label)
          .font(.caption)
          .accessibilityLabel(Text("Command approval status: \(status.label)"))
      }
      if draft != nil {
        let title = statuses.contains(.manualRequired) || statuses.contains(.keyboardRequired)
          ? "Review Permissions…" : "Manage Permissions…"
        Button(title, action: review)
          .buttonStyle(.link)
          .accessibilityLabel("\(title) for \(command.editorDisplayName)")
      }
    }
  }
}
