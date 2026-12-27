import Configuration
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct SequenceEditor: View {
    typealias Sequence = ConfigurationDocument.Workflow.KeyboardSequenceActivation

    private struct ChordDraft: Identifiable {
      let id = UUID()
      var keyCode: UInt16?
      var modifiers: Set<EditorShortcutBadge.Modifier> = []
    }

    @Environment(EditorConfiguration.self) private var configuration
    @State private var chords: [ChordDraft]
    @State private var bundleIdentifier: String
    @State private var suppressesInput: Bool
    @State private var heldLeader: Bool
    @State private var minimumHold: Int
    @State private var allowRepeat: Bool
    @State private var confirmingRemoval = false

    let shortcuts: ShortcutPresentation
    let heldBinding: Bool
    let keys: [UInt16]
    let layout: KeyCodeSystem.Layout?
    let draft: EditorConfiguration.RenameDraft
    let error: String?
    let cancel: () -> Void
    let commit: (Sequence?) -> Void

    init(
      current: Sequence?, shortcuts: ShortcutPresentation, keys: [UInt16], layout: KeyCodeSystem.Layout?,
      draft: EditorConfiguration.RenameDraft, error: String?,
      cancel: @escaping () -> Void, commit: @escaping (Sequence?) -> Void,
    ) {
      self.shortcuts = shortcuts
      heldBinding = current?.heldLeader == true && (try? draft.snapshot
        .file?
        .workflow(at: draft.address)
        .keyboardBinding) != nil
      self.keys = keys
      self.layout = layout
      self.draft = draft
      self.error = error
      self.cancel = cancel
      self.commit = commit
      chords = (shortcuts.bindingChords ?? shortcuts.wildcardPrefix ?? current?.chords)?.map { chord in
        ChordDraft(keyCode: chord.keyCode, modifiers: Set(chord.modifiers.compactMap {
          EditorShortcutBadge.Modifier(rawValue: $0.rawValue)
        }))
      } ?? [ChordDraft(), ChordDraft()]
      bundleIdentifier = current?.bundleIdentifier ?? ""
      suppressesInput = current?.leaderKey == true
      heldLeader = current?.heldLeader == true
      minimumHold = current?.minimumHoldMilliseconds ?? 0
      allowRepeat = current?.allowRepeat == true
    }

    var content: some View {
      let typedBinding = shortcuts.bindingChords != nil || shortcuts.wildcardPrefix != nil
      let canEdit = shortcuts.canEditSequence
      let sequence = canEdit ? proposedSequence : nil
      let issue = typedBinding ? nil : sequence.flatMap { configuration.keyboardSequenceIssue(draft, sequence: $0) }

      VStack(alignment: .leading) {
        if canEdit {
          chordFields(typedBinding: typedBinding)
          if shortcuts.wildcardPrefix != nil {
            Text("Final chord: Any Key (unchanged)")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          if !typedBinding { scopeFields }
        } else {
          Text("This chord chain can be removed, but the workflow isn’t eligible for editing it.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let message = error ?? issue {
          Text(message).font(.caption).foregroundStyle(.red)
        }
        HStack {
          if shortcuts.canClearSequence {
            Button("Remove Chord Chain…", role: .destructive) { confirmingRemoval = true }
          }
          Spacer()
          Button("Cancel", role: .cancel, action: cancel)
          if canEdit {
            Button("Save") {
              if let sequence { commit(sequence) }
            }
            .buttonStyle(EditorButtonStyle(positive: true))
            .disabled(sequence == nil || issue != nil)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .surface(.quaternary)
      .alert("Remove Chord Chain?", isPresented: $confirmingRemoval) {
        Button("Cancel", role: .cancel) {}
        Button("Remove Chord Chain", role: .destructive) { commit(nil) }
      } message: {
        Text("Automatic triggers will pause until you review the configuration again.")
      }
    }

    @ViewBuilder
    private func chordFields(typedBinding: Bool) -> some View {
      if !typedBinding {
        Text(
          heldLeader ? "Hold the first key and press the second. Tap the first key alone to send it normally." :
            "The first chord needs Control, Option, Command, or Fn. Later chords can be unmodified.",
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      ForEach($chords) { $chord in
        let id = chord.id
        let position = (chords.firstIndex { $0.id == id } ?? 0) + 1
        VStack(alignment: .leading) {
          HStack {
            Text("Chord \(position)").font(.subheadline.bold())
            Spacer()
            if !typedBinding, chords.count > Sequence.supportedLengths.lowerBound {
              Button("Remove Chord") { chords.removeAll { $0.id == id } }
                .accessibilityLabel("Remove Chord \(position)")
            }
          }
          ChordPicker(
            title: "Key for chord \(position)",
            keys: keys,
            layout: layout,
            keyCode: $chord.keyCode,
            modifiers: $chord.modifiers,
            allowsModifiers: !heldBinding,
          )
        }
      }
      if !typedBinding, !heldBinding {
        Button("Add Chord") { chords.append(ChordDraft()) }
          .disabled(heldLeader || chords.count >= Sequence.supportedLengths.upperBound)
      }
    }

    @ViewBuilder
    private var scopeFields: some View {
      if !heldBinding {
        TextField("Application Bundle ID", text: $bundleIdentifier, prompt: Text("com.example.App"))
        Toggle("Keep first key held across matches", isOn: $heldLeader)
          .disabled(chords.count != 2)
      }
      if heldLeader {
        TextField("Minimum hold (ms)", value: $minimumHold, format: .number)
        Toggle("Repeat when the second key repeats", isOn: $allowRepeat)
      }
      if !heldLeader { Toggle("Suppress keystrokes (leader key)", isOn: $suppressesInput) }
      Text(
        heldBinding ? "Changing either key requires a new review. The saved scope stays the same." :
          heldLeader ? "Leave the bundle ID blank for a global held leader." : suppressesInput
          ? "Enter an exact bundle ID. A match consumes the keys; an unused prefix is replayed."
          : "Keystrokes pass through. Leave the bundle ID blank for a global chain.",
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }

    private var proposedSequence: Sequence? {
      let selectedChords = chords.compactMap { chord -> Sequence.Chord? in
        guard let keyCode = chord.keyCode else { return nil }

        let modifiers = EditorShortcutBadge.modifiers.compactMap { modifier in
          chord.modifiers.contains(modifier) ? Sequence.Chord.Modifier(rawValue: modifier.rawValue) : nil
        }
        return .init(keyCode: keyCode, modifiers: modifiers)
      }
      guard selectedChords.count == chords.count else { return nil }

      return .init(
        chords: selectedChords,
        bundleIdentifier: bundleIdentifier.isEmpty ? nil : bundleIdentifier,
        leaderKey: !heldLeader && suppressesInput ? true : nil,
        heldLeader: heldLeader ? true : nil,
        minimumHoldMilliseconds: heldLeader && minimumHold != 0 ? minimumHold : nil,
        allowRepeat: heldLeader && allowRepeat ? true : nil,
      )
    }
  }
}
