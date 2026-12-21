import Configuration
import Foundation
import HostInput
import KeyboardTriggers
import KeyCodeSystem
@testable import ServiceApp

extension PhysicalMacroDrafts {
  /// Independently sampled frontmost process, system focus and focused window.
  struct FocusObservation: Equatable {
    let scope: MacroSession.Scope
    let frontmostPID: pid_t
    let launchDate: Date
    let systemFocusedPID: pid_t
    let focusedWindow: WindowFocusTarget

    func matches(_ context: Context) -> Bool {
      scope == context.scope && frontmostPID == context.target.pid && launchDate == context.target.launchDate
        && systemFocusedPID == frontmostPID && focusedWindow == context.target
    }
  }

  struct Context {
    let scope: MacroSession.Scope
    let target: WindowFocusTarget
    let revision: Int
    let file: ConfigurationFile
    let layout: KeyCodeSystem.Layout.ShortcutLookup

    @MainActor func available(_ slot: KeyboardTriggers.SavedShortcut) -> MacroSession.Stroke? {
      guard target.pid > 0, target.id != 0, target.launchDate?.timeIntervalSinceReferenceDate.isFinite == true,
            layout.isCurrent,
            let preview = file.previewMacroSlot(
              key: slot.key,
              modifiers: slot.modifiers,
              bundleIdentifier: scope.bundleID,
              layout: layout,
            ),
            preview.claims.isEmpty, preview.unresolvedIDs.isEmpty else { return nil }

      return preview.signature
    }
  }

  enum Change {
    case create([MacroSession.Step]), replace([MacroSession.Step]), delete, record(Recording)
  }

  enum Recording { case create, replace }
  enum Input {
    case keyDown(MacroSession.Stroke, repeating: Bool), keyUp(MacroSession.Stroke)
    case workflow(String), stop
  }

  enum Result { case ignored, appended, stopped, rejected }

  struct CommandRequest: Hashable {
    let planID: UUID
    let command: ConfigurationFile.MacroCommand
  }

  enum Effect: Equatable {
    case command(CommandRequest)
    // Directly recorded keys have no originating workflow command.
    case keyDown(CommandRequest?, MacroSession.Stroke)
    case keyUp(CommandRequest?, MacroSession.Stroke)
  }

  struct ProcessTermination {
    let scope: MacroSession.Scope
    let pid: pid_t
    let launchDate: Date
  }

  struct OutstandingKey {
    let id = UUID()
    let scope: MacroSession.Scope
    let target: WindowFocusTarget
    let request: CommandRequest?
    let stroke: MacroSession.Stroke
  }

  typealias Permissions = [CommandRequest: UUID]

  struct Review {
    let recordingID: UUID
    let stroke: MacroSession.Stroke
    let steps: [MacroSession.Step]
    let iterations: Int
    let references: [String: Data]
    let commands: Set<CommandRequest>
    let keyboardOutputs: [ConfigurationFile.MacroCommand: [MacroSession.Stroke]]
    let scope: MacroSession.Scope
    let target: WindowFocusTarget
    let revision: Int
    let layout: Data
  }

  struct Authorization: Equatable {
    let planID: UUID
    let permissions: Permissions
  }
}
