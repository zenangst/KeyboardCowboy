import Carbon
import FileSystem
import KeyCodeSystem
import ModifierRemappingFeature
import SwiftUI

struct QuoteKeypadEditor: View {
  private typealias Document = ModifierRemapping.LayerDocument
  private typealias Store = ModifierRemapping.LayerDocumentStore
  private typealias Layer = ModifierRemapping.MomentaryLayer

  private static let quote = UInt16(kVK_ANSI_Quote)
  private static let keypadDigits = [
    kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
    kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
  ].map(UInt16.init)

  static let preset = ModifierRemapping.LayerDocument.Mapping(
    isEnabled: false, sourceKeyCode: quote, holdMilliseconds: 200,
    bindings: zip(
      [kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_E, kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D, kVK_ANSI_Z, kVK_ANSI_X, kVK_ANSI_C],
      [7, 8, 9, 4, 5, 6, 1, 2, 3],
    ).map { Layer.Binding(sourceKeyCode: UInt16($0), targetKeyCode: keypadDigits[$1]) },
  )

  let geometry: KeyCodeSystem.KeyboardGeometry
  let layout: KeyCodeSystem.Layout?

  private let url = Store.defaultURL()
  @State private var expanded = false
  @State private var saved: Store.Snapshot?
  @State private var draft: Document.Mapping?
  @State private var loadError: String?
  @State private var saveError: String?
  @State private var changedOnDisk = false

  var body: some View {
    Section {
      DisclosureGroup(isExpanded: $expanded) {
        Text("Tap the physical US Quote position to send the key normally, or hold it to use the keypad layer.")
        if let label = layout?.displayValue(for: Int(Self.quote)) {
          Text("Current layout label for that position: \(label)")
        }
        Text("Default positions: QWE / ASD / ZXC on US QWERTY → keypad 789 / 456 / 123. Input labels follow the current macOS layout; the bindings use physical positions.")
          .foregroundStyle(.secondary)
        Text("Saving the layer, even with Enable Layer turned on, does not opt in. In the Service menu, choose Enable Modifier Remaps for This Launch separately.")
          .fontWeight(.semibold)

        if let mapping = Binding($draft) {
          if mapping.wrappedValue.sourceKeyCode == Self.quote {
            layerFields(mapping)
              .disabled(!canEdit)
            if !mapping.wrappedValue.isValid {
              Text(Store.Failure.invalidMapping.localizedDescription)
                .foregroundStyle(.red)
            }
          } else {
            Text("The saved layer uses a different activator. This editor only edits layers at the physical Quote position.")
              .foregroundStyle(.secondary)
          }
        } else {
          Button("Use Quote → Keypad Preset") { draft = Self.preset }
            .disabled(!canEdit)
          Text("The preset starts as a disabled, unsaved draft.").foregroundStyle(.secondary)
        }

        if changedOnDisk { Text("Layer settings changed on disk. Reload to discard this draft.").foregroundStyle(.red) }
        if let error = loadError ?? saveError { Text(error).foregroundStyle(.red) }
        HStack {
          Button(hasEdits ? "Discard Draft and Reload Layer" : "Reload Layer from Disk") { reload(discardDraft: true) }
          Spacer()
          Button("Save Layer") { save() }.disabled(!canSave)
        }
      } label: {
        VStack(alignment: .leading) {
          Text("Quote → Keypad").font(.headline)
          Text(status).foregroundStyle(.secondary)
        }
      }
    }
    .task { await observe() }
  }

  private var hasEdits: Bool { draft != saved?.document.mapping }
  private var canEdit: Bool { saved != nil && loadError == nil && !changedOnDisk }
  private var canSave: Bool {
    canEdit && hasEdits && draft?.sourceKeyCode == Self.quote && draft?.isValid == true
  }

  private var status: String {
    if loadError != nil { return "Layer settings couldn’t be loaded" }
    if changedOnDisk { return "Layer settings changed on disk · Unsaved draft" }
    if let draft, hasEdits {
      return draft.isEnabled ? "Unsaved draft · Enabled" : "Unsaved draft · Disabled"
    }
    if let mapping = saved?.document.mapping {
      return mapping.isEnabled ? "Saved · Enabled" : "Saved · Disabled"
    }
    return saved == nil ? "Loading layer settings…" : "No layer saved"
  }

  private func layerFields(_ mapping: Binding<Document.Mapping>) -> some View {
    let inputs = geometry.keys.map(\.id).filter { code in
      Layer(sourceKeyCode: Self.quote, holdDuration: .milliseconds(1),
            bindings: [.init(sourceKeyCode: code, targetKeyCode: Self.keypadDigits[0])]) != nil
    }
    return Group {
      Toggle("Enable Layer", isOn: mapping.isEnabled)
      TextField("Hold threshold (ms)", value: mapping.holdMilliseconds, format: .number)
      // Each pair occupies a fixed slot; editing both codes must keep the row's identity.
      ForEach(0 ..< mapping.wrappedValue.bindings.count, id: \.self) { slot in
        let pair = mapping.bindings[slot]
        LabeledContent("Pair \(slot + 1)") {
          HStack {
            keyPicker(
              "Input for pair \(slot + 1)", codes: inputs,
              selection: Binding(
                get: { pair.wrappedValue.sourceKeyCode },
                set: { pair.wrappedValue = .init(sourceKeyCode: $0, targetKeyCode: pair.wrappedValue.targetKeyCode) },
              ),
            )
            Text("→").accessibilityHidden(true)
            keyPicker(
              "Output for pair \(slot + 1)", codes: Self.keypadDigits,
              selection: Binding(
                get: { pair.wrappedValue.targetKeyCode },
                set: { pair.wrappedValue = .init(sourceKeyCode: pair.wrappedValue.sourceKeyCode, targetKeyCode: $0) },
              ),
            )
          }
          .labelsHidden()
        }
      }
    }
  }

  private func keyPicker(_ title: String, codes: [UInt16], selection: Binding<UInt16>) -> some View {
    Picker(title, selection: selection) {
      if !codes.contains(selection.wrappedValue) {
        Text(keyName(selection.wrappedValue)).tag(selection.wrappedValue)
      }
      ForEach(codes, id: \.self) { code in
        Text(keyName(code)).tag(code)
      }
    }
  }

  private func keyName(_ code: UInt16) -> String {
    if let digit = Self.keypadDigits.firstIndex(of: code) { return "Keypad \(digit)" }
    return ModifierKeyboardDiagram.accessibleName(for: code, layout: layout)
  }

  private func observe() async {
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let observer = try FileSystem.FileObserver(at: url)
      defer { observer.cancel() }
      reload()
      for await _ in observer.changes {
        guard !Task.isCancelled else { return }

        reload()
      }
    } catch {
      loadError = error.localizedDescription
    }
  }

  private func reload(discardDraft: Bool = false) {
    do {
      let current = try Store.load(from: url)
      loadError = nil
      if current != saved, hasEdits, !discardDraft {
        changedOnDisk = true
        return
      }
      if current != saved || discardDraft {
        saved = current
        draft = current.document.mapping
        saveError = nil
      }
      changedOnDisk = false
    } catch {
      loadError = error.localizedDescription
    }
  }

  private func save() {
    guard canSave, let saved, let draft else { return }

    do {
      self.saved = try Store.save(Document(mapping: draft), replacing: saved, at: url)
      saveError = nil
    } catch {
      saveError = error.localizedDescription
    }
  }
}
