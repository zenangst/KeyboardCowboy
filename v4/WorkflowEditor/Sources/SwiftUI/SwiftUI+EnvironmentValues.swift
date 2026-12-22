import Bonzai
import SwiftUI

extension EnvironmentValues {
  @Entry var brand = BonzaiBrand.keyboardCowboy
  @Entry var cornerRadius: KeyPath<CornerRadiusSpec, Double>? = \.medium
  @Entry var cornerRadiusValue: Double?
  @Entry var inferredPadding: CGFloat = 0
  @Entry var spacing: KeyPath<SpacingSpec, Double>?
}
