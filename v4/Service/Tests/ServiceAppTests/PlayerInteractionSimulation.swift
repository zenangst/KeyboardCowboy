import Commands
import Configuration
import Foundation
import MouseFeature
@testable import ServiceApp

/// Offline only. All observations are injected; nil means incomplete evidence, not a miss.
enum PlayerInteractionSimulation {
  struct Player: Equatable {
    var window: WindowFocusTarget
    var document, element: UUID
    var frame: CGRect
  }

  struct Menu: Equatable {
    var generation, click: UUID
    var owner: Player
  }

  struct State: Equatable {
    var focusedPID: pid_t
    var players: [Player]
    var menu: Menu?
  }

  struct Item: Equatable {
    var element: UUID
    var menu: Menu
    var title: String
    var enabled = true
    var pressable = true
  }

  enum Effect {
    case focus(Player)
    case click(UUID, Player, CGPoint, right: Bool)
    case press(Item)
  }

  private static func labels(_ workflow: ConfigurationDocument.Workflow) -> (source: String, actions: [String])? {
    let rows = workflow.commands
    guard workflow.isEnabled, workflow.execution == "serial", rows.count == 6, rows.allSatisfy(\.isEffectivelyEnabled),
          Set(rows.map(\.id)).count == rows.count,
          case let .uiElement(source) = rows[0].content, source.property == .description,
          case let .mouse(left) = rows[1].content, case .click(.focused(.topLeading)) = left.kind,
          case let .mouse(first) = rows[2].content, case .rightClick(.focused(.topLeading)) = first.kind,
          case let .mouse(second) = rows[3].content, case .rightClick(.focused(.topLeading)) = second.kind,
          case let .uiElement(enter) = rows[4].content, enter.property == .title,
          case let .uiElement(exit) = rows[5].content, exit.property == .title, enter.value != exit.value,
          [source, enter, exit].allSatisfy({ $0.isValid && $0.role == .wildcard }),
          [source.meta, left.meta, first.meta, second.meta, enter.meta, exit.meta].allSatisfy({
            ($0.delay ?? 0) == 0 && $0.notification == nil && $0.variableName == nil
          }) else { return nil }

    return (source.value, [enter.value, exit.value])
  }

  static func simulate(
    _ workflow: ConfigurationDocument.Workflow,
    observe: (String) -> State?,
    focusedHit: (CGPoint) -> Player?,
    query: (String) -> [Item]?,
    perform: (Effect) -> Bool,
  ) -> Bool {
    guard let labels = labels(workflow),
          !Task.isCancelled, let initial = observe(labels.source), initial.menu == nil, initial.players.count == 1,
          let player = initial.players.first, player.window.id != 0, player.window.pid > 0,
          player.window.launchDate?.timeIntervalSinceReferenceDate.isFinite == true,
          initial.focusedPID == player.window.pid,
          player.frame.width > 5, player.frame.height > 5,
          [player.frame.minX, player.frame.minY, player.frame.maxX, player.frame.maxY].allSatisfy(\.isFinite)
    else { return false }

    func snapshot() -> State? {
      guard !Task.isCancelled, let state = observe(labels.source), state.players == initial.players,
            state.focusedPID == initial.focusedPID, !Task.isCancelled else { return nil }

      return state
    }
    func current(_ menu: Menu?) -> Bool {
      guard let state = snapshot() else { return false }

      return state.menu == menu
    }
    let point = Mouse.Anchor.topLeading.point(in: player.frame)
    func click(right: Bool, over menu: Menu?) -> UUID? {
      let token = UUID()
      guard current(menu), focusedHit(point) == player, current(menu), focusedHit(point) == player, current(menu),
            perform(.click(token, player, point, right: right)), !Task.isCancelled else { return nil }

      return token
    }
    func opened(by click: UUID) -> Menu? {
      guard let menu = snapshot()?.menu, menu.click == click, menu.owner == player, current(menu) else { return nil }

      return menu
    }

    guard current(nil), perform(.focus(player)), !Task.isCancelled, click(right: false, over: nil) != nil,
          let firstClick = click(right: true, over: nil), let firstMenu = opened(by: firstClick),
          let secondClick = click(right: true, over: firstMenu), let secondMenu = opened(by: secondClick),
          secondMenu.generation != firstMenu.generation else { return false }

    var pressed = false
    var dismissed = false
    for action in labels.actions {
      // A press can dismiss the menu. Still run the next saved query, but never press a replacement.
      guard let state = snapshot(), state.menu == secondMenu || (pressed && state.menu == nil),
            current(state.menu), let matches = query(action), matches.count <= 1,
            current(state.menu), let verified = query(action), verified == matches,
            current(state.menu) else { return false }

      dismissed = state.menu == nil
      guard let item = matches.first else { continue }
      guard state.menu == secondMenu, item.menu == secondMenu, item.enabled, item.pressable,
            item.title.utf8.elementsEqual(action.utf8), verified[0].title.utf8.elementsEqual(action.utf8),
            perform(.press(item)), !Task.isCancelled else { return false }

      pressed = true
    }
    guard pressed, let final = snapshot(),
          final.menu == nil || (!dismissed && final.menu == secondMenu) else { return false }

    return current(final.menu)
  }
}
