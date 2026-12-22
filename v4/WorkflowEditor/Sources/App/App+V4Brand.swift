import Bonzai
import SwiftUI

typealias CornerRadiusSpec = BonzaiBrand.Scale
typealias SpacingSpec = BonzaiBrand.Scale

extension BonzaiBrand.Scale {
  var compact: Double { small / 2 }
  var labelGap: Double { small * 0.75 }
  var modifierGap: Double { medium + small / 4 }
  var controlGap: Double { (medium + large) / 2 }
  var sectionGap: Double { large + medium }
  var sheetInset: Double { extraLarge + medium }
}

extension BonzaiBrand {
  var commandCardGradient: LinearGradient {
    LinearGradient(
      colors: [Color.primary.opacity(0.08), Color.primary.opacity(0.04)],
      startPoint: .top, endPoint: .bottom,
    )
  }

  var commandIconSize: CGFloat { 24 }
  var groupIconSize: CGFloat { commandIconSize }
  var groupMenuSize: CGFloat { 22 }
  var groupRowHeight: CGFloat { 34 }
  var keycapSize: CGFloat { 24 }
  var keycapRadius: CGFloat { 5 }
  var searchFieldWidth: ClosedRange<CGFloat> { 160 ... 320 }
  var preferredSearchFieldWidth: CGFloat { 260 }
  var groupEditorWindowSize: CGSize { CGSize(width: 440, height: 520) }
  var scriptEditorHeight: ClosedRange<CGFloat> { 120 ... 240 }
  var preferredScriptEditorHeight: CGFloat { 160 }

  static let keyboardCowboy: Self = {
    let cornerRadius = Scale(extraLarge: 16, large: 12, medium: 8, small: 4)
    let spacing = Scale(extraLarge: 16, large: 8, medium: 4, small: 4)
    return .init(
      spacing: spacing, cornerRadius: cornerRadius,
      card: .init(
        outer: .init(padding: spacing.large, cornerRadius: cornerRadius.large),
        nested: [
          .init(padding: spacing.medium, cornerRadius: cornerRadius.medium),
          .init(padding: spacing.small, cornerRadius: cornerRadius.small),
        ],
        background: .quaternary,
      ),
    )
  }()
}
