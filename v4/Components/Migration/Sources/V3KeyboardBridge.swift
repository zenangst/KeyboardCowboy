import Commands

/// Recognize literal kc invocations only. A match grants neither ownership nor permission to run.
public enum V3KeyboardBridge: Sendable {
  case open(String), dismiss, focus(Command.WindowFocus.Kind)
  case next, previous, back, desktop(Int), move(Int)

  private static let literals: [String: Self] = [
    "system.notifications.dismiss": .dismiss,
    "space.next --wrap": .next,
    "space.previous --wrap": .previous,
    "space.back": .back,
    "window.focus.left": .focus(.moveFocusToNextWindowOnLeft),
    "window.focus.right": .focus(.moveFocusToNextWindowOnRight),
    "window.focus.up": .focus(.moveFocusToNextWindowUpwards),
    "window.focus.down": .focus(.moveFocusToNextWindowDownwards),
    "window.focus.next-in-app": .focus(.moveFocusToNextWindowFront),
    "window.focus.previous-in-app": .focus(.moveFocusToPreviousWindowFront),
    "window.focus.next-in-space": .focus(.moveFocusToNextWindowGlobal),
    "window.focus.previous-in-space": .focus(.moveFocusToPreviousWindowGlobal),
    "window.focus.cycle-stack": .focus(.moveFocusToNextWindowInStack),
    "window.focus.previous-in-stack": .focus(.moveFocusToPreviousWindowInStack),
  ]

  public init?(source: String) {
    let prefix = "#!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run "
    guard source.hasPrefix(prefix) else { return nil }

    let command = String(source.dropFirst(prefix.count))
    if let literal = Self.literals[command] {
      self = literal
      return
    }
    let parts = command.split(separator: " ")
    if parts.count == 3, command == "open.app \(parts[1]) --switch-space" {
      self = .open(String(parts[1]))
      return
    }
    guard parts.count == 2, let number = Int(parts[1]), number > 0 else { return nil }

    switch command {
    case "space.desktop \(number)": self = .desktop(number)
    case "window.move.to-desktop \(number)": self = .move(number)
    default: return nil
    }
  }
}
