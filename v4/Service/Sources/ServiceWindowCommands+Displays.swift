import AppKit
import WindowFeature

extension ServiceWindowCommands {
  static func inventory() -> [WindowTidy.Window] {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    let bundles = Dictionary(
      NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleIdentifier) },
      uniquingKeysWith: { first, _ in first },
    )
    return rows.compactMap { row in
      let ownerName = row[kCGWindowOwnerName as String] as? String ?? ""
      guard row[kCGWindowLayer as String] as? Int == 0,
            !["WindowManager", "Window Server", "borders"].contains(ownerName),
            let id = row[kCGWindowNumber as String] as? CGWindowID,
            let owner = row[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
            let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0,
            let bounds = row[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame.width > 0, frame.height > 0
      else { return nil }

      return .init(
        id: id,
        owner: owner,
        frame: frame,
        bundleIdentifier: bundles[owner] ?? nil,
        ownerName: ownerName,
        alpha: alpha,
      )
    }
  }

  static func nativeTilingMargin(for frame: CGRect, in visible: CGRect) -> CGFloat? {
    nativeTilingMargin(for: frame, in: visible, preferred: preferredNativeTilingMargin())
  }

  static func preferredNativeTilingMargin() -> CGFloat {
    let settings = UserDefaults(suiteName: "com.apple.WindowManager")
    return if settings?.bool(forKey: "EnableTiledWindowMargins") == true {
      (settings?.object(forKey: "TiledWindowSpacing") as? NSNumber).map { CGFloat($0.doubleValue) } ?? 8
    } else {
      0
    }
  }

  static func nativeTilingMargin(for frame: CGRect, in visible: CGRect, preferred: CGFloat) -> CGFloat? {
    // Native windows can retain old geometry or use the system's eight-point
    // inset independently of the stored spacing value. Require an exact tile.
    [preferred, 0, 8].first {
      WindowTiling.classify(frame, in: visible, margin: $0) != nil
    }
  }

  static func displays() -> [WindowManagement.Display] {
    let screens = NSScreen.screens
    guard let primary = screens.first else { return [] }

    func ax(_ frame: CGRect) -> CGRect {
      CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }
    return screens.map { .init(bounds: ax($0.frame), visibleBounds: ax($0.visibleFrame)) }
  }

  static func display(for frame: CGRect, in displays: [WindowManagement.Display]) -> WindowManagement.Display? {
    func overlap(_ display: WindowManagement.Display) -> CGFloat {
      let area = display.bounds.intersection(frame)
      return area.isNull ? 0 : area.width * area.height
    }
    guard let display = displays.max(by: { overlap($0) < overlap($1) }), overlap(display) > 0 else { return nil }

    return display
  }
}
