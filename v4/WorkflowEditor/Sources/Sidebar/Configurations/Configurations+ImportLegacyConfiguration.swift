import Configuration
import ShortcutsFeature
import SwiftUI
import UniformTypeIdentifiers

extension SidebarSplit {
  @Injectable
  struct ImportLegacyConfiguration: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var pickingFile = false
    @State private var preparing = false
    @State private var preview: Preview?
    @State private var error: String?

    var content: some View {
      VStack(alignment: .leading) {
        Button("Import v3 Configuration…") { pickingFile = true }
          .disabled(preparing)
        if let error {
          Text(error).font(.caption).foregroundStyle(.secondary)
        }
      }
      .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json]) { result in
        preparing = true
        Task { await review(result) }
      }
      .fileDialogDefaultDirectory(URL.homeDirectory.appending(path: ".config/keyboardcowboy"))
      .sheet(item: $preview) { preview in
        ImportPreviewSheet(preview: preview)
      }
    }

    private func review(_ result: Result<URL, any Error>) async {
      defer { preparing = false }
      error = nil
      do {
        let url = try result.get()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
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
