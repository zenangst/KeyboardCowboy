#if DEBUG
  import AppKit
  import Carbon
  import Configuration
  @testable import ServiceApp
  import ServiceIPC
  @testable import Spaces
  import Testing

  extension HeldDesktopTests {
    @Test func `focus loss during desktop arrival cancels 28 posted swipes without retry`() async throws {
      let (keys, url) = try writeDesktopKeys()
      defer { try? FileManager.default.removeItem(at: url) }
      let document = try await approveDesktopKeys(keys: keys, url: url)
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let log = RunDiagnostics(directory: directory)
      RunDiagnostics.active = log
      defer { RunDiagnostics.active = nil }
      for (number, count) in [(2, 13), (3, 11), (4, 4)] {
        for _ in 0 ..< count {
          try await verifyArrival(document, url: url, desktop: number, transition: .focusLost)
        }
        try await verifyArrival(document, url: url, desktop: number, transition: .otherApp)
      }
      log.close()
      let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      let text = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
      let lines = text.split(separator: "\n")
      let posted = lines.count { $0.contains("space swipePosted") }
      let cancelled = lines.count { $0.contains("failed action=space.desktop reason=cancelled") }
      let confirmed = lines.count { $0.contains("returned action=space.desktop changed=true") }
      #expect(posted == 31 && cancelled == 28 && confirmed == 3)
      print("Desktop arrival: posted=\(posted), focus-loss cancellations=\(cancelled), held controls=\(confirmed)")
    }

    private func verifyArrival(
      _ document: ConfigurationDocument, url: URL, desktop: Int, transition: Transition,
    ) async throws {
      let input = try DesktopInput()
      let keyboard = input.makeKeyboard()
      let runtime = input.makeRuntime(keyboard)
      defer { keyboard.stop(); runtime.stop() }
      let first = try snapshot(1)
      let landing = try snapshot(desktop)
      var current = first
      var samples = 0
      let spaces = Spaces.Navigator(snapshot: { current }, jump: { start, destination in
        input.effects.append(Int(destination))
        current = landing
        return try await Spaces.Navigator.waitForArrival(on: start.displayID, at: destination) { _ in
          samples += 1
          if samples == 1 { await withCheckedContinuation { input.firstCompletion = $0 } }
          return landing
        }
      })
      let runner = ServiceRunner(
        frontmostApplication: { input.app }, hasAccessibility: { true }, canPost: { true }, spaces: spaces,
        openEditor: { Issue.record("Unexpected editor") },
      )
      defer { runner.stop() }
      runner.loadConfiguration(document)
      try await input.start(transition, runtime: runtime, keyboard: keyboard, url: url) {
        keyboard.replace(
          from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
          run: { id, pid in
            do {
              let result = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid))
              #expect(transition == .otherApp && result == .succeeded)
            } catch ServiceIPC.Failure.workflowFailed {
              #expect(transition == .focusLost && Task.isCancelled)
            } catch { Issue.record(error) }
          },
        )
      }
      let tap = try #require(input.context)
      #expect(try input.edge(tap, kVK_Tab, true) == nil)
      let key = [kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4][desktop - 2]
      #expect(try input.edge(tap, key, true) == nil)
      let pending = try #require(keyboard.pending)
      defer { input.firstCompletion?.resume() }
      try await input.changeSpace(transition)
      #expect(pending.isCancelled == (transition == .focusLost))
      input.firstCompletion?.resume()
      input.firstCompletion = nil
      await pending.value
      #expect(input.effects == [desktop])
      #expect((samples == 1) == (transition == .focusLost))
      #expect(spaces.history.previousSpace(in: landing) == (transition == .focusLost ? nil : first.currentID))
    }

    private func snapshot(_ id: Int) throws -> Spaces.Snapshot {
      try #require(Spaces.Snapshot(row: [
        "Display Identifier": "Main", "Current Space": ["id64": id],
        "Spaces": (1 ... 4).map { ["id64": $0, "type": 0] },
      ]))
    }
  }
#endif
