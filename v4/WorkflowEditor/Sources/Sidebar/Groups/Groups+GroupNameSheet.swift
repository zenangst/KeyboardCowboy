import AppKit
import Configuration
import SwiftUI
import UniformTypeIdentifiers

extension SidebarSplit {
  @Injectable
  struct GroupNameSheet: View {
    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.dismiss) private var dismiss
    @Environment(\.brand) private var brand
    @State private var name: String
    @State private var isEnabled: Bool
    @State private var symbol: String
    @State private var color: Color
    @State private var ruleMode: String
    @State private var bundleIDs: [String]
    @State private var bundleID = ""
    @State private var isSaving = false
    @State private var saveConflict = false
    @State private var error: String?
    @FocusState private var isNameFocused: Bool
    let draft: EditorConfiguration.GroupNameDraft
    var onClose: (() -> Void)?

    init(draft: EditorConfiguration.GroupNameDraft, onClose: (() -> Void)? = nil) {
      self.draft = draft
      self.onClose = onClose
      _name = State(initialValue: draft.name)
      _isEnabled = State(initialValue: draft.isEnabled)
      _symbol = State(initialValue: draft.symbol)
      _color = State(initialValue: Color(hex: draft.color))
      switch draft.applicationRule {
      case .all:
        _ruleMode = State(initialValue: "all")
        _bundleIDs = State(initialValue: [])
      case let .allow(ids):
        _ruleMode = State(initialValue: "allow")
        _bundleIDs = State(initialValue: ids)
      case let .disallow(ids):
        _ruleMode = State(initialValue: "disallow")
        _bundleIDs = State(initialValue: ids)
      case nil:
        _ruleMode = State(initialValue: "opaque")
        _bundleIDs = State(initialValue: [])
      }
    }

    var content: some View {
      let isStale = saveConflict || !configuration.matches(draft)
      VStack(alignment: .leading, spacing: \.sectionGap) {
        HStack {
          Text(draft.isRename ? "Edit Group" : "Add Group").font(.headline)
          if draft.isRename {
            Spacer()
            Toggle("Enabled", isOn: $isEnabled)
              .toggleStyle(.switch)
              .accessibilityLabel("Group enabled")
          }
        }
        TextField("Group name", text: $name).focused($isNameFocused)
        if draft.isRename {
          HStack {
            Image(systemName: validSymbol ? symbol : "questionmark.square")
              .foregroundStyle(color)
              .accessibilityHidden(true)
            TextField("SF Symbol", text: $symbol)
            GroupIconPicker(symbol: $symbol)
          }
          ColorPicker("Color", selection: $color, supportsOpacity: false)
          Picker("Frontmost app rule", selection: $ruleMode) {
            Text("All apps").tag("all")
            Text("Allow only").tag("allow")
            Text("Disallow").tag("disallow")
            if ruleMode == "opaque" { Text("Legacy rule (uneditable)").tag("opaque") }
          }
          .disabled(draft.applicationRule == nil)
          if ruleMode == "opaque" {
            Text("This legacy rule is preserved but cannot be edited.")
              .foregroundStyle(.secondary)
          } else if ruleMode == "allow" || ruleMode == "disallow" {
            HStack {
              TextField("Bundle ID", text: $bundleID)
              Button("Add", action: addBundleID)
                .disabled(bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              Button("Choose App…", action: chooseApplication)
            }
            List(bundleIDs, id: \.self) { identifier in
              HStack {
                Text(identifier).lineLimit(1).textSelection(.enabled)
                Spacer()
                Button("Remove", systemImage: "minus.circle") {
                  bundleIDs.removeAll { $0 == identifier }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Remove \(identifier)")
              }
            }
            .frame(height: brand.groupRowHeight * 4)
          }
        }
        if isStale {
          Text("The configuration changed. Cancel and reopen to edit the current revision.")
            .foregroundStyle(.secondary)
        } else if let error {
          Text(error).foregroundStyle(.red)
        }
        HStack {
          Spacer()
          Button("Cancel", role: .cancel) { close() }
            .keyboardShortcut(.cancelAction)
          Button(draft.isRename ? "Save" : "Add") { save() }
            .keyboardShortcut(.defaultAction)
            .disabled(isStale || !validName || !validRule || !validSymbol)
        }
      }
      .padding()
      .frame(width: brand.groupEditorWindowSize.width)
      .defaultFocus($isNameFocused, true)
      .disabled(isSaving)
      .interactiveDismissDisabled(isSaving)
    }

    private var validName: Bool {
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var validSymbol: Bool {
      symbol == draft.symbol || NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil
    }

    private var validRule: Bool {
      ruleMode == "all" || ruleMode == "opaque" || !bundleIDs.isEmpty
    }

    private var editedRule: ConfigurationFile.GroupApplicationRule? {
      switch ruleMode {
      case "all": .all
      case "allow": .allow(bundleIDs)
      case "disallow": .disallow(bundleIDs)
      default: nil
      }
    }

    private func addBundleID() {
      let value = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !value.isEmpty, !value.contains(where: \.isWhitespace), !bundleIDs.contains(value) else { return }

      bundleIDs.append(value)
      bundleID = ""
    }

    private func chooseApplication() {
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.application]
      panel.allowsMultipleSelection = true
      panel.canChooseDirectories = false
      guard panel.runModal() == .OK else { return }

      for url in panel.urls {
        guard let identifier = Bundle(url: url)?.bundleIdentifier, !bundleIDs.contains(identifier) else { continue }

        bundleIDs.append(identifier)
      }
    }

    private func save() {
      isSaving = true
      error = nil
      Task {
        defer { isSaving = false }
        do {
          if draft.isRename {
            try await configuration.saveGroup(
              draft, name: name, icon: (symbol, color == Color(hex: draft.color) ? draft.color : color.toHex()),
              rule: editedRule, isEnabled: isEnabled,
            )
          } else {
            try await configuration.saveGroupName(draft, name: name)
          }
          close()
        } catch ConfigurationWriter.SaveError.conflict {
          saveConflict = true
        } catch {
          self.error = error.localizedDescription
        }
      }
    }

    private func close() {
      if let onClose { onClose() } else { dismiss() }
    }
  }
}
