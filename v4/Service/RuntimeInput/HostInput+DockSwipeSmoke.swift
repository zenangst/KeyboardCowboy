#if DEBUG
  import AppKit
  import OSLog
  import Spaces

  package extension HostInput {
    @MainActor
    static func smokeDockSwipe(arguments: [String]) async {
      let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "DockSwipeSmoke")
      var arguments = arguments
      var travel = Spaces.SwipeTravel.standard
      if arguments.first == "--travel" {
        guard arguments.count > 1, let selected = Spaces.SwipeTravel(rawValue: arguments[1]) else {
          log.error("Expected --travel standard, reduced, minimal, or commit")
          return
        }

        travel = selected
        arguments.removeFirst(2)
      }
      guard let option = arguments.first,
            (arguments.count == 1 && Spaces.Direction(rawValue: option) != nil)
            || (option == "--check" && arguments.count == 1)
            || (["--check", "desktop"].contains(option) && arguments.count == 2 && Int(arguments[1]) != nil)
      else {
        log.error("Expected next, previous, desktop <number>, or --check [desktop-number]")
        return
      }
      guard Spaces.isSupported else {
        log.error("This probe only supports macOS 27")
        return
      }

      let probe = SwipeProbe(travel: travel, log: log)
      do {
        try await probe.run(option: option, arguments: arguments)
      } catch {
        log.error("Probe interrupted: \(error.localizedDescription, privacy: .public)")
      }
    }

    @MainActor private struct SwipeProbe {
      let travel: Spaces.SwipeTravel
      let log: Logger

      func run(option: String, arguments: [String]) async throws {
        let direction = Spaces.Direction(rawValue: option) ?? .next
        let permitted = Spaces.canPostSwipe
        if option != "--check", permitted {
          let action = option == "desktop" ? "jumping to Desktop \(arguments[1])" : "posting one \(option) swipe"
          try speak("Space swipe probe ready. Leave the pointer on the test display. In ten seconds, \(action).")
          try await Task.sleep(for: .seconds(10))
        }
        guard Spaces.prepareSwipe(direction, travel: travel) != nil else {
          log.error("Could not construct all three gesture phases. Nothing posted.")
          return
        }

        log
          .notice(
            """
            Gesture constructed with \(travel.rawValue, privacy: .public) travel; event posting allowed: \
            \(permitted, privacy: .public)
            """,
          )
        guard let start = Spaces.snapshot() else {
          log.error("Could not read Spaces for the pointer's display. Nothing posted.")
          return
        }

        log
          .notice(
            """
            Current Space: \(start.currentIndex + 1, privacy: .public) of \(start.orderedIDs.count, privacy: .public), \
            ID \(start.currentID, privacy: .public), display \(start.displayID, privacy: .public)
            """,
          )
        if arguments.count == 2, let number = Int(arguments[1]) {
          guard try await checkDesktop(number, start: start, post: option == "desktop" && permitted) else { return }
        } else if option != "--check", permitted {
          guard let expectedID = start.adjacent(to: direction) else {
            log.notice("No adjacent Space in that direction. Nothing posted.")
            return
          }

          _ = try await move(from: start, to: expectedID)
        }
        try speak("Space swipe probe complete.")
      }

      func checkDesktop(_ number: Int, start: Spaces.Snapshot, post: Bool) async throws -> Bool {
        guard let route = start.route(toDesktop: number) else {
          log.error("No Desktop \(number, privacy: .public) on this display")
          return false
        }

        log
          .notice(
            """
            Desktop \(number, privacy: .public), ID \(route.id, privacy: .public), swipe distance \
            \(route.steps, privacy: .public) (+next/-previous)
            """,
          )
        guard post else { return false }
        guard abs(route.steps) > 1 else {
          log.notice("Choose a desktop at least two swipes away to test the burst. Nothing posted.")
          return false
        }

        var history = Spaces.History()
        guard var current = try await move(from: start, to: route.id),
              history.recordJump(from: start, to: current, expectedID: route.id)
        else {
          try speak("Space jump verification failed. Stopping the probe.")
          return false
        }

        // Exercise the toggle in both directions and finish back at the origin.
        for _ in 0 ..< 3 {
          try speak("Going back to the previously used Space in five seconds.")
          try await Task.sleep(for: .seconds(5))
          guard let previous = history.previousSpace(in: current),
                let landed = try await move(from: current, to: previous),
                history.recordJump(from: current, to: landed, expectedID: previous)
          else {
            try speak("Space Back verification failed. Stopping the probe.")
            return false
          }

          current = landed
        }
        log.notice("Verified numbered jump and three Space Back toggles")
        return true
      }

      func speak(_ text: String) throws {
        let speech = Process()
        speech.executableURL = URL(filePath: "/usr/bin/say")
        speech.arguments = [text]
        try speech.run()
      }

      func move(from start: Spaces.Snapshot, to expectedID: UInt64) async throws -> Spaces.Snapshot? {
        guard let current = Spaces.snapshot(), current.displayID == start.displayID,
              current.currentID == start.currentID, current.orderedIDs == start.orderedIDs
        else {
          log.error("Display, current Space, or layout changed. Nothing posted.")
          return nil
        }
        guard let swipe = Spaces.prepareJump(from: current, toSpace: expectedID, travel: travel) else {
          log.error("Could not prepare the jump. Nothing posted.")
          return nil
        }

        let changes = SpaceChanges()
        let center = NSWorkspace.shared.notificationCenter
        let observer = center.addObserver(
          forName: NSWorkspace.activeSpaceDidChangeNotification,
          object: nil,
          queue: .main,
        ) { _ in
          MainActor.assumeIsolated { changes.count += 1 }
        }
        defer { center.removeObserver(observer) }
        guard swipe.post() else {
          log.error("Event posting permission was lost. Nothing posted.")
          return nil
        }

        try await Task.sleep(for: .seconds(2))
        log
          .notice(
            """
            Posted jump to ID \(expectedID, privacy: .public); observed \(changes.count, privacy: .public) Space \
            change \
            notifications
            """,
          )
        return destination(displayID: start.displayID, expectedID: expectedID)
      }

      func destination(displayID: String, expectedID: UInt64) -> Spaces.Snapshot? {
        guard let end = Spaces.snapshot(displayID: displayID) else {
          log.error("Could not verify the destination on the original display")
          return nil
        }
        guard end.currentID == expectedID else {
          log
            .error(
              """
              Wrong destination: expected ID \(expectedID, privacy: .public), found \(end.currentID, privacy: .public)
              """,
            )
          return nil
        }

        log
          .notice(
            """
            Verified destination: Space \(end.currentIndex + 1, privacy: .public), ID \(end.currentID, privacy: .public)
            """,
          )
        return end
      }
    }

    @MainActor
    private final class SpaceChanges {
      var count = 0
    }
  }
#endif
