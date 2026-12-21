import AccessibilitySystem
import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import FileSystem
import HostInput
import HostOpen
import KeyCodeSystem
import MachPortSystem
import MenuBarFeature
import OSLog
import ScriptingFeature
import ServiceIPC
import ShortcutsFeature
import Spaces
import SystemFeature
import WindowFeature
import WorkflowRuntime

extension ServiceRunner {
  @MainActor struct AccessibilityChecks {
    let accessibility: AccessibilitySystem.Client
    func toolbarVisible(_ pid: pid_t) async throws -> Bool {
      try await accessibility.withApplication(processIdentifier: pid) { session in
        guard let window = try session.focusedWindow(),
              try session.processIdentifier(of: window) == pid else { return false }

        let children = try session.children(of: window)
        for child in children where try session.read(.role, of: child).rawValue == kAXToolbarRole {
          guard try session.processIdentifier(of: child) == pid, try session.parent(of: child) == window,
                try session.frame(of: child).intersects(session.frame(of: window)) else { return false }

          return try session.focusedWindow() == window
        }
        return false
      }
    }

    func captureSelectionSearch(_ pid: pid_t) async throws -> SearchCheck? {
      let source = try await accessibility.withApplication(processIdentifier: pid) { session in
        guard let window = try session.focusedWindow() else { return nil as AccessibilitySystem.Session.TextFocus? }

        return try session.textFocus(
          in: window,
          capturingSelection: true,
          isCurrent: ServiceRunner.searchAccessIsCurrent,
        )
      }
      guard let source else { return nil }

      return { succeeded in
        try await accessibility.withApplication(processIdentifier: pid) { session in
          try session.matchesSelectionSearch(
            after: source,
            menuSucceeded: succeeded,
            isCurrent: ServiceRunner.searchAccessIsCurrent,
          )
        }
      }
    }

    func captureTab(_ app: NSRunningApplication, _ expected: CGWindowID, _ title: String) async throws -> TabPress? {
      let pid = app.processIdentifier
      guard let launch = app.launchDate,
            let transition = try await accessibility.withApplication(
              processIdentifier: pid,
              { session -> AccessibilitySystem.Session.TabTransition? in
                guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
                      try session.windowIDCandidate(for: window) == expected else { return nil }

                return try session.pendingTab(title, in: window) { try session.processIdentifier(of: $0) == pid }
              },
            ) else { return nil }

      return { button in
        try await accessibility.withApplication(processIdentifier: pid) { session in
          try session.pressTabButton(
            button,
            after: transition,
            owns: { try session.processIdentifier(of: $0) == pid },
            isCurrent: {
              guard let current = NSWorkspace.shared.frontmostApplication else { return false }

              return current.processIdentifier == pid && current.launchDate == launch && !current
                .isTerminated && !IsSecureEventInputEnabled()
            },
          )
        }
      }
    }

    func sheetFree(_ pid: pid_t, _ expected: CGWindowID) async throws -> Bool {
      try await accessibility.withApplication(processIdentifier: pid) { session in
        guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
              try session.processIdentifier(of: window) == pid, try session.windowIDCandidate(for: window) == expected,
              try session.attachedSheets(of: window).isEmpty else { return false }

        return try session.focusedWindow() == window
      }
    }
  }
}
