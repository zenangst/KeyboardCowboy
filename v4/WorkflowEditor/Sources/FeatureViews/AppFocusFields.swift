import ApplicationCatalog
import Commands
import SwiftUI

@Injectable
struct AppFocusFields: View {
  struct Values {
    enum Target: Hashable {
      case current, previous, application
    }

    var target: Target
    var application: ApplicationCatalog.Application?
    var tiling: Command.AppFocus.Tiling?
    var createNewWindow: Bool
    var hideOtherApps: Bool

    init(_ command: Command.AppFocus? = nil) {
      switch command?.target ?? .current {
      case .current: target = .current
      case .previous: target = .previous
      case let .application(identifier):
        target = .application
        application = .init(bundleIdentifier: identifier, bundleName: "", path: "")
      }
      tiling = command?.tiling
      createNewWindow = command?.createNewWindow ?? true
      hideOtherApps = command?.hideOtherApps ?? false
    }

    var bundleIdentifier: String? {
      switch target {
      case .current: return ApplicationCatalog.WildCard.current.rawValue
      case .previous: return ApplicationCatalog.WildCard.previous.rawValue
      case .application:
        guard let identifier = application?.bundleIdentifier, identifier.utf8.count <= 255 else { return nil }

        return identifier
      }
    }
  }

  @Binding var values: Values
  let initialFocus: CommandEditorFocus

  var content: some View {
    VStack(alignment: .leading) {
      Picker("Focus", selection: $values.target) {
        Text("Current Application").tag(Values.Target.current)
        Text("Previous Application").tag(Values.Target.previous)
        Text("Specific Application").tag(Values.Target.application)
      }
      .pickerStyle(.menu)
      .commandEditorFocus(initialFocus)
      if values.target == .application {
        AppTargetPicker(application: $values.application, mode: .required)
      }
      Picker("Window Tiling", selection: $values.tiling) {
        Text("None").tag(nil as Command.AppFocus.Tiling?)
        ForEach(Command.AppFocus.Tiling.allCases, id: \.self) { tiling in
          Text(tiling.title).tag(tiling)
        }
      }
      .pickerStyle(.menu)
      if values.target == .current {
        Toggle("Request a new window", isOn: $values.createNewWindow)
      }
      Toggle("Hide other apps", isOn: $values.hideOtherApps)
    }
  }
}
