import Foundation
@testable import ServiceApp
import Testing

@MainActor
struct SavedActivateLastApplicationTests {
  private final class App {
    let identity: PreviousWindowFocus.ApplicationHistory.Entry
    var isRunning = true

    init(_ bundleID: String, pid: pid_t, launchDate: Date = .distantPast) {
      identity = .init(bundleID: bundleID, pid: pid, launchDate: launchDate)
    }
  }

  @MainActor
  private final class Workspace {
    let source = App("com.example.editor", pid: 1)
    let target = App("com.example.browser", pid: 2)
    lazy var frontmost = source
    var hasPredecessor = true
    var acceptsActivation = true
    var onLookup: (Workspace) -> Void = { _ in }
    var onWait: (Workspace) -> Void = { _ in }
    var lookups = 0
    var activations: [PreviousWindowFocus.ApplicationHistory.Entry] = []
    var waits = 0

    func run() async throws -> Bool {
      try await PreviousWindowFocus.activateLastApplication(
        from: source,
        frontmost: { self.frontmost },
        identity: { $0.isRunning ? $0.identity : nil },
        previous: {
          #expect($0 === self.source)
          self.lookups += 1
          self.onLookup(self)
          return self.hasPredecessor ? self.target : nil
        },
        activate: { target, source in
          #expect(source === self.frontmost)
          self.activations.append(target.identity)
          return self.acceptsActivation
        },
        wait: {
          self.waits += 1
          self.onWait(self)
        },
      )
    }
  }

  @Test func `confirms exact predecessor after one activation`() async throws {
    let workspace = Workspace()
    workspace.onWait = { $0.frontmost = $0.target }

    #expect(try await workspace.run())
    #expect(workspace.lookups == 1)
    #expect(workspace.activations == [workspace.target.identity])
    #expect(workspace.waits == 1)
  }

  enum MissingPrerequisite: CaseIterable {
    case sourceExited, sourceRelaunched, sourceBundleChanged, sourcePIDChanged, noPredecessor, targetExited,
         focusChangedDuringLookup
  }

  @Test(arguments: MissingPrerequisite.allCases)
  func `requires live exact source and target`(_ prerequisite: MissingPrerequisite) async throws {
    let workspace = Workspace()
    switch prerequisite {
    case .sourceExited: workspace.source.isRunning = false
    case .sourceRelaunched: workspace.frontmost = App("com.example.editor", pid: 1, launchDate: .distantFuture)
    case .sourceBundleChanged: workspace.frontmost = App("com.example.other", pid: 1)
    case .sourcePIDChanged: workspace.frontmost = App("com.example.editor", pid: 3)
    case .noPredecessor: workspace.hasPredecessor = false
    case .targetExited: workspace.target.isRunning = false
    case .focusChangedDuringLookup: workspace.onLookup = { $0.frontmost = App("com.example.other", pid: 3) }
    }

    #expect(try await !workspace.run())
    #expect(workspace.activations.isEmpty)
    #expect(workspace.waits == 0)
  }

  enum Unconfirmed: CaseIterable {
    case refusal, timeout, thirdApplication, targetExited, targetRelaunched
  }

  @Test(arguments: Unconfirmed.allCases)
  func `stops without retry or fallback`(_ failure: Unconfirmed) async throws {
    let workspace = Workspace()
    workspace.acceptsActivation = failure != .refusal
    workspace.onWait = { workspace in
      switch failure {
      case .refusal, .timeout: break
      case .thirdApplication: workspace.frontmost = App("com.example.other", pid: 3)
      case .targetExited: workspace.target.isRunning = false
      case .targetRelaunched: workspace.frontmost = App("com.example.browser", pid: 2, launchDate: .distantFuture)
      }
    }

    #expect(try await !workspace.run())
    #expect(workspace.lookups == 1)
    #expect(workspace.activations == [workspace.target.identity])
    #expect(workspace.waits == (failure == .refusal ? 0 : failure == .timeout ? 6 : 1))
  }

  @Test func `cancellation during lookup prevents activation`() async {
    let workspace = Workspace()
    workspace.onLookup = { _ in withUnsafeCurrentTask { $0?.cancel() } }

    let operation = Task { try await workspace.run() }
    await #expect(throws: CancellationError.self) { try await operation.value }
    #expect(workspace.lookups == 1)
    #expect(workspace.activations.isEmpty)
  }
}
