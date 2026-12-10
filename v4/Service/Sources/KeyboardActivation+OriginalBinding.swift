import Carbon

extension KeyboardActivation {
  struct OriginalBinding {
    let id: String
    let code: UInt16
    let bundle: String
    var matched = false

    func matches(code: Int64, flags: CGEventFlags, bundleID: String?) -> Bool {
      let left = NX_DEVICELSHIFTKEYMASK | NX_DEVICELCTLKEYMASK | NX_DEVICELALTKEYMASK | NX_DEVICELCMDKEYMASK
      let required: CGEventFlags = [.maskNonCoalesced, .maskShift, .maskControl, .maskAlternate, .maskCommand,
                                    CGEventFlags(rawValue: UInt64(left))]
      return code == self.code && flags == required && bundleID == bundle
    }

    /// v3's previousExactMatch consumes repeats but handleKeyUp forwards this Open App's release.
    mutating func suppressRepeat(_ type: CGEventType, isRepeat: Bool) -> Bool {
      if type == .keyDown, isRepeat { return matched }
      if type == .keyUp || type == .keyDown { matched = false }
      return false
    }
  }
}
