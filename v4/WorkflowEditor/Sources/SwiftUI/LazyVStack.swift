import SwiftUI

@Injectable
struct LazyVStack<Content: View>: View {
  @Spacing var spacing
  let alignment: HorizontalAlignment
  private let makeContent: () -> Content
  let pinnedViews: PinnedScrollableViews
  let spacingKeyPath: KeyPath<SpacingSpec, Double>?
  let spacingOverride: Double?

  init(@ViewBuilder content: @escaping () -> Content) {
    alignment = .leading
    makeContent = content
    pinnedViews = []
    spacingKeyPath = nil
    spacingOverride = nil
  }

  init(
    alignment: HorizontalAlignment = .leading,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    self.pinnedViews = pinnedViews
    spacingKeyPath = nil
    spacingOverride = nil
  }

  init(
    spacing: Double = 0,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: @escaping () -> Content,
  ) {
    alignment = .leading
    makeContent = content
    self.pinnedViews = pinnedViews
    spacingKeyPath = nil
    spacingOverride = spacing
  }

  init(
    spacing: KeyPath<SpacingSpec, Double>,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: @escaping () -> Content,
  ) {
    alignment = .leading
    makeContent = content
    self.pinnedViews = pinnedViews
    spacingKeyPath = spacing
    spacingOverride = nil
  }

  init(
    alignment: HorizontalAlignment = .leading,
    spacing: Double = 0,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    self.pinnedViews = pinnedViews
    spacingKeyPath = nil
    spacingOverride = spacing
  }

  init(
    alignment: HorizontalAlignment = .leading,
    spacing: KeyPath<SpacingSpec, Double>,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    self.pinnedViews = pinnedViews
    spacingKeyPath = spacing
    spacingOverride = nil
  }

  init(
    alignment: HorizontalAlignment = .leading,
    spacing: Double? = nil,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: @escaping () -> Content,
  ) {
    self.alignment = alignment
    makeContent = content
    self.pinnedViews = pinnedViews
    spacingKeyPath = nil
    spacingOverride = spacing
  }

  var content: some View {
    let resolvedSpacing = spacingOverride ?? spacingKeyPath.map { spacing[keyPath: $0] } ?? spacing.small

    SwiftUI.LazyVStack(
      alignment: alignment,
      spacing: resolvedSpacing,
      pinnedViews: pinnedViews,
    ) {
      makeContent()
    }
  }
}
