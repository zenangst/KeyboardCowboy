import SwiftUI

enum EditorCommandApprovalStatus {
  case notRequired, unavailable, checking, unknown, disabled
  case manualRequired, manualApproved, keyboardRequired, keyboardApproved

  static func resolve(_ status: CommandApprovalProbe.Status?, isActive: Bool) -> [Self] {
    guard let status else { return [.unavailable] }

    var result: [Self] = []
    if let keyboard = status.keyboard, isActive || keyboard {
      result.append(keyboard ? .keyboardApproved : .keyboardRequired)
    }
    if let manual = status.manual, isActive || manual {
      result.append(manual ? .manualApproved : .manualRequired)
    }
    return result.isEmpty ? [.disabled] : result
  }

  static func action(for statuses: [Self]) -> LocalizedStringKey? {
    if statuses.contains(.keyboardRequired) ||
      (!statuses.contains(.keyboardApproved) && statuses.contains(.manualRequired)) { return "Review Permissions…" }
    if statuses.contains(.manualApproved) || statuses.contains(.keyboardApproved) || statuses.contains(.disabled) {
      return "Manage Permissions…"
    }
    if statuses.contains(.unknown) { return "Check Permissions…" }
    return nil
  }

  var label: LocalizedStringKey {
    switch self {
    case .notRequired: "Approval not required"
    case .unavailable: "Approval unavailable"
    case .checking: "Checking approvals…"
    case .unknown: "Approval status could not be verified"
    case .disabled: "Approval not required while disabled"
    case .manualRequired: "Manual run: Not approved"
    case .manualApproved: "Manual run: Approved"
    case .keyboardRequired: "Keyboard shortcut: Not approved"
    case .keyboardApproved: "Keyboard shortcut: Approved"
    }
  }
}

@Injectable
struct ShellReviewButton: View {
  let statuses: [EditorCommandApprovalStatus]
  let commandName: String
  let review: () -> Void

  var content: some View {
    VStack(alignment: .leading, spacing: \.compact) {
      ForEach(statuses, id: \.self) { status in
        Text(status.label)
          .font(.caption)
          .accessibilityLabel(Text("Command approval status: \(Text(status.label))"))
      }
      if let action = EditorCommandApprovalStatus.action(for: statuses) {
        Button(action, action: review)
          .buttonStyle(.link)
          .accessibilityLabel(Text("\(Text(action)) for \(commandName)"))
      }
    }
  }
}
