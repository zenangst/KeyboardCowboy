import ApplicationServices
import Foundation

extension AccessibilitySystem.NativeTransport {
  /// Type IDs are checked before every Foundation/Core Foundation conversion.
  static func decode(_ value: CFTypeRef?, operation name: String) throws -> AccessibilitySystem.ReadValue {
    guard let value else { throw AccessibilitySystem.Failure(.malformedValue, operation: name) }

    switch CFGetTypeID(value) {
    case CFBooleanGetTypeID():
      return .bool(CFEqual(value, kCFBooleanTrue))
    case AXUIElementGetTypeID():
      return .element(AccessibilitySystem.Handle(native: (value as! AXUIElement))) // swiftlint:disable:this force_cast
    case AXValueGetTypeID():
      return try decodeGeometry(value as! AXValue, operation: name) // swiftlint:disable:this force_cast
    case CFStringGetTypeID():
      guard let string = value as? String else { throw malformed(name) }

      return .string(string)
    case CFURLGetTypeID():
      guard let url = value as? URL else { throw malformed(name) }

      return .url(url)
    case CFArrayGetTypeID():
      return try decodeElements(value, operation: name)
    default:
      throw malformed(name)
    }
  }

  private static func decodeGeometry(
    _ geometry: AXValue,
    operation name: String,
  ) throws -> AccessibilitySystem.ReadValue {
    switch AXValueGetType(geometry) {
    case .cgPoint:
      var point = CGPoint.zero
      guard AXValueGetValue(geometry, .cgPoint, &point), point.x.isFinite, point.y.isFinite else { break }

      return .point(point)
    case .cgSize:
      var size = CGSize.zero
      let valid = AXValueGetValue(geometry, .cgSize, &size) &&
        size.width.isFinite && size.height.isFinite && size.width >= 0 && size.height >= 0
      guard valid else { break }

      return .size(size)
    case .cfRange:
      var range = CFRange()
      let valid = AXValueGetValue(geometry, .cfRange, &range) && range.location >= 0 && range.location != NSNotFound &&
        range.length >= 0 && range.length <= Int.max - range.location
      guard valid else { break }

      return .range(NSRange(location: range.location, length: range.length))
    case .cgRect:
      var rect = CGRect.zero
      let valid = AXValueGetValue(geometry, .cgRect, &rect) && rect.origin.x.isFinite && rect.origin.y.isFinite &&
        rect.size.width.isFinite && rect.size.height.isFinite && rect.size.width >= 0 && rect.size.height >= 0 &&
        rect.maxX.isFinite && rect.maxY.isFinite
      guard valid else { break }

      return .rect(rect)
    default:
      break
    }
    throw malformed(name)
  }

  private static func decodeElements(
    _ value: CFTypeRef,
    operation name: String,
  ) throws -> AccessibilitySystem.ReadValue {
    guard let values = value as? [CFTypeRef] else { throw malformed(name) }

    let handles = try values.map { value -> AccessibilitySystem.Handle in
      guard CFGetTypeID(value) == AXUIElementGetTypeID() else { throw malformed(name) }

      // Swift cannot conditionally cast an opaque CF type; the type ID check validates this cast.
      return AccessibilitySystem.Handle(native: (value as! AXUIElement)) // swiftlint:disable:this force_cast
    }
    return .elements(handles)
  }

  private static func malformed(_ operation: String) -> AccessibilitySystem.Failure {
    AccessibilitySystem.Failure(.malformedValue, operation: operation)
  }
}
