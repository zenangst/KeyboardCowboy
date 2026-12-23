@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

typealias AXS = AccessibilitySystem

/// A fresh fixture is constructed on the worker for every transaction.
final class Fixture: AXS.Transport {
  var frameWrites: [String] = []
  var failGeometry: String?
  var framePosition = CGPoint(x: -140, y: 40)
  var frameSize = CGSize(width: 30, height: 10)
  var geometryReadError = false
  var settableAttributes: [String: Bool] = [:]
  var onHiddenWrite: ((AXS.Handle, Bool) throws -> Void)?
  var selectedRowWrites: [AXS.Handle] = []
  func selectRow(_ row: AXS.Handle, in outline: AXS.Handle) throws {
    chargeCall()
    #expect(outline == second)
    selectedRowWrites.append(row)
  }

  var settableError: AXS.Failure?
  let app = AXS.Handle()
  let otherApp = AXS.Handle()
  let first = AXS.Handle()
  let second = AXS.Handle()
  let nested = AXS.Handle()
  var timeoutHandles: Set<AXS.Handle> = []
  var failWindows = false
  var failTimeout = false
  var failRaise = false
  var raisedHandles: [AXS.Handle] = []
  var pressedHandles: [AXS.Handle] = []
  var advertisedActions: [String] = []
  var mainHandle: AXS.Handle?
  var selectedText = ""
  var sourceSelection: String? {
    didSet { selectedRange.length = sourceSelection?.utf16.count ?? 0 }
  }

  var nextSelection: String?
  var searchWrites: [String] = []
  var selectedRange = NSRange(location: 0, length: 0)
  var missingSelection = false
  var missingFirstURL = false
  var selectedFiles: [AXS.Handle]?
  var stringURL = false
  var cycle = false
  var malformedRole = false
  var onRead: (() -> Void)?
  var attributeOverride: ((String, AXS.Handle) throws -> AXS.ReadValue?)?
  var batch: ((String, AXS.Handle) throws -> (AXS.ReadValue?, [AXS.Handle]))?
  var ancestry: ((AXS.Handle) throws -> (AXS.Role, AXS.Handle))?
  var outlineState: ((AXS.Handle) throws -> (AXS.Role, AXS.ReadValue))?
  var artificialLatencyNanoseconds = 0
  var calls = 0

  private func chargeCall() {
    calls += 1
    if artificialLatencyNanoseconds > 0 {
      Thread.sleep(forTimeInterval: Double(artificialLatencyNanoseconds) / 1_000_000_000)
    }
  }

  func roleAnd(_ name: String, of handle: AXS.Handle) throws -> (AXS.Role, AXS.ReadValue)? {
    if name == kAXEnabledAttribute {
      guard let outlineState else { return nil }

      chargeCall()
      return try outlineState(handle)
    }
    #expect(name == kAXParentAttribute)
    guard let ancestry else { return nil }

    chargeCall()
    let (role, parent) = try ancestry(handle)
    return (role, .element(parent))
  }

  func readWithChildren(_ name: String, from handle: AXS.Handle) throws -> (AXS.ReadValue?, [AXS.Handle])? {
    chargeCall()
    return try batch?(name, handle)
  }

  var hitOverride: ((CGPoint) -> AXS.Handle)?
  var hitPoint: CGPoint?
  var hitIsWindow = false
  var hitHasWindow = false
  var textField: AXS.Handle?
  var sharedWindow = false
  var secureField = false
  var searchValue: String?
  var searchSubrole = kAXSearchFieldSubrole
  var fieldWindow: AXS.Handle?
  var focusedWindow: AXS.Handle?
  var selectBothDirectChildren = false
  var secondHasReadableChildren = false
  var sheets: [AXS.Handle]?
  var nestedHasReadableChildren = false

  func application(_ pid: Int32) -> AXS.Handle { pid == 43 ? otherApp : app }
  var owners: [AXS.Handle: Int32] = [:]
  func processIdentifier(of handle: AXS.Handle) throws -> Int32 { owners[handle] ?? (handle == otherApp ? 43 : 42) }
  var focusOnApp = false
  var systemFocus: AXS.Handle?
  func focusedElement() throws -> AXS.Handle { systemFocus ?? (focusOnApp ? app : textField ?? first) }
  func element(at point: CGPoint) throws -> AXS.Handle {
    if let hitOverride { return hitOverride(point) }
    guard point == hitPoint else {
      throw AXS.Failure(.noValue, operation: "elementAtPosition", rawAXStatus: AXError.noValue.rawValue)
    }

    return first
  }

  func setTimeout(_ seconds: Float, on handle: AXS.Handle) throws {
    #expect(seconds > 0)
    if failTimeout {
      throw AXS.Failure(
        .cannotComplete,
        operation: "setMessagingTimeout",
        rawAXStatus: -25204,
      )
    }
    timeoutHandles.insert(handle)
  }

  func isSettable(_ name: String, on handle: AXS.Handle) throws -> Bool {
    chargeCall()
    #expect(timeoutHandles.contains(handle))
    if name == kAXHiddenAttribute, handle == app { return settableAttributes[name] == true }
    if name == kAXSelectedTextAttribute, handle == textField { return settableAttributes[name] == true }
    #expect(handle == second)
    if let settableError { throw settableError }
    guard let settable = settableAttributes[name] else {
      throw AXS.Failure(.attributeUnsupported, operation: name)
    }

    return settable
  }

  var rangeY = 40
  func bounds(for range: NSRange, from handle: AXS.Handle) throws -> CGRect {
    #expect(timeoutHandles.contains(handle))
    #expect(handle == first)
    #expect(range == selectedRange)
    return CGRect(x: -140, y: rangeY, width: range.length * 8, height: 10)
  }

  func actionNames(on handle: AXS.Handle) throws -> [String] {
    #expect(timeoutHandles.contains(handle))
    return advertisedActions
  }

  func perform(_ action: AXS.Action, on handle: AXS.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    switch action {
    case .raise:
      if failRaise {
        throw AXS.Failure(
          .actionUnsupported,
          operation: kAXRaiseAction,
          rawAXStatus: AXError.actionUnsupported.rawValue,
        )
      }
      raisedHandles.append(handle)
    case .press:
      pressedHandles.append(handle)
    case .pick:
      #expect(handle == nested)
    case let .advertised(name):
      #expect(advertisedActions.contains(name))
    }
  }

  func write(_ name: String, value: Bool, to handle: AXS.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    if name == kAXHiddenAttribute, let onHiddenWrite { return try onHiddenWrite(handle, value) }
    #expect(name == "AXMain")
    mainHandle = value ? handle : nil
  }

  func write(_ name: String, value: String, to handle: AXS.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(handle == first)
    #expect(name == "AXSelectedText")
    selectedText = value
    if searchValue != nil {
      searchWrites.append(value)
      searchValue = value
    }
  }

  func write(_ name: String, value: CGPoint, to handle: AXS.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(name == kAXPositionAttribute)
    frameWrites.append(name)
    if failGeometry == name { throw AXS.Failure(.cannotComplete, operation: name, rawAXStatus: -25204) }
    framePosition = value
  }

  func write(_ name: String, value: CGSize, to handle: AXS.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(name == kAXSizeAttribute)
    frameWrites.append(name)
    if failGeometry == name { throw AXS.Failure(.cannotComplete, operation: name, rawAXStatus: -25204) }
    frameSize = CGSize(width: max(100, value.width), height: value.height)
  }
}

func withGeometryFixture(
  request: AXS.Request = .init(),
  _ test: (Fixture, AXS.Session, AXS.Element) throws -> Void,
) throws {
  let queue = DispatchQueue(label: "GeometryFixture")
  try queue.sync {
    let fixture = Fixture()
    let session = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: request)
    defer { session.invalidate() }
    let window = try #require(try session.focusedWindow())
    try test(fixture, session, window)
  }
}

extension Fixture {
  func read(_ name: String, from handle: AXS.Handle) throws -> AXS.ReadValue {
    chargeCall()
    onRead?()
    #expect(timeoutHandles.contains(handle))
    if let value = try attributeOverride?(name, handle) { return value }
    if name == "AXFocused" { return .bool(handle == second) }
    if name == "AXSelected" {
      return .bool(handle == first || handle == nested || (selectBothDirectChildren && handle == second))
    }
    if let value = textAttribute(name, from: handle) { return value }
    if let value = fileAttribute(name, from: handle) { return value }
    if let value = try geometryAttribute(name, from: handle) { return value }
    return try treeAttribute(name, from: handle)
  }

  private func textAttribute(_ name: String, from handle: AXS.Handle) -> AXS.ReadValue? {
    let isApplication = handle == app || (sharedWindow && handle == otherApp)
    if name == "AXFocusedWindow", isApplication { return .element(focusedWindow ?? second) }
    if let textField {
      if name == kAXFocusedUIElementAttribute, isApplication { return .element(textField) }
      if handle == textField {
        if name == kAXWindowAttribute { return .element(fieldWindow ?? second) }
        if name == kAXRoleAttribute { return .string(kAXTextFieldRole) }
        if name == kAXEnabledAttribute { return .bool(true) }
        if name == kAXSubroleAttribute, secureField { return .string(kAXSecureTextFieldSubrole) }
        return searchAttribute(name)
      }
    }
    return nil
  }

  private func searchAttribute(_ name: String) -> AXS.ReadValue? {
    if let searchValue {
      if name == kAXSubroleAttribute { return .string(searchSubrole) }
      if name == kAXValueAttribute { return .string(searchValue) }
    }
    return nil
  }

  private func fileAttribute(_ name: String, from handle: AXS.Handle) -> AXS.ReadValue? {
    if name == kAXFocusedUIElementAttribute, handle == app, selectedFiles != nil { return .element(first) }
    if name == kAXSelectedRowsAttribute, handle == first, let selectedFiles { return .elements(selectedFiles) }
    if name == kAXURLAttribute, handle == nested,
       selectedFiles != nil { return .url(URL(fileURLWithPath: "/tmp/a file.png")) }
    if name == kAXWindowAttribute, handle == first, hitHasWindow { return .element(second) }
    if name == kAXMenuBarAttribute, handle == app { return .element(first) }
    if name == kAXEnabledAttribute { return .bool(handle == nested) }
    if name == "AXParent", handle == first { return .element(second) }
    return nil
  }

  private func geometryAttribute(_ name: String, from handle: AXS.Handle) throws -> AXS.ReadValue? {
    if name == "AXPosition" {
      if geometryReadError { throw AXS.Failure(.noValue, operation: name) }
      return .point(framePosition)
    }
    if name == kAXSelectedTextRangeAttribute { return .range(selectedRange) }
    if name == "AXSize" { return .size(frameSize) }
    if name == "AXSelectedText" {
      if handle == nested, let sourceSelection {
        if let nextSelection { self.sourceSelection = nextSelection }
        return .string(sourceSelection)
      }
      #expect(handle == first)
      if missingSelection { throw AXS.Failure(.noValue, operation: name) }
      return .string(selectedText)
    }
    return nil
  }

  private func treeAttribute(_ name: String, from handle: AXS.Handle) throws -> AXS.ReadValue {
    if name == "AXWindows" {
      if failWindows {
        throw AXS.Failure(.cannotComplete, operation: name, rawAXStatus: -25204)
      }
      return .elements(handle == otherApp ? [nested] : [first, second])
    }

    if name == "AXChildren" { return try childAttribute(from: handle) }

    if name == "AXRole" {
      if malformedRole { return .malformed }
      if sheets?.contains(handle) == true { return .string(kAXSheetRole) }
      if handle == first, hitIsWindow { return .string(kAXWindowRole) }
      return .string(handle == app ? "AXApplication" : "AXWebArea")
    }

    return try urlAttribute(name, from: handle)
  }

  private func childAttribute(from handle: AXS.Handle) throws -> AXS.ReadValue {
    if handle == second, let sheets { return .elements(sheets) }
    if handle == app { return .elements([first, second]) }
    if handle == first { return .elements([nested]) }
    if handle == second, secondHasReadableChildren { return .elements([]) }
    if handle == nested, nestedHasReadableChildren { return .elements([]) }
    if cycle { return .elements([app]) }
    throw AXS.Failure(.attributeUnsupported, operation: kAXChildrenAttribute)
  }

  private func urlAttribute(_ name: String, from handle: AXS.Handle) throws -> AXS.ReadValue {
    if name == "AXURL" {
      if handle == first, missingFirstURL { throw AXS.Failure(.noValue, operation: name) }
      if stringURL { return .string("https://example.com") }
      let path = handle == first ? "first" : handle == second ? "second" : "nested"
      return .url(URL(string: "https://example.com/\(path)")!)
    }

    throw AXS.Failure(.attributeUnsupported, operation: name)
  }
}
