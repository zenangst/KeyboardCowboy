import Carbon

extension KeyboardActivation {
  struct OriginalBinding {
    let id: String
    let code: UInt16
    let bundle: String?

    func matches(code: Int64, flags: CGEventFlags, bundleID: String?) -> Bool {
      guard code == self.code else { return false }
      guard let bundle else { return flags == [.maskNonCoalesced, .maskSecondaryFn] }

      let left = NX_DEVICELSHIFTKEYMASK | NX_DEVICELCTLKEYMASK | NX_DEVICELALTKEYMASK | NX_DEVICELCMDKEYMASK
      let required: CGEventFlags = [
        .maskNonCoalesced,
        .maskShift,
        .maskControl,
        .maskAlternate,
        .maskCommand,
        CGEventFlags(rawValue: UInt64(left)),
      ]
      return bundleID == bundle && flags == required
    }
  }

  struct OriginalInput {
    var routes: [OriginalBinding] = []
    private var matched = false

    mutating func claim(
      code: Int64,
      flags: CGEventFlags,
      bundleID: String?,
      layoutIsCurrent: @autoclosure () -> Bool,
    ) -> String? {
      guard let route = routes.first(where: { $0.matches(code: code, flags: flags, bundleID: bundleID) }),
            layoutIsCurrent()
      else { return nil }

      matched = true
      return route.id
    }

    /// v3's previousExactMatch consumes repeats; handleKeyUp forwards these non-repeating actions' releases.
    mutating func suppressRepeat(_ type: CGEventType, isRepeat: Bool) -> Bool {
      if type == .keyDown, isRepeat { return matched }
      if type == .keyUp || type == .keyDown { matched = false }
      return false
    }
  }
}
