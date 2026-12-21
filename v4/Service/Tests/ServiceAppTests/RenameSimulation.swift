import Commands
import Configuration
import Foundation

/// Test-only, single-use evidence. A new sheet and an AX identifier cannot establish a rename session.
final class RenameSimulation {
  typealias Control = XcodeChainSimulation.Control
  typealias Key = Command.KeyboardSequence.LayoutPlayback.Key

  struct Context: Equatable {
    var destination: XcodeChainSimulation.Destination
    var configuration, layout, document, revision, symbol: UUID
  }

  struct Session: Equatable {
    var request, generation, sheet, button: UUID
    var context: Context
  }

  struct Observation: Equatable {
    var context: Context
    var sheets: [UUID] = []
    var controls: [Control] = []
    var session: Session?
    var confirmed: Session?
  }

  struct Review: Equatable {
    var workflow: String
    var context: Context
    var permissions: [String: UUID]
  }

  enum Effect {
    case chord(Key, UUID)
    case wait(Duration)
    case press(Session, Control)
  }

  private var review: Review?
  private let workflow: ConfigurationDocument.Workflow
  init(workflow: ConfigurationDocument.Workflow, review: Review) {
    self.workflow = workflow
    self.review = review
  }

  func run(
    current: () -> Review?,
    observe: () -> Observation?,
    now: () -> Duration,
    approvedSession: () -> Session?,
    perform: (Effect) -> Bool,
  ) -> Bool {
    guard let review else { return false }

    self.review = nil
    let rows = workflow.commands.filter(\.isEffectivelyEnabled)
    guard workflow.isEnabled, workflow.execution == "serial", workflow.id == review.workflow,
          rows.count == 2, review.permissions.count == 2, Set(review.permissions.values).count == 2,
          Set(rows.map(\.id)) == Set(review.permissions.keys),
          case let .keyboardSequence(sequence) = rows[0].content, sequence.isValid,
          let playback = sequence.layoutPlayback, playback.iterations == 1,
          playback.keys == [Key(label: "r", modifiers: [.control, .option])],
          let delay = sequence.meta.delay, delay == 1000, sequence.meta.notification == nil,
          sequence.meta.variableName == nil,
          case let .uiElement(action) = rows[1].content, action.isValid, action.role == .wildcard,
          action.property == .identifier, action.value == "_NS:35",
          (action.meta.delay ?? 0) == 0, action.meta.notification == nil, action.meta.variableName == nil,
          review.context.destination.valid else { return false }

    func authorized() -> Bool { !Task.isCancelled && current() == review }
    let request = UUID()
    let initial = Observation(context: review.context)
    guard observe() == initial, authorized(), perform(.chord(playback.keys[0], request)),
          authorized() else { return false }

    let start = now()
    let duration = Duration.milliseconds(delay)
    guard perform(.wait(duration)), now() - start >= duration, authorized(),
          let panel = observe(), panel.context == review.context, panel.confirmed == nil,
          let session = panel.session, session.context == review.context, session.request == request,
          panel.sheets == [session.sheet], approvedSession() == session else { return false }

    let matches = panel.controls.filter { $0.property == action.property && $0.value == action.value }
    guard matches.count == 1, let button = matches.first, button.id == session.button,
          button.owner == review.context.destination, button.container == session.sheet,
          button.role == .button, button.enabled, button.pressable,
          observe() == panel, approvedSession() == session, authorized(),
          perform(.press(session, button)) else { return false }

    return observe() == Observation(context: review.context, confirmed: session) && authorized()
  }
}
