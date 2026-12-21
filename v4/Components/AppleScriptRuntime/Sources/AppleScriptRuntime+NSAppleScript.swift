import Cocoa
import RuntimeEnvironment

public extension AppleScriptRuntime {
  final class NSAppleScript: Sendable {
    let mode: Mode

    enum Mode: @unchecked Sendable {
      case production(Cocoa.NSAppleScript)
      #if DEBUG
        case testing
      #endif
    }

    public init(_ env: RuntimeEnvironment.Mode, source: String) throws {
      switch env {
      case .production:
        guard let appleScript = Cocoa.NSAppleScript(source: source) else {
          throw Error.unableToCreateAppleScript(source: source)
        }

        mode = .production(appleScript)
      #if DEBUG
        case .testing:
          guard Testing.mock.createSource(source) else {
            throw Error.unableToCreateAppleScript(source: source)
          }

          mode = .testing
      #endif
      }
    }

    public init(
      _ env: RuntimeEnvironment.Mode,
      contentsOf url: URL,
      error errorInfo: AutoreleasingUnsafeMutablePointer<NSDictionary?>?,
    ) throws {
      var creationError: NSDictionary?
      let mode: Mode?
      switch env {
      case .production:
        mode = Cocoa.NSAppleScript(contentsOf: url, error: &creationError).map(Mode.production)
      #if DEBUG
        case .testing:
          if Testing.mock.createFile(url) {
            mode = .testing
          } else {
            mode = nil
            creationError = Testing.mock.createFileError(url).map(Self.errorDictionary(from:))
          }
      #endif
      }

      errorInfo?.pointee = creationError
      guard let mode else {
        if let creationError {
          throw Error.unableToResolveAppleScriptWithError(
            path: url.absoluteString,
            underlyingError: Self.error(from: creationError),
          )
        }
        throw Error.unableToResolveAppleScript(path: url.absoluteString)
      }

      self.mode = mode
    }

    public func compileAndReturnError(_ errorInfo: AutoreleasingUnsafeMutablePointer<NSDictionary?>?) throws {
      var compilationError: NSDictionary?
      let succeeded: Bool
      switch mode {
      case let .production(appleScript):
        succeeded = appleScript.compileAndReturnError(&compilationError)
      #if DEBUG
        case .testing:
          Testing.mock.onCompile()
          succeeded = Testing.mock.compileAndReturnError
          if !succeeded {
            compilationError = Testing.mock.compileError().map(Self.errorDictionary(from:))
          }
      #endif
      }
      errorInfo?.pointee = compilationError
      if !succeeded {
        if let compilationError {
          throw Error.unableToCompileWithError(Self.error(from: compilationError))
        }
        throw Error.unableToCompile
      }
    }

    public func executeAndReturnError(
      _ errorInfo: AutoreleasingUnsafeMutablePointer<NSDictionary?>?,
    ) throws -> NSAppleEventDescriptor {
      let descriptor: NSAppleEventDescriptor
      var executionError: NSDictionary?
      switch mode {
      case let .production(appleScript):
        descriptor = NSAppleEventDescriptor(.production(appleScript.executeAndReturnError(&executionError)))
      #if DEBUG
        case .testing:
          executionError = Testing.mock.execute().map(Self.errorDictionary(from:))
          descriptor = NSAppleEventDescriptor(.testing)
      #endif
      }

      errorInfo?.pointee = executionError
      if let executionError {
        throw Error.unableToExecute(Self.error(from: executionError))
      }

      return descriptor
    }

    #if DEBUG
      private static func errorDictionary(from error: NSError) -> NSDictionary {
        [
          Cocoa.NSAppleScript.errorNumber: error.code,
          Cocoa.NSAppleScript.errorMessage: error.localizedFailureReason ?? error.localizedDescription,
          Cocoa.NSAppleScript.errorBriefMessage: error.localizedDescription,
        ]
      }
    #endif

    private static func error(from dictionary: NSDictionary) -> NSError {
      let code = dictionary[Cocoa.NSAppleScript.errorNumber] as? Int ?? 0

      let errorMessage = dictionary[Cocoa.NSAppleScript.errorMessage] as? String ?? "Missing error message"
      let descriptionMessage = dictionary[Cocoa.NSAppleScript.errorBriefMessage] ?? "Missing description"
      let errorDomain = "com.zenangst.KeyboardCowboy.AppleScriptPlugin"
      return NSError(domain: errorDomain, code: code, userInfo: [
        NSLocalizedFailureReasonErrorKey: errorMessage,
        NSLocalizedDescriptionKey: descriptionMessage,
      ])
    }
  }
}
