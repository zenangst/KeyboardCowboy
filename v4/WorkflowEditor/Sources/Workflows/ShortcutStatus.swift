enum ShortcutStatus {
  case readOnly, unavailableShortcut, unavailableSequence, pendingReview

  var message: String {
    switch self {
    case .readOnly: "Keyboard mode shortcuts are read-only."
    case .unavailableShortcut: "This shortcut is unavailable in the saved configuration."
    case .unavailableSequence: "This chord chain is unavailable in the saved configuration."
    case .pendingReview: "Pending activation review."
    }
  }
}
