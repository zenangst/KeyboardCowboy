import AppKit
import ApplicationCatalog
import Commands
import Configuration
import SwiftUI
import UniformTypeIdentifiers

@Injectable
struct AppTargetPicker: View {
  enum Mode {
    case openWith, required, frontmost, keyboardPeek
  }

  @Binding var application: ApplicationCatalog.Application?
  let mode: Mode
  var initialFocus: CommandEditorFocus?
  @State private var error: String?

  var content: some View {
    VStack(alignment: .leading, spacing: \.medium) {
      Text(mode == .openWith ? "Open With" : "Application")
        .fontWeight(.medium)
        .accessibilityAddTraits(.isHeader)
      VStack(alignment: .leading, spacing: \.compact) {
        if let application {
          if !application.displayName.isEmpty {
            Text(application.displayName)
          }
          Text(application.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
        } else {
          switch mode {
          case .openWith: Text("Default Application")
          case .required, .keyboardPeek: Text("No application selected")
          case .frontmost: Text("Frontmost Application")
          }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      ViewThatFits(in: .horizontal) {
        HStack { actions }
        VStack(alignment: .leading) { actions }
      }
      if let error {
        Text(error)
          .font(.caption)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  @ViewBuilder
  private var actions: some View {
    Button("Choose Application…", action: chooseApplication)
      .commandEditorFocus(initialFocus)
    if mode == .openWith || mode == .frontmost, application != nil {
      Button(mode == .frontmost ? "Use Frontmost" : "Use Default") {
        application = nil
        error = nil
      }
    }
  }

  private func chooseApplication() {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(filePath: "/Applications")
    panel.allowedContentTypes = [.applicationBundle]
    panel.treatsFilePackagesAsDirectories = false
    panel.prompt = "Choose"
    guard panel.runModal() == .OK, let url = panel.url else { return }

    do {
      let chosen = try Self.application(at: url)
      guard mode != .keyboardPeek || ConfigurationFile.isKeyboardPeekTarget(chosen.bundleIdentifier) else {
        throw ConfigurationWriter.SaveError.invalidKeyboardPeekTarget
      }

      application = chosen
      error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }

  static func application(at url: URL) throws -> ApplicationCatalog.Application {
    guard url.isFileURL, url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
          let identifier = bundle.bundleIdentifier, Command.Open.isBundleIdentifier(identifier)
    else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

    let displayName = FileManager.default.displayName(atPath: bundle.bundlePath)
    let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? displayName
    return .init(bundleIdentifier: identifier, bundleName: name, displayName: displayName, path: bundle.bundlePath)
  }
}
