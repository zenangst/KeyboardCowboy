import Commands
import Configuration
import Foundation
@testable import ServiceApp

enum RenameFixture {
  typealias Sim = RenameSimulation
  static let faults = [
    "ok",
    "existing",
    "missingGrant",
    "otherWorkflow",
    "sameGrant",
    "rejectedChord",
    "early",
    "revoked",
    "unrelated",
    "oldRequest",
    "otherSymbol",
    "revision",
    "focus",
    "extraSheet",
    "duplicate",
    "wrongID",
    "otherButton",
    "otherSheet",
    "disabled",
    "notPressable",
    "replaced",
    "stale",
    "lateRevocation",
    "failedPress",
    "noReceipt",
    "foreignReceipt",
    "noSessionGrant",
    "wrongSessionGrant",
    "sessionRevoked",
  ]

  static func check(_ workflow: ConfigurationDocument.Workflow, fault: String) -> Bool {
    let ids = workflow.commands.map(\.id)
    var grant = Sim.Review(workflow: workflow.id, context: context(), permissions: [ids[0]: UUID(), ids[1]: UUID()])
    if fault == "sameGrant" { grant.permissions[ids[1]] = grant.permissions[ids[0]] }
    if fault == "otherWorkflow" { grant.workflow = "unrelated" }
    if fault == "missingGrant" { grant.permissions[ids[1]] = nil }
    let plan = Sim(workflow: workflow, review: grant)
    var state = Sim.Observation(context: grant.context)
    var approved: Sim.Session?
    if fault == "existing" { state.sheets = [UUID()] }
    var elapsed = Duration.zero
    var trace = [String]()
    var reads = 0
    func observe() -> Sim.Observation {
      reads += 1
      if reads == 3 {
        if fault == "replaced" { state.sheets = [UUID()] }
        if fault == "stale" { state.session?.generation = UUID() }
        if fault == "lateRevocation" { grant.permissions[ids[1]] = UUID() }
        if fault == "sessionRevoked" { approved = nil }
      }
      return state
    }
    func perform(_ effect: Sim.Effect) -> Bool {
      switch effect {
      case let .chord(key, request):
        guard key == .init(label: "r", modifiers: [.control, .option]) else { return false }

        trace.append("chord")
        return present(request, fault: fault, state: &state, approved: &approved)
      case let .wait(delay):
        guard delay == .milliseconds(1000) else { return false }

        trace.append("wait")
        elapsed += fault == "early" ? .milliseconds(999) : delay
        if fault == "revoked" { grant.permissions[ids[0]] = UUID() }
        if fault == "revision" { state.context.revision = UUID() }
        if fault == "focus" { state.context.destination.systemFocusedPID += 1 }
      case let .press(session, button):
        trace.append("press")
        guard state.session == session, state.controls == [button], fault != "failedPress" else { return false }

        state = .init(context: grant.context, confirmed: fault == "noReceipt" ? nil : session)
        if fault == "foreignReceipt" { state.confirmed?.generation = UUID() }
      }
      return true
    }
    func run() -> Bool {
      plan.run(current: { grant }, observe: observe, now: { elapsed }, approvedSession: { approved }, perform: perform)
    }
    let result = run()
    let expected = expectedTrace(fault)
    return result == (fault == "ok") && trace == expected && !run() && trace == expected
  }

  private static func expectedTrace(_ fault: String) -> [String] {
    let count = switch fault {
    case "existing", "missingGrant", "otherWorkflow", "sameGrant", "invalid": 0
    case "rejectedChord": 1
    case "ok", "failedPress", "noReceipt", "foreignReceipt": 3
    default: 2
    }
    return Array(["chord", "wait", "press"].prefix(count))
  }

  private static func present(
    _ request: UUID,
    fault: String,
    state: inout Sim.Observation,
    approved: inout Sim.Session?,
  ) -> Bool {
    let context = state.context
    let sheet = UUID()
    var button = Sim.Control(
      id: UUID(),
      owner: context.destination,
      container: sheet,
      role: .button,
      property: .identifier,
      value: "_NS:35",
    )
    var session = Sim.Session(
      request: request,
      generation: UUID(),
      sheet: sheet,
      button: button.id,
      context: context,
    )
    if fault != "noSessionGrant" { approved = session }
    if fault == "wrongSessionGrant" { approved?.generation = UUID() }
    if fault == "oldRequest" { session.request = UUID() }
    if fault == "otherSymbol" { session.context.symbol = UUID() }
    if fault == "wrongID" { button.value = "_NS:350" }
    if fault == "otherButton" { button.id = UUID() }
    if fault == "otherSheet" { button.container = UUID() }
    if fault == "disabled" { button.enabled = false }
    if fault == "notPressable" { button.pressable = false }
    state.session = fault == "unrelated" ? nil : session
    state.sheets = fault == "extraSheet" ? [sheet, UUID()] : [sheet]
    state.controls = fault == "duplicate" ? [button, button] : [button]
    return fault != "rejectedChord"
  }

  private static func context() -> Sim.Context {
    let destination = XcodeChainSimulation.Destination(
      bundleID: "com.apple.dt.Xcode",
      window: .init(
        id: 3,
        pid: 42,
        launchDate: Date(timeIntervalSince1970: 1),
      ),
      element: UUID(),
      generation: UUID(),
      systemFocusedPID: 42,
    )
    return Sim.Context(
      destination: destination,
      configuration: UUID(),
      layout: UUID(),
      document: UUID(),
      revision: UUID(),
      symbol: UUID(),
    )
  }
}
