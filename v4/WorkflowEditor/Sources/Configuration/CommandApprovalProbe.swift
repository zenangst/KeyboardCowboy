import Configuration
import Darwin
import FileSystem
import Foundation
import KeyCodeSystem
import os

enum CommandApprovalProbe {
  struct Status: Codable, Sendable, Equatable {
    let manual: Bool?
    let keyboard: Bool?
  }

  private struct Request: Codable {
    let url: URL
    let digest: Data
    let configuration: String
    let group: String
    let workflow: String
    let commands: [String]
    let layout: Data?
  }

  private static let argument = "--read-command-approval-status"

  @MainActor static func reviews(
    in snapshot: ConfigurationDocument, at location: ConfigurationLocation,
    workflow: ConfigurationWriter.WorkflowAddress, commandID: String,
  ) -> (InlineShellApproval.Review, InlineShellApproval.Review?)? {
    let keyboard = InlineShellApproval.keyboardReview(
      in: snapshot, at: location, workflow: workflow, commandID: commandID,
    )
    guard let review = InlineShellApproval.review(
      in: snapshot, at: location, workflow: workflow, commandID: commandID,
    ) ?? keyboard else { return nil }

    if let keyboard, keyboard.compiledAppleScript?.bytes != review.compiledAppleScript?.bytes { return nil }
    return (review, keyboard)
  }

  @MainActor static func statuses(
    in snapshot: ConfigurationDocument, at location: ConfigurationLocation,
    workflow: ConfigurationWriter.WorkflowAddress, commandIDs: [String],
  ) -> [String: Status] {
    var result: [String: Status] = [:]
    for id in commandIDs {
      guard let (manual, keyboard) = reviews(in: snapshot, at: location, workflow: workflow, commandID: id)
      else { continue }

      result[id] = Status(
        manual: manual.binding == nil ? InlineShellApproval.isApproved(manual, at: location) : nil,
        keyboard: keyboard.map { InlineShellApproval.isApproved($0, at: location) },
      )
    }
    return result
  }

  /// The canonical keyboard review requires the main actor, so run it without sharing the UI's main thread.
  @concurrent static func inspect(
    _ draft: EditorConfiguration.RenameDraft, at location: ConfigurationLocation, commandIDs: [String],
    layout: Data?,
  ) async -> [String: Status]? {
    guard !Task.isCancelled, let executable = Bundle.main.executableURL,
          let context = try? EditorConfiguration.ShellApprovalContext(at: location, layout: layout) else { return nil }

    let address = draft.address
    let request = Request(
      url: location.url, digest: location.snapshotDigest(for: draft.snapshot.source),
      configuration: address.configurationID,
      group: address.groupID, workflow: address.workflowID, commands: commandIDs, layout: layout,
    )
    guard let data = try? JSONEncoder().encode(request),
          let response = await run(executable, input: data), !Task.isCancelled,
          (try? EditorConfiguration.ShellApprovalContext(at: location, layout: layout)) == context,
          (try? FileSystem.RevisionedFile.read(at: location.url)) == draft.snapshot.source else { return nil }

    return try? JSONDecoder().decode([String: Status].self, from: response)
  }

  @MainActor static func respondIfRequested() -> Bool {
    guard CommandLine.arguments.dropFirst().first == argument else { return false }

    if !WorkflowEditorMain.isPrivateAcceptance, let response = try? response() {
      try? FileHandle.standardOutput.write(contentsOf: response)
    }
    return true
  }

  @MainActor private static func response() throws -> Data? {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let request = try JSONDecoder().decode(Request.self, from: input)
    let home = (0 ..< 4).reduce(request.url) { url, _ in url.deletingLastPathComponent() }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    guard location.url.standardizedFileURL == request.url.standardizedFileURL,
          request.layout == (try? KeyCodeSystem.Layout.ShortcutLookup.current())?.fingerprint else { return nil }

    let source = try ConfigurationReader.read(from: location.url)
    guard location.snapshotDigest(for: source) == request.digest else { return nil }

    let snapshot = try ConfigurationReader.parse(source)
    let address = ConfigurationWriter.WorkflowAddress(
      configurationID: request.configuration, groupID: request.group, workflowID: request.workflow,
    )
    return try JSONEncoder().encode(
      statuses(in: snapshot, at: location, workflow: address, commandIDs: request.commands),
    )
  }

  private static func run(_ executable: URL, input: Data) async -> Data? {
    let process = Process()
    let stdin = Pipe()
    let stdout = Pipe()
    process.executableURL = executable
    process.arguments = [argument]
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let queue = DispatchQueue.global(qos: .userInitiated)

    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        queue.async {
          let writer = stdin.fileHandleForWriting
          defer { try? writer.close() }
          do {
            try cancelled.withLock {
              guard !$0 else { throw CancellationError() }

              try process.run()
            }
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            try writer.write(contentsOf: input)
            try writer.close()
            let output = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            continuation.resume(returning: process.terminationStatus == 0 ? output : nil)
          } catch {
            cancelled.withLock { _ in
              if process.isRunning { process.terminate() }
            }
            continuation.resume(returning: nil)
          }
        }
      }
    } onCancel: {
      queue.async {
        cancelled.withLock {
          $0 = true
          if process.isRunning { process.terminate() }
        }
      }
    }
  }
}
