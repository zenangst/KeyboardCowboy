import Configuration
import Foundation
import HostInput
import KeyboardTriggers
import KeyCodeSystem
@testable import ServiceApp

extension PhysicalMacroDrafts {
  struct Draft {
    let id: UUID
    let slot: KeyboardTriggers.SavedShortcut
    let stroke: MacroSession.Stroke
    let scope: MacroSession.Scope
    let target: WindowFocusTarget
    let revision: Int
    let layout: Data
    var recording: Bool
    var references: [String: Data] = [:]
    var commands = Set<ConfigurationFile.MacroCommand>()
    var schedules: [String: [ConfigurationFile.MacroStep]] = [:]
    var keyboardOutputs: [ConfigurationFile.MacroCommand: [MacroSession.Stroke]] = [:]

    func matchesOrigin(_ context: Context) -> Bool {
      scope == context.scope && target == context.target && revision == context.revision && layout == context.layout
        .fingerprint
    }

    mutating func bind(_ step: MacroSession.Step, in context: Context) -> Bool {
      guard case let .workflow(id) = step else { return true }
      guard let review = context.file.macroWorkflowReview(id, in: scope.bundleID),
            review.steps.contains(where: { if case .command = $0 { true } else { false } }) else { return false }

      if let pinned = references[id] { return pinned == review.fingerprint }
      for case let .command(command, .some(sequence)) in review.steps {
        guard let pairs = try? HostInput.resolveKeyboardSequence(sequence, lookup: {
          context.layout.keyCode(for: $0.label, expectedFixedCode: $0.expectedKeyCode)
        }) else { return false }

        keyboardOutputs[command] = pairs.map { .init(keyCode: $0.code, flags: $0.flags.rawValue) }
      }
      references[id] = review.fingerprint
      commands.formUnion(review.commands)
      schedules[id] = review.steps
      return true
    }

    func matches(_ file: ConfigurationFile) -> Bool {
      references.allSatisfy { file.macroWorkflowFingerprint($0.key, in: scope.bundleID) == $0.value }
    }
  }
}
