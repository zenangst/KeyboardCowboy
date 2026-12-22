import Carbon
import KeyCodeSystem
import SwiftUI

@Injectable
struct ModifierKeyboardDiagram: View {
  let geometry: KeyCodeSystem.KeyboardGeometry
  let layout: KeyCodeSystem.Layout?
  let selected: UInt16?
  let remapSource: UInt16?
  let remapLabel: String
  let choosing: Bool
  let canChoose: (UInt16) -> Bool
  let onKey: (UInt16) -> Void

  var content: some View {
    GeometryReader { proxy in
      let unit = proxy.size.width / KeyCodeSystem.KeyboardGeometry.width
      ZStack(alignment: .topLeading) {
        ForEach(geometry.keys) { key in
          ModifierKeycap(
            key: key, unit: unit, layout: layout, active: !choosing || canChoose(key.id),
            choosing: choosing, highlighted: !choosing && key.id == selected,
            mapping: !choosing && key.id == remapSource ? remapLabel : nil, onKey: onKey,
          )
        }
      }
    }
    .aspectRatio(KeyCodeSystem.KeyboardGeometry.width / KeyCodeSystem.KeyboardGeometry.height, contentMode: .fit)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Keyboard")
  }

  static func legend(for code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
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

  private static func characterLegend(for code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
    switch Int(code) {
    case kVK_JIS_Eisu: "英数"
    case kVK_JIS_Kana: "かな"
    case kVK_JIS_Yen: layout?.displayValue(for: Int(code)) ?? "¥"
    case kVK_JIS_Underscore: layout?.displayValue(for: Int(code)) ?? "_"
    default: layout?.displayValue(for: Int(code)) ?? KeyCodeSystem.specialKeys[Int(code)] ?? "\(code)"
    }
  }

  static func accessibleName(for code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
    switch Int(code) {
    case kVK_Escape: "Escape"
    case kVK_CapsLock: "Caps Lock"
    case kVK_Return: "Return"
    case kVK_Tab: "Tab"
    case kVK_Delete: "Delete"
    default: modifierName(for: code, layout: layout)
    }
  }

  private static func modifierName(for code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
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
