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
  private typealias Geometry = KeyCodeSystem.KeyboardGeometry
  private enum Destination { case tap, hold }

  private static let escape = ModifierRemapping.Source.escape.keyCode
  private static let tab = UInt16(kVK_Tab)
  private static let escapePreset = Document.legacyEscape

  private let url = Store.defaultURL()
  @State private var saved: Store.Snapshot?
  @State private var draft = Document()
  @State private var loadError: String?
  @State private var saveError: String?
  @State private var changedOnDisk = false
  @State private var selectedKey = Self.escape
  @State private var inspectEscapeMapping = false
  @State private var destination: Destination?
  @State private var detectedGeometry: Geometry?
  @AppStorage("modifierRemappingGeometry") private var geometryOverride: Geometry?
  @State private var layout: KeyCodeSystem.Layout?

  var content: some View {
    Form {
      keyboardSection
      if destination == nil {
        details.disabled(saved == nil)
        typingProtection.disabled(saved == nil)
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

  private var keyboardSection: some View {
    Section("Keyboard remapping") {
      Picker("Keyboard shape", selection: $geometryOverride) {
        Text("Automatic (\(detectedGeometry?.rawValue ?? "ANSI fallback"))").tag(nil as Geometry?)
        ForEach(Geometry.allCases, id: \.self) { geometry in
          Text(geometry.rawValue).tag(Optional(geometry))
        }
      }
      if let destination {
        HStack {
          Text(destination == .tap ? "Choose a tap key" : "Choose a hold modifier")
            .font(.headline)
          Spacer()
          Button("Cancel") { self.destination = nil }
        }
        Text("The keyboard shows original key legends while choosing.")
          .foregroundStyle(.secondary)
      } else {
        Text("Select a key to inspect, add, or edit its tap and hold behavior.")
          .foregroundStyle(.secondary)
      }
      ModifierKeyboardDiagram(
        geometry: geometryOverride ?? detectedGeometry ?? .ansi,
        layout: layout,
        selected: selectedKey,
        mappings: ModifierKeyboardDiagram.mappings(for: draft),
        choosing: destination != nil,
        canChoose: canChoose,
        onKey: selectKey,
      )
    }
    .disabled(saved == nil)
  }

  private var details: some View {
    Section("Selected key") {
      Text(name(for: selectedKey)).font(.headline)
      selectedKeyControls
      if selectedKey == UInt16(kVK_CapsLock) {
        Text("If macOS maps Caps Lock to Escape, select Escape here.")
          .foregroundStyle(.secondary)
        Button("Select Escape") { selectKey(Self.escape) }
      }
    }
  }

  @ViewBuilder private var selectedKeyControls: some View {
    let physicalRule = draft.dualRoleRules?.contains { $0.sourceKeyCode == selectedKey } == true
    let escapeMapping = draft.mapping?.source?.keyCode == selectedKey
    if physicalRule, escapeMapping {
      Picker("Mapping", selection: $inspectEscapeMapping) {
        Text("Physical key mapping").tag(false)
        Text("Escape preset mapping").tag(true)
      }
    }
    if selectedKey == Self.tab {
      tabControls
    } else if escapeMapping, !physicalRule || inspectEscapeMapping, let rule = Binding($draft.mapping) {
      escapeControls(rule)
    } else if physicalRule, let rules = Binding($draft.dualRoleRules) {
      DualRoleRulesSection(
        rules: rules,
        selectedKey: $selectedKey,
        layout: layout,
        reservedSources: Set([Self.tab, Self.escape, draft.mapping?.source?.keyCode].compactMap(\.self)),
      )
    } else {
      addMappingControls
    }
  }

  @ViewBuilder private var tabControls: some View {
    if let rule = Binding($draft.workflowHold) {
      Toggle("Enable this mapping", isOn: rule.isEnabled)
      PhysicalKeyRecorder(keyCode: rule.tapKeyCode.wrappedValue, layout: layout, title: "Tap output key") {
        rule.tapKeyCode.wrappedValue = $0
      }
      TextField("Tap window (ms)", value: rule.tapMilliseconds, format: .number)
      Text("Hold output: Fn. The stored hold value (\(rule.holdMilliseconds.wrappedValue) ms) does not delay chords.")
        .foregroundStyle(.secondary)
      Button("Remove Mapping", role: .destructive) { draft.workflowHold = nil }
    } else {
      Text("Not remapped.")
      Button("Add Tab / Fn Mapping") { draft.workflowHold = .init() }
    }
  }

  @ViewBuilder private func escapeControls(_ rule: Binding<Document.Mapping>) -> some View {
    let mapping = rule.wrappedValue
    let hold = mapping.resolvedHoldModifier.map { name(for: $0.keyCode) } ?? "Choose a modifier"
    let supported = mapping.source == Self.escapePreset.source && mapping.tapKeyCode == Self.escapePreset.tapKeyCode
      && mapping.resolvedHoldModifier == Self.escapePreset.resolvedHoldModifier

    Text("Tap → \(name(for: mapping.tapKeyCode)). Hold → \(hold).")
    if !supported {
      Text("The Service supports Escape tap and Left Control hold for this mapping.")
        .foregroundStyle(.secondary)
    }
    Toggle("Enable this mapping", isOn: rule.isEnabled)
      .disabled(!supported && !mapping.isEnabled)
    PhysicalKeyRecorder(keyCode: mapping.tapKeyCode, layout: layout, title: "Tap output key") {
      rule.tapKeyCode.wrappedValue = $0
    }
    HStack {
      Button("Set Tap…") { destination = .tap }
      Button("Set Hold…") { destination = .hold }
    }
    if let window = Binding(rule.tapMilliseconds) {
      TextField("Tap window (ms)", value: window, format: .number)
      Text("A standalone hold starts 10 ms before the tap window ends. Releasing after that does not also tap.")
        .foregroundStyle(.secondary)
    } else {
      TextField("Hold threshold (ms)", value: rule.holdMilliseconds, format: .number)
      Text("Release before the threshold to tap. Pressing another key starts the hold immediately.")
        .foregroundStyle(.secondary)
      if supported {
        Button("Use Escape Preset Timing and Source Flags") {
          draft.mapping = Self.escapePreset
          draft.mapping?.isEnabled = mapping.isEnabled
        }
      }
    }
    if case .modifier = mapping.source, mapping.holdModifier != nil {
      Button("Keep source modifier on hold") { rule.holdModifier.wrappedValue = nil }
    }
    if !supported, selectedKey == Self.escape {
      Button("Restore Escape Preset") { draft.mapping = Self.escapePreset }
    }
    Button("Remove Mapping", role: .destructive) { draft.mapping = nil }
  }

  @ViewBuilder private var addMappingControls: some View {
    Text("Not remapped.")
    if selectedKey == Self.escape {
      if let source = draft.mapping?.source {
        Text("Adding the Escape mapping will replace the mapping on \(name(for: source.keyCode)).")
          .foregroundStyle(.secondary)
        Button("Replace with Escape Mapping") { draft.mapping = Self.escapePreset }
      } else {
        Button("Add Escape / Control Mapping") { draft.mapping = Self.escapePreset }
      }
    } else if canChooseTap(selectedKey) {
      Button("Add Physical Key Mapping") {
        let rule = Document.DualRoleRule(
          sourceKeyCode: selectedKey,
          tapKeyCode: selectedKey,
          holdModifier: draft.dualRoleRules?.isEmpty == false ? .function : .leftControl,
          holdMilliseconds: 200,
        )
        draft.dualRoleRules = (draft.dualRoleRules ?? []) + [rule]
      }
    } else if selectedKey != UInt16(kVK_CapsLock) {
      Text("This key is not a supported remap source.").foregroundStyle(.secondary)
    }
  }

  private var typingProtection: some View {
    Section("Typing behavior") {
      Toggle("Typing Protection", isOn: $draft.typingProtectionEnabled)
      Text("""
      When enabled, remapped letter keys type normally right away if a typing key was pressed in the last 250 ms. \
      Tap/hold remapping resumes after 250 ms without typing.
      """)
      .foregroundStyle(.secondary)
    }
  }

  private var invalidMapping: Bool {
    draft.mapping?.isValid == false || draft.workflowHold?.isValid == false
  }

  private var hasEdits: Bool {
    saved.map { $0.document != draft } ?? false
  }

  private var statusMessages: some View {
    Group {
      if invalidMapping { Text(Store.Failure.invalidMapping.localizedDescription).foregroundStyle(.red) }
      if changedOnDisk { Text("Remaps changed on disk. Reload to discard this draft.").foregroundStyle(.red) }
      if !draft.dualRoleRulesAreValid { Text(dualRoleRuleValidationMessage).foregroundStyle(.red) }
      if let error = loadError ?? saveError { Text(error).foregroundStyle(.red) }
    }
  }

  private var dualRoleRuleValidationMessage: String {
    if draft.dualRoleRules?.allSatisfy(\.isValid) == false {
      return "Each rule needs a non-modifier tap key and a hold threshold from 1–2000 ms."
    }
    return "Physical key source keys must be unique and cannot overlap a reserved remap source."
  }

  private var saveControls: some View {
    Section {
      Text("Save your changes, then enable Remapping in the Service menu.")
        .foregroundStyle(.secondary)
      HStack {
        Button("Reload from Disk") { reload(discardDraft: true) }
        Spacer()
        Button("Save") { save() }
          .disabled(
            loadError != nil || changedOnDisk || !hasEdits || invalidMapping
              || !draft.dualRoleRulesAreValid || destination != nil,
          )
      }
    }
  }

  private func name(for code: UInt16) -> String {
    ModifierKeyboardDiagram.accessibleName(for: code, layout: layout)
  }
}

extension ModifierRemappingEditor {
  private func refreshKeyboard() {
    detectedGeometry = Geometry.current()
    layout = (try? KeyCodeSystem.Layout.current()) ?? (try? .init(inputSourceID: "com.apple.keylayout.US"))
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
      if snapshot == saved, !discardDraft {
        changedOnDisk = false
      } else if hasEdits, !discardDraft {
        changedOnDisk = true
      } else {
        if saved == nil {
          selectedKey = snapshot.document.mapping?.source?.keyCode ?? Self.escape
        }
        saved = snapshot
        draft = snapshot.document
        inspectEscapeMapping = false
        destination = nil
        changedOnDisk = false
        saveError = nil
      }
    } catch {
      loadError = error.localizedDescription
    }
  }

  private func save() {
    guard let saved, !changedOnDisk, loadError == nil else { return }

    do {
      self.saved = try Store.save(draft, replacing: saved, at: url)
      saveError = nil
    } catch {
      saveError = error.localizedDescription
    }
  }

  private func modifier(for code: UInt16) -> Modifier? {
    Modifier.allCases.first { $0.keyCode == code }
  }

  private func canChooseTap(_ code: UInt16) -> Bool {
    code < 128 && modifier(for: code) == nil && code != UInt16(kVK_CapsLock) && code != UInt16(kVK_Function)
  }

  private func canChoose(_ code: UInt16) -> Bool {
    switch destination {
    case .hold: modifier(for: code) != nil
    case .tap: canChooseTap(code)
    case nil: true
    }
  }

  private func selectKey(_ code: UInt16) {
    guard let destination else {
      selectedKey = code
      inspectEscapeMapping = false
      return
    }
    guard draft.mapping?.source?.keyCode == selectedKey, canChoose(code) else { return }

    switch destination {
    case .tap: draft.mapping?.tapKeyCode = code
    case .hold: draft.mapping?.holdModifier = modifier(for: code)
    }
    self.destination = nil
  }
}
