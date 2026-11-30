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
  static func observe(from url: URL, onUpdate: (Update) -> Void) async {
    guard !Task.isCancelled else { return }
    let observer: FileSystem.FileObserver
    do {
      observer = try .init(at: url)
    } catch {
      onUpdate(.failure(.watchFailed(error.localizedDescription)))
      return
    }
    defer { observer.cancel() }

    var lastSource: Data?
    var lastError: String?
    func reload() async {
      let result = await readChangedDocument(from: url, ignoring: lastSource)
      guard !Task.isCancelled else { return }
      switch result {
      case let .success(document):
        let recovered = lastError != nil
        lastError = nil
        if let document {
          lastSource = document.source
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

    await reload()
    for await _ in observer.changes {
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return
      }
      await reload()
    }
  }

  @concurrent private static func readChangedDocument(
    from url: URL, ignoring lastSource: Data?,
  ) async -> Result<ConfigurationDocument?, ReadError> {
    do {
      let data = try read(from: url)
      return .success(data == lastSource ? nil : try parse(data))
    } catch let error as ReadError {
      return .failure(error)
    } catch {
      return .failure(.invalidDocument(error.localizedDescription))
    }
  }
}
