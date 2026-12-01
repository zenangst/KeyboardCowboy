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
  }

  enum CycleAction: Equatable, Sendable {
    case nextInStack, previousInStack, nextInSpace, previousInSpace
  }
}
