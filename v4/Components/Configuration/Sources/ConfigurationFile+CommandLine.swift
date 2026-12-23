import Commands
import Foundation
import Migration

extension ConfigurationDocument.CommandRow {
  var unresolvedCommandLine: Content? {
    guard kind == "builtInCommand", case .unsupported = content, let legacyPayload,
          inlineShellRevision == nil, keyboardScriptDigest == nil else { return nil }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let saved = try? V3CommandLine.convert(bytes), saved.meta.id.utf8.elementsEqual(id.utf8),
          saved.meta.isEnabled == isEnabled else { return nil }

    return .unresolvedCommandLine(argument: saved.argument, metadata: saved.meta)
  }
}
