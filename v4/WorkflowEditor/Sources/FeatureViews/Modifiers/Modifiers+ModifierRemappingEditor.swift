import AppKit
import Carbon
import FileSystem
import KeyCodeSystem
import ModifierRemappingFeature
import SwiftUI

@Injectable
struct ModifierRemappingEditor: View {
  private typealias Document = ModifierRemapping.Document
  private typealias Store = ModifierRemapping.DocumentStore
  private typealias Modifier = ModifierRemapping.Modifier
  private typealias Source = ModifierRemapping.Source
  private typealias Geometry = KeyCodeSystem.KeyboardGeometry
  private enum Destination { case tap, hold }

  private static let escapePreset = Document.legacyEscape

  private let url = Store.defaultURL()
  @State private var saved: Store.Snapshot?
  @State private var draft = Self.escapePreset
  @State private var hasMappingDraft = false
  @State private var workflowHold: Document.WorkflowHold?
  @State private var dualRoleRules: [Document.DualRoleRule] = []
  @State private var loadError: String?
  @State private var saveError: String?
  @State private var changedOnDisk = false
  @State private var selectedKey = Source.escape.keyCode
  @State private var destination: Destination?
  @State private var detectedGeometry: Geometry?
  @AppStorage("modifierRemappingGeometry") private var geometryOverride: Geometry?
  @State private var layout: KeyCodeSystem.Layout?

  var content: some View {
    Form {
      workflowHoldSection
      DualRoleRulesSection(rules: $dualRoleRules, layout: layout)
        .disabled(saved == nil)
      supportedRemapSection
      keyboardSection
      if destination == nil {
        details.disabled(saved == nil)
      }
      statusMessages
      saveControls
    }
    .formStyle(.grouped)
    .frame(minWidth: 690, minHeight: 480)
    .task {
      refreshKeyboard()
      await observe()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      refreshKeyboard()
    }
    .onReceive(DistributedNotificationCenter.default().publisher(
      for: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
    )) { _ in
      refreshKeyboard()
    }
  }

  private var workflowHoldSection: some View {
    Section("Tab tap / system-wide Fn hold") {
      if let rule = Binding($workflowHold) {
        Toggle("Use the Tab / Fn remap", isOn: rule.isEnabled)
        PhysicalKeyRecorder(
          keyCode: rule.tapKeyCode.wrappedValue, layout: layout, title: "Tap output key",
        ) { rule.tapKeyCode.wrappedValue = $0 }
        TextField("Tap window (ms)", value: rule.tapMilliseconds, format: .number)
        Text(
          """
          Hold → Fn. Keyboard events are translated before workflows match, and unconsumed events reach the active \
          app. The v3 hold value (\(rule.wrappedValue.holdMilliseconds) ms) is not a chord delay. Hardware or \
          system-reserved keys that never reach the session tap cannot be remapped.
          """,
        )
      } else {
        Button("Add Tab / Fn Remap") { workflowHold = .init() }
      }
      Text(
        """
        Save the rule and enable Remapping in the Service menu. Changes to the saved rule take effect automatically.
        """,
      )
      .foregroundStyle(.secondary)
    }.disabled(saved == nil)
  }

  private var supportedRemapSection: some View {
    Section("Supported remap") {
      Text(
        """
        Tap Escape to send Escape; hold it for Left Control. Caps Lock works only if macOS already sends Escape for \
        it.
        """,
      )
      if !hasMappingDraft || !hasSupportedKeys {
        Button(hasMappingDraft ? "Replace Draft with Escape Preset" : "Use Escape Preset") {
          draft = Self.escapePreset
          hasMappingDraft = true
          selectedKey = Source.escape.keyCode
          destination = nil
        }
        .disabled(saved == nil || loadError != nil || changedOnDisk || destination != nil)
        Text("The preset starts disabled. Click Save to keep it or replace the saved mapping.")
          .foregroundStyle(.secondary)
      }
      Text("To use the remap, turn on the mapping, save it, then opt in from the Service menu.")
        .foregroundStyle(.secondary)
    }
  }

  private var keyboardSection: some View {
    Section("Keyboard") {
      Picker("Keyboard shape", selection: $geometryOverride) {
        Text("Automatic (\(detectedGeometry?.rawValue ?? "ANSI fallback"))").tag(nil as Geometry?)
        ForEach(Geometry.allCases, id: \.self) { geometry in
          Text(geometry.rawValue).tag(Optional(geometry))
        }
      }
      HStack {
        Text(
          destination == .tap ? "Choose a tap key" : destination == .hold ? "Choose a hold modifier" :
            "Choose a source key",
        )
        .font(.headline)
        Spacer()
        Button("Cancel") { destination = nil }
          .opacity(destination == nil ? 0 : 1)
          .disabled(destination == nil)
          .accessibilityHidden(destination == nil)
      }
      Text(
        destination == nil ? "Select a key to inspect or edit its mapping." :
          "The keyboard shows original key legends while choosing.",
      )
      .foregroundStyle(.secondary)
      ModifierKeyboardDiagram(
        geometry: geometryOverride ?? detectedGeometry ?? .ansi,
        layout: layout, selected: selectedKey,
        remapSource: hasMappingDraft && hasSupportedKeys ? draft.source?.keyCode : nil,
        remapLabel: remapLegend, choosing: destination != nil,
        canChoose: canChoose, onKey: selectKey,
      )
    }
    .disabled(saved == nil)
  }

  private var statusMessages: some View {
    Group {
      if !draft.isValid { Text(Store.Failure.invalidMapping.localizedDescription).foregroundStyle(.red) }
      if changedOnDisk { Text("Remaps changed on disk. Reload to discard this draft.").foregroundStyle(.red) }
      if !dualRoleRulesAreValid {
        Text(dualRoleRuleValidationMessage).foregroundStyle(.red)
      }
      if let error = loadError ?? saveError { Text(error).foregroundStyle(.red) }
    }
  }

  private var saveControls: some View {
    HStack {
      Button("Reload from Disk") { reload(discardDraft: true) }
      Spacer()
      Button("Save") { save() }
        .disabled(
          saved == nil || loadError != nil || changedOnDisk || !hasEdits || !draft.isValid || workflowHold?
            .isValid == false || !dualRoleRulesAreValid || destination != nil,
        )
    }
  }

  private var dualRoleRulesAreValid: Bool {
    Document(mapping: hasMappingDraft ? draft : nil, workflowHold: workflowHold, dualRoleRules: dualRoleRules)
      .dualRoleRulesAreValid && dualRoleRules.allSatisfy(\.isValid)
  }

  private var dualRoleRuleValidationMessage: String {
    if !dualRoleRules.allSatisfy(\.isValid) {
      return "Each rule needs a non-modifier tap key and a hold threshold from 1–2000 ms."
    }
    return "Physical key source keys must be unique and cannot overlap an enabled Escape or Tab remap."
  }

  private var details: some View {
    Section("Selected key") {
      Text(name(for: selectedKey)).font(.headline)
      if selectedKey == draft.source?.keyCode, hasMappingDraft {
        Text("Tap → \(name(for: draft.tapKeyCode)). Hold → \(holdName).")
        PhysicalKeyRecorder(keyCode: draft.tapKeyCode, layout: layout, title: "Tap output key") {
          draft.tapKeyCode = $0
        }
        if !hasSupportedKeys {
          Text("The Service won’t apply this mapping.").foregroundStyle(.secondary)
        }
        Toggle("Enable this mapping", isOn: $draft.isEnabled)
          .disabled(!hasSupportedKeys && !draft.isEnabled)
        if let window = Binding($draft.tapMilliseconds) {
          TextField("Tap window (ms)", value: window, format: .number)
          Text(
            """
            v3 schedules Control 10 ms before this window ends. Once Control is delivered, releasing Escape will not \
            also tap. The declared hold value (\(draft.holdMilliseconds) ms) is preserved.
            """,
          )
        } else {
          TextField("Hold threshold (ms)", value: $draft.holdMilliseconds, format: .number)
        }
        if hasSupportedKeys, draft.tapMilliseconds == nil {
          Text(
            """
            Release before the threshold to tap. Pressing another key starts the hold immediately. v3 used separate \
            tap and hold timings.
            """,
          )
          .foregroundStyle(.secondary)
          Button("Use v3 Escape Timings and Source Flags") {
            let enabled = draft.isEnabled
            draft = Self.escapePreset
            draft.isEnabled = enabled
          }
        }
        if case .modifier = draft.source, draft.holdModifier != nil {
          Button("Keep source modifier on hold") { draft.holdModifier = nil }
        }
      } else {
        Text("Not remapped.")
        if source(for: selectedKey) != nil, hasMappingDraft {
          Text("Setting a mapping here replaces the current draft rule.").foregroundStyle(.secondary)
        }
      }
      if selectedKey == UInt16(kVK_CapsLock) {
        Text("If macOS maps Caps Lock to Escape, select Escape here.")
        Button("Select Escape") { selectedKey = Source.escape.keyCode }
      }
      if source(for: selectedKey) != nil {
        HStack {
          Button("Set Tap…") { destination = .tap }
          Button("Set Hold…") { destination = .hold }
        }
      } else if selectedKey != UInt16(kVK_CapsLock) {
        Text("This key is not a supported remap source.").foregroundStyle(.secondary)
      }
    }
  }

  private var hasEdits: Bool {
    (hasMappingDraft ? draft : nil) != saved?.document.mapping || workflowHold != saved?.document.workflowHold
      || dualRoleRules != (saved?.document.dualRoleRules ?? [])
  }

  private var hasSupportedKeys: Bool {
    draft.source == Self.escapePreset.source && draft.tapKeyCode == Self.escapePreset.tapKeyCode
      && draft.resolvedHoldModifier == Self.escapePreset.resolvedHoldModifier
  }

  private var holdName: String {
    draft.resolvedHoldModifier.map { name(for: $0.keyCode) } ?? "Choose a modifier"
  }

  private var remapLegend: String {
    let tap = ModifierKeyboardDiagram.legend(for: draft.tapKeyCode, layout: layout)
    let hold = draft.resolvedHoldModifier.map { ModifierKeyboardDiagram.legend(for: $0.keyCode, layout: layout) } ?? "?"
    return "\(tap) / \(hold)"
  }

  private func name(for code: UInt16) -> String { ModifierKeyboardDiagram.accessibleName(for: code, layout: layout) }
}

extension ModifierRemappingEditor {
  private func refreshKeyboard() {
    detectedGeometry = Geometry.current()
    layout = try? KeyCodeSystem.Layout.current()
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
    if discardDraft {
      destination = nil
      saveError = nil
    }
    do {
      let snapshot = try Store.load(from: url)
      loadError = nil
      if snapshot != saved || discardDraft {
        if saved != nil, hasEdits, !discardDraft {
          changedOnDisk = true
        } else {
          saved = snapshot
          draft = snapshot.document.mapping ?? Self.escapePreset
          hasMappingDraft = snapshot.document.mapping != nil
          workflowHold = snapshot.document.workflowHold
          dualRoleRules = snapshot.document.dualRoleRules ?? []
          selectedKey = draft.source?.keyCode ?? Source.escape.keyCode
          destination = nil
          changedOnDisk = false
          saveError = nil
        }
      } else {
        changedOnDisk = false
      }
    } catch {
      loadError = error.localizedDescription
    }
  }

  private func save() {
    guard let saved, !changedOnDisk, loadError == nil else { return }

    do {
      self.saved = try Store.save(
        Document(
          mapping: hasMappingDraft ? draft : nil,
          workflowHold: workflowHold,
          dualRoleRules: dualRoleRules.isEmpty ? nil : dualRoleRules,
        ),
        replacing: saved,
        at: url,
      )
      saveError = nil
    } catch {
      saveError = error.localizedDescription
    }
  }

  private func modifier(for code: UInt16) -> Modifier? {
    Modifier.allCases.first { $0.keyCode == code }
  }

  private func source(for code: UInt16) -> Source? {
    code == Source.escape.keyCode ? .escape : modifier(for: code).map(Source.modifier)
  }

  private func canChoose(_ code: UInt16) -> Bool {
    switch destination {
    case .hold: modifier(for: code) != nil
    case .tap: modifier(for: code) == nil && code != UInt16(kVK_CapsLock) && code != UInt16(kVK_Function)
    case nil: true
    }
  }

  private func selectKey(_ code: UInt16) {
    guard let destination else {
      selectedKey = code
      return
    }
    guard let source = source(for: selectedKey), canChoose(code) else { return }

    if draft.source != source {
      switch source {
      case .escape:
        draft = Self.escapePreset
      case let .modifier(modifier):
        draft = Document.Mapping(
          isEnabled: false,
          modifier: modifier,
          tapKeyCode: Source.escape.keyCode,
          holdMilliseconds: 200,
        )
      case .keyCode:
        return
      }
    }
    switch destination {
    case .tap: draft.tapKeyCode = code
    case .hold: draft.holdModifier = modifier(for: code)
    }
    hasMappingDraft = true
    self.destination = nil
  }
}
