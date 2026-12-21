import Darwin
import FileSystem
import Foundation
import ProcessSystem
@testable import ScriptingFeature
import System
import Testing

private func runProcess(_ source: String) throws -> String? {
  let process = ProcessSystem.Process(.production, launchStyle: .headless(source))
  process.executableURL = URL(fileURLWithPath: "/bin/sh")
  process.arguments = ["-c", source]
  return try ShellScript.Executor(.production).execute(process)
}

@Test func `successful process still prefers and cleans stdout`() throws {
  #expect(try runProcess("printf '\\033[31mhello\\033[0m'; printf ignored >&2") == "hello")
  #expect(try runProcess("printf ignored >&2") == "")
}

@Test func `failed process retains both streams`() throws {
  do {
    _ = try runProcess("printf output; printf diagnostic >&2; exit 23")
    Issue.record("Expected a subprocess failure")
  } catch let error as ScriptProcessError {
    #expect(error.status == 23)
    #expect(error.reason == .exit)
    #expect(error.stdout == Data("output".utf8))
    #expect(error.stderr == Data("diagnostic".utf8))
    #expect(error.localizedDescription.contains("status 23"))
    #expect(error.localizedDescription.contains("diagnostic"))
  }
}

@Test func `malformed diagnostics retain surrounding text and raw bytes`() {
  let bytes = Data([65, 255, 66])
  let error = ScriptProcessError(status: 1, reason: .exit, stdout: bytes, stderr: Data())
  #expect(error.localizedDescription.hasSuffix("stdout: A�B"))
  #expect(error.stdout == bytes)
}

@Test func `signal termination is reported`() throws {
  do {
    _ = try runProcess("printf before; kill -TERM $$")
    Issue.record("Expected a subprocess failure")
  } catch let error as ScriptProcessError {
    #expect(error.reason == .signal)
    #expect(error.status == SIGTERM)
    #expect(error.stdout == Data("before".utf8))
    #expect(error.localizedDescription.contains("signal"))
  }
}

@Test func `inline and file shell failures propagate`() throws {
  let source = "#!/bin/sh\nprintf inline; printf problem >&2; exit 19"
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sh")
  try source.write(to: file, atomically: true, encoding: .utf8)
  defer { try? FileManager.default.removeItem(at: file) }
  for run in [
    { try ShellScript.Executor(.production).execute(ShellScript.Builder(.production).build(source)) },
    { try ShellScript.Executor(.production).executeFile(at: file.path) },
  ] {
    do {
      _ = try run()
      Issue.record("Expected a shell failure")
    } catch let error as ScriptProcessError {
      #expect(error.status == 19)
      #expect(error.stdout == Data("inline".utf8))
      #expect(error.stderr == Data("problem".utf8))
    }
  }
}

@Test func `jxa inline and file failures propagate`() throws {
  let source = "throw new Error('intentional JXA failure')"
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".js")
  try source.write(to: file, atomically: true, encoding: .utf8)
  defer { try? FileManager.default.removeItem(at: file) }
  for run in [
    { try JXA.Executor(.production).execute(source) },
    { try JXA.Executor(.production).execute(FilePath(file.path)) },
  ] {
    do {
      _ = try run()
      Issue.record("Expected a JXA failure")
    } catch let error as ScriptProcessError {
      #expect(error.status != 0)
      #expect(!error.stderr.isEmpty)
      #expect(String(data: error.stderr, encoding: .utf8)?.contains("intentional JXA failure") == true)
    }
  }
}
