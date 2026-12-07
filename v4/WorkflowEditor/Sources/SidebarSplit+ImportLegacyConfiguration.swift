import Configuration
import SwiftUI
import UniformTypeIdentifiers

extension SidebarSplit {
  struct ImportLegacyConfiguration: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var pickingFile = false
    @State private var confirmingImport = false
    @State private var preview: ConfigurationWriter.LegacyImport?
    @State private var error: String?

    var body: some View {
      VStack(alignment: .leading) {
        Button("Import v3 Configuration…") { pickingFile = true }
        if let error {
          Text(error).font(.caption).foregroundStyle(.secondary)
        }
      }
      .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json]) { result in
        Task { await review(result) }
      }
      .fileDialogDefaultDirectory(URL.homeDirectory.appending(path: ".config/keyboardcowboy"))
      .alert("Import v3 configuration?", isPresented: $confirmingImport, presenting: preview) { preview in
        Button("Cancel", role: .cancel) {}
        Button("Import") {
          do {
            try configuration.importLegacy(preview)
          } catch {
            self.error = error.localizedDescription
          }
        }
      } message: { preview in
        Text(summary(preview))
      }
    }

    private func review(_ result: Result<URL, any Error>) async {
      error = nil
      do {
        let url = try result.get()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
        confirmingImport = true
      } catch {
        self.error = error.localizedDescription
      }
    }

    private func summary(_ preview: ConfigurationWriter.LegacyImport) -> String {
      let configurations = preview.document.configurations
      let groups = configurations.flatMap(\.groups)
      let workflows = groups.flatMap(\.workflows)
      let review = workflows.flatMap(\.commands).filter {
        switch $0.content {
        case .windowFocus, .windowTiling, .windowManagement, .windowTidy, .windowSystem, .dismissNotification,
             .inputSource, .keyboardSequence, .open, .application, .appFocus, .text, .shortcut, .script,
             .mouse, .menuBar, .uiElement, .activateLastApplication, .repeatLastWorkflow, .runWorkflow: false
        case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid: true
        }
      }
      var lines = [
        "\(preview.sourceName): \(configurations.count) configurations, \(groups.count) groups, \(workflows.count) workflows.",
      ]
      if !review.isEmpty {
        lines.append("\(review.count) unsupported or invalid commands need review:")
        lines.append(review.prefix(5).map(\.name).joined(separator: ", "))
        if review.count > 5 { lines.append("And \(review.count - 5) more.") }
      }
      lines.append("The v3 file stays unchanged. Review is required before workflows can run. Legacy triggers stay inactive.")
      return lines.joined(separator: "\n")
    }
  }
}
