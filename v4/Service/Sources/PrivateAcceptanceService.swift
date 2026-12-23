#if PRIVATE_ACCEPTANCE
import AppKit
import Configuration
import Dispatch
import Foundation
import ServiceIPC

@main
enum PrivateAcceptanceService {
  static let productionBundleID = "com.zenangst.keyboardcowboy.v4"
  static let privateBundleID = "com.zenangst.v4.private-service"

  @MainActor
  static func main() {
    do {
      let server = try start(
        bundleID: Bundle.main.bundleIdentifier,
        productionRunning: NSRunningApplication.runningApplications(withBundleIdentifier: productionBundleID)
          .contains { !$0.isTerminated },
        arguments: CommandLine.arguments,
        environment: ProcessInfo.processInfo.environment,
      )
      withExtendedLifetime(server) { dispatchMain() }
    } catch {
      FileHandle.standardError.write(Data("Private Service refused startup. Check isolation and snapshot.\n".utf8))
      exit(EXIT_FAILURE)
    }
  }

  static func start(
    bundleID: String?, productionRunning: Bool, arguments: [String], environment: [String: String],
  ) throws -> ServiceIPC.Server {
    guard bundleID == privateBundleID, let root = environment["KC_PRIVATE_ROOT"] else {
      throw ServiceIPC.Failure.accessDenied
    }
    guard !productionRunning else { throw ServiceIPC.Failure.unavailable }

    let location = try ConfigurationLocation.privateAcceptance(arguments: arguments, root: root)
    let socketDirectory = URL(fileURLWithPath: root, isDirectory: true).appending(path: "ipc").path
    guard environment["KC_SOCKET_DIRECTORY"] == socketDirectory else {
      throw ServiceIPC.Failure.accessDenied
    }

    return try listen(at: socketDirectory, document: ConfigurationReader.load(from: location.url))
  }

  static func listen(at socketDirectory: String, document: ConfigurationDocument) throws -> ServiceIPC.Server {
    guard document.file?.schemaVersion == 2, document.file?.requiresActivationReview == true else {
      throw ServiceIPC.Failure.accessDenied
    }

    let workflows = workflowList(from: document)
    let endpoint = ServiceIPC.Endpoint(directory: URL(fileURLWithPath: socketDirectory, isDirectory: true))
    return try ServiceIPC.Server(
      at: endpoint,
      workflowList: { workflows },
      status: {
        ServiceIPC.Status(serviceVersion: "private-acceptance", configuration: .loaded, hasSnapshot: true)
      },
    )
  }

  static func workflowList(from document: ConfigurationDocument) -> ServiceIPC.WorkflowList {
    let workflows = document.configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.map {
          ServiceIPC.WorkflowList.Row(
            configurationID: configuration.id,
            groupID: group.id,
            id: $0.id,
            name: $0.name,
            isEnabled: $0.isEnabled && group.isEnabled,
          )
        }
      }
    }
    return ServiceIPC.WorkflowList(workflows: workflows, isStale: false)
  }
}
#endif
