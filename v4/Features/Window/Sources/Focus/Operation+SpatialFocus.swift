import AccessibilitySystem
import AppKit
import CoreGraphics
import os

extension Operation {
  @MainActor
  final class SpatialFocus {
    enum Selection {
      case center(CGRect, CGRect, CGFloat)
      case quarter(WindowFocus.Quarter, CGRect, CGFloat)
      case directional(DirectionalFocus)
      case spaceRing(WindowFocus.SpaceRing.Direction)
      case savedCycle(WindowFocus.SpaceRing.Direction, WindowFocus.SavedScope, NSRunningApplication)
      case stack(WindowFocus.StackCycle.Direction)

      var usesSpaceRing: Bool {
        if case .spaceRing = self { return true }
        return false
      }

      var filter: Filter {
        switch self {
        case .spaceRing, .stack: .space
        case .savedCycle(_, .stage, _): .stage
        case .savedCycle: .savedInventory
        default: .spatial
        }
      }
    }

    enum Filter { case space, spatial, stage, savedInventory }
    private let accessibility: AccessibilitySystem.Client
    private let processIdentifiers: Set<pid_t>?
    private var center = WindowFocus.CenterCycle()
    private var quarter = WindowFocus.QuarterCycle()
    private var spaceRing = WindowFocus.SpaceRing()
    private var savedRings: [WindowFocus.SavedScope: WindowFocus.StageRing] = [:]
    private var stack = WindowFocus.StackCycle()
    private var running = false
    private let revision = OSAllocatedUnfairLock(initialState: 0)
    private var spaceObserver: NSObjectProtocol?

    init(accessibility: AccessibilitySystem.Client, processIdentifiers: Set<pid_t>? = nil) {
      self.accessibility = accessibility
      self.processIdentifiers = processIdentifiers
      spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main,
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.reset() }
      }
    }

    isolated deinit {
      if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }

    func reset() {
      revision.withLock { $0 &+= 1 }
      resetCycles()
      spaceRing.reset()
      savedRings.removeAll()
      stack.reset()
    }

    func observeStageFocus(windowID: CGWindowID, owner: pid_t) {
      guard NSWorkspace.shared.frontmostApplication?.processIdentifier == owner else { return }

      let windows = Self.inventory(filter: .savedInventory)
      let entry = WindowFocus.StageRing.Entry(windowID: windowID, owner: owner)
      for scope: WindowFocus.SavedScope in [.app, .space, .stage] {
        savedRings[scope, default: .init()].observe(entry, in: windows, scope: scope)
      }
    }

    func callAsFunction(_ selection: Selection) async throws -> Bool {
      try Task.checkCancellation()
      guard !running, let source = NSWorkspace.shared.frontmostApplication,
            processIdentifiers?.contains(source.processIdentifier) ?? true,
            source.processIdentifier != getpid() else { return false }

      if case let .savedCycle(_, _, original) = selection, source != original { return false }

      running = true
      let usesSpaceRing = selection.usesSpaceRing
      defer {
        if usesSpaceRing { spaceRing.cancelSelection() }
        if case let .savedCycle(_, scope, _) = selection { savedRings[scope]?.cancelSelection() }
        running = false
      }
      let stamp = revision.withLock { $0 }
      guard let focused = try await focusedID(of: source.processIdentifier),
            revision.withLock({ $0 }) == stamp, NSWorkspace.shared.frontmostApplication == source else { return false }

      let filter = selection.filter
      let inventory = Self.inventory(filter: filter)
      let anchors = inventory.filter { $0.id == focused }
      guard anchors.count == 1, let anchor = anchors.first, anchor.owner == source.processIdentifier else {
        return false
      }

      let eligible = inventory.filter {
        guard processIdentifiers?.contains($0.owner) ?? true,
              $0.owner != getpid(), let app = NSRunningApplication(processIdentifier: $0.owner) else { return false }

        return !app.isHidden && !app.isTerminated
      }
      let context = Context(source: source, anchor: anchor, stamp: stamp, filter: filter)
      let selected = try await select(selection, in: eligible, context: context)
      return try await focus(selected, selection: selection, eligible: eligible, context: context)
    }
  }
}

extension Operation.SpatialFocus {
  private typealias Window = WindowFocus.SpaceRing.Window
  private struct Context {
    let source: NSRunningApplication
    let anchor: Window
    let stamp: Int
    let filter: Filter
  }

  private func select(_ selection: Selection, in eligible: [Window], context: Context) async throws -> CGWindowID? {
    let anchor = context.anchor
    let focused = anchor.id
    let source = context.source
    let stamp = context.stamp
    switch selection {
    case let .center(display, visibleFrame, spacing):
      return center.select(
        in: display,
        visibleFrame: visibleFrame,
        spacing: spacing,
        windows: eligible.map(\.spatialWindow),
        focusedWindowID: focused,
      )
    case let .quarter(region, display, spacing):
      center.reset()
      return quarter.select(
        region,
        in: display,
        spacing: spacing,
        windows: eligible.map(\.spatialWindow),
        focusedWindowID: focused,
      )
    case let .directional(operation):
      resetCycles()
      return try await accessibility.withApplication(processIdentifier: anchor.owner) { [revision] session in
        try operation(
          anchorID: focused,
          candidates: eligible,
          session: session,
          isCurrent: { revision.withLock { $0 } == stamp && NSWorkspace.shared.frontmostApplication == source },
        )
      }
    case let .spaceRing(direction):
      center.reset()
      guard eligible.contains(anchor) else { return nil }

      spaceRing.update(eligible)
      spaceRing.observeFocus(windowID: focused, owner: source.processIdentifier)
      return spaceRing.select(direction, frontmostOwner: source.processIdentifier)?.id
    case let .stack(direction):
      return stack.select(direction, windows: eligible.map(\.spatialWindow), focusedWindowID: focused)
    case let .savedCycle(direction, scope, _):
      center.reset()
      savedRings[scope, default: .init()].observe(
        .init(windowID: focused, owner: source.processIdentifier),
        in: eligible,
        scope: scope,
      )
      return savedRings[scope]?.select(direction)
    }
  }

  private func focus(
    _ initial: CGWindowID?, selection: Selection, eligible: [Window], context: Context,
  ) async throws -> Bool {
    var selected = initial
    let source = context.source
    let focused = context.anchor.id
    let stamp = context.stamp
    let stackDirection: WindowFocus.StackCycle.Direction? = if case let .stack(direction) = selection {
      direction
    } else { nil }
    let ringDirection: WindowFocus.SpaceRing.Direction? = if case let .spaceRing(direction) = selection {
      direction
    } else { nil }
    var excluded: Set<CGWindowID> = []
    while let id = selected {
      guard let candidate = eligible.first(where: { $0.id == id }),
            let target = NSRunningApplication(processIdentifier: candidate.owner),
            try await focusedID(of: source.processIdentifier) == focused,
            revision.withLock({ $0 }) == stamp,
            NSWorkspace.shared.frontmostApplication == source else { return false }

      let skipDialogs = stackDirection != nil || ringDirection != nil
      let result = try await raise(candidate, in: target, context: context, skipDialogs: skipDialogs)
      try Task.checkCancellation()
      guard revision.withLock({ $0 }) == stamp else { return false }

      // Only skip confirmed ineligible targets. Never retarget after attempting a raise.
      if result == .ineligible {
        excluded.insert(id)
        if let stackDirection {
          selected = stack.target(stackDirection, from: focused, excluding: excluded)
        } else if let ringDirection {
          selected = spaceRing.select(ringDirection, frontmostOwner: source.processIdentifier, excluding: excluded)?
            .id
        } else {
          return false
        }
        continue
      }
      return try await confirm(result, candidate: candidate, target: target, selection: selection, context: context)
    }
    return false
  }

  private func confirm(
    _ result: Operation.RaiseVerifiedWindow.Result, candidate: Window, target: NSRunningApplication,
    selection: Selection, context: Context,
  ) async throws -> Bool {
    let source = context.source
    let id = candidate.id
    guard result == .raised || result == .activated,
          Self.isCurrent(candidate, in: target, inventory: Self.inventory(filter: context.filter))
    else { return false }

    if result == .raised, NSWorkspace.shared.frontmostApplication != target {
      guard NSWorkspace.shared.frontmostApplication == source, target.activate(from: source) else { return false }
    }
    let observed = try await focusedID(of: candidate.owner)
    guard revision.withLock({ $0 }) == context.stamp, NSWorkspace.shared.frontmostApplication == target, observed == id
    else { return false }

    if selection.usesSpaceRing { spaceRing.observeFocus(windowID: id, owner: candidate.owner) }
    if case .savedCycle = selection { observeStageFocus(windowID: id, owner: candidate.owner) }
    return true
  }

  private func raise(
    _ candidate: Window, in target: NSRunningApplication, context: Context, skipDialogs: Bool,
  ) async throws -> Operation.RaiseVerifiedWindow.Result {
    let source = context.source
    let anchor = context.anchor
    let stamp = context.stamp
    let filter = context.filter
    return try await accessibility.withApplication(processIdentifier: candidate.owner) { [revision] session in
      try Operation.RaiseVerifiedWindow.run(
        id: candidate.id, windows: session.windows,
        identity: { try session.windowIDCandidate(for: $0, matching: candidate.id) },
        isCurrent: {
          if source == target {
            guard let current = try session.focusedWindow(),
                  try session.windowIDCandidate(for: current) == anchor.id else { return false }
          }
          let fresh = Self.inventory(filter: filter)
          return !target.isHidden && !target.isTerminated && !source.isHidden && !source.isTerminated
            && Self.isSelectionCurrent(
              anchor: anchor,
              target: candidate,
              in: fresh,
              originalAppIsFrontmost: NSWorkspace.shared.frontmostApplication == source,
            )
            && revision.withLock { $0 } == stamp
        },
        isEligible: {
          // Some apps expose non-key overlays as layer-zero AX system dialogs.
          !skipDialogs
            || (try? session.read(.subrole, of: $0)) != NSAccessibility.Subrole.systemDialog.rawValue
        },
        raise: {
          try session.checkpoint()
          try session.perform(.raise, on: $0)
        },
        activateFocused: { window in
          guard source != target, try session.focusedWindow() == window,
                NSWorkspace.shared.frontmostApplication == source, revision.withLock({ $0 }) == stamp
          else { return false }

          do {
            try session.write(.frontmost, value: true, to: session.application)
            return true
          } catch let failure as AccessibilitySystem.Failure where failure.kind == .attributeUnsupported {
            return false
          }
        },
      )
    }
  }

  private func resetCycles() {
    center.reset()
    quarter.reset()
  }

  private func focusedID(of pid: pid_t) async throws -> CGWindowID? {
    try await accessibility.withApplication(processIdentifier: pid) { session in
      guard let window = try session.focusedWindow() else { return nil }

      return try session.windowIDCandidate(for: window)
    }
  }

  private nonisolated static func isCurrent(
    _ candidate: WindowFocus.SpaceRing.Window,
    in app: NSRunningApplication,
    inventory: [WindowFocus.SpaceRing.Window],
  ) -> Bool {
    !app.isHidden && !app.isTerminated && stillPresent(candidate, in: inventory)
  }

  nonisolated static func isSelectionCurrent(
    anchor: WindowFocus.SpaceRing.Window, target: WindowFocus.SpaceRing.Window,
    in inventory: [WindowFocus.SpaceRing.Window], originalAppIsFrontmost: Bool,
  ) -> Bool {
    originalAppIsFrontmost && stillPresent(anchor, in: inventory) && stillPresent(target, in: inventory)
  }

  private nonisolated static func stillPresent(
    _ candidate: WindowFocus.SpaceRing.Window, in inventory: [WindowFocus.SpaceRing.Window],
  ) -> Bool {
    let matches = inventory.filter { $0.id == candidate.id }
    return matches.count == 1 && matches[0].owner == candidate.owner
      && matches[0].frame == candidate.frame
  }

  private nonisolated static func inventory(filter: Filter) -> [WindowFocus.SpaceRing.Window] {
    guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] else { return [] }

    return rows.compactMap { row in
      // System overlays can cover the display without exposing a raisable AX window.
      guard row[kCGWindowLayer as String] as? Int == 0,
            let id = row[kCGWindowNumber as String] as? CGWindowID, id != 0,
            let owner = row[kCGWindowOwnerPID as String] as? pid_t, owner > 0,
            let alpha = row[kCGWindowAlpha as String] as? Double,
            let bounds = row[kCGWindowBounds as String] as? [String: Any],
            let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }

      let name = row[kCGWindowOwnerName as String] as? String
      guard filter == .stage || filter == .savedInventory || name != nil else { return nil }

      let window = WindowFocus.SpaceRing.Window(
        id: id,
        owner: owner,
        frame: frame,
        alpha: alpha,
        ownerName: name ?? "",
      )
      switch filter {
      case .space: return window.isEligible ? window : nil
      case .spatial: return window.isSpatiallyEligible ? window : nil
      case .savedInventory: return row[kCGWindowIsOnscreen as String] as? Bool == true && window
        .isEligible ? window : nil
      case .stage:
        guard row[kCGWindowIsOnscreen as String] as? Bool == true else { return nil }

        return window.isStageEligible ? window : nil
      }
    }
  }
}
