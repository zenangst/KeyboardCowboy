import AppKit
import Carbon
import FileSystem
import KeyCodeSystem
import ModifierRemappingFeature
import SwiftUI

struct ModifierRemappingEditor: View {
  private typealias Document = ModifierRemapping.Document
  private typealias Store = ModifierRemapping.DocumentStore
  private typealias Modifier = ModifierRemapping.Modifier
  private typealias Source = ModifierRemapping.Source
  private typealias Geometry = KeyCodeSystem.KeyboardGeometry
  private enum Destination { case tap, hold }

  private static let defaultDraft = Document.Mapping(
    isEnabled: false, modifier: .leftControl, tapKeyCode: Source.escape.keyCode, holdMilliseconds: 200,
  )

  private let url = Store.defaultURL()
  @State private var saved: Store.Snapshot?
  @State private var draft = Self.defaultDraft
  @State private var hasMappingDraft = false
  @State private var loadError: String?
  @State private var saveError: String?
  @State private var changedOnDisk = false
  @State private var selectedKey = Modifier.leftControl.keyCode
  @State private var destination: Destination?
  @State private var detectedGeometry: Geometry?
  @AppStorage("modifierRemappingGeometry") private var geometryOverride: Geometry?
  @State private var layout: KeyCodeSystem.Layout?

  var body: some View {
    Form {
      Section("Keyboard") {
        Picker("Keyboard shape", selection: $geometryOverride) {
          Text("Automatic (\(detectedGeometry?.rawValue ?? "ANSI fallback"))").tag(nil as Geometry?)
          ForEach(Geometry.allCases, id: \.self) { geometry in
            Text(geometry.rawValue).tag(Optional(geometry))
          }
        }
        HStack {
          Text(destination == .tap ? "Choose a tap key" : destination == .hold ? "Choose a hold modifier" : "Choose a source key")
            .font(.headline)
          Spacer()
          Button("Cancel") { destination = nil }
            .opacity(destination == nil ? 0 : 1)
            .disabled(destination == nil)
            .accessibilityHidden(destination == nil)
        }
        Text(destination == nil ? "Select a key to inspect or edit its mapping." : "The keyboard shows original key legends while choosing.")
          .foregroundStyle(.secondary)
        ModifierKeyboardDiagram(
          geometry: geometryOverride ?? detectedGeometry ?? .ansi,
          layout: layout, selected: selectedKey,
          remapSource: showRemap ? draft.source?.keyCode : nil,
          remapLabel: remapLegend, choosing: destination != nil,
          canChoose: canChoose, onKey: selectKey,
        )
      }
      .disabled(saved == nil)
      if destination == nil {
        details.disabled(saved == nil)
      }
      if !draft.isValid { Text(Store.Failure.invalidMapping.localizedDescription).foregroundStyle(.red) }
      if changedOnDisk { Text("Remaps changed on disk. Reload to discard this draft.").foregroundStyle(.red) }
      if let error = loadError ?? saveError { Text(error).foregroundStyle(.red) }
      HStack {
        Button("Reload from Disk") { reload(discardDraft: true) }
        Spacer()
        Button("Save") { save() }
          .disabled(saved == nil || loadError != nil || changedOnDisk || !hasEdits || !draft.isValid || destination != nil)
      }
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

  private var details: some View {
    Section("Selected key") {
      Text(name(for: selectedKey)).font(.headline)
      if selectedKey == draft.source?.keyCode && showRemap {
        Text("Tap → \(name(for: draft.tapKeyCode)). Hold → \(holdName).")
        Toggle("Enabled in saved configuration", isOn: $draft.isEnabled)
        TextField("Hold threshold (ms)", value: $draft.holdMilliseconds, format: .number)
        if case .modifier = draft.source, draft.holdModifier != nil {
          Button("Keep source modifier on hold") { draft.holdModifier = nil }
        }
      } else {
        Text("Not remapped.")
        if source(for: selectedKey) != nil && showRemap {
          Text("Setting a mapping here replaces the current draft rule.").foregroundStyle(.secondary)
        }
      }
      if selectedKey == UInt16(kVK_CapsLock) {
        Text("If macOS maps Caps Lock to Escape, select Escape here.")
        Button("Select Escape") { selectedKey = Source.escape.keyCode }
      } else if selectedKey == Source.escape.keyCode {
        Text("This also matches Caps Lock when macOS delivers it as Escape.").foregroundStyle(.secondary)
      }
      if source(for: selectedKey) != nil {
        HStack {
          Button("Set Tap…") { destination = .tap }
          Button("Set Hold…") { destination = .hold }
        }
      } else if selectedKey != UInt16(kVK_CapsLock) {
        Text("This key is not a supported remap source.").foregroundStyle(.secondary)
      }
      Text("Global remapping requires launching the Service with --enable-modifier-remaps. Only Escape tap / Left Control hold is supported.")
        .foregroundStyle(.secondary)
    }
  }

  private var hasEdits: Bool { (hasMappingDraft ? draft : nil) != saved?.document.mapping }
  private var showRemap: Bool { hasMappingDraft }
  private var holdName: String {
    draft.resolvedHoldModifier.map { name(for: $0.keyCode) } ?? "Choose a modifier"
  }

  private var remapLegend: String {
    let tap = ModifierKeyboardDiagram.legend(for: draft.tapKeyCode, layout: layout)
    let hold = draft.resolvedHoldModifier.map { ModifierKeyboardDiagram.legend(for: $0.keyCode, layout: layout) } ?? "?"
    return "\(tap) / \(hold)"
  }

  private func name(for code: UInt16) -> String { ModifierKeyboardDiagram.accessibleName(for: code, layout: layout) }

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
        if saved != nil && hasEdits && !discardDraft {
          changedOnDisk = true
        } else {
          saved = snapshot
          draft = snapshot.document.mapping ?? Self.defaultDraft
          hasMappingDraft = snapshot.document.mapping != nil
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
      self.saved = try Store.save(Document(mapping: draft), replacing: saved, at: url)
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
      draft = Self.defaultDraft
      draft.source = source
      if source == .escape { draft.holdModifier = .leftControl }
    }
    switch destination {
    case .tap: draft.tapKeyCode = code
    case .hold: draft.holdModifier = modifier(for: code)
    }
    hasMappingDraft = true
    self.destination = nil
  }
}
