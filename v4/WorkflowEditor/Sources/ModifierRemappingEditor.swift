import AppKit
import FileSystem
import ModifierRemappingFeature
import SwiftUI

struct ModifierRemappingEditor: View {
  private typealias Document = ModifierRemapping.Document
  private typealias Store = ModifierRemapping.DocumentStore
  private typealias Modifier = ModifierRemapping.Modifier
  private typealias Source = ModifierRemapping.Source
  private enum Capture { case source, tapKey }

  private static let defaultDraft = Document.Mapping(
    isEnabled: false, modifier: .leftControl, tapKeyCode: 53, holdMilliseconds: 200,
  )

  private let url = Store.defaultURL()
  @State private var saved: Store.Snapshot?
  @State private var draft = Self.defaultDraft
  @State private var loadError: String?
  @State private var saveError: String?
  @State private var changedOnDisk = false
  @State private var capture: Capture?
  @State private var captureMonitor: Any?
  @State private var captureWindow: NSWindow?

  var body: some View {
    Form {
      Section("Tap and hold") {
        Toggle("Enabled in saved configuration", isOn: $draft.isEnabled)
        Picker("Source key", selection: Binding(get: { draft.source ?? .escape }, set: selectSource)) {
          Text("Escape").tag(Source.escape)
          ForEach(Modifier.allCases, id: \.self) { modifier in
            Text(label(for: modifier)).tag(Source.modifier(modifier))
          }
        }
        Button("Capture Source Key…") { beginCapture(.source) }
        TextField("Tap key code", value: $draft.tapKeyCode, format: .number)
        Button("Capture Tap Key…") { beginCapture(.tapKey) }
        Picker("Hold modifier", selection: $draft.holdModifier) {
          if draft.source != .escape { Text("Keep source modifier").tag(nil as Modifier?) }
          ForEach(Modifier.allCases, id: \.self) { modifier in
            Text(label(for: modifier)).tag(Optional(modifier))
          }
        }
        TextField("Hold threshold (ms)", value: $draft.holdMilliseconds, format: .number)
        if let capture {
          Text(capture == .source ? "Press Escape or a supported modifier." : "Press a non-modifier key.")
          Button("Cancel Capture") { stopCapture() }
        }
      }
      .disabled(saved == nil)
      Section("Preview") {
        Text("Tap \(sourceName) → \(tapKeyName). Hold → \(draft.resolvedHoldModifier.map(label(for:)) ?? "Choose a modifier").")
        if draft.source == .escape {
          Text("This also matches Caps Lock when macOS maps it to Escape. Physical Escape matches the same rule.")
            .foregroundStyle(.secondary)
        }
        Text(draft.isEnabled ? "Enabled in this draft." : "Disabled in this draft.")
        Text("Saving only updates the remapping file. The Service does not apply remaps yet.")
          .foregroundStyle(.secondary)
      }
      if !draft.isValid { Text(Store.Failure.invalidMapping.localizedDescription).foregroundStyle(.red) }
      if changedOnDisk { Text("Remaps changed on disk. Reload to discard this draft.").foregroundStyle(.red) }
      if let error = loadError ?? saveError { Text(error).foregroundStyle(.red) }
      HStack {
        Button("Reload from Disk") { reload(discardDraft: true) }
        Spacer()
        Button("Save") { save() }
          .disabled(saved == nil || loadError != nil || changedOnDisk || !hasEdits || !draft.isValid || capture != nil)
      }
    }
    .formStyle(.grouped)
    .frame(minWidth: 490, minHeight: 440)
    .task { await observe() }
    .onDisappear { stopCapture() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
      if notification.object as? NSWindow === captureWindow { stopCapture() }
    }
  }

  private var tapKeyName: String { draft.tapKeyCode == 53 ? "Escape" : "key code \(draft.tapKeyCode)" }
  private var sourceName: String {
    if case let .modifier(modifier) = draft.source { return label(for: modifier) }
    return "Escape"
  }

  private var hasEdits: Bool { draft != (saved?.document.mapping ?? Self.defaultDraft) }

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
      stopCapture()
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

  private func beginCapture(_ target: Capture) {
    stopCapture()
    guard let window = NSApp.keyWindow else { return }
    capture = target
    captureWindow = window
    captureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
      let consumed = MainActor.assumeIsolated {
        guard event.window === window else { return false }
        switch target {
        case .source:
          if event.type == .keyDown && !event.isARepeat && event.keyCode == Source.escape.keyCode {
            selectSource(.escape)
            stopCapture()
            return true
          }
          guard event.type == .flagsChanged,
                let modifier = Modifier.allCases.first(where: { $0.keyCode == event.keyCode }) else { return false }
          selectSource(.modifier(modifier))
          stopCapture()
          return false
        case .tapKey:
          guard event.type == .keyDown && !event.isARepeat else { return false }
          draft.tapKeyCode = event.keyCode
          stopCapture()
          return true
        }
      }
      return consumed ? nil : event
    }
  }

  private func selectSource(_ source: Source) {
    draft.source = source
    if source == .escape && draft.holdModifier == nil { draft.holdModifier = .leftControl }
  }

  private func stopCapture() {
    if let captureMonitor { NSEvent.removeMonitor(captureMonitor) }
    captureMonitor = nil
    captureWindow = nil
    capture = nil
  }

  private func label(for modifier: Modifier) -> String {
    switch modifier {
    case .leftCommand: "Left Command"
    case .rightCommand: "Right Command"
    case .leftShift: "Left Shift"
    case .rightShift: "Right Shift"
    case .leftOption: "Left Option"
    case .rightOption: "Right Option"
    case .leftControl: "Left Control"
    case .rightControl: "Right Control"
    }
  }
}
