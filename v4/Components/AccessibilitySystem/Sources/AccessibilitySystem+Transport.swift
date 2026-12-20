import CoreGraphics
import Foundation

extension AccessibilitySystem {
  protocol Transport {
    func application(_ pid: Int32) -> Handle
    func processIdentifier(of handle: Handle) throws -> pid_t
    func focusedElement() throws -> Handle
    func element(at point: CGPoint) throws -> Handle
    func setTimeout(_ seconds: Float, on handle: Handle) throws
    func read(_ name: String, from handle: Handle) throws -> ReadValue
    func readWithChildren(_ name: String, from handle: Handle) throws -> (ReadValue?, [Handle])?
    func roleAnd(_ name: String, of handle: Handle) throws -> (Role, ReadValue)?
    func isSettable(_ name: String, on handle: Handle) throws -> Bool
    func readElements(_ name: String, from handle: Handle, limit: Int) throws -> [Handle]
    func bounds(for range: NSRange, from handle: Handle) throws -> CGRect
    func actionNames(on handle: Handle) throws -> [String]
    func perform(_ action: Action, on handle: Handle) throws
    func selectRow(_ row: Handle, in outline: Handle) throws
    func write(_ name: String, value: Bool, to handle: Handle) throws
    func write(_ name: String, value: String, to handle: Handle) throws
    func write(_ name: String, value: CGPoint, to handle: Handle) throws
    func write(_ name: String, value: CGSize, to handle: Handle) throws
  }
}

extension AccessibilitySystem.Transport {
  func roleAnd(
    _: String,
    of _: AccessibilitySystem.Handle
  ) throws -> (AccessibilitySystem.Role, AccessibilitySystem.ReadValue)? { nil }

  func readWithChildren(
    _: String,
    from _: AccessibilitySystem.Handle
  ) throws -> (AccessibilitySystem.ReadValue?, [AccessibilitySystem.Handle])? {
    nil
  }

  func readElements(
    _ name: String, from handle: AccessibilitySystem.Handle, limit: Int,
  ) throws -> [AccessibilitySystem.Handle] {
    guard case .elements(let elements) = try read(name, from: handle) else {
      throw AccessibilitySystem.Failure(.malformedValue, operation: name)
    }
    guard elements.count <= limit else {
      throw AccessibilitySystem.Failure(.traversalLimitReached, operation: name)
    }

    return elements
  }

  func actionNames(on handle: AccessibilitySystem.Handle) throws -> [String] { [] }
}
