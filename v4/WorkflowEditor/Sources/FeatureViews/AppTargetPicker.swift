import AppKit
import ApplicationCatalog
import Commands
import Configuration
import SwiftUI
import UniformTypeIdentifiers

struct AppTargetPicker: View {
  enum Mode {
    case openWith, required, frontmost
  }

  @Binding var application: ApplicationCatalog.Application?
  let mode: Mode
  @State private var error: String?

  var body: some View {
    LabeledContent(mode == .openWith ? "Open With" : "Application") {
      VStack(alignment: .trailing) {
        if let application {
          if !application.displayName.isEmpty {
            Text(application.displayName)
          }
          Text(application.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
        } else {
          switch mode {
          case .openWith: Text("Default Application")
          case .required: Text("No application selected")
          case .frontmost: Text("Frontmost Application")
          }
        }
        HStack {
          Button("Choose Application…", action: chooseApplication)
          if mode != .required, application != nil {
            Button(mode == .frontmost ? "Use Frontmost" : "Use Default") {
              application = nil
              error = nil
            }
          }
        }
        if let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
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
      application = try Self.application(at: url)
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
