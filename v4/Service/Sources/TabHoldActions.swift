import AppKit
import Carbon
import MachPortSystem

@MainActor
enum TabHoldActions {
  private static let rex = "com.superlogical.rex"

  static func preflight() throws {
    _ = try applicationURL(for: rex)
  }

  static func openSpotlight() throws {
    try dispatchSpotlight(binding: spotlightBinding, post: { $0.post(tap: $1) })
  }

  static func dispatchSpotlight(
    binding: () -> (CGKeyCode, CGEventFlags)?, post: (CGEvent, CGEventTapLocation) -> Void,
  ) throws {
    let key = CGKeyCode(kVK_Space)
    let poster = MachPortSystem.KeyboardEventPoster(eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature)
    let down = try poster.createEvent(keyCode: key, action: .down, flags: .maskCommand)
    let up = try poster.createEvent(keyCode: key, action: .up, flags: .maskCommand)
    guard let (code, flags) = binding(), code == key, flags == .maskCommand else {
      throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError, userInfo: [
        NSLocalizedDescriptionKey: "Could not verify an enabled Command-Space shortcut for Spotlight.",
      ])
    }

    // WindowServer evaluates symbolic hotkeys on the HID stream, before application delivery.
    post(down, .cghidEventTap)
    post(up, .cghidEventTap)
  }

  private static func spotlightBinding() -> (CGKeyCode, CGEventFlags)? {
    typealias Connection = @convention(c) () -> Int32
    typealias Mode = @convention(c) (Int32, UnsafeMutablePointer<Int32>) -> Int32
    typealias Enabled = @convention(c) (Int32) -> Bool
    typealias Value = @convention(c) (Int32, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt16>,
                                      UnsafeMutablePointer<UInt32>) -> Int32
    guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
    else { return nil }

    defer { dlclose(library) }
    guard let connection = dlsym(library, "SLSMainConnectionID"),
          let mode = dlsym(library, "SLSGetGlobalHotKeyOperatingMode"),
          let enabled = dlsym(library, "SLSIsSymbolicHotKeyEnabled"),
          let value = dlsym(library, "SLSGetSymbolicHotKeyValue") else { return nil }

    let spotlightSearchField: Int32 = 64
    let cid = unsafeBitCast(connection, to: Connection.self)()
    var operatingMode: Int32 = -1
    var character: UInt16 = 0
    var key: UInt16 = .max
    var modifiers: UInt32 = 0
    guard cid != 0, unsafeBitCast(mode, to: Mode.self)(cid, &operatingMode) == 0, operatingMode == 0,
          unsafeBitCast(enabled, to: Enabled.self)(spotlightSearchField),
          unsafeBitCast(value, to: Value.self)(spotlightSearchField, &character, &key, &modifiers) == 0 else { return nil }

    return (key, CGEventFlags(rawValue: UInt64(modifiers)))
  }

  static func openRex() async throws {
    try await open(rex)
  }

  private static func open(_ identifier: String) async throws {
    let url = try applicationURL(for: identifier)
    _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
  }

  private static func applicationURL(for identifier: String) throws -> URL {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
          Bundle(url: url)?.bundleIdentifier == identifier
    else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kLSApplicationNotFoundErr),
                    userInfo: [NSLocalizedDescriptionKey: "Application unavailable: \(identifier)"])
    }

    return url
  }
}
