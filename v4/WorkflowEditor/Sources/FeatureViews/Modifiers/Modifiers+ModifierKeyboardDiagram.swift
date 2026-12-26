import Carbon
import KeyCodeSystem
import ModifierRemappingFeature
import SwiftUI

@Injectable
struct ModifierKeyboardDiagram: View {
  @Spacing private var spacing

  struct Mapping: Equatable {
    let tap: UInt16
    let hold: UInt16?
    let isEnabled: Bool

    func accessibilityDescription(layout: KeyCodeSystem.Layout?) -> String {
      let tap = ModifierKeyboardDiagram.accessibleName(for: tap, layout: layout)
      let hold = hold.map { ModifierKeyboardDiagram.accessibleName(for: $0, layout: layout) } ?? "unassigned"
      return "Tap \(tap), hold \(hold), \(isEnabled ? "enabled" : "disabled")"
    }
  }

  let geometry: KeyCodeSystem.KeyboardGeometry
  let layout: KeyCodeSystem.Layout?
  let selected: UInt16?
  let mappings: [UInt16: Mapping]
  let choosing: Bool
  let canChoose: (UInt16) -> Bool
  let onKey: (UInt16) -> Void

  var content: some View {
    VStack(alignment: .leading, spacing: spacing.small) {
      diagram
      if !choosing {
        additionalKeys
        if !mappings.isEmpty {
          HStack {
            Label("Enabled", systemImage: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
            Label("Disabled", systemImage: "minus.circle").foregroundStyle(.secondary)
          }
          .font(.caption)
          .accessibilityHidden(true)
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Keyboard")
  }

  private var diagram: some View {
    GeometryReader { proxy in
      let unit = proxy.size.width / KeyCodeSystem.KeyboardGeometry.width
      ZStack(alignment: .topLeading) {
        ForEach(geometry.keys) { key in
          keycap(key.id, height: key.height * unit, lowerInset: key.lowerInset * unit)
            .frame(width: key.width * unit - spacing.small, height: key.height * unit - spacing.small)
            .offset(x: key.x * unit + spacing.compact, y: key.y * unit + spacing.compact)
        }
      }
    }
    .aspectRatio(KeyCodeSystem.KeyboardGeometry.width / KeyCodeSystem.KeyboardGeometry.height, contentMode: .fit)
  }

  @ViewBuilder private var additionalKeys: some View {
    let keys = Set(mappings.keys).subtracting(geometry.keys.map(\.id)).sorted()
    if !keys.isEmpty {
      Text("Mapped keys outside this layout")
        .font(.caption)
        .foregroundStyle(.secondary)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 48, maximum: 64))]) {
        ForEach(keys, id: \.self) { code in
          keycap(code, height: 44)
            .frame(height: 44)
        }
      }
    }
  }

  private func keycap(_ code: UInt16, height: CGFloat, lowerInset: CGFloat = 0) -> ModifierKeycap {
    ModifierKeycap(
      code: code, height: height, lowerInset: lowerInset, layout: layout,
      active: !choosing || canChoose(code), choosing: choosing, highlighted: !choosing && code == selected,
      mapping: choosing ? nil : mappings[code], onKey: onKey,
    )
  }

  nonisolated static func mappings(for document: ModifierRemapping.Document) -> [UInt16: Mapping] {
    var mappings: [UInt16: Mapping] = [:]
    if let rule = document.mapping, let source = rule.source?.keyCode {
      mappings[source] = .init(
        tap: rule.tapKeyCode,
        hold: rule.resolvedHoldModifier?.keyCode,
        isEnabled: rule.isEnabled,
      )
    }
    if let rule = document.workflowHold {
      mappings[rule.sourceKeyCode] = .init(
        tap: rule.tapKeyCode,
        hold: UInt16(kVK_Function),
        isEnabled: rule.isEnabled,
      )
    }
    for rule in document.dualRoleRules ?? [] {
      mappings[rule.sourceKeyCode] = .init(
        tap: rule.tapKeyCode,
        hold: rule.holdModifier.keyCode,
        isEnabled: rule.isEnabled,
      )
    }
    return mappings
  }

  nonisolated static func legend(for code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
    switch Int(code) {
    case kVK_Command, kVK_RightCommand: "⌘"
    case kVK_Control, kVK_RightControl: "⌃"
    case kVK_Option, kVK_RightOption: "⌥"
    case kVK_Shift, kVK_RightShift: "⇧"
    case kVK_CapsLock: "⇪"
    case kVK_Function: "fn"
    default: characterLegend(for: code, layout: layout)
    }
  }

  private nonisolated static func characterLegend(for code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
    switch Int(code) {
    case kVK_JIS_Eisu: "英数"
    case kVK_JIS_Kana: "かな"
    case kVK_JIS_Yen: layout?.displayValue(for: Int(code)) ?? "¥"
    case kVK_JIS_Underscore: layout?.displayValue(for: Int(code)) ?? "_"
    default: layout?.displayValue(for: Int(code)) ?? KeyCodeSystem.specialKeys[Int(code)] ?? "\(code)"
    }
  }

  nonisolated static func accessibleName(for code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
    switch Int(code) {
    case kVK_Escape: "Escape"
    case kVK_CapsLock: "Caps Lock"
    case kVK_Return: "Return"
    case kVK_Tab: "Tab"
    case kVK_Delete: "Delete"
    case kVK_Function: "Fn"
    default: modifierName(for: code, layout: layout)
    }
  }

  static func outputLegend(for code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
    switch Int(code) {
    case kVK_Escape: "Esc"
    case kVK_Tab: "Tab"
    case kVK_Function: "Fn"
    case kVK_Control, kVK_Command, kVK_Option, kVK_Shift: "L\(legend(for: code, layout: layout))"
    case kVK_RightControl, kVK_RightCommand, kVK_RightOption, kVK_RightShift: "R\(legend(for: code, layout: layout))"
    default: legend(for: code, layout: layout).uppercased()
    }
  }

  private nonisolated static func modifierName(for code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
    switch Int(code) {
    case kVK_Command: "Left Command"
    case kVK_RightCommand: "Right Command"
    case kVK_Control: "Left Control"
    case kVK_RightControl: "Right Control"
    case kVK_Option: "Left Option"
    case kVK_RightOption: "Right Option"
    case kVK_Shift: "Left Shift"
    case kVK_RightShift: "Right Shift"
    default: legend(for: code, layout: layout)
    }
  }

  struct KeycapShape: InsettableShape {
    let lowerInset: CGFloat
    var insetAmount: CGFloat = 0

    func path(in bounds: CGRect) -> Path {
      let rect = bounds.insetBy(dx: insetAmount, dy: insetAmount)
      if lowerInset == 0 { return RoundedRectangle(cornerRadius: 5).path(in: rect) }
      var path = Path()
      path.move(to: CGPoint(x: rect.minX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.minX + lowerInset, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.minX + lowerInset, y: rect.midY))
      path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
      path.closeSubpath()
      return path
    }

    func inset(by amount: CGFloat) -> Self {
      Self(lowerInset: lowerInset, insetAmount: insetAmount + amount)
    }
  }
}
