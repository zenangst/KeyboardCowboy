import SwiftUI

/// Renders an optional collection without owning layout or selection.
@Injectable
struct ContentList<
  Items: RandomAccessCollection, Row: View, NoSource: View, Empty: View,
>: View where Items.Element: Identifiable {
  private let items: Items?
  private let row: (Items.Element) -> Row
  private let noSource: () -> NoSource
  private let empty: () -> Empty

  init(
    _ items: Items?,
    @ViewBuilder row: @escaping (Items.Element) -> Row,
    @ViewBuilder noSource: @escaping () -> NoSource,
    @ViewBuilder empty: @escaping () -> Empty,
  ) {
    self.items = items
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
      ForEach(items, content: row)
    }
  }
}
