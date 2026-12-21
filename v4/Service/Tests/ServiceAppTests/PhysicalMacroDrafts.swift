import Configuration
import Foundation
import HostInput
import KeyboardTriggers
import KeyCodeSystem
@testable import ServiceApp

/// Isolated scratch slots. No event source, activation, persistence or live effects.
@MainActor
final class PhysicalMacroDrafts {
  private enum Phase: Equatable {
    case planned, reviewing, authorized(Authorization), running(Authorization)
  }

  private let current: () -> Context?
  private let observeFocus: () -> FocusObservation?
  private let observedTermination: () -> ProcessTermination?
  private let commandPermissions: () -> Permissions
  // Use one context snapshot per synchronous operation, including the occupancy check.
  private var scope: MacroSession.Scope?
  private lazy var slots = MacroSession { [weak self] in
    guard let self else { return nil }

    if let playback, case let .running(grant) = playback.phase {
      return runningScope(for: grant)
    }
    return scope
  }

  private var pending: Draft?
  private(set) var outstandingKey: OutstandingKey?
  private var edgeInFlight = false
  private var saved: [MacroSession.Key: Draft] = [:]
  private struct Playback {
    let id: UUID
    let draft: Draft
    let review: Review
    var phase: Phase
  }

  private var playback: Playback?

  init(
    current: @escaping () -> Context?,
    observeFocus: @escaping () -> FocusObservation?,
    observedTermination: @escaping () -> ProcessTermination? = { nil },
    commandPermissions: @escaping () -> Permissions = { [:] },
  ) {
    self.observeFocus = observeFocus
    self.observedTermination = observedTermination
    self.commandPermissions = commandPermissions
    // Reject a focus transition while the context snapshot is being read.
    self.current = {
      guard let before = observeFocus(), let context = current(), before.matches(context),
            observeFocus() == before else { return nil }

      return context
    }
  }

  func steps(for stroke: MacroSession.Stroke) -> [MacroSession.Step]? {
    scope = current()?.scope
    return slots.recording(for: stroke)
  }

  func stage(_ change: Change, at slot: KeyboardTriggers.SavedShortcut) -> UUID? {
    guard outstandingKey == nil, pending == nil, playback == nil, let context = current(),
          let stroke = context.available(slot) else { return nil }

    scope = context.scope
    let occupied = slots.recording(for: stroke) != nil
    let steps: [MacroSession.Step]?
    var recording = false
    switch change {
    case let .create(value) where !occupied && !value.isEmpty: steps = value
    case let .replace(value) where occupied && !value.isEmpty: steps = value
    case .delete where occupied: steps = nil
    case let .record(intent) where occupied == (intent == .replace):
      steps = []
      recording = true
    default: return nil
    }
    guard let id = slots.begin(steps == nil ? .remove : .record) else { return nil }
    guard slots.choose(stroke, for: id) else {
      slots.cancel()
      return nil
    }

    var draft = Draft(
      id: id,
      slot: slot,
      stroke: stroke,
      scope: context.scope,
      target: context.target,
      revision: context.revision,
      layout: context.layout.fingerprint,
      recording: recording,
    )
    for step in steps ?? [] {
      guard draft.bind(step, in: context), slots.append(step, to: id) else {
        slots.cancel()
        return nil
      }
    }

    pending = draft
    return id
  }

  private func validContext(for draft: Draft) -> Context? {
    guard !Task.isCancelled, let context = current(), draft.matchesOrigin(context),
          context.layout.isCurrent else { return nil }

    return context
  }

  func inject(_ input: Input, into id: UUID) -> Result {
    guard let draft = pending, draft.id == id, draft.recording else { return .rejected }
    guard let context = validContext(for: draft) else {
      cancel(id)
      return .rejected
    }

    scope = context.scope
    let step: MacroSession.Step
    switch input {
    case .keyUp, .keyDown(_, repeating: true): return .ignored
    case .stop:
      pending?.recording = false
      return .stopped
    case let .keyDown(stroke, repeating: false):
      if stroke == draft.stroke {
        pending?.recording = false
        return .stopped
      }
      step = .tap(stroke)
    case let .workflow(reference): step = .workflow(reference)
    }
    guard pending?.bind(step, in: context) == true, slots.append(step, to: id) else {
      cancel(id)
      return .rejected
    }

    return .appended
  }

  func cancel(_ id: UUID) {
    if playback?.id == id {
      playback = nil
      slots.cancel()
      return
    }
    guard pending?.id == id else { return }

    pending = nil
    slots.cancel()
  }

  func confirm(_ id: UUID) -> Bool {
    guard let draft = pending, draft.id == id, !draft.recording else { return false }

    defer { cancel(id) }
    guard let context = validatedSlot(draft) else { return false }

    scope = context.scope
    guard slots.confirm(draft.stroke, for: id) else { return false }

    let key = MacroSession.Key(bundleID: context.scope.bundleID, stroke: draft.stroke)
    saved[key] = slots.recording(for: draft.stroke) == nil ? nil : draft
    return true
  }
}

extension PhysicalMacroDrafts {
  func planPlayback(at slot: KeyboardTriggers.SavedShortcut, iterations: Int = 1) -> UUID? {
    guard outstandingKey == nil, pending == nil, playback == nil, !Task.isCancelled, let context = current(),
          let stroke = context.available(slot),
          let draft = saved[.init(bundleID: context.scope.bundleID, stroke: stroke)],
          draft.matchesOrigin(context) else { return nil }

    scope = context.scope
    guard let steps = slots.recording(for: stroke), draft.matches(context.file) else { return nil }

    let id = UUID()
    let review = Review(
      recordingID: draft.id,
      stroke: stroke,
      steps: steps,
      iterations: min(10, max(1, iterations)),
      references: draft.references,
      commands: Set(draft.commands.map { CommandRequest(
        planID: id,
        command: $0,
      ) }),
      keyboardOutputs: draft.keyboardOutputs,
      scope: draft.scope,
      target: draft.target,
      revision: draft.revision,
      layout: draft.layout,
    )
    playback = Playback(id: id, draft: draft, review: review, phase: .planned)
    return id
  }

  func review(_ id: UUID) -> Review? {
    guard let plan = playback, plan.id == id, plan.phase == .planned else { return nil }

    return plan.review
  }

  private func permissions(for review: Review) -> Permissions? {
    let supplied = commandPermissions()
    var result = Permissions()
    for request in review.commands {
      guard let generation = supplied[request] else { return nil }

      result[request] = generation
    }
    guard Set(result.values).count == result.count else { return nil }

    return result
  }

  /// This decision is local to one simulation; it grants no workflow or system permissions.
  func authorize(_ id: UUID, decide: (Review) -> Bool) -> Authorization? {
    guard let plan = playback, plan.id == id, plan.phase == .planned else { return nil }

    playback?.phase = .reviewing
    guard let grants = permissions(for: plan.review), validatedSlot(plan.draft) != nil, playback?.id == id,
          decide(plan.review),
          permissions(for: plan.review) == grants, validatedSlot(plan.draft) != nil, playback?.id == id
    else {
      cancel(id)
      return nil
    }

    let authorization = Authorization(planID: id, permissions: grants)
    playback?.phase = .authorized(authorization)
    return authorization
  }

  private func validatedSlot(_ draft: Draft) -> Context? {
    guard let context = validContext(for: draft), context.available(draft.slot) == draft.stroke,
          draft.matches(context.file) else { return nil }

    return context
  }

  private func runningScope(for grant: Authorization) -> MacroSession.Scope? {
    guard let plan = playback, plan.phase == .running(grant),
          permissions(for: plan.review) == grant.permissions,
          let context = validatedSlot(plan.draft), playback?.id == grant.planID else { return nil }

    return context.scope
  }

  private func release(_ key: OutstandingKey, perform: (Effect) async throws -> Bool) async throws -> Bool {
    guard try await perform(.keyUp(key.request, key.stroke)) else { return false }

    outstandingKey = nil
    return true
  }

  /// Focus loss alone never proves exit. Retire the simulated key without sending an edge.
  func retireTerminatedKey(_ id: UUID) -> Bool {
    guard !edgeInFlight, !Task.isCancelled, let key = outstandingKey, key.id == id else { return false }

    edgeInFlight = true
    defer { edgeInFlight = false }
    guard let exit = observedTermination(), exit.scope == key.scope,
          exit.pid == key.target.pid, exit.launchDate == key.target.launchDate else { return false }

    if let focus = observeFocus(), focus.frontmostPID == exit.pid, focus.launchDate == exit.launchDate { return false }

    outstandingKey = nil
    return true
  }

  /// Explicit cleanup only. A failed or ambiguous release never resumes playback.
  func retryRelease(_ id: UUID, perform: (Effect) async throws -> Bool) async throws -> Bool {
    guard !edgeInFlight, !Task.isCancelled, let key = outstandingKey, key.id == id else { return false }

    edgeInFlight = true
    defer { edgeInFlight = false }
    guard let context = current(), context.scope == key.scope, context.target == key.target else { return false }

    return try await release(key, perform: perform)
  }

  func simulate(
    _ authorization: Authorization,
    wait: (Duration) async throws -> Void,
    perform: (Effect) async throws -> Bool,
  ) async throws -> Bool {
    guard let plan = playback, plan.phase == .authorized(authorization) else { return false }

    playback?.phase = .running(authorization)
    defer { cancel(plan.id) }
    return try await slots.play(plan.draft.stroke, iterations: plan.review.iterations, wait: wait) { step in
      switch step {
      case let .tap(stroke): try await pair(
          stroke, from: nil, plan: plan, authorization: authorization, perform: perform,
        )
      case let .workflow(id):
        try await playWorkflow(id, plan: plan, authorization: authorization, wait: wait, perform: perform)
      }
    }
  }

  private func playWorkflow(
    _ id: String, plan: Playback, authorization: Authorization,
    wait: (Duration) async throws -> Void, perform: (Effect) async throws -> Bool,
  ) async throws -> Bool {
    guard let schedule = plan.draft.schedules[id] else { return false }

    for step in schedule {
      guard runningScope(for: authorization) != nil else { return false }

      switch step {
      case let .command(leaf, keyboard):
        let request = CommandRequest(planID: plan.id, command: leaf)
        guard authorization.permissions[request] != nil else { return false }

        if keyboard == nil {
          guard try await perform(.command(request)) else { return false }

          continue
        }
        guard try await playKeys(request, plan: plan, authorization: authorization, perform: perform) else {
          return false
        }

      case let .delay(duration):
        try await wait(duration)
      }
    }
    return true
  }

  private func playKeys(
    _ request: CommandRequest, plan: Playback, authorization: Authorization, perform: (Effect) async throws -> Bool,
  ) async throws -> Bool {
    guard let outputs = plan.review.keyboardOutputs[request.command] else { return false }

    for stroke in outputs {
      guard try await pair(
        stroke, from: request, plan: plan, authorization: authorization, perform: perform,
      ) else { return false }
    }

    return true
  }

  private func pair(
    _ stroke: MacroSession.Stroke, from request: CommandRequest?, plan: Playback, authorization: Authorization,
    perform: (Effect) async throws -> Bool,
  ) async throws -> Bool {
    guard outstandingKey == nil, runningScope(for: authorization) != nil else { return false }

    // Reserve before suspension: cancellation can clear the plan while the sink owns the down.
    let key = OutstandingKey(scope: plan.draft.scope, target: plan.draft.target, request: request, stroke: stroke)
    outstandingKey = key
    edgeInFlight = true
    defer { edgeInFlight = false }
    do {
      guard try await perform(.keyDown(request, stroke)) else {
        outstandingKey = nil
        return false
      }
    } catch {
      // A throwing sink may have accepted the down before reporting cancellation.
      _ = try? await release(key, perform: perform)
      throw error
    }
    // Complete the accepted pair even if focus or permission changed on key-down.
    return try await release(key, perform: perform)
  }
}
