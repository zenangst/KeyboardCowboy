import AppKit
import Commands
import CoreGraphics

extension Operation {
  @MainActor
  struct HideAllApps {
    struct Window {
      let id: Int
      let pid: Int32
      let owner: String
      let frame: CGRect
      let alpha: Double
    }

    struct Application {
      let pid: Int32
      let launchDate: Date?
      let bundleID: String?
      let bundleURL: URL?
      let isRegular: Bool
      let isHidden: @MainActor () -> Bool
      let hide: @MainActor () -> Void
    }

    let screens: @MainActor () -> [CGRect]
    let applications: @MainActor () -> [Application]
    let windows: @MainActor () -> [Window]
    let ownBundleID: String?
    let ownPID: Int32
    let pause: @MainActor () async throws -> Void

    func callAsFunction(_ commands: [Command.Application], canHide: @MainActor () -> Bool = { true }) async throws {
      try Task.checkCancellation()
      guard canHide() else { return }

      let frames = screens()
      guard let main = frames.first else { return }

      let apps = applications()
      let targetID = commands.last?.application.bundleIdentifier
      let targetPID = try commands.last.flatMap { try verifiedTargetPID($0, in: apps) }
      let opens = commands.filter { $0.action == .open || $0.action == .unhide }
      let protectedIDs = Set(opens.map(\.application.bundleIdentifier) + [ownBundleID].compactMap(\.self))
      let finder = "com.apple.finder"
      let hideFinderFirst = !opens.isEmpty && opens.allSatisfy { $0.action == .unhide }
        && !protectedIDs.contains(finder)
      let earlyFinder = hideFinderFirst ? apps.first { $0.bundleID == finder && $0.pid != ownPID } : nil
      let inventory = windows()
      let frame = targetPID.flatMap { pid in
        frames.first { visiblePIDs(in: $0, windows: inventory).contains(pid) }
      } ?? main
      let visible = visiblePIDs(in: frame, windows: inventory)
      let candidates = candidates(
        from: apps,
        visible: visible,
        targetID: targetID,
        protectedIDs: protectedIDs,
        excluding: earlyFinder?.pid,
      )

      // v3 activated Podcasts and posted global Cmd-H. Ordinary hide is not an equivalent fallback.
      guard !candidates.contains(where: { $0.bundleID == "com.apple.podcasts" }) else {
        throw SystemCommand.ExecutionError.unsupportedPodcastsHide
      }

      let pinned = candidates + apps.filter { $0.pid == targetPID || $0.pid == earlyFinder?.pid }
      try validate(pinned, in: apps)
      func wait() async throws {
        try await pause()
        try Task.checkCancellation()
        let current = applications()
        guard try commands.last.flatMap({ try verifiedTargetPID($0, in: current) }) == targetPID else {
          throw SystemCommand.ExecutionError.unverifiedHideTarget
        }

        try validate(pinned, in: current)
      }

      try Task.checkCancellation()
      if let earlyFinder, canHide() { earlyFinder.hide() }
      try await hide(candidates, canHide: canHide, wait: wait)
      // Wait only for apps we tried to hide; unrelated windows may remain visible.
      let attempted = Set(candidates.map(\.pid))
      guard !attempted.isEmpty else { return }

      for _ in 0 ..< 100 {
        try Task.checkCancellation()
        guard canHide() else { return }

        if visiblePIDs(in: frame, windows: windows()).isDisjoint(with: attempted) { return }
        try await wait()
      }
    }

    private func validate(_ pinned: [Application], in current: [Application]) throws {
      let byPID = Dictionary(grouping: current, by: \.pid)
      for app in pinned {
        guard app.pid > 0, let launch = app.launchDate, let matches = byPID[app.pid],
              matches.count == 1, let match = matches.first,
              match.launchDate == launch, match.bundleID == app.bundleID, match.bundleURL == app.bundleURL else {
          throw SystemCommand.ExecutionError.unverifiedHideTarget
        }
      }
    }

    private func verifiedTargetPID(_ command: Command.Application, in apps: [Application]) throws -> Int32? {
      let target = command.application
      guard !target.bundleIdentifier.isEmpty, target.path.hasPrefix("/") else {
        throw SystemCommand.ExecutionError.unverifiedHideTarget
      }

      let path = URL(filePath: target.path).standardizedFileURL.path
      var pid: Int32?
      for app in apps {
        let sameID = app.bundleID == target.bundleIdentifier
        let samePath = app.bundleURL?.standardizedFileURL.path == path
        guard sameID || samePath else { continue }
        guard sameID, samePath, app.pid > 0, pid == nil else {
          throw SystemCommand.ExecutionError.unverifiedHideTarget
        }

        pid = app.pid
      }
      // A later Open step may not have launched its target yet.
      return pid
    }

    private func hide(
      _ candidates: [Application], canHide: @MainActor () -> Bool, wait: @MainActor () async throws -> Void,
    ) async throws {
      for app in candidates {
        try Task.checkCancellation()
        guard canHide() else { return }

        app.hide()
        for _ in 0 ..< 10 {
          try Task.checkCancellation()
          guard canHide() else { return }

          if app.isHidden() { break }
          try await wait()
        }
      }
    }

    private func visiblePIDs(in frame: CGRect, windows: [Window]) -> Set<Int32> {
      let excluded = ["borders", "WindowManager", "Window Server"]
      return Set(windows.lazy
        .filter {
          $0.id > 0 && !excluded.contains($0.owner) && $0.frame.width > 300 && $0.frame.height > 200
            && $0.alpha == 1 && $0.frame.intersects(frame)
        }
        .map(\.pid))
    }

    private func candidates(
      from apps: [Application],
      visible: Set<Int32>,
      targetID: String?,
      protectedIDs: Set<String>,
      excluding excludedPID: Int32?,
    ) -> [Application] {
      apps.filter { app in
        guard app.pid != ownPID, app.pid != excludedPID, visible.contains(app.pid),
              app.isRegular, !app.isHidden(),
              let url = app.bundleURL, url.pathExtension == "app", !url.path.contains("Frameworks/")
        else { return false }

        return app.bundleID.map { $0 != targetID && !protectedIDs.contains($0) } ?? true
      }
    }

    static func live(limitingTo processIdentifiers: Set<Int32>? = nil) -> Self {
      Self(
        screens: {
          guard let main = NSScreen.main, let primary = NSScreen.screens.first else { return [] }

          return ([main] + NSScreen.screens.filter { $0 != main }).map { screen in
            let frame = screen.visibleFrame
            return CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY,
                          width: frame.width, height: frame.height)
          }
        },
        applications: {
          NSWorkspace.shared
            .runningApplications
            .filter {
              !$0.isTerminated && (processIdentifiers?.contains($0.processIdentifier) ?? true)
            }
            .map { app in
              Application(
                pid: app.processIdentifier,
                launchDate: app.launchDate,
                bundleID: app.bundleIdentifier,
                bundleURL: app.bundleURL,
                isRegular: app.activationPolicy == .regular, isHidden: { app.isHidden },
                hide: { _ = app.hide() },
              )
            }
        },
        windows: {
          let rows = CGWindowListCopyWindowInfo([.excludeDesktopElements, .optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] ?? []
          return rows.compactMap { row in
            guard let id = row[kCGWindowNumber as String] as? Int,
                  let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  let alpha = row[kCGWindowAlpha as String] as? Double else { return nil }

            return Window(id: id, pid: pid, owner: row[kCGWindowOwnerName as String] as? String ?? "",
                          frame: frame, alpha: alpha)
          }
        },
        ownBundleID: Bundle.main.bundleIdentifier,
        ownPID: ProcessInfo.processInfo.processIdentifier,
        pause: { try await Task.sleep(for: .milliseconds(10)) },
      )
    }
  }
}
