import Bonzai
import SwiftUI

typealias CornerRadiusSpec = BonzaiBrand.Scale
typealias SpacingSpec = BonzaiBrand.Scale

extension BonzaiBrand {
  var commandIconSize: CGFloat { 24 }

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
