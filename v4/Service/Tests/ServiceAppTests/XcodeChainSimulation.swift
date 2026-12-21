import Commands
import Configuration
import Foundation
@testable import ServiceApp

/// Offline evidence only. A matching control or a successful press alone is not a postcondition.
enum XcodeChainSimulation {
  struct Destination: Equatable {
    var bundleID: String
    var window: WindowFocusTarget
    var element: UUID
    var generation: UUID
    var systemFocusedPID: pid_t

    var valid: Bool {
      bundleID == "com.apple.dt.Xcode" && window.id != 0 && window.pid > 0 && systemFocusedPID == window.pid &&
        window.launchDate?.timeIntervalSinceReferenceDate.isFinite == true
    }
  }

  struct Control: Equatable {
    var id: UUID
    var owner: Destination
    var container: UUID
    var role: Command.UIElement.Role
    var property: Command.UIElement.Property
    var value: String
    var enabled = true
    var pressable = true
    var position: CGPoint?
  }

  struct Repository: Equatable {
    var repository, worktree, branch, review: UUID
    var head: UUID
    var comments: Set<UUID>
    var approved, amend: Bool
  }

  struct Settings: Equatable {
    var openedBy: UUID
    var pane: UUID
    var selector: UUID?
    var choice: UUID
  }

  struct State: Equatable {
    var destination: Destination
    var windows: Set<UInt32>
    var sheet = false
    var controls: [Control] = []
    /// Expected results supplied independently of the observed controls, keyed by command ID.
    var expectedResults: [String: UUID] = [:]
    var repository: Repository?
    var settings: Settings?
    var closeTarget: Destination?
  }

  enum Effect: Equatable {
    case open(UUID, [String])
    case clickText(Control, CGPoint)
    case press(Control)
    case close(Destination, Command.KeyboardSequence.LayoutPlayback.Key)
  }

  private static func plain(_ meta: Command.Metadata) -> Bool {
    meta.notification == nil && meta.variableName == nil && (meta.delay ?? 0) == 0
  }

  private static func unique(_ action: Command.UIElement, in state: State, container: UUID) -> Control? {
    let matches = state.controls.filter {
      $0.role == action.role && $0.property == action.property && $0.value.utf8.elementsEqual(action.value.utf8)
    }
    guard matches.count == 1, let control = matches.first, control.owner == state.destination,
          state.controls.count(where: { $0.id == control.id }) == 1,
          control.container == container, control.enabled,
          control.role == .staticText || control.pressable else { return nil }

    return control
  }

  static func simulate(
    _ workflow: ConfigurationDocument.Workflow,
    observe: () -> State?,
    hit: (CGPoint) -> UUID?,
    perform: (Effect) -> Bool,
  ) -> Bool {
    let rows = workflow.commands.filter(\.isEffectivelyEnabled)
    let actions = rows.compactMap { row -> Command.UIElement? in
      guard case let .uiElement(action) = row.content, action.isValid, plain(action.meta) else { return nil }

      return action
    }
    guard workflow.isEnabled, !Task.isCancelled, let original = observe(), original.destination.valid, !original.sheet,
          original.windows.contains(original.destination.window.id), original.settings == nil else { return false }

    func advance(_ effect: Effect, from before: State) -> State? {
      guard observe() == before, !Task.isCancelled, perform(effect), !Task.isCancelled,
            let after = observe(), after.destination.valid, !after.sheet,
            after.expectedResults == original.expectedResults,
            after == observe() else { return nil }

      return after
    }
    if workflow.execution == "concurrent" {
      return reviewChanges(rows: rows, actions: actions, original: original, advance: advance)
    }
    guard workflow.execution == "serial" else { return false }

    return settings(rows: rows, actions: actions, original: original, advance: advance, hit: { point, id, opened in
      !Task.isCancelled && hit(point) == id && observe() == opened && !Task.isCancelled && hit(point) == id
    })
  }

  private static func reviewChanges(
    rows: [ConfigurationDocument.CommandRow], actions: [Command.UIElement], original: State,
    advance: (Effect, State) -> State?,
  ) -> Bool {
    guard actions.count == rows.count, actions.allSatisfy({ $0.role == .button }),
          var repository = original.repository, !repository.amend else { return false }

    let values = actions.map(\.value)
    var results = [Repository]()
    if values == ["Commit", "Comment", "Amend"] {
      guard actions.map(\.property) == [.description, .title, .description],
            let head = original.expectedResults[rows[0].id], head != repository.head,
            let comment = original.expectedResults[rows[1].id], head != comment,
            !repository.comments.contains(comment) else { return false }

      repository.head = head
      results.append(repository)
      repository.comments.insert(comment)
    } else {
      guard values == ["Approve", "Amend"], !repository.approved,
            actions.allSatisfy({ $0.property == .description }) else { return false }

      repository.approved = true
    }
    results.append(repository)
    repository.amend = true
    results.append(repository)

    var state = original
    for (action, expected) in zip(actions, results) {
      guard let button = unique(action, in: state, container: expected.review),
            let next = advance(.press(button), state), next.destination == original.destination,
            next.windows == original.windows, next.settings == nil, next.repository == expected else { return false }

      state = next
    }
    return true
  }

  private static func settings(
    rows: [ConfigurationDocument.CommandRow], actions: [Command.UIElement], original: State,
    advance: (Effect, State) -> State?, hit: (CGPoint, UUID, State) -> Bool,
  ) -> Bool {
    guard rows.count == 4, actions.count == 2,
          case let .menuBar(menu) = rows[0].content, menu.application == nil, plain(menu.meta),
          let path = menu.namedPath, path == ["Xcode", "Settings…"],
          actions[0].role == .staticText, actions[0].value == "General", actions[0].searchScope == nil,
          actions[1].role == .button, actions[1].property == .description,
          ["AppearanceLight", "AppearanceDark"].contains(actions[1].value),
          Set(rows.map(\.id)).count == rows.count,
          let expectedPane = original.expectedResults[rows[1].id],
          let expectedChoice = original.expectedResults[rows[2].id], expectedChoice != expectedPane,
          case let .keyboardSequence(close) = rows[3].content, plain(close.meta), close.isValid,
          let playback = close.layoutPlayback, playback.iterations == 1,
          playback.keys == [.init(label: "w", modifiers: [.command])] else { return false }

    let token = UUID()
    guard let opened = advance(.open(token, path), original),
          let settings = opened.settings, settings.openedBy == token, settings.selector == nil,
          opened.repository == original.repository,
          !original.windows.contains(opened.destination.window.id),
          opened.windows == original.windows.union([opened.destination.window.id]),
          opened.destination.window == original.destination.window.replacingWindow(with: opened.destination.window.id),
          opened.destination.generation == original.destination.generation,
          opened.destination.element != original.destination.element,
          let selector = unique(actions[0], in: opened, container: opened.destination.element),
          let point = selector.position, point.x.isFinite, point.y.isFinite,
          hit(point, selector.id, opened),
          let selected = advance(.clickText(selector, point), opened), selected.destination == opened.destination,
          selected.windows == opened.windows, selected.repository == original.repository, let pane = selected.settings,
          pane.openedBy == token,
          pane.selector == selector.id, pane.pane != settings.pane, pane.pane == expectedPane,
          let choice = unique(actions[1], in: selected, container: pane.pane), choice.id == expectedChoice,
          choice.id != selector.id, choice.id != pane.choice,
          let changed = advance(.press(choice), selected), changed.destination == opened.destination,
          changed.windows == opened.windows, changed.controls == selected.controls,
          changed.repository == original.repository else { return false }

    var expected = pane
    expected.choice = choice.id
    guard changed.settings == expected, changed.closeTarget == opened.destination,
          let restored = advance(.close(opened.destination, playback.keys[0]), changed) else { return false }

    return restored == original
  }
}
