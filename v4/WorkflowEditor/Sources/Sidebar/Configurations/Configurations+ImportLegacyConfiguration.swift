import Configuration
import ShortcutsFeature
import SwiftUI
import UniformTypeIdentifiers

extension SidebarSplit {
  @Injectable
  struct ImportLegacyConfiguration: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var pickingFile = false
    @State private var pickingRecovery = false
    @State private var preparing = false
    @State private var preview: Preview?
    @State private var migrationReview: MigrationReviewRequest?
    @State private var error: String?

    var content: some View {
      VStack(alignment: .leading) {
        Button("Import v3 Configuration…") {
          pickingRecovery = false
          pickingFile = true
        }
        Button("Restore Original Copy…") {
          pickingRecovery = true
          pickingFile = true
        }
        .help("Choose a recovery folder to restore a separate copy. No configuration is replaced.")
        if let snapshot = configuration.groupEditingSnapshot,
           snapshot.file?.schemaVersion == ConfigurationFile.currentVersion, let location = configuration.location {
          Button("Preview Native Migration…") {
            migrationReview = MigrationReviewRequest(snapshot: snapshot, location: location)
          }
          .help("See which workflows the upgrade would preserve and compare prior script permissions.")
          Button("Export Native Review Copy") {
            preparing = true
            error = nil
            Task {
              defer { preparing = false }
              do {
                let folder = try await ConfigurationWriter.exportNative(snapshot, at: location)
                NSWorkspace.shared.activateFileViewerSelecting([folder])
              } catch {
                self.error = error.localizedDescription
              }
            }
          }
          .help("Save a pending copy and the original for recovery. Your current configuration stays unchanged.")
        }
        if let error {
          Text(error).font(.caption).foregroundStyle(.secondary)
        }
      }
      .disabled(preparing)
      .fileImporter(isPresented: $pickingFile, allowedContentTypes: pickingRecovery ? [.folder] : [.json]) { result in
        preparing = true
        Task { await review(result) }
      }
      .fileDialogDefaultDirectory(
        pickingRecovery ? configuration.location?.url.deletingLastPathComponent() :
          URL.homeDirectory.appending(path: ".config/keyboardcowboy"),
      )
      .sheet(item: $preview) { preview in
        ImportPreviewSheet(preview: preview)
      }
      .sheet(item: $migrationReview) { request in
        MigrationReviewSheet(request: request)
      }
    }

    private func review(_ result: Result<URL, any Error>) async {
      defer { preparing = false }
      error = nil
      do {
        let url = try result.get()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if pickingRecovery {
          let copy = url.deletingLastPathComponent().appending(path: "Restored-\(UUID().uuidString).json")
          try await ConfigurationWriter.restoreNativeSource(from: url, to: copy)
          NSWorkspace.shared.activateFileViewerSelecting([copy])
          return
        }
        let draft = try await ConfigurationWriter.prepareLegacyImport(from: url) {
          await ((try? Shortcuts.Catalog().refresh()) ?? []).map { ($0.name, $0.id) }
        }
        preview = try Preview(draft, native: configuration.groupEditingSnapshot)
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
