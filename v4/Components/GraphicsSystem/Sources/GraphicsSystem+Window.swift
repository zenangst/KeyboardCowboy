import CoreGraphics

public extension GraphicsSystem {
  struct CGWindow: Identifiable, Hashable {
    public let id: Int
    public let ownerName: String
    public let pid: pid_t
    public let rect: CGRect
    public let windowName: String

    init?(_ dictionary: [String: Any]) {
      guard let pid = dictionary[kCGWindowOwnerPID, pid_t.self],
            let id = dictionary[kCGWindowNumber, Int.self] else { return nil }

      self.id = id
      self.pid = pid
      windowName = dictionary[kCGWindowName, ""]
      ownerName = dictionary[kCGWindowOwnerName, ""]
      rect = Rect(dictionary[kCGWindowBounds, [String: Double]()]).toCGRect
    }
  }
}

private extension [String: Any] {
  subscript<T>(key: CFString, _: T.Type) -> T? {
    self[key as String] as? T
  }

  subscript<T>(key: CFString, default: T) -> T {
    (self[key as String] as? T) ?? `default`
  }
}

private struct Rect: Hashable {
  let x: Double
  let y: Double
  let width: Double
  let height: Double

  var toCGRect: CGRect {
    CGRect(x: x, y: y, width: width, height: height)
  }

  init(_ dictionary: [String: Double]) {
    x = dictionary["X", default: 0.0]
    y = dictionary["Y", default: 0.0]
    width = dictionary["Width", default: 0.0]
    height = dictionary["Height", default: 0.0]
  }

  init(_ rect: CGRect) {
    x = rect.origin.x
    y = rect.origin.y
    width = rect.size.width
    height = rect.size.height
  }
}
