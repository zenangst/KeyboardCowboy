import SwiftUI

@Injectable
struct HStack<Content: View>: View {
  @Spacing var spacing
  let alignment: VerticalAlignment
  private let makeContent: () -> Content
  let spacingKeyPath: KeyPath<SpacingSpec, Double>?
  let spacingOverride: Double?

  init(@ViewBuilder content: @escaping () -> Content) {
    alignment = .center
    makeContent = content
    spacingKeyPath = nil
    spacingOverride = nil
  }

  init(
    alignment: VerticalAlignment = .center,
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
    alignment = .center
    makeContent = content
    spacingKeyPath = nil
    spacingOverride = spacing
  }

  init(
    spacing: KeyPath<SpacingSpec, Double>,
    @ViewBuilder content: @escaping () -> Content,
  ) {
    alignment = .center
    makeContent = content
    spacingKeyPath = spacing
    spacingOverride = nil
  }

  init(
    alignment: VerticalAlignment = .center,
    spacing: Double = 0,
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    spacingKeyPath = nil
    spacingOverride = spacing
  }

  init(
    alignment: VerticalAlignment = .center,
    spacing: KeyPath<SpacingSpec, Double>,
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    spacingKeyPath = spacing
    spacingOverride = nil
  }

  init(
    alignment: VerticalAlignment = .center,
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

    SwiftUI.HStack(alignment: alignment, spacing: resolvedSpacing) {
      makeContent()
    }
  }
}
