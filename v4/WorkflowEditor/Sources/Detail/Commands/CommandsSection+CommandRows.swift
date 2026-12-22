import SwiftUI

extension DetailSplit.CommandsSection {
  @Injectable
  struct CommandRows<Card: View>: View {
    @FocusState private var focused: Bool
    @State private var selection: RowID?
    let rows: [Row]
    let scroll: ScrollViewProxy
    let enabled: Bool
    @ViewBuilder let card: (Row, Bool, @escaping () -> Void) -> Card

    var content: some View {
      VStack {
        ForEach(rows) { row in
          card(row, selection == row.id) {
            guard enabled else { return }

            selection = row.id
            focused = true
          }
          .id(row.id)
        }
      }
      .background {
        // Keep list focus out of the buttons' isFocused environment.
        Rectangle()
          .fill(.clear)
          .focusable(enabled && !rows.isEmpty)
          .focusEffectDisabled()
          .focused($focused)
          .accessibilityLabel("Commands")
          .onKeyPress(keys: [.upArrow, .downArrow], action: navigate)
      }
      .onChange(of: focused) { _, active in
        guard active else { return }

        if selection == nil { selection = rows.first?.id }
        if let selection { scroll.scrollTo(selection) }
      }
      .onChange(of: rows.map(\.id)) { _, ids in
        if let selection, !ids.contains(selection) { self.selection = focused ? ids.first : nil }
      }
    }

    private func navigate(_ press: KeyPress) -> KeyPress.Result {
      guard enabled, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]),
            let index = rows.firstIndex(where: { $0.id == selection }) else { return .ignored }

      let next = index + (press.key == .upArrow ? -1 : 1)
      if rows.indices.contains(next) {
        selection = rows[next].id
        scroll.scrollTo(rows[next].id)
      }
      return .handled
    }
  }
}
