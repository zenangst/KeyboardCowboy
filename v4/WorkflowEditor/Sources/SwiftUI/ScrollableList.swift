import SwiftUI

/// Scrolls rows when present. Renders missing and empty states outside the scroll view.
@Injectable
struct ScrollableList<
  Items: RandomAccessCollection, Row: View, NoSource: View, Empty: View,
>: View where Items.Element: Identifiable {
  private let items: Items?
  private let row: (Items.Element) -> Row
  private let noSource: () -> NoSource
  private let empty: () -> Empty
  private let axis: Axis.Set
  private let spacing: KeyPath<SpacingSpec, Double>

  init(
    _ items: Items?,
    axis: Axis.Set = .vertical,
    spacing: KeyPath<SpacingSpec, Double> = \.none,
    @ViewBuilder row: @escaping (Items.Element) -> Row,
    @ViewBuilder noSource: @escaping () -> NoSource,
    @ViewBuilder empty: @escaping () -> Empty,
  ) {
    self.items = items
    self.axis = axis
    self.spacing = spacing
    self.row = row
    self.noSource = noSource
    self.empty = empty
  }

  var content: some View {
    switch items {
    case nil:
      noSource()
    case let .some(items) where items.isEmpty:
      empty()
    case let .some(items):
      ScrollView(axis) {
        let content = ForEach(items, content: row)

        if axis == [.vertical] {
          VStack(spacing: spacing) { content }
        } else if axis == [.horizontal] {
          HStack(spacing: spacing) { content }
        } else {
          content
        }
      }
    }
  }
}
