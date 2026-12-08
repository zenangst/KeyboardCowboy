import Foundation

public extension Command.WindowFocus {
  enum Kind: String, CaseIterable, Codable, Sendable {
    case moveFocusToNextWindowOnLeft
    case moveFocusToNextWindowOnRight
    case moveFocusToNextWindowUpwards
    case moveFocusToNextWindowDownwards
    case moveFocusToNextWindowUpperLeftQuarter
    case moveFocusToNextWindowUpperRightQuarter
    case moveFocusToNextWindowLowerLeftQuarter
    case moveFocusToNextWindowLowerRightQuarter
    case moveFocusToNextWindowCenter
    case moveFocusToNextWindowFront
    case moveFocusToPreviousWindowFront
    case moveFocusToNextWindow
    case moveFocusToPreviousWindow
    case moveFocusToNextWindowGlobal
    case moveFocusToPreviousWindowGlobal
    case moveFocusToNextWindowInStack = "cycleWindowStack"
    case moveFocusToPreviousWindowInStack

    /// The cycle actions currently supported by the live workflow dispatcher.
    public var cycleAction: CycleAction? {
      switch self {
      case .moveFocusToNextWindowInStack: .nextInStack
      case .moveFocusToPreviousWindowInStack: .previousInStack
      case .moveFocusToNextWindowGlobal: .nextInSpace
      case .moveFocusToPreviousWindowGlobal: .previousInSpace
      default: nil
      }
    }

    public var isSupportedManually: Bool {
      switch self {
      case .moveFocusToNextWindow, .moveFocusToPreviousWindow: false // Stage Manager
      default: true
      }
    }

    public var focusLabel: LocalizedStringResource {
      switch self {
      case .moveFocusToNextWindowOnLeft: "Focus Window to the Left"
      case .moveFocusToNextWindowOnRight: "Focus Window to the Right"
      case .moveFocusToNextWindowUpwards: "Focus Window Above"
      case .moveFocusToNextWindowDownwards: "Focus Window Below"
      case .moveFocusToNextWindowUpperLeftQuarter: "Focus Window in the Top Left Quarter"
      case .moveFocusToNextWindowUpperRightQuarter: "Focus Window in the Top Right Quarter"
      case .moveFocusToNextWindowLowerLeftQuarter: "Focus Window in the Bottom Left Quarter"
      case .moveFocusToNextWindowLowerRightQuarter: "Focus Window in the Bottom Right Quarter"
      case .moveFocusToNextWindowCenter: "Focus Window in the Center"
      case .moveFocusToNextWindowFront: "Next Window of Active App"
      case .moveFocusToPreviousWindowFront: "Previous Window of Active App"
      case .moveFocusToNextWindow: "Next Window in Stage Manager (Unsupported)"
      case .moveFocusToPreviousWindow: "Previous Window in Stage Manager (Unsupported)"
      case .moveFocusToNextWindowGlobal: "Next Window in Space"
      case .moveFocusToPreviousWindowGlobal: "Previous Window in Space"
      case .moveFocusToNextWindowInStack: "Next Window in Stack"
      case .moveFocusToPreviousWindowInStack: "Previous Window in Stack"
      }
    }
  }

  enum CycleAction: Equatable, Sendable {
    case nextInStack, previousInStack, nextInSpace, previousInSpace
  }
}
