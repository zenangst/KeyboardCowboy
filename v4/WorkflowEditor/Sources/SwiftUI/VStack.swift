import SwiftUI

@Injectable
struct VStack<Content: View>: View {
  @Spacing var spacing
  let alignment: HorizontalAlignment
  private let makeContent: () -> Content
  let spacingKeyPath: KeyPath<SpacingSpec, Double>?
  let spacingOverride: Double?

  init(@ViewBuilder content: @escaping () -> Content) {
    alignment = .leading
    makeContent = content
    spacingKeyPath = nil
    spacingOverride = nil
  }

  init(
    alignment: HorizontalAlignment = .leading,
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    spacingKeyPath = nil
    spacingOverride = nil
  }

  init(
    spacing: Double = 0,
    @ViewBuilder content: @escaping () -> Content,
  ) {
    alignment = .leading
    makeContent = content
    spacingKeyPath = nil
    spacingOverride = spacing
  }

  init(
    spacing: KeyPath<SpacingSpec, Double>,
    @ViewBuilder content: @escaping () -> Content,
  ) {
    alignment = .leading
    makeContent = content
    spacingKeyPath = spacing
    spacingOverride = nil
  }

  init(
    alignment: HorizontalAlignment = .leading,
    spacing: Double = 0,
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    spacingKeyPath = nil
    spacingOverride = spacing
  }

  init(
    alignment: HorizontalAlignment = .leading,
    spacing: KeyPath<SpacingSpec, Double>,
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    spacingKeyPath = spacing
    spacingOverride = nil
  }

  init(
    alignment: HorizontalAlignment = .leading,
    spacing: Double? = nil,
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    spacingKeyPath = nil
    spacingOverride = spacing
  }

  var content: some View {
    let resolvedSpacing = spacingOverride ?? spacingKeyPath.map { spacing[keyPath: $0] } ?? spacing.medium

    SwiftUI.VStack(alignment: alignment, spacing: resolvedSpacing) {
      makeContent()
    }
  }
}
