import CoreGraphics

public enum GraphicsSystem {}

public extension GraphicsSystem {
  struct CGEvent {
    public let keyCode: Int64
    public let type: CGEventType
    public let isRepeat: Bool

    public init(_ event: CoreGraphics::CGEvent) {
      keyCode = event.getIntegerValueField(.keyboardEventKeycode)
      type = event.type
      isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) == 1
    }
  }
}
