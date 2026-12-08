import Bonzai
import SwiftUI

typealias CornerRadiusSpec = BonzaiBrand.Scale
typealias SpacingSpec = BonzaiBrand.Scale

extension BonzaiBrand {
  static let keyboardCowboy: Self = {
    let cornerRadius = Scale(extraLarge: 24, large: 16, medium: 8, small: 4)
    let spacing = Scale(extraLarge: 24, large: 16, medium: 8, small: 4)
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
