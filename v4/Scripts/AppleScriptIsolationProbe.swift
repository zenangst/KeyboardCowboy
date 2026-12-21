import Foundation
import OSAKit
import ScriptingFeature

private let hostID = "com.zenangst.keyboardcowboy.isolationprobe"
private let serviceID = hostID + ".arithmetic"

private func requirement(_ identifier: String) -> String {
  guard let team = Bundle.main.object(forInfoDictionaryKey: "ProbeTeam") as? String else { exit(1) }

  return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
}

@objc protocol ArithmeticProbe {
  func compute(reply: @escaping @Sendable (Int32, Bool) -> Void)
  #if AUTOMATION_PROBE
    func checkAutomation(reply: @escaping @Sendable (String) -> Void)
  #endif
}

@MainActor private func runCounter() async throws -> Bool {
  let dispatcher = ScriptCommandDispatcher(.production)
  let result = try await dispatcher.executeReviewedAppleScript(id: "counter") {
    """
    set n to 0
    repeat 300000 times
      set n to n + 1
    end repeat
    return n as text
    """
  }
  return result == "300000" && onMainThread()
}

private func onMainThread() -> Bool { Thread.isMainThread }

#if PROBE_HELPER
  @main private final class Helper: NSObject, NSXPCListenerDelegate, ArithmeticProbe {
    static func main() {
      let delegate = Helper()
      let listener = NSXPCListener.service()
      listener.delegate = delegate
      withExtendedLifetime(delegate) { listener.resume() }
    }

    func listener(_: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
      connection.setCodeSigningRequirement(requirement(hostID))
      connection.exportedInterface = NSXPCInterface(with: ArithmeticProbe.self)
      connection.exportedObject = self
      connection.resume()
      return true
    }

    func compute(reply: @escaping @Sendable (Int32, Bool) -> Void) {
      Task { @MainActor in
        let resources = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        let fixture = resources.appending(path: "Resources/Counter.txt")
        let readable = (try? Data(contentsOf: fixture)) == Data("fixture".utf8)
        let result = try? await runCounter()
        reply(getpid(), readable && result == true)
      }
    }

    #if AUTOMATION_PROBE
      func checkAutomation(reply: @escaping @Sendable (String) -> Void) {
        Task { @MainActor in reply(AutomationProbe.report()) }
      }
    #endif
  }
#else
  @main @MainActor private enum Host {
    static func main() {
      DispatchQueue.global().asyncAfter(deadline: .now() + 240) { exit(2) }
      Task {
        do {
          #if AUTOMATION_PROBE
            try await AutomationProbe.compare(connect())
          #else
            try await run()
          #endif
          exit(0)
        } catch {
          print("Probe failed:", error)
          exit(1)
        }
      }
      RunLoop.main.run()
      exit(1)
    }

    static func connect() -> NSXPCConnection {
      let connection = NSXPCConnection(serviceName: serviceID)
      connection.setCodeSigningRequirement(requirement(serviceID))
      connection.remoteObjectInterface = NSXPCInterface(with: ArithmeticProbe.self)
      connection.resume()
      return connection
    }

    static func request(_ connection: NSXPCConnection) async throws -> Int32 {
      try await withCheckedThrowingContinuation { continuation in
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
          continuation.resume(throwing: error)
        }
        guard let endpoint = proxy as? ArithmeticProbe else {
          continuation.resume(throwing: CocoaError(.coderInvalidValue))
          return
        }

        endpoint.compute { pid, verified in continuation.resume(returning: verified ? pid : 0) }
      }
    }

    static func verifyExecutor() async throws {
      guard let team = Bundle.main.object(forInfoDictionaryKey: "ProbeTeam") as? String else { exit(1) }

      let client = AppleScript.XPC(host: hostID, team: team)
      let dispatcher = ScriptCommandDispatcher(.production, isolated: client)
      if CommandLine.arguments.contains("--expect-rejection") {
        do {
          _ = try await dispatcher.executeReviewedAppleScript(id: "denied") { "return 1" }
          throw CocoaError(.executableLoad)
        } catch AppleScript.XPC.Failure.unconfirmed {
          print("Executor rejected wrong host identifier")
          return
        }
      }
      for value in [17, 23] {
        let output = try await dispatcher.executeReviewedAppleScript(id: "same") { "return \(value)" }
        guard output == String(value) else { throw CocoaError(.executableLoad) }
      }
      guard let path = realpath(FileManager.default.temporaryDirectory.path, nil) else { exit(1) }

      defer { free(path) }
      let directory = URL(filePath: String(cString: path))
      let file = directory.appending(path: "\(UUID()).scpt")
      let script = OSAScript(source: "return 42")
      guard let bytes = script.compiledData(forType: OSAStorageScriptType, using: [], error: nil)
      else { throw CocoaError(.executableLoad) }

      try bytes.write(to: file, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: file) }
      let snapshot = try AppleScript.CompiledFileSnapshot(at: file.path)
      try Data("replaced".utf8).write(to: file)
      guard try await dispatcher.executeReviewedAppleScriptFile(snapshot) == "42"
      else { throw CocoaError(.executableLoad) }

      print("Executor verified same-ID source changes and pinned compiled bytes after replacement")
      try await CallbackProbe.compare {
        try await dispatcher.executeReviewedAppleScript(id: "load") {
          "set n to 0\nrepeat 300000 times\nset n to n + 1\nend repeat\nreturn n"
        } == "300000"
      }
      let short = AppleScript.XPC(host: hostID, team: team, timeoutSeconds: 5)
      try await CallbackProbe.verifyStall(.init(.production, isolated: short))
      try await CallbackProbe.verifyCancellation(dispatcher)
    }

    static func run() async throws {
      try await verifyExecutor()
      let connection = connect()
      defer { connection.invalidate() }
      if CommandLine.arguments.contains("--expect-rejection") {
        do {
          _ = try await request(connection)
          throw CocoaError(.executableLoad)
        } catch CocoaError.xpcConnectionInvalid, CocoaError.xpcConnectionInterrupted {
          print("Rejected same-team client with wrong identifier")
          return
        }
      }
      let local = try await CallbackProbe.measure("In-process") { try await runCounter() }
      guard local else { throw CocoaError(.executableLoad) }

      let pid = try await CallbackProbe.measure("Cold") { try await request(connection) }
      guard pid > 0, pid != getpid() else { throw CocoaError(.executableLoad) }

      print("Host:", getpid(), "helper:", pid, "main thread, bundle fixture and output verified")
      let warm = try await CallbackProbe.measure("Warm") { try await request(connection) }
      guard warm == pid else { throw CocoaError(.executableLoad) }
    }
  }
#endif
