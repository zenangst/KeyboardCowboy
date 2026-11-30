import Darwin
import Foundation
import ServiceIPC

@main
enum KC {
  private static let usage = "Usage: kc status [--json]"

  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments {
    case ["--help"], ["-h"], ["status", "--help"], ["status", "-h"]:
      print(usage)
    case ["status"], ["status", "--json"]:
      status(json: arguments.contains("--json"))
    default:
      write(usage, to: .standardError)
      exit(2)
    }
  }

  private static func status(json: Bool) {
    let response = fetchStatus()
    if json {
      printJSON(response)
    } else {
      printStatus(response)
    }
    if let error = response.error {
      exit(error == .unavailable ? 3 : 4)
    }
  }

  private static func fetchStatus() -> ServiceIPC.Response {
    do {
      return try ServiceIPC.status(at: .local())
    } catch let failure as ServiceIPC.Failure {
      return .failed(failure)
    } catch {
      return .failed(.transportError)
    }
  }

  private static func printJSON(_ response: ServiceIPC.Response) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    do {
      print(String(decoding: try encoder.encode(response), as: UTF8.self))
    } catch {
      write(ServiceIPC.Failure.invalidResponse.localizedDescription, to: .standardError)
      exit(4)
    }
  }

  private static func printStatus(_ response: ServiceIPC.Response) {
    guard let status = response.status else {
      if let error = response.error {
        write(error.localizedDescription, to: .standardError)
      }
      return
    }
    print("Keyboard Cowboy v4 Service \(status.serviceVersion)")
    switch status.configuration {
    case .loading: print("Configuration: loading")
    case .missing: print("Configuration: missing")
    case .loaded: print("Configuration: loaded")
    case .reloadError:
      print("Configuration: reload error" + (status.hasSnapshot ? " (last good snapshot retained)" : ""))
    }
  }

  private static func write(_ message: String, to stream: FileHandle) {
    stream.write(Data((message + "\n").utf8))
  }
}
