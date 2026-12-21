import FileSystem
import Foundation

public extension ConfigurationReader {
  enum Update: Sendable {
    case snapshot(ConfigurationDocument)
    /// The last successfully delivered snapshot, if any, remains current.
    case failure(ReadError)
    /// A read succeeded again without changing the last good snapshot.
    case recovered
  }

  @MainActor
  final class Baseline {
    fileprivate var source: Data?
    fileprivate var revision = 0

    public init() {}

    /// Call after a successful local save, before yielding to the watcher.
    public func acceptLocalSave(_ document: ConfigurationDocument) {
      source = document.source
      revision &+= 1
    }
  }

  struct MissingOverridePath: LocalizedError {
    public var errorDescription: String? { "Usage: --configuration <path>" }
  }

  static func overrideURL(in arguments: [String]) throws -> URL? {
    guard let flag = arguments.firstIndex(of: "--configuration") else { return nil }

    let index = arguments.index(after: flag)
    guard index < arguments.endIndex, !arguments[index].isEmpty, !arguments[index].hasPrefix("--") else {
      throw MissingOverridePath()
    }

    let path = (arguments[index] as NSString).expandingTildeInPath
    return URL(fileURLWithPath: path)
  }

  /// Observes one read-only configuration until the owning task is cancelled.
  @MainActor
  static func observe(from url: URL, baseline: Baseline? = nil, onUpdate: (Update) -> Void) async {
    guard !Task.isCancelled else { return }

    let observer: FileSystem.FileObserver
    do {
      observer = try .init(at: url)
    } catch {
      onUpdate(.failure(.watchFailed(error.localizedDescription)))
      return
    }
    defer { observer.cancel() }

    let baseline = baseline ?? Baseline()
    var lastError: String?

    await reload(url, baseline: baseline, lastError: &lastError, onUpdate: onUpdate)
    for await _ in observer.changes {
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return
      }
      await reload(url, baseline: baseline, lastError: &lastError, onUpdate: onUpdate)
    }
  }

  @MainActor private static func reload(
    _ url: URL, baseline: Baseline, lastError: inout String?, onUpdate: (Update) -> Void,
  ) async {
    while !Task.isCancelled {
      let revision = baseline.revision
      let readResult = await perform { try read(from: url) }
      guard !Task.isCancelled else { return }

      if revision != baseline.revision { continue }

      let result: Result<ConfigurationDocument?, ReadError> = switch readResult {
      case let .failure(error): .failure(error)
      case let .success(data) where data == baseline.source: .success(nil)
      case let .success(data):
        await perform { try parse(data) }.map(Optional.some)
      }
      guard !Task.isCancelled else { return }

      if revision != baseline.revision { continue }

      publish(result, baseline: baseline, lastError: &lastError, onUpdate: onUpdate)
      return
    }
  }

  @MainActor private static func publish(
    _ result: Result<ConfigurationDocument?, ReadError>, baseline: Baseline,
    lastError: inout String?, onUpdate: (Update) -> Void,
  ) {
    switch result {
    case let .success(document):
      let recovered = lastError != nil
      lastError = nil
      if let document {
        baseline.source = document.source
        onUpdate(.snapshot(document))
      } else if recovered {
        onUpdate(.recovered)
      }
    case let .failure(error):
      let message = error.localizedDescription
      guard message != lastError else { return }

      lastError = message
      onUpdate(.failure(error))
    }
  }

  @concurrent private static func perform<Value: Sendable>(
    _ work: @Sendable () throws -> Value,
  ) async -> Result<Value, ReadError> {
    do {
      return try .success(work())
    } catch let error as ReadError {
      return .failure(error)
    } catch {
      return .failure(.invalidDocument(error.localizedDescription))
    }
  }
}
