import ApplicationServices
import Foundation

extension AccessibilitySystem {
  struct NativeTransport: Transport {
    func application(_ pid: Int32) -> Handle {
      Handle(native: AXUIElementCreateApplication(pid))
    }

    func processIdentifier(of handle: Handle) throws -> pid_t {
      let operation = "AXUIElementGetPid"
      guard let native = handle.native else { throw Failure(.invalidElement, operation: operation) }

      var pid: pid_t = 0
      let status = AXUIElementGetPid(native, &pid)
      guard status == .success, pid > 0 else {
        throw Failure(.invalidElement, operation: operation, rawAXStatus: status.rawValue)
      }

      return pid
    }

    func focusedElement() throws -> Handle {
      let name = kAXFocusedUIElementAttribute
      let system = AXUIElementCreateSystemWide()
      var value: CFTypeRef?
      try check(AXUIElementCopyAttributeValue(system, name as CFString, &value), operation: name)
      guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
        throw Failure(.malformedValue, operation: name)
      }

      return Handle(native: (value as! AXUIElement)) // swiftlint:disable:this force_cast
    }

    func element(at point: CGPoint) throws -> Handle {
      let operation = "elementAtPosition"
      let x = Float(point.x)
      let y = Float(point.y)
      guard x.isFinite, y.isFinite else {
        throw Failure(.invalidConfiguration, operation: operation)
      }

      var element: AXUIElement?
      try check(
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), x, y, &element),
        operation: operation
      )
      guard let element else { throw Failure(.malformedValue, operation: operation) }

      return Handle(native: element)
    }

    func setTimeout(_ seconds: Float, on handle: Handle) throws {
      guard let native = handle.native else {
        throw Failure(.invalidElement, operation: "setMessagingTimeout")
      }

      try check(AXUIElementSetMessagingTimeout(native, seconds), operation: "setMessagingTimeout")
    }

    func read(_ name: String, from handle: Handle) throws -> ReadValue {
      guard let native = handle.native else {
        throw Failure(.invalidElement, operation: name)
      }

      var value: CFTypeRef?
      try check(AXUIElementCopyAttributeValue(native, name as CFString, &value), operation: name)
      return try Self.decode(value, operation: name)
    }

    func roleAnd(_ name: String, of handle: Handle) throws -> (Role, ReadValue)? {
      guard let native = handle.native else { throw Failure(.invalidElement, operation: "sidebarRow") }

      var values: CFArray?
      let status = AXUIElementCopyMultipleAttributeValues(
        native,
        [kAXRoleAttribute, name] as CFArray,
        .stopOnError,
        &values
      )
      if status == .notImplemented || status == .illegalArgument { return nil }
      try check(status, operation: "sidebarRow")
      guard let pair = values as? [CFTypeRef], pair.count == 2 else {
        throw Failure(.malformedValue, operation: "sidebarRow")
      }

      return try (
        Attribute<Role>.role.decode(Self.decode(pair[0], operation: kAXRoleAttribute)),
        Self.decode(pair[1], operation: name)
      )
    }

    func readWithChildren(_ name: String, from handle: Handle) throws -> (ReadValue?, [Handle])? {
      guard let native = handle.native else { throw Failure(.invalidElement, operation: name) }

      var values: CFArray?
      let status = AXUIElementCopyMultipleAttributeValues(native, [name, kAXChildrenAttribute] as CFArray, [], &values)
      if status == .notImplemented { return nil }
      try check(status, operation: "scanAttributes")
      guard let pair = values as? [CFTypeRef], pair.count == 2 else { throw Failure(
        .malformedValue,
        operation: "scanAttributes"
      ) }

      return try decodePair(pair[0], pair[1], name: name)
    }

    func decodePair(_ attribute: CFTypeRef, _ children: CFTypeRef, name: String) throws -> (ReadValue?, [Handle]) {
      func optional(_ value: CFTypeRef, _ key: String) throws -> ReadValue? {
        if CFGetTypeID(value) == CFNullGetTypeID() { return nil }
        if CFGetTypeID(value) == AXValueGetTypeID() {
          let boxed = value as! AXValue // swiftlint:disable:this force_cast
          if AXValueGetType(boxed) == .axError {
            var error = AXError.failure
            guard AXValueGetValue(boxed, .axError, &error), error != .success else { throw Failure(
              .malformedValue,
              operation: key
            ) }

            if error == .noValue || error == .attributeUnsupported { return nil }
            try check(error, operation: key)
          }
        }
        return try Self.decode(value, operation: key)
      }
      let label = try optional(attribute, name)
      guard let list = try optional(children, kAXChildrenAttribute) else { return (label, []) }
      guard case let .elements(handles) = list else { throw Failure(.malformedValue, operation: kAXChildrenAttribute) }

      return (label, handles)
    }

    func isSettable(_ name: String, on handle: Handle) throws -> Bool {
      guard let native = handle.native else { throw Failure(.invalidElement, operation: name) }

      var settable = DarwinBoolean(false)
      try check(AXUIElementIsAttributeSettable(native, name as CFString, &settable), operation: name)
      return settable.boolValue
    }

    func readElements(_ name: String, from handle: Handle, limit: Int) throws -> [Handle] {
      guard let native = handle.native else { throw Failure(.invalidElement, operation: name) }

      var values: CFArray?
      // Ask for one extra element so an incomplete list cannot look unique.
      try check(AXUIElementCopyAttributeValues(native, name as CFString, 0, limit + 1, &values), operation: name)
      guard let values else { throw Failure(.malformedValue, operation: name) }
      guard CFArrayGetCount(values) <= limit else { throw Failure(.traversalLimitReached, operation: name) }
      guard case .elements(let elements) = try Self.decode(values, operation: name) else {
        throw Failure(.malformedValue, operation: name)
      }

      return elements
    }

    func bounds(for range: NSRange, from handle: Handle) throws -> CGRect {
      let name = kAXBoundsForRangeParameterizedAttribute
      guard range.location >= 0, range.location != NSNotFound, range.length >= 0,
            range.length <= Int.max - range.location else {
        throw Failure(.invalidConfiguration, operation: name)
      }
      guard let native = handle.native else { throw Failure(.invalidElement, operation: name) }

      var parameter = CFRange(location: range.location, length: range.length)
      guard let argument = AXValueCreate(.cfRange, &parameter) else {
        throw Failure(.malformedValue, operation: name)
      }

      var value: CFTypeRef?
      try check(AXUIElementCopyParameterizedAttributeValue(native, name as CFString, argument, &value), operation: name)
      guard case .rect(let rect) = try Self.decode(value, operation: name) else {
        throw Failure(.malformedValue, operation: name)
      }

      return rect
    }

    func actionNames(on handle: Handle) throws -> [String] {
      let operation = "AXUIElementCopyActionNames"
      guard let native = handle.native else { throw Failure(.invalidElement, operation: operation) }

      var names: CFArray?
      try check(AXUIElementCopyActionNames(native, &names), operation: operation)
      guard let names = names as? [String] else { throw Failure(.malformedValue, operation: operation) }

      return names
    }

    func perform(_ action: Action, on handle: Handle) throws {
      let name = switch action {
      case .raise: kAXRaiseAction
      case .press: kAXPressAction
      case .pick: kAXPickAction
      case .advertised(let name): name
      }
      let operation = if case .advertised = action { "AXUIElementPerformAction" } else { name }
      guard let native = handle.native else {
        throw Failure(.invalidElement, operation: operation)
      }

      if case .advertised = action, try !actionNames(on: handle).contains(name) {
        throw Failure(.actionUnsupported, operation: "AXUIElementPerformAction")
      }

      try check(AXUIElementPerformAction(native, name as CFString), operation: operation)
    }

    func selectRow(_ row: Handle, in outline: Handle) throws {
      guard let native = row.native else { throw Failure(.invalidElement, operation: kAXSelectedRowsAttribute) }

      try setAttribute(kAXSelectedRowsAttribute, value: [native] as CFArray, on: outline)
    }

    func write(_ name: String, value: Bool, to handle: Handle) throws {
      try setAttribute(name, value: value ? kCFBooleanTrue : kCFBooleanFalse, on: handle)
    }

    func write(_ name: String, value: String, to handle: Handle) throws {
      try setAttribute(name, value: value as CFString, on: handle)
    }

    func write(_ name: String, value: CGPoint, to handle: Handle) throws {
      var point = value
      guard let geometry = AXValueCreate(.cgPoint, &point) else {
        throw Failure(.malformedValue, operation: name)
      }

      try setAttribute(name, value: geometry, on: handle)
    }

    func write(_ name: String, value: CGSize, to handle: Handle) throws {
      var size = value
      guard let geometry = AXValueCreate(.cgSize, &size) else {
        throw Failure(.malformedValue, operation: name)
      }

      try setAttribute(name, value: geometry, on: handle)
    }

    private func setAttribute(_ name: String, value: CFTypeRef, on handle: Handle) throws {
      guard let native = handle.native else {
        throw Failure(.invalidElement, operation: name)
      }

      try check(AXUIElementSetAttributeValue(native, name as CFString, value), operation: name)
    }

    // Type IDs are checked before every Foundation/Core Foundation conversion.
    static func decode(_ value: CFTypeRef?, operation name: String) throws -> ReadValue {
      guard let value else { throw Failure(.malformedValue, operation: name) }

      switch CFGetTypeID(value) {
      case CFBooleanGetTypeID():
        return .bool(CFEqual(value, kCFBooleanTrue))
      case AXUIElementGetTypeID():
        return .element(Handle(native: (value as! AXUIElement))) // swiftlint:disable:this force_cast
      case AXValueGetTypeID():
        let geometry = value as! AXValue // swiftlint:disable:this force_cast
        switch AXValueGetType(geometry) {
        case .cgPoint:
          var point = CGPoint.zero
          if AXValueGetValue(geometry, .cgPoint, &point), point.x.isFinite, point.y.isFinite {
            return .point(point)
          }
        case .cgSize:
          var size = CGSize.zero
          if AXValueGetValue(geometry, .cgSize, &size),
             size.width.isFinite, size.height.isFinite, size.width >= 0, size.height >= 0 {
            return .size(size)
          }
        case .cfRange:
          var range = CFRange()
          if AXValueGetValue(geometry, .cfRange, &range),
             range.location >= 0, range.location != NSNotFound, range.length >= 0,
             range.length <= Int.max - range.location {
            return .range(NSRange(location: range.location, length: range.length))
          }
        case .cgRect:
          var rect = CGRect.zero
          if AXValueGetValue(geometry, .cgRect, &rect),
             rect.origin.x.isFinite, rect.origin.y.isFinite,
             rect.size.width.isFinite, rect.size.height.isFinite,
             rect.size.width >= 0, rect.size.height >= 0,
             rect.maxX.isFinite, rect.maxY.isFinite {
            return .rect(rect)
          }
        default:
          break
        }
        throw Failure(.malformedValue, operation: name)
      case CFStringGetTypeID():
        guard let string = value as? String else {
          throw Failure(.malformedValue, operation: name)
        }

        return .string(string)
      case CFURLGetTypeID():
        guard let url = value as? URL else {
          throw Failure(.malformedValue, operation: name)
        }

        return .url(url)
      case CFArrayGetTypeID():
        guard let values = value as? [CFTypeRef] else {
          throw Failure(.malformedValue, operation: name)
        }

        let handles = try values.map { value -> Handle in
          guard CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw Failure(.malformedValue, operation: name)
          }

          // Swift cannot conditionally cast an opaque CF type; the type ID
          // check above validates this cast before it is performed.
          return Handle(native: (value as! AXUIElement)) // swiftlint:disable:this force_cast
        }
        return .elements(handles)
      default:
        throw Failure(.malformedValue, operation: name)
      }
    }

    private func check(_ status: AXError, operation: String) throws {
      guard status != .success else { return }

      let kind: Failure.Kind = switch status {
      case .noValue: .noValue
      case .attributeUnsupported: .attributeUnsupported
      case .actionUnsupported: .actionUnsupported
      case .invalidUIElement: .invalidElement
      case .apiDisabled: .apiDisabled
      case .cannotComplete: .cannotComplete
      default: .other
      }
      throw Failure(kind, operation: operation, rawAXStatus: status.rawValue)
    }
  }
}
