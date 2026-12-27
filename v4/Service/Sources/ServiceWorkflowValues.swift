import Commands
import Foundation
import ScriptingFeature

enum ServiceWorkflowValues {
  enum Failure: Error { case invalidText, invalidOpenDestination }

  static func inputVariables(_ runtime: [String: String], snapshot: [String: String]) -> [String: String] {
    runtime.merging(snapshot) { _, captured in captured }
  }

  static func shortcutOutput(name: String, stdout: String?) -> String {
    // v3 assigns the display name plus the newline-trimmed stdout, not raw stdout.
    stdout.map { name + " " + $0.trimmingCharacters(in: .newlines) } ?? name
  }

  static func legacyUserModeOutput(_ action: LegacyUserModeState.Action, name: String, isEnabled: Bool) -> String {
    let separator = action == .toggle ? ": " : " "
    return name + separator + (isEnabled ? "✅" : "⏸️")
  }

  @MainActor static func runAppleScript(
    _ command: Command.Script,
    using dispatcher: ScriptCommandDispatcher,
    validateOutput: (String?) throws -> Void = { _ in },
  ) async throws -> String {
    guard case .appleScript(variant: .regular) = command.kind, case let .inline(source) = command.source
    else { throw CocoaError(.executableLoad) }

    let output = try await dispatcher.executeReviewedAppleScript(id: command.id) { source }
    try validateOutput(output)
    return scriptOutput(command.meta, output: output)
  }

  static func scriptOutput(_ metadata: Command.Metadata, output: String?) -> String {
    guard let output else { return metadata.name }

    // v3 keeps the raw result for a named variable and formats display-only output.
    return metadata.variableName != nil ? output : shortcutOutput(name: metadata.name, stdout: output)
  }

  static func resolve(
    _ insertion: Command.Text.Insertion,
    variables: [String: String],
  ) throws -> Command.Text.Insertion {
    var replacements = variables
    let references = Command.ContextVariable.referenced(in: insertion.input)
    for reference in references where reference != .selectedText && replacements[reference.rawValue] == nil {
      replacements[reference.rawValue] = "$" + reference.rawValue
    }
    let result = try Command.Text.Insertion(
      input: expand(insertion.input, variables: replacements, failure: .invalidText),
      mode: insertion.mode,
      actions: insertion.actions,
      meta: insertion.meta,
    )
    guard result.isValid else { throw Failure.invalidText }

    return result
  }

  static func resolve(_ command: Command.Open, variables: [String: String]) throws -> (url: URL, output: String) {
    guard Command.ContextVariable.referenced(in: command.path).allSatisfy({
      $0 == .selectedText || variables[$0.rawValue] != nil
    }) else { throw Failure.invalidOpenDestination }

    var resolved = command
    resolved.path = try expand(command.path, variables: variables, failure: .invalidOpenDestination)
    guard let url = resolved.literalURL else { throw Failure.invalidOpenDestination }

    return (url, command.name.isEmpty ? resolved.path : command.name)
  }

  private static func expand(_ input: String, variables: [String: String], failure: Failure) throws -> String {
    guard !variables.isEmpty, input.contains("$") else { return input }

    let tokens = variables.keys.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
    var remaining = input[...]
    var resolved = ""
    var byteCount = 0
    func append(_ part: Substring) throws {
      byteCount += part.utf8.count
      guard byteCount <= 16384 else { throw failure }

      resolved += part
    }
    while let dollar = remaining.firstIndex(of: "$") {
      try append(remaining[..<dollar])
      remaining = remaining[remaining.index(after: dollar)...]
      // Match the longest known name and never expand dollars inside a replacement.
      if let name = tokens.first(where: { remaining.hasPrefix($0) }), let value = variables[name] {
        try append(value[...])
        remaining = remaining.dropFirst(name.count)
      } else {
        try append("$")
      }
    }
    try append(remaining)

    return resolved
  }
}
