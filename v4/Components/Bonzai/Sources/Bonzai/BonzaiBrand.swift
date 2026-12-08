/// App-supplied layout configuration. Bonzai does not choose product values.
public struct BonzaiBrand: Sendable {
  public struct Scale: Sendable, Hashable {
    public var none: Double { .zero }
    public let small: Double
    public let medium: Double
    public let large: Double
    public let extraLarge: Double

    public init(extraLarge: Double, large: Double, medium: Double, small: Double) {
      self.extraLarge = extraLarge
      self.large = large
      self.medium = medium
      self.small = small
    }
  }

  public let spacing: Scale
  public let cornerRadius: Scale
  public let card: SurfaceStyle

  public init(spacing: Scale, cornerRadius: Scale, card: SurfaceStyle) {
    self.spacing = spacing
    self.cornerRadius = cornerRadius
    self.card = card
  }
}
