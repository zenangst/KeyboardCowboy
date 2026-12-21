import Carbon
import Foundation
import OSAKit

public extension AppleScript {
  /// A flat compiled `.scpt` data-fork snapshot. Capturing it does not parse the script.
  struct CompiledFileSnapshot: Sendable {
    public enum LoadError: Error, Equatable, Sendable {
      case unsupportedLanguage
      case invalidCompiledScript
      case unexpectedOrigin
    }

    public let path: String
    public let bytes: Data

    /// Shares `FileSourceSnapshot`'s literal path rules, read errors, and byte cap.
    public init(at path: String) throws {
      let path = try FileSourceSnapshot.literalAbsolutePath(path)
      guard path.lowercased().hasSuffix(".scpt") else { throw FileSourceSnapshot.ReadError.unsupportedFormat }

      let bytes = try FileSourceSnapshot.readBytes(atAbsolutePath: path, rejectResourceFork: true)
      try self.init(path: path, bytes: bytes)
    }

    init(path: String, bytes: Data) throws {
      guard bytes.count <= FileSourceSnapshot.maximumByteCount
      else { throw FileSourceSnapshot.ReadError.sourceTooLarge }
      guard bytes.starts(with: "FasdUAS ".utf8) else { throw FileSourceSnapshot.ReadError.unsupportedFormat }

      self.path = path
      self.bytes = bytes
    }

    /// After authorizing `bytes`, load them without giving OSAKit an origin URL.
    @MainActor public func load() throws -> OSAScript {
      guard let descriptor = NSAppleEventDescriptor(descriptorType: DescType(typeOSAGenericStorage), data: bytes),
            let language = OSALanguage(forScriptDataDescriptor: descriptor)
      else { throw LoadError.invalidCompiledScript }
      guard Self.isAppleScript(language) else { throw LoadError.unsupportedLanguage }

      let script = try OSAScript(
        scriptDataDescriptor: descriptor, from: nil, languageInstance: language.sharedLanguageInstance(),
        using: .dontSetScriptLocation,
      )
      guard Self.isAppleScript(script.language) else { throw LoadError.unsupportedLanguage }
      guard script.isCompiled else { throw LoadError.invalidCompiledScript }
      guard script.url == nil else { throw LoadError.unexpectedOrigin }

      return script
    }

    /// An injected loading boundary receives only the captured bytes.
    @MainActor public func load<Loaded>(using loader: (Data) throws -> Loaded) rethrows -> Loaded {
      try loader(bytes)
    }

    private static func isAppleScript(_ language: OSALanguage) -> Bool {
      language.type == OSType(kOSAComponentType) &&
        language.subType == OSType(kAppleScriptSubtype) &&
        language.manufacturer == 0x6170_706C // 'appl'
    }
  }
}
