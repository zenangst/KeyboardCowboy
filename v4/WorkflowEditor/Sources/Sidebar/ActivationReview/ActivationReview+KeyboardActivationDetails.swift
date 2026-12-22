import Configuration
import KeyCodeSystem
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct KeyboardActivationDetails: View {
    enum Trigger {
      case chord(ConfigurationFile.KeyboardActivation)
      case sequence(ConfigurationFile.KeyboardSequenceActivation)
    }

    let trigger: Trigger
    let layout: KeyCodeSystem.Layout?

    var content: some View {
      VStack(alignment: .leading) {
        switch trigger {
        case let .chord(route):
          let chord = chordName(keyCode: route.chord.keyCode, modifiers: route.chord.modifiers.map(\.rawValue))
          Text("Keyboard trigger: \(chord).")
          if route.originalKey != nil {
            if route.chord.modifiers.contains(.command) { Text("Left modifiers only.") }
            Text("Original binding: consumes the press and repeats; passes the release.")
          } else if route.chord.consumesInput == true {
            Text("Consumes the matched keystroke.")
          }
          if let mode = route.chord.modeID { Text("Only in keyboard set \(mode).") }
        case let .sequence(route):
          let chords = route.sequence.chords.map { chord in
            chordName(keyCode: chord.keyCode, modifiers: chord.modifiers.map(\.rawValue))
          }
          Text("Keyboard sequence: \(chords.joined(separator: ", then ")).")
          if route.sequence.heldLeader == true {
            Text("Hold the first key across matches. Tap it alone to send it normally.")
          } else if route.sequence.leaderKey == true {
            Text("Suppresses matched keystrokes and replays an unused prefix.")
          }
        }
        if let scope { Text(scope) }
      }
      .font(.caption)
    }

    private var scope: LocalizedStringKey? {
      let bundle: String?
      let excluded: Set<String>
      switch trigger {
      case let .chord(route):
        bundle = route.chord.bundleIdentifier
        excluded = route.excludedBundleIdentifiers
      case let .sequence(route):
        bundle = route.sequence.bundleIdentifier
        excluded = route.excludedBundleIdentifiers
      }
      if let bundle { return "Only when \(bundle) is frontmost." }
      if !excluded.isEmpty { return "Global except in: \(excluded.sorted().joined(separator: ", "))." }
      if case let .chord(route) = trigger, route.chord.isImportedWorkflowShortcut == true {
        return "Global shortcut. The matched keystroke is passed through."
      }
      return nil
    }

    private func chordName(keyCode: UInt16, modifiers: [String]) -> String {
      (modifiers.map(\.capitalized) + [EditorShortcutBadge.keyName(keyCode, layout: layout)])
        .joined(separator: " + ")
    }
  }
}
