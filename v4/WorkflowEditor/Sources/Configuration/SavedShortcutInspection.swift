import Configuration
import KeyboardTriggers
import KeyCodeSystem

struct SavedShortcutInspection: Equatable {
  enum Step: Equatable {
    case chord(key: String, code: UInt16, modifiers: [KeyboardTriggers.Modifier])
    case anyKey
  }

  let steps: [Step]

  static func unresolvedBinding(
    in workflow: ConfigurationDocument.Workflow, layout: KeyCodeSystem.Layout.ShortcutLookup?,
  ) -> KeyboardTriggers.Binding? {
    guard let binding = workflow.keyboardBinding, workflow.importedKeyboardRoute == nil,
          workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
          workflow.keyboardSequenceActivation == nil, isSupported(binding) else { return nil }
    guard layout.flatMap({ resolve(binding, layout: $0) }) == nil else { return nil }

    return binding
  }

  static func resolve(
    _ binding: KeyboardTriggers.Binding, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) -> Self? {
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    guard isSupported(binding), let path = compiler.sequence(for: binding.savedShortcuts) else { return nil }

    let signatures = [path.signature] + path.continuation
    var steps: [Step] = zip(binding.shortcuts, signatures).map { chord, signature in
      .chord(key: chord.key, code: signature.keyCode, modifiers: chord.modifiers ?? [])
    }
    if path.endsWithAnyKey { steps.append(.anyKey) }
    return .init(steps: steps)
  }

  private static func isSupported(_ binding: KeyboardTriggers.Binding) -> Bool {
    let chords = binding.shortcuts
    let maxLength = ConfigurationDocument.Workflow.KeyboardSequenceActivation.supportedLengths.upperBound
    guard (1 ... maxLength).contains(chords.count), let last = chords.last,
          chords.dropLast().allSatisfy({ !$0.key.isEmpty && $0.key != "any" }) else { return false }

    if last.key == "any" { return chords.count > 1 && (last.modifiers ?? []).isEmpty }
    return !last.key.isEmpty
  }
}
